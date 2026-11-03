return function(kind)
    local name = bar.settings.item or bar.name
    local hovered, scanning = false, false
    local rows = {}
    local title = kind == "wifi" and "Wi-Fi" or "Bluetooth"
    bar.add({name=name, position="right", icon=kind == "wifi" and "symbol:wifi" or "symbol:antenna.radiowaves.left.and.right",
        label=title, popup_width=bar.settings.popup_width or 320})
    local function popup(labels)
        local operations, next_rows = {}, {}
        for _, row in ipairs(rows) do table.insert(operations, {command="remove", item=row}) end
        for index, label in ipairs(labels) do
            if index > 32 then break end
            local row = name .. ".network." .. index
            next_rows[#next_rows+1] = row
            operations[#operations+1] = {command="add", item={name=row, position="popup", label=label}}
        end
        operations[#operations+1] = {command="set", item=name, patch={popup_items=next_rows, popup_open=hovered}}
        bar.batch(operations)
        rows = next_rows
    end
    local function update(value)
        if not value then return end
        if kind == "wifi" then
            bar.set(name, {label=value.ssid or (value.powered and "Wi-Fi" or "Wi-Fi off"), color=value.powered and "@foreground" or "@muted"})
        else
            local connected = 0
            for _, device in ipairs(value.devices or {}) do if device.connected then connected = connected + 1 end end
            bar.set(name, {label=connected > 0 and tostring(connected) or title, color=value.available and value.powered and "@foreground" or "@muted"})
        end
    end
    local function scan()
        if scanning then bar.set(name, {popup_open=true}); return end
        scanning = true
        popup({kind == "wifi" and "Scanning networks…" or "Discovering devices…"})
        bar.async(function()
            local ok, value = pcall(bar.sample, kind, "scan")
            scanning = false
            if not hovered then return end
            if not ok then popup({"Could not scan: " .. tostring(value)}); return end
            update(value)
            local labels = {title}
            if value.error then
                labels[#labels+1] = value.error
                if value.permission then labels[#labels+1] = "Run: barbar permissions " .. value.permission end
            elseif not value.powered then labels[#labels+1] = title .. " is turned off"
            else
                for _, entry in ipairs(value.networks or value.devices or {}) do
                    if #labels >= 30 then break end
                    local label = entry.ssid or entry.name
                    if entry.connected then label = "✓ " .. label end
                    if kind == "wifi" then label = label .. string.format("  %d dBm", entry.rssi)
                    elseif entry.paired then label = label .. " · paired" end
                    labels[#labels+1] = label
                end
                if #labels == 1 then labels[#labels+1] = "No networks or devices found" end
            end
            labels[#labels+1] = "Click the widget to open " .. title .. " settings"
            popup(labels)
        end)
    end
    bar.on("mouse.entered", function(event)
        if event.item ~= name then return end
        hovered = true
        bar.set(name, {popup_display=event.display or 0})
        scan()
    end)
    bar.on("mouse.exited", function(event)
        if event.item ~= name then return end
        hovered = false
        bar.set(name, {popup_open=false})
    end)
    bar.on("mouse.clicked", function(event)
        if event.item == name and event.button == 0 then bar.open_settings(kind) end
    end)
    if kind == "wifi" then
        bar.on("init", function() update(bar.sensor("wifi")) end)
        bar.on("wifi.changed", update)
    else
        local function refresh()
            bar.async(function()
                local ok, value = pcall(bar.sample, "bluetooth", "status")
                if ok then update(value) end
            end)
        end
        bar.on("init", refresh)
        bar.on("tick", refresh)
        bar.on("system.woke", refresh)
    end
end
