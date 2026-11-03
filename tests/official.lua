local items, handlers, jobs, actions = {}, {}, {}, {}
local powers, power_calls, fail_power, sample_override
local sensors = {
    cpu={available=true, percent=25}, memory={available=true, percent=50, used=8589934592},
    input_source={id="layout", name="English", language="en"}, wifi={powered=true, ssid="Home"},
}
local function load_plugin(name, settings)
    items, handlers, jobs, actions = {}, {}, {}, {}
    powers, power_calls, fail_power, sample_override = {wifi=true,bluetooth=true}, {}, false, nil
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
        log=function() end,
        sample=function(kind)
            if sample_override then return sample_override end
            if kind == "disc" then return {available=true,percent=40,available_bytes=107374182400} end
            if kind == "wifi" then return {available=true,can_toggle=true,powered=powers.wifi,ssid=powers.wifi and "Home" or nil,networks={{ssid="Home",rssi=-42,connected=true},{ssid="Cafe",rssi=-60}}} end
            return {available=true,can_toggle=true,powered=powers.bluetooth,devices={{name="Keyboard",paired=true,connected=true},{name="Headphones",paired=false}}}
        end,
    }
    require=function(name) assert(name == "radio"); return assert(load(SOURCES.radio))() end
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
load_plugin("input_source"); assert(items.input_source.label == "EN")
handlers["input_source.changed"]({id="other",name="German",language="de"}); assert(items.input_source.label == "DE")
for _,name in ipairs({"time","date"}) do
    load_plugin(name, {format="%Y",calendar_app="Fantastical"})
    assert(items[name].label == os.date("%Y"))
    assert(items[name].clickable)
    handlers["mouse.clicked"]({item="other",button=0}); assert(actions[#actions] ~= "Fantastical")
    handlers["mouse.clicked"]({item=name,button=0}); assert(actions[#actions] == "Fantastical")
    actions={}
end
for _,kind in ipairs({"wifi","bluetooth"}) do
    load_plugin(kind)
    if kind == "bluetooth" then run_job() end
    handlers["mouse.entered"]({item=kind,display=2})
    assert(items[kind].popup_display == 2)
    assert(items[kind].popup_open and #items[kind].popup_items == 3)
    handlers["mouse.clicked"]({item=kind,button=0}); assert(actions[#actions] == kind)
    assert(not items[kind].popup_open)
    run_job(); assert(not items[kind].popup_open, "late scan reopened popup")
    handlers["mouse.entered"]({item=kind}); run_job()
    assert(items[kind].popup_open and #items[kind].popup_items == 4)
    assert(items[kind].clickable and items[kind .. ".power"].clickable and items[kind .. ".settings"].clickable)
    assert(not items[kind .. ".network.1"].clickable, "discovery rows are informational")
    local row=items[items[kind].popup_items[2]]
    assert(row.label:find(kind == "wifi" and "Home" or "Keyboard",1,true))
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

    load_plugin(kind)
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
