local settings = bar.settings
local name = settings.item or bar.name
assert(type(settings.command) == "table" and #settings.command > 0, "command must be a nonempty argument array")
local command = {}
for _, arg in ipairs(settings.command) do
    assert(type(arg) == "string", "command arguments must be strings")
    command[#command + 1] = arg
end
if command[1]:find("/") and command[1]:sub(1, 1) ~= "/" then command[1] = bar.config_dir .. "/" .. command[1] end
local clickable = false
for _, event in ipairs(settings.events or {}) do if event == "mouse.clicked" and not settings.stream then clickable = true end end
bar.add({name=name, position=settings.position or "right", icon=settings.icon or "", clickable=clickable})
local function apply(output)
    if settings.json then bar.set(name, bar.json(output))
    else bar.set(name, {label=output:gsub("%s+$", "")}) end
end
local function arguments(sender, data)
    local args = {"/usr/bin/env", "NAME=" .. name, "SENDER=" .. sender,
        "CONFIG_DIR=" .. bar.config_dir, "INFO=" .. bar.encode(data),
        "BUTTON=" .. (data.button == 0 and "left" or data.button == 1 and "right" or "other"),
        "MODIFIER=" .. table.concat(data.modifier_names or {}, ","), "SCROLL_DELTA=" .. tostring(data.delta or 0)}
    for _, arg in ipairs(command) do args[#args + 1] = arg end
    return args
end
if settings.stream then
    local event = name .. ".output"
    bar.on("init", function() bar.watch(arguments("stream", {}), event) end)
    bar.on(event, function(data) apply(data.line) end)
else
    local function subscribe(event, sender)
        bar.on(event, function(data)
            if data.item and data.item ~= name then return end
            apply(bar.exec(arguments(sender, data), settings.timeout_ms or 3000))
        end)
    end
    subscribe("init", "forced")
    subscribe("tick", "routine")
    for _, event in ipairs(settings.events or {}) do subscribe(event, event) end
end
