local name = bar.settings.item or "battery"
bar.add({ name = name, position = "right", icon = "⚡" })
local function update()
    local output = bar.exec({ "/usr/bin/pmset", "-g", "batt" })
    local percent = output:match("(%d+)%%")
    bar.set(name, { label = percent and (percent .. "%") or "AC", drawing = true })
end
bar.on("init", update)
bar.on("tick", update)
bar.on("system.woke", update)
