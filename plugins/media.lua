local name = bar.settings.item or "media"
local event = name .. ".notification"
bar.add({ name = name, position = "center", drawing = false })
bar.observe("com.spotify.client.PlaybackStateChanged", event)
bar.observe("com.apple.Music.playerInfo", event)
local function update(media)
    if not media or not media.available then bar.set(name, {drawing=false}); return end
    bar.set(name, {label = media.artist ~= "" and (media.artist .. " · " .. media.title) or media.title,
        image = media.artwork and "media.artwork" or "", drawing = true})
end
bar.on("init", function() update(bar.sensor("media")) end)
bar.on("media.changed", update)
bar.on(event, function(notification)
    local native = bar.sensor("media")
    if native and native.available and native.source == "native" then return end
    local info = notification.info
    local artist, title = info.Artist or "", info.Name or ""
    bar.set(name, {label = artist ~= "" and (artist .. " · " .. title) or title,
        drawing = title ~= "" and info["Player State"] ~= "Stopped"})
    bar.emit("media.changed", {available = title ~= "", source = "notification", artist = artist, title = title, album = info.Album or "", state = info["Player State"] or ""})
end)
