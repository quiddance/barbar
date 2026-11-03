local name = bar.settings.item or "battery"
bar.add({ name = name, position = "right", icon = "⚡", drawing = false })
local function update(power)
    if not power then return end
    bar.set(name, {
        label = power.percent and (string.format("%.0f", power.percent) .. "%") or "AC",
        icon = power.charging and "⚡" or "▰", drawing = power.present,
    })
end
bar.on("init", function() update(bar.sensor("power")) end)
bar.on("power.changed", update)
