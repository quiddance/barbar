bar.add({name="connection", position="right", icon="●", drawing=false,
    icon_style={color="@success"}})
local function network(state)
    if state then bar.set("connection", {label=state.online and "Online" or "Offline", drawing=true}) end
end
bar.on("init", function() network(bar.sensor("network")) end)
bar.on("network.changed", network)
local phase = 0
bar.on("tick", function()
    phase = phase + 0.5
    bar.push("popup.graph", (math.sin(phase) + 1) / 2)
end)
local function animate()
    bar.animate("menu", {width=180, background="@accent/40"}, 250, "ease_out")
    bar.animate("menu", {width=95, background="@transparent"}, 250, "ease_in_out", true)
end
bar.on("mouse.clicked", function(event)
    if event.item == "menu" and event.button == 0 then animate() end
    if event.item == "details" and event.button == 0 then
        for _, item in ipairs(bar.query().items) do
            if item.name == "details" then bar.set("details", {popup_open=not item.popup_open}); break end
        end
    end
end)
bar.on("popup.selected", function(event)
    if event.item ~= "menu" then return end
    if event.index == 0 then animate()
    elseif event.path[2] == 0 then bar.animate("/^(menu|details)$/", {opacity=0.4})
    else bar.animate("/^(menu|details)$/", {opacity=1}) end
end)
bar.on("slider.changed", function(event)
    if event.item == "popup.level" then
        bar.set("popup.status", {label=string.format("Preview level: %.0f%%", event.value * 100)})
    end
end)
