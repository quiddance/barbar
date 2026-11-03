local name = bar.settings.item or bar.name
bar.add({name=name, position="right", icon="symbol:cpu", label="CPU …",
    kind=bar.settings.graph and "graph" or "item", width=bar.settings.graph and 110 or 0})
local function update(value)
    if not value or not value.available then return end
    bar.set(name, {label=string.format("%.0f%%", value.percent)})
    if bar.settings.graph then bar.push(name, value.percent / 100) end
end
bar.on("init", function() update(bar.sensor("cpu")) end)
bar.on("cpu.changed", update)
bar.on("resync", function() update(bar.sensor("cpu")) end)
