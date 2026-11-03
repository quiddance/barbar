local items, handlers, jobs, actions = {}, {}, {}, {}
local sensors = {
    cpu={available=true, percent=25}, memory={available=true, percent=50, used=8589934592},
    input_source={id="layout", name="English", language="en"}, wifi={powered=true, ssid="Home"},
}
local function load_plugin(name, settings)
    items, handlers, jobs = {}, {}, {}
    bar = {
        name=name, settings=settings or {}, calendar_app="com.apple.iCal",
        add=function(item) assert(not items[item.name]); items[item.name]=item end,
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
        open_settings=function(name) actions[#actions+1]=name end,
        open_app=function(name) actions[#actions+1]=name end,
        log=function() end,
        sample=function(kind)
            if kind == "disc" then return {available=true,percent=40,available_bytes=107374182400} end
            if kind == "wifi" then return {available=true,powered=true,ssid="Home",networks={{ssid="Home",rssi=-42,connected=true},{ssid="Cafe",rssi=-60}}} end
            return {available=true,powered=true,devices={{name="Keyboard",paired=true,connected=true},{name="Headphones",paired=false}}}
        end,
    }
    require=function(name) assert(name == "radio"); return assert(load(SOURCES.radio))() end
    assert(load(SOURCES[name]))()
    if handlers.init then handlers.init() end
end
load_plugin("cpu", {graph=true}); assert(items.cpu.label == "25%" and items.cpu.value == 0.25)
handlers["cpu.changed"]({available=true,percent=75}); assert(items.cpu.value == 0.75)
load_plugin("memory", {format="bytes"}); assert(items.memory.label == "8.0 GiB")
load_plugin("disc", {format="free"}); jobs[1](); assert(items.disc.label == "100 GiB free")
load_plugin("input_source"); assert(items.input_source.label == "EN")
handlers["input_source.changed"]({id="other",name="German",language="de"}); assert(items.input_source.label == "DE")
for _,name in ipairs({"time","date"}) do
    load_plugin(name, {format="%Y",calendar_app="Fantastical"})
    assert(items[name].label == os.date("%Y"))
    handlers["mouse.clicked"]({item="other",button=0}); assert(actions[#actions] ~= "Fantastical")
    handlers["mouse.clicked"]({item=name,button=0}); assert(actions[#actions] == "Fantastical")
    actions={}
end
for _,kind in ipairs({"wifi","bluetooth"}) do
    load_plugin(kind)
    handlers["mouse.entered"]({item=kind,display=2})
    assert(items[kind].popup_display == 2)
    assert(items[kind].popup_open and #items[kind].popup_items == 1)
    handlers["mouse.clicked"]({item=kind,button=0}); assert(actions[#actions] == kind)
    handlers["mouse.exited"]({item=kind}); assert(not items[kind].popup_open)
    local pending=jobs[#jobs]; pending(); assert(not items[kind].popup_open, "late scan reopened popup")
    handlers["mouse.entered"]({item=kind}); jobs[#jobs]()
    assert(items[kind].popup_open and #items[kind].popup_items == 4)
    local row=items[items[kind].popup_items[2]]
    assert(row.label:find(kind == "wifi" and "Home" or "Keyboard",1,true))
    handlers["mouse.exited"]({item=kind})
end
