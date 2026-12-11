return function(kind)
    local name = bar.settings.item or bar.name
    local title = kind == "wifi" and "Wi-Fi" or "Bluetooth"
    local power_row, settings_row = name .. ".power", name .. ".settings"
    local permission_row = name .. ".permission"
    local hovered, visible, scanning, changing = false, false, false, false
    local powered, can_toggle, control_error, permission
    local hover_version, revision = 0, 0
    local rows, lines = {}, {}
    local scan
    bar.add({name=name, display_name=title, position="right", icon=kind == "wifi" and "symbol:wifi" or "symbol:bluetooth",
        label=bar.settings.show_label and title or "", popup_width=bar.settings.popup_width or 320, clickable=true})

    local function popup(next_lines)
        if next_lines then lines = next_lines end
        local operations, next_rows = {}, {}
        for _, row in ipairs(rows) do operations[#operations+1] = {command="remove", item=row} end
        local function add(row, label, icon, color, clickable)
            next_rows[#next_rows+1] = row
            local item={name=row, position="popup", icon=icon or "", color=color or "@foreground", clickable=clickable or false}
            if type(label) == "table" then for key,value in pairs(label) do item[key]=value end
            else item.label=label end
            operations[#operations+1] = {command="add", item=item}
        end
        local label = powered == nil and ("Checking " .. title .. "…") or ("Turn " .. title .. (powered and " off" or " on"))
        if permission == "bluetooth" then label = "Allow Bluetooth access…"
        elseif can_toggle == false then label = title .. " power control unavailable" end
        if changing then label = "Changing " .. title .. "…" end
        local actionable = not changing and (permission == "bluetooth" or can_toggle and powered ~= nil)
        add(power_row, label, "symbol:power", actionable and "@accent" or "@muted", actionable)
        if permission == "location" then add(permission_row, "Allow Location access…", "symbol:location", "@accent", true) end
        for index, label in ipairs(lines) do
            if #next_rows >= 31 then break end
            add(name .. ".network." .. index, label)
        end
        add(settings_row, "Open " .. title .. " settings…", nil, nil, true)
        operations[#operations+1] = {command="set", item=name, patch={popup_items=next_rows, popup_open=visible}}
        bar.batch(operations)
        rows = next_rows
    end

    local function update(value)
        if not value then return end
        if kind == "bluetooth" or value.permission or value.networks then permission = value.permission end
        if value.powered ~= nil then powered = value.powered end
        if value.can_toggle ~= nil then can_toggle = value.can_toggle
        elseif can_toggle == nil then can_toggle = value.available ~= false end
        if kind == "wifi" then
            local rssi = value.rssi
            local level = type(rssi) == "number" and rssi < 0 and (rssi >= -60 and 3 or rssi >= -70 and 2 or 1) or 0
            bar.set(name, {label=bar.settings.show_label and (powered and (value.ssid or "Wi-Fi") or "Wi-Fi off") or "",
                icon=powered and ("symbol:wifi.level." .. level) or "symbol:wifi.slash", color=powered and "@foreground" or "@muted"})
        else
            local connected = 0
            for _, device in ipairs(value.devices or {}) do if device.connected then connected = connected + 1 end end
            bar.set(name, {label=bar.settings.show_label and (powered == false and "Bluetooth off" or connected > 0 and tostring(connected) or title) or "",
                color=powered and "@foreground" or "@muted"})
        end
    end

    scan = function()
        if scanning or changing then popup(); return end
        scanning = true
        local request = revision
        popup({kind == "wifi" and "Scanning networks…" or "Discovering devices…"})
        bar.async(function()
            local ok, value = pcall(bar.sample, kind, "scan")
            scanning = false
            if not visible then return end
            if request ~= revision then
                if not control_error then scan() end
                return
            end
            if not ok then popup({"Could not scan: " .. tostring(value)}); return end
            update(value)
            local labels = {}
            if value.error then
                labels[#labels+1] = value.error
            elseif not powered then labels[#labels+1] = title .. " is turned off"
            else
                for _, entry in ipairs(value.networks or value.devices or {}) do
                    if #labels >= 30 then break end
                    local label = entry.ssid or entry.name
                    if kind == "wifi" then
                        label={label=label, icon=entry.connected and "✓" or "", detail=string.format("%d dBm",entry.rssi),
                            icon_style={font="SF Pro Text",width=14,padding=0},label_style={align="left"},hoverable=true}
                    else
                        if entry.connected then label = "✓ " .. label end
                        if entry.paired then label = label .. " · paired" end
                    end
                    labels[#labels+1] = label
                end
                if #labels == 0 then labels[#labels+1] = "No networks or devices found" end
            end
            popup(labels)
        end)
    end

    local function close()
        visible, hovered = false, false
        hover_version = hover_version + 1
        bar.set(name, {popup_open=false})
    end
    local function owns(item)
        return item and (item == name or item:sub(1, #name + 1) == name .. ".")
    end
    bar.on("mouse.entered", function(event)
        if not owns(event.item) then
            if visible then close() end
            return
        end
        if event.item ~= name and not visible then return end
        local was_visible = visible
        hovered, visible = true, true
        hover_version = hover_version + 1
        if event.item == name then
            bar.set(name, {popup_display=event.display or 0})
            if not was_visible then control_error = nil; scan() else popup() end
        end
    end)
    bar.on("mouse.exited", function(event)
        if not owns(event.item) then return end
        hovered = false
        hover_version = hover_version + 1
        local version = hover_version
        bar.async(function()
            bar.sleep(250)
            if version == hover_version and not hovered then close() end
        end)
    end)
    bar.on("popup.closed", function(event) if event.item == name then close() end end)
    bar.on("mouse.clicked", function(event)
        if event.button ~= 0 then return end
        if event.item == name then
            local was_visible = visible
            hovered, visible = true, true
            hover_version = hover_version + 1
            bar.set(name, {popup_display=event.display or 0})
            if not was_visible then control_error = nil; scan() else popup() end
        elseif event.item == settings_row then
            close()
            bar.open_settings(kind)
        elseif visible and permission and (event.item == permission_row or event.item == power_row and permission == "bluetooth") then
            close()
            bar.request_permission(permission)
        elseif event.item == power_row and visible and not changing and powered ~= nil and can_toggle then
            local desired = not powered
            changing, control_error = true, nil
            revision = revision + 1
            popup()
            bar.async(function()
                local ok, value = pcall(bar.set_radio_power, kind, desired)
                changing = false
                if ok then
                    update(value)
                    if visible then scan() end
                else
                    control_error = tostring(value)
                    if visible then popup({"Power change failed: " .. control_error}) end
                end
            end)
        end
    end)
    bar.on(kind .. ".changed", function(value)
        local previous_permission = permission
        if value.powered ~= nil and value.powered ~= powered then revision = revision + 1 end
        update(value)
        if visible then
            if previous_permission and not permission then scan() else popup() end
        end
    end)
    if kind == "wifi" then
        bar.on("init", function() update(bar.sensor("wifi")) end)
    else
        local function refresh()
            bar.async(function()
                local request = revision
                local ok, value = pcall(bar.sample, "bluetooth", "status")
                if ok and not changing and request == revision then
                    update(value)
                    if visible then popup() end
                end
            end)
        end
        bar.on("init", refresh)
        bar.on("tick", refresh)
        bar.on("system.woke", refresh)
    end
end
