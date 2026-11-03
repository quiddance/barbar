local name = bar.settings.item or "clock"
bar.add({ name = name, position = "right", icon = "◷" })
local function update()
    bar.set(name, { label = os.date(bar.settings.format or "%a %d %b  %H:%M") })
end
bar.on("init", update)
bar.on("tick", update)
bar.on("system.woke", update)
