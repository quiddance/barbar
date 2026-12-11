local items, handlers, jobs, actions = {}, {}, {}, {}
local powers, power_calls, fail_power, sample_override, fail_exec, exec_result
local sensors = {
    cpu={available=true, percent=25}, memory={available=true, percent=50, used=8589934592},
    input_source={id="layout", name="English", language="en"}, wifi={powered=true, ssid="Home", rssi=-42},
}
local function load_plugin(name, settings)
    items, handlers, jobs, actions = {}, {}, {}, {}
    powers, power_calls, fail_power, sample_override, fail_exec, exec_result = {wifi=true,bluetooth=true}, {}, false, nil, false, ""
    bar = {
        name=name, settings=settings or {}, calendar_app="com.apple.iCal",
        add=function(item) assert(not items[item.name]); assert(item.color == nil or type(item.color) == "string"); items[item.name]=item end,
        set=function(name, patch) for key,value in pairs(patch) do items[name][key]=value end end,
        push=function(name,value) items[name].value=value end,
        batch=function(operations)
            for _,op in ipairs(operations) do
                if op.command == "remove" then items[op.item]=nil
                elseif op.command == "add" then bar.add(op.item)
                elseif op.command == "set" then bar.set(op.item, op.patch) end
            end
        end,
        on=function(event,fn) handlers[event]=fn end,
        observe=function(name,event) actions[#actions+1]={notification=name,event=event} end,
        query=function() return {bar={height=32},items=items} end,
        sensor=function(name) return sensors[name] end,
        async=function(fn) jobs[#jobs+1]=fn end,
        sleep=function() end,
        request_permission=function(kind) actions[#actions+1] = "permission:" .. kind end,
        set_radio_power=function(kind, enabled)
            power_calls[#power_calls+1] = {kind=kind,enabled=enabled}
            if fail_power then error("permission denied") end
            powers[kind] = enabled
            return {available=true,powered=enabled,can_toggle=true,ssid="Cached network name"}
        end,
        open_settings=function(name) actions[#actions+1]=name end,
        open_app=function(name) actions[#actions+1]=name end,
        show_utility=function(kind,options) actions[#actions+1]={utility=kind,options=options} end,
        wm=function(command) actions[#actions+1]=command; return sensors.wm or {enabled=false} end,
        utility_status=function(kind,options) return {label=kind .. " ready"} end,
        log=function() end,
        exec=function(args, timeout)
            actions[#actions+1]=args
            assert(timeout == 10000)
            if fail_exec then error("Automation denied") end
            return exec_result
        end,
        sample=function(kind)
            if sample_override then return sample_override end
            if kind == "disc" then return {available=true,percent=40,available_bytes=107374182400} end
            if kind == "wifi" then return {available=true,can_toggle=true,powered=powers.wifi,ssid=powers.wifi and "Home" or nil,rssi=powers.wifi and -42 or nil,networks={{ssid="Home",rssi=-42,connected=true},{ssid="Cafe",rssi=-60}}} end
            return {available=true,can_toggle=true,powered=powers.bluetooth,devices={{name="Keyboard",paired=true,connected=true},{name="Headphones",paired=false}}}
        end,
    }
    require=function(name) assert(SOURCES[name]); return assert(load(SOURCES[name]))() end
    assert(load(SOURCES[name]))()
    if handlers.init then handlers.init() end
end
local function run_job(index)
    local job = table.remove(jobs, index or 1)
    assert(job, "no pending job")
    job()
end
load_plugin("cpu", {graph=true}); assert(items.cpu.label == "25%" and items.cpu.value == 0.25 and not items.cpu.clickable)
handlers["cpu.changed"]({available=true,percent=75}); assert(items.cpu.value == 0.75)
load_plugin("memory", {format="bytes"}); assert(items.memory.label == "8.0 GiB" and not items.memory.clickable)
load_plugin("disc", {format="free"}); jobs[1](); assert(items.disc.label == "100 GiB free")
load_plugin("input_source"); assert(items.input_source.label == "EN" and items.input_source.show_icon == false)
handlers["input_source.changed"]({id="other",name="German",language="de"}); assert(items.input_source.label == "DE")
for _,name in ipairs({"time","date","clock"}) do
    load_plugin(name, {format="%Y",calendar_app="Fantastical"})
    assert(items[name].label == os.date("%Y"))
    assert(items[name].clickable)
    assert(items[name].show_icon == false and items[name].icon ~= "")
    handlers["mouse.clicked"]({item="other",button=0}); assert(actions[#actions] ~= "Fantastical")
    handlers["mouse.clicked"]({item=name,button=0}); assert(actions[#actions] == "Fantastical")
    actions={}
end
for _,name in ipairs({"time","date","clock","input_source"}) do
    load_plugin(name,{show_icon=true}); assert(items[name].show_icon == true)
end
load_plugin("wifi")
assert(items.wifi.icon == "symbol:wifi.level.3")
for _, case in ipairs({{-40,3}, {-60,3}, {-61,2}, {-70,2}, {-71,1}, {-90,1}, {0,0}, {false,0}, {"unknown",0}}) do
    handlers["wifi.changed"]({powered=true,rssi=case[1]})
    assert(items.wifi.icon == "symbol:wifi.level." .. case[2], "signal changes must update the icon even without an SSID")
end
handlers["wifi.changed"]({powered=true})
assert(items.wifi.icon == "symbol:wifi.level.0", "missing signal must not display full strength")
handlers["wifi.changed"]({powered=false,rssi=-42})
assert(items.wifi.icon == "symbol:wifi.slash")

for _,kind in ipairs({"wifi","bluetooth"}) do
    load_plugin(kind)
    if kind == "bluetooth" then run_job() end
    assert(items[kind].label == "" and items[kind].display_name ~= "")
    handlers[kind .. ".changed"]({powered=false,can_toggle=true})
    assert(items[kind].label == "" and items[kind].color == "@muted")
    assert(items[kind].icon == (kind == "wifi" and "symbol:wifi.slash" or "symbol:bluetooth"))
end
for _,kind in ipairs({"wifi","bluetooth"}) do
    load_plugin(kind)
    if kind == "bluetooth" then run_job() end
    handlers["mouse.entered"]({item=kind})
    handlers["mouse.exited"]({item=kind})
    handlers["mouse.entered"]({item=kind == "wifi" and "bluetooth" or "wifi"})
    assert(not items[kind].popup_open, "hovering another widget must dismiss immediately")
    run_job() -- The old scan must not reopen the dismissed popup.
    assert(not items[kind].popup_open)
    handlers["mouse.entered"]({item=kind})
    run_job() -- The old exit timer must not close a newly reopened popup.
    assert(items[kind].popup_open)
    run_job()
    handlers["mouse.entered"]({item="volume"})
    assert(not items[kind].popup_open, "hovering a non-radio widget must also dismiss")
end
for _,kind in ipairs({"wifi","bluetooth"}) do
    load_plugin(kind,{show_label=true})
    if kind == "bluetooth" then run_job() end
    handlers["mouse.entered"]({item=kind,display=2})
    assert(items[kind].popup_display == 2)
    assert(items[kind].popup_open and #items[kind].popup_items == 3)
    handlers["mouse.clicked"]({item=kind,button=0}); assert(actions[#actions] ~= kind and items[kind].popup_open)
    handlers["popup.closed"]({item=kind})
    assert(not items[kind].popup_open)
    run_job(); assert(not items[kind].popup_open, "late scan reopened popup")
    handlers["mouse.entered"]({item=kind}); run_job()
    assert(items[kind].popup_open and #items[kind].popup_items == 4)
    assert(items[kind].clickable and items[kind .. ".power"].clickable and items[kind .. ".settings"].clickable)
    assert(not items[kind .. ".network.1"].clickable, "discovery rows are informational")
    local row=items[items[kind].popup_items[2]]
    assert(row.label:find(kind == "wifi" and "Home" or "Keyboard",1,true))
    if kind == "wifi" then
        assert(items.wifi.icon == "symbol:wifi.level.3", "scanning must retain the current signal strength")
        local other=items[kind .. ".network.2"]
        assert(row.label == "Home" and row.icon == "✓" and row.detail == "-42 dBm")
        assert(other.label == "Cafe" and other.icon == "" and other.detail == "-60 dBm")
        assert(row.icon_style.width == other.icon_style.width and row.hoverable and other.hoverable)
    end
    local power = kind .. ".power"
    handlers["mouse.exited"]({item=kind})
    assert(items[kind].popup_open, "popup must allow crossing the gap")
    handlers["mouse.entered"]({item=power}); run_job()
    assert(items[kind].popup_open, "entering controls must cancel dismissal")
    handlers["mouse.clicked"]({item=power,button=0})
    assert(not items[power].clickable, "pending controls must lose their hover/click affordance")
    handlers["mouse.clicked"]({item=power,button=0})
    assert(#jobs == 1, "duplicate clicks must not queue another power request")
    run_job(); assert(powers[kind] == false and power_calls[1].enabled == false)
    assert(items[kind].label:find("off",1,true), "a cached network name must not hide the off state")
    run_job(); assert(items[kind].label:find("off",1,true))
    assert(items[power].label:find(" on",1,true))
    handlers["mouse.clicked"]({item=power,button=0}); run_job(); run_job()
    assert(powers[kind] and power_calls[2].enabled)
    fail_power = true
    handlers["mouse.clicked"]({item=power,button=0}); run_job()
    assert(powers[kind], "a failed power change must not fake the new state")
    assert(items[kind .. ".network.1"].label:find("permission denied",1,true))
    handlers["mouse.clicked"]({item=kind .. ".settings",button=0})
    assert(actions[#actions] == kind and not items[kind].popup_open)

    load_plugin(kind,{show_label=true})
    if kind == "bluetooth" then run_job() end
    handlers["mouse.entered"]({item=kind})
    handlers["mouse.clicked"]({item=power,button=0})
    run_job(2) -- Complete the control request before the old discovery request.
    sample_override = {available=true,powered=true,can_toggle=true,networks={},devices={}}
    run_job()
    assert(items[kind].label:find("off",1,true), "stale discovery must not undo the confirmed power state")
    sample_override = nil
    run_job()
    handlers[kind .. ".changed"]({available=true,powered=false,can_toggle=false})
    handlers["mouse.clicked"]({item=power,button=0})
    assert(#power_calls == 1, "unsupported controls must not send power requests")
    assert(not items[power].clickable)
    handlers["mouse.exited"]({item=kind}); run_job()
    assert(not items[kind].popup_open)
    handlers["popup.closed"]({item=kind})
    handlers["mouse.entered"]({item=kind}); run_job()
    local required = kind == "wifi" and "location" or "bluetooth"
    handlers[kind .. ".changed"]({available=false,can_toggle=false,permission=required})
    local permission_button = kind == "wifi" and kind .. ".permission" or power
    assert(items[permission_button].clickable)
    handlers["mouse.clicked"]({item=permission_button,button=0})
    assert(actions[#actions] == "permission:" .. required and not items[kind].popup_open)
end

sensors.power={present=true,percent=0,charging=false}
load_plugin("battery")
for level=0,5 do
    handlers["power.changed"]({present=true,percent=level*20,charging=false})
    assert(items.battery.icon == "symbol:battery.level." .. level and items.battery.label == level*20 .. "%")
end
handlers["power.changed"]({present=true,percent=79,charging=true})
assert(items.battery.icon == "symbol:battery.level.4" and items.battery.label == "79% ⚡")
handlers["power.changed"]({present=true,percent=150})
assert(items.battery.icon == "symbol:battery.level.5" and items.battery.label == "100%")
handlers["power.changed"]({present=false})
assert(not items.battery.drawing)

sensors.media={available=true,app="Spotify",title="First",artist="Artist",playing=true}
load_plugin("spotify")
assert(items["spotify.track"].drawing and items["spotify.track"].label == "Artist · First" and items.spotify.position == "center")
assert((items["spotify.track"].label_style.width or 0) == 0 and items["spotify.track"].label_style.max_chars == 28 and items["spotify.track"].label_style.scroll)
local long_title = string.rep("Long title 🎵 ", 20)
handlers["media.changed"]({available=true,app="Spotify",title=long_title,artist="Artist",playing=true})
assert(items["spotify.track"].label == "Artist · " .. long_title, "scrolling must retain the full track title")
assert(items["spotify.playpause"].icon == "symbol:pause.fill" and items["spotify.playpause"].display_name == "Pause Spotify" and #jobs == 0)
handlers["media.changed"]({available=true,app="Music",title="Other",artist="Other"})
assert(items["spotify.track"].drawing and items["spotify.track"].label == "Spotify", "Spotify must stay visible without showing another player's track")
handlers["spotify.notification"]({info={Name="Second",Artist="Artist",["Player State"]="Paused"}})
assert(items["spotify.track"].drawing and items["spotify.track"].label == "Artist · Second" and items["spotify.track"].color == "@muted")
handlers["media.changed"]({available=true,app="Spotify",title="Stale",artist="Old"})
assert(items["spotify.track"].label == "Artist · Second", "native metadata must not overwrite newer Spotify notifications")
handlers["spotify.notification"]({info={Name="Second",["Player State"]="Playing"}})
assert(items["spotify.track"].label == "Second" and items["spotify.track"].color == "@foreground")
handlers["mouse.clicked"]({item="other",button=0})
assert(actions[#actions] ~= "com.spotify.client")
handlers["mouse.clicked"]({item="spotify.track",button=0})
assert(actions[#actions] == "com.spotify.client")
handlers["spotify.notification"]({info={["Player State"]="Stopped"}})
assert(items["spotify.track"].drawing and items["spotify.track"].label == "Spotify")
handlers["spotify.notification"]({info="invalid"})
assert(items["spotify.track"].drawing and items["spotify.track"].label == "Spotify")
assert(items["spotify.playpause"].icon == "symbol:play.fill" and items["spotify.playpause"].display_name == "Play Spotify")
sensors.media=nil
for _,state in ipairs({"playing", "paused", "stopped"}) do
    load_plugin("spotify"); exec_result=state .. "\n"; run_job()
    assert(items["spotify.playpause"].icon == (state == "playing" and "symbol:pause.fill" or "symbol:play.fill"))
    assert(items["spotify.playpause"].display_name == (state == "playing" and "Pause Spotify" or "Play Spotify"))
end
load_plugin("spotify"); fail_exec=true; run_job()
assert(items["spotify.playpause"].icon == "symbol:play.fill" and #jobs == 0)
load_plugin("spotify",{item="music",position="left"})
assert(items["music.track"].drawing and items["music.track"].label == "Spotify" and items.music.position == "left")
handlers["music.notification"]({info={}})
handlers["media.changed"]({available=true,app="Spotify",title="Native song",artist=""})
assert(items["music.track"].label == "Native song", "empty notifications must not block native metadata")
handlers["music.notification"]({info={Name="New song",["Player State"]="Playing"}})
exec_result="paused\n"; run_job()
assert(items["music.track"].drawing and items["music.track"].label == "New song")

assert(items.music.kind == "group" and #items.music.members == 4)
assert(items["music.playpause"].icon == "symbol:pause.fill")
handlers["music.notification"]({info={Name="New song",["Player State"]="Paused"}})
assert(items["music.playpause"].icon == "symbol:play.fill")
for _,control in ipairs({{"previous","previous track"},{"playpause","playpause"},{"next","next track"}}) do
    local event={item="music." .. control[1],button=0}
    handlers["mouse.clicked"](event)
    handlers["mouse.clicked"](event)
    assert(#jobs == 1, "duplicate clicks must not queue playback commands")
    run_job()
    local command=actions[#actions]
    assert(command[1] == "/usr/bin/osascript" and command[2] == "-e")
    assert(command[3] == 'tell application id "com.spotify.client" to ' .. control[2])
end
handlers["mouse.clicked"]({item="music.next",button=1})
assert(#jobs == 0)
fail_exec=true
handlers["mouse.clicked"]({item="music.playpause",button=0}); run_job()
assert(items["music.track"].label == "Spotify control unavailable")
fail_exec=false
handlers["mouse.clicked"]({item="music.playpause",button=0}); run_job()
assert(#jobs == 0, "failed commands must allow retry")

for _,kind in ipairs({"network","awake","timer","weather","world_clocks","temperature"}) do
    load_plugin(kind,{item="custom",city="Test city"})
    run_job()
    assert(items.custom.label == kind .. " ready")
    handlers["mouse.clicked"]({item="custom",button=0,display=2})
    assert(actions[#actions].utility==kind and actions[#actions].options.item=="custom" and actions[#actions].options.display==2)
    handlers.tick(); handlers.tick(); assert(#jobs==1); run_job()
end
sensors.audio = {available=true,volume=0.5,muted=false}
load_plugin("volume")
assert(items.volume.clickable and items.volume.icon=="symbol:speaker.wave.2")
for _,sample in ipairs({{0,"speaker"},{0.01,"speaker.wave.1"},{1/3,"speaker.wave.1"},
    {0.34,"speaker.wave.2"},{2/3,"speaker.wave.2"},{0.67,"speaker.wave.3"},{1,"speaker.wave.3"}}) do
    handlers["audio.changed"]({available=true,volume=sample[1],muted=false})
    assert(items.volume.icon == "symbol:" .. sample[2])
end
handlers["audio.changed"]({available=true,volume=1,muted=true})
assert(items.volume.icon == "symbol:speaker.slash")
handlers["audio.changed"]({available=false})
assert(items.volume.icon == "symbol:speaker")
handlers["audio.changed"](nil)
assert(items.volume.icon == "symbol:speaker")
handlers["mouse.clicked"]({item="volume",button=0})
assert(actions[#actions].utility=="volume")
load_plugin("date")
handlers["mouse.clicked"]({item="date",button=0})
assert(actions[#actions].utility=="calendar" and actions[#actions].options.calendar_app=="com.apple.iCal")

load_plugin("wm"); run_job(); assert(items.wm.drawing == false)
sensors.wm={enabled=true,focused=1,displays={{id="display",index=2}},workspaces={{name="dev",monitor="display",focused=true,visible=true,windows={{id=1,title="Editor",app_name="Editor App"}}},{name="web",monitor="display",focused=false,visible=false,windows={}}}}
handlers["wm.changed"](sensors.wm)
assert(items["wm.active"].label=="Editor App" and items["wm.dev"].width==26)
assert(items.wm.kind=="group" and #items.wm.members==2 and items["wm.dev"].display==2 and items["wm.dev"].highlight)
handlers["mouse.clicked"]({item="wm.web",button=0}); run_job(); assert(actions[#actions]=="workspace web")
handlers["mouse.clicked"]({item="wm.dev",button=1,display=2})
assert(items["wm.dev"].popup_open and items["wm.dev"].popup_display==2)
assert(items["wm.dev.window.1"].label=="Editor App — Editor" and items["wm.dev.window.1"].detail=="Minimize")
handlers["mouse.clicked"]({item="wm.dev.window.1",button=0});run_job();assert(actions[#actions]=="minimize-window 1")
sensors.wm.workspaces[1].windows[1].minimized=true
handlers["wm.changed"](sensors.wm);assert(not items["wm.dev.window.1"].clickable and items["wm.dev.window.1"].detail=="Minimized")
sensors.wm.workspaces[1].windows[1].minimized=false;sensors.wm.workspaces[1].windows[1].unavailable=true
handlers["wm.changed"](sensors.wm);assert(not items["wm.dev.window.1"].clickable and items["wm.dev.window.1"].detail=="Not visible")
for id=2,10 do sensors.wm.workspaces[1].windows[id]={id=id,title="Window "..id,app_name="App"} end
handlers["wm.changed"](sensors.wm);assert(items["wm.dev.window.next"])
handlers["mouse.clicked"]({item="wm.dev.window.next",button=0});assert(items["wm.dev.window.10"] and not items["wm.dev.window.1"])
handlers["mouse.clicked"]({item="wm.dev.window.previous",button=0});assert(items["wm.dev.window.1"])
handlers["mouse.exited"]({item="wm.dev"});handlers["mouse.entered"]({item="wm.dev.window.1"});run_job();assert(items["wm.dev"].popup_open)
handlers["mouse.entered"]({item="wm.web"});assert(not items["wm.dev"].popup_open and items["wm.web"].popup_open)
handlers["mouse.exited"]({item="wm.web"});run_job();assert(not items["wm.web"].popup_open)
handlers["wm.changed"]({enabled=false}); assert(not items.wm.drawing and not items["wm.dev"].drawing)
