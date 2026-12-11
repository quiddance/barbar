return function(kind, title, icon)
    local name = bar.settings.item or bar.name
    bar.add({name=name,display_name=title,position=bar.settings.position or "right",icon="symbol:" .. icon,clickable=true})
    local options={}
    for key,value in pairs(bar.settings) do options[key]=value end
    options.item=name
    local busy=false
    local function update()
        if busy then return end
        busy=true
        bar.async(function()
            local ok, value=pcall(bar.utility_status,kind,options)
            busy=false
            if ok then bar.set(name,value) else bar.log(tostring(value)) end
        end)
    end
    bar.on("init",update)
    bar.on("tick",update)
    bar.on("system.woke",update)
    bar.on("mouse.clicked",function(event)
        if event.item==name and event.button==0 then options.display=event.display; bar.show_utility(kind,options) end
    end)
end
