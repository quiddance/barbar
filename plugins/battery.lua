local name = bar.settings.item or "battery"
bar.add({ name = name, display_name = "Battery", position = "right", icon = "symbol:battery.level.0", image_size = 24, drawing = false })
local function update(power)
    if not power then return end
    local percent = type(power.percent) == "number" and math.max(0, math.min(100, power.percent)) or nil
    local level = percent and math.floor(percent / 20 + 0.5) or 0
    bar.set(name, {
        label = (percent and (string.format("%.0f", percent) .. "%") or "AC") .. (power.charging and " ⚡" or ""),
        icon = "symbol:battery.level." .. level, drawing = power.present,
    })
end
bar.on("init", function() update(bar.sensor("power")) end)
bar.on("power.changed", update)
