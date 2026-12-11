local name = bar.settings.item or bar.name
local notification = name .. ".notification"
local notified = false
local track, previous, toggle, next_track = name .. ".track", name .. ".previous", name .. ".playpause", name .. ".next"
bar.add({name=name, display_name="Spotify", position=bar.settings.position or "center",
    kind="group", members={track,previous,toggle,next_track}, padding_left=0, padding_right=0})
bar.add({name=track, display_name="Spotify",
    icon="app:com.spotify.client", label="Spotify", drawing=true, clickable=true,
    label_style={max_chars=28, scroll=true}})
for _,button in ipairs({{previous,"Previous track","backward.end.fill"}, {toggle,"Play Spotify","play.fill"}, {next_track,"Next track","forward.end.fill"}}) do
    bar.add({name=button[1], display_name=button[2], icon="symbol:" .. button[3],
        label="", clickable=true, width=28, image_size=12, padding_left=8, padding_right=8})
end
bar.observe("com.spotify.client.PlaybackStateChanged", notification)

local function playback(state)
    if state ~= "Playing" and state ~= "Paused" and state ~= "Stopped" then return end
    bar.set(toggle, {icon=state == "Playing" and "symbol:pause.fill" or "symbol:play.fill",
        display_name=state == "Playing" and "Pause Spotify" or "Play Spotify"})
end
local function render(title, artist, playing)
    title = type(title) == "string" and title or ""
    artist = type(artist) == "string" and artist or ""
    local has_track = title ~= "" and playing ~= "Stopped"
    bar.set(track, {label=has_track and (artist ~= "" and (artist .. " · " .. title) or title) or "Spotify",
        drawing=true, popup={}, color=has_track and playing == "Paused" and "@muted" or "@foreground"})
    playback(playing)
end
local function update(media)
    if notified then return end
    if media and media.available and media.app == "Spotify" then
        render(media.title, media.artist, type(media.playing) == "boolean" and (media.playing and "Playing" or "Paused") or nil)
    else
        render(nil, nil, nil)
    end
end
bar.on("init", function()
    local media = bar.sensor("media")
    update(media)
    if media and media.available and media.app == "Spotify" and type(media.playing) == "boolean" then return end
    bar.async(function()
        local ok, state = pcall(bar.exec, {"/usr/bin/osascript", "-e", 'if application id "com.spotify.client" is running then\n tell application id "com.spotify.client" to return player state as text\nelse\n return "stopped"\nend if'}, 10000)
        if ok and not notified and type(state) == "string" then
            playback(({playing="Playing",paused="Paused",stopped="Stopped"})[state:match("^%s*(%a+)%s*$")])
        end
    end)
end)
bar.on("media.changed", update)
bar.on(notification, function(event)
    local info = event and event.info
    if type(info) ~= "table" or (type(info.Name) ~= "string" and info["Player State"] ~= "Stopped") then return end
    notified = true
    render(info.Name, info.Artist, info["Player State"])
end)
local commands = {[previous]="previous track", [toggle]="playpause", [next_track]="next track"}
local busy = false
bar.on("mouse.clicked", function(event)
    if event.button ~= 0 then return end
    if event.item == track then bar.open_app("com.spotify.client"); return end
    local command = commands[event.item]
    if not command or busy then return end
    busy = true
    bar.async(function()
        local ok, err = pcall(bar.exec, {"/usr/bin/osascript", "-e", 'tell application id "com.spotify.client" to ' .. command}, 10000)
        busy = false
        if not ok then
            bar.log("Spotify control failed: " .. tostring(err))
            bar.set(track, {label="Spotify control unavailable", popup={"Allow Barbar to control Spotify in System Settings → Privacy & Security → Automation, then retry."}})
        end
    end)
end)
