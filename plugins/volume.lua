local name = bar.settings.item or "volume"
bar.add({ name = name, position = "right", kind = "slider", width = 90, drawing = false })
local function update(audio)
    if audio then bar.set(name, {drawing = audio.available, value = audio.volume or 0}) end
end
bar.on("init", function() update(bar.sensor("audio")) end)
bar.on("audio.changed", update)
bar.on("slider.changed", function(event)
    if event.item == name then bar.set_volume(event.value); bar.set(name, {value = event.value}) end
end)
