local name = bar.settings.item or bar.name
bar.add({name=name, position="right", icon="symbol:memorychip", label="RAM …",
    kind=bar.settings.graph and "graph" or "item", width=bar.settings.graph and 110 or 0})
local function update(value)
    if not value or not value.available then return end
    local label = bar.settings.format == "bytes" and string.format("%.1f GiB", value.used / 1073741824)
        or string.format("%.0f%%", value.percent)
    bar.set(name, {label=label})
    if bar.settings.graph then bar.push(name, value.percent / 100) end
end
bar.on("init", function() update(bar.sensor("memory")) end)
bar.on("memory.changed", update)
bar.on("resync", function() update(bar.sensor("memory")) end)
