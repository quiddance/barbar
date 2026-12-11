-- Official integration; the core knows only generic items, commands, and events.
local bin = bar.settings.command or "aerospace"
local prefix = bar.settings.prefix or "aerospace"
local position = bar.settings.position or "left"
local known = {}
local targets = {}
local active = prefix .. ".active"
local spaces = prefix .. ".spaces"
local stream = prefix .. ".event"
bar.add({ name = spaces, display_name = "AeroSpace Spaces", kind = "group", position = position, members = {}, padding_left = 0, padding_right = 0 })
bar.add({ name = active, display_name = "AeroSpace Active App", position = position, drawing = false })

local function query(args)
    local command = { bin }
    for _, arg in ipairs(args) do command[#command + 1] = arg end
    return bar.json(bar.exec(command))
end

local function refresh()
    local ok, workspaces = pcall(query, {
        "list-workspaces", "--all", "--json", "--format",
        "%{workspace}%{monitor-appkit-nsscreen-screens-id}%{workspace-is-focused}%{workspace-is-visible}",
    })
    if not ok then
        for name in pairs(known) do bar.set(name, { drawing = false }) end
        bar.set(active, { drawing = false })
        return
    end
    local windows = query({ "list-windows", "--all", "--json", "--format",
        "%{window-id}%{workspace}%{app-name}%{window-title}" })
    local apps = {}
    for _, window in ipairs(windows) do
        local workspace = window.workspace
        apps[workspace] = apps[workspace] or {}
        apps[workspace][window["app-name"]] = true
    end
    local barConfig = bar.query().bar or {}
    local tileSize = math.max(20, (barConfig.height or 32) - 6)
    local compact = bar.settings.show_apps == false
    local seen, members = {}, {}
    for _, workspace in ipairs(workspaces) do
        local id = workspace.workspace
        local name = prefix .. ".space." .. id
        local labels = {}
        for app in pairs(apps[id] or {}) do labels[#labels + 1] = app end
        table.sort(labels)
        local focused = workspace["workspace-is-focused"] == true or workspace["workspace-is-focused"] == "true"
        local visible = workspace["workspace-is-visible"] == true or workspace["workspace-is-visible"] == "true"
        if not known[name] then
            bar.add({ name = name, position = position, clickable = true })
            known[name] = true
        end
        local square = compact and tostring(id):match("^%d+$") ~= nil
        bar.set(name, {
            icon = id, label = compact and "" or table.concat(labels, " · "), highlight = focused,
            width = square and tileSize or 0,
            padding_left = square and 0 or 8, padding_right = square and 0 or 8,
            icon_style = { width = square and tileSize or 0, align = square and "center" or "left" },
            color = #labels > 0 and "@foreground" or "@muted", popup = labels,
            display = tonumber(workspace["monitor-appkit-nsscreen-screens-id"]) or 0,
            drawing = not bar.settings.hide_empty or visible or #labels > 0,
        })
        members[#members + 1] = name
        seen[name] = true
        targets[name] = id
    end
    for name in pairs(known) do
        if not seen[name] then bar.remove(name); known[name] = nil; targets[name] = nil end
    end
    bar.set(spaces, { members = members })
    local count, after_workspaces = 0, nil
    for _, item in ipairs(bar.query().items) do
        if item.name ~= active then
            count = count + 1
            if seen[item.name] then after_workspaces = count + 1 end
        end
    end
    if after_workspaces then bar.move(active, after_workspaces) end
    local focused_ok, focused = pcall(query, { "list-windows", "--focused", "--json" })
    local window = focused_ok and focused[1] or nil
    bar.set(active, { label = window and window["app-name"] or "", drawing = window ~= nil,
        popup = window and { window["window-title"] or "" } or {} })
end

bar.on("init", function()
    local streaming = pcall(bar.exec, { bin, "subscribe", "--help" })
    if streaming then
        bar.watch({ bin, "subscribe", "--all" }, stream)
    else
        bar.log("subscribe unavailable; using aerospace.changed hooks and periodic reconciliation")
    end
    refresh()
end)
bar.on(stream, refresh)
bar.on("tick", refresh)
bar.on("resync", refresh)
bar.on("aerospace.changed", refresh)
bar.on("front_app.changed", refresh)
bar.on("display.changed", refresh)
bar.on("windows.changed", refresh)
bar.on("system.woke", refresh)
bar.on("mouse.clicked", function(event)
    if targets[event.item] and event.button == 0 then
        bar.exec({ bin, "workspace", targets[event.item] })
        refresh()
    end
end)
