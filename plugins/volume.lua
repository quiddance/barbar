local name = bar.settings.item or "volume"
bar.add({name=name,display_name="Volume",position="right",icon="symbol:speaker",clickable=true})
local function update(audio)
    if not audio then return end
    local icon = "symbol:speaker"
    if audio.muted then icon = "symbol:speaker.slash"
    elseif audio.available ~= false and type(audio.volume) == "number" and audio.volume > 0 then
        local level = audio.volume <= 1/3 and 1 or audio.volume <= 2/3 and 2 or 3
        icon = "symbol:speaker.wave." .. level
    end
    bar.set(name,{icon=icon})
end
bar.on("init",function() update(bar.sensor("audio")) end)
bar.on("audio.changed",update)
bar.on("mouse.clicked",function(event)
    if event.item==name and event.button==0 then bar.show_utility("volume",{item=name,display=event.display}) end
end)
