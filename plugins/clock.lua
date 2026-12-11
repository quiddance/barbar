local name = bar.settings.item or "clock"
bar.add({ name = name, position = "right", icon = "symbol:clock", show_icon = bar.settings.show_icon == true, clickable = true })
local function update()
    bar.set(name, { label = os.date(bar.settings.format or "%a %d %b  %H:%M") })
end
bar.on("init", update)
bar.on("tick", update)
bar.on("system.woke", update)
bar.on("clock.changed", update)
bar.on("mouse.clicked", function(event)
    if event.item == name and event.button == 0 then
        if bar.settings.calendar_app then bar.open_app(bar.settings.calendar_app)
        else bar.show_utility("calendar",{calendar_app=bar.calendar_app,item=name,display=event.display}) end
    end
end)
