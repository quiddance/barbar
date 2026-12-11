local name = bar.settings.item or bar.name
local members, targets = {}, {}
local latest, opened, page, hover_version, hovered = nil, nil, 1, 0, false
local rows, actions = {}, {}
local function close()
    if opened then bar.set(opened,{popup_open=false}) end
    opened, hovered = nil, false
    hover_version = hover_version + 1
end
local function popup()
    if not opened or not latest then return end
    local workspace
    for _,entry in ipairs(latest.workspaces or {}) do if entry.name==targets[opened] then workspace=entry;break end end
    if not workspace then close();return end
    local windows=workspace.windows or {}
    local pages=math.max(1,math.ceil(#windows/8));page=math.min(page,pages)
    local operations,next_rows={},{};actions={}
    for _,row in ipairs(rows) do operations[#operations+1]={command="remove",item=row} end
    local function add(suffix,label,detail,action,muted)
        local row=opened..".window."..suffix
        next_rows[#next_rows+1]=row
        operations[#operations+1]={command="add",item={name=row,position="popup",label=label,detail=detail or "",show_icon=false,
            label_style={align="left"},color=muted and "@muted" or "@foreground",clickable=action~=nil,hoverable=action~=nil}}
        actions[row]=action
    end
    add("heading",#windows==0 and "No windows" or "Windows · "..workspace.name,pages>1 and page.." / "..pages or nil,nil,true)
    for i=(page-1)*8+1,math.min(page*8,#windows) do
        local w=windows[i]
        local app=w.app_name or w.app_id or "App"
        local title=w.title and w.title~="" and w.title or "Untitled window"
        local disabled=w.minimized or w.unavailable or w.fullscreen
        local status=w.minimized and "Minimized" or w.unavailable and "Not visible" or w.fullscreen and "Fullscreen" or "Minimize"
        add(tostring(w.id),app.." — "..title,status,not disabled and {id=w.id} or nil,disabled)
    end
    if page>1 then add("previous","Previous windows",nil,{page=page-1}) end
    if page<pages then add("next","More windows",nil,{page=page+1}) end
    if latest.window_error then add("error",latest.window_error,nil,nil,true) end
    operations[#operations+1]={command="set",item=opened,patch={popup_items=next_rows,popup_open=true}}
    bar.batch(operations);rows=next_rows
end
local active = bar.settings.active_item or bar.name .. ".active"
bar.add({name=active,display_name="Active App",position=bar.settings.position or "left",drawing=false})
bar.add({name=name,display_name="Workspaces",kind="group",members={},position=bar.settings.position or "left",padding_left=0,padding_right=0,drawing=false})
local function render(snapshot)
    latest=snapshot
    if type(snapshot) ~= "table" or not snapshot.enabled then
        close()
        bar.set(name,{drawing=false})
        bar.set(active,{drawing=false})
        for item in pairs(targets) do bar.set(item,{drawing=false}) end
        return
    end
    local displays = {}
    for _,display in ipairs(snapshot.displays or {}) do displays[display.id]=display.index end
    local seen, order, focusedWindow = {}, {}, nil
    local tileSize = math.max(20, ((bar.query().bar or {}).height or 32) - 6)
    for _,workspace in ipairs(snapshot.workspaces or {}) do
        local item = name .. "." .. workspace.name
        if not members[item] then
            bar.add({name=item,display_name="Workspace " .. workspace.name,clickable=true,show_icon=false,popup_width=480})
            members[item]=true
        end
        local titles = {}
        for _,window in ipairs(workspace.windows or {}) do titles[#titles+1]=window.title; if window.id == snapshot.focused then focusedWindow=window end end
        bar.set(item,{label=workspace.name,width=tileSize,padding_left=0,padding_right=0,label_style={align="center"},color=#titles>0 and "@foreground" or "@muted",highlight=workspace.focused,drawing=not bar.settings.hide_empty or workspace.visible or #titles>0,display=displays[workspace.monitor] or 0,popup={}})
        targets[item]=workspace.name; seen[item]=true; order[#order+1]=item
    end
    for item in pairs(members) do if not seen[item] then bar.remove(item);members[item]=nil;targets[item]=nil end end
    popup()
    bar.set(name,{drawing=true,members=order})
    bar.set(active,{label=focusedWindow and (focusedWindow.app_name or focusedWindow.app_id) or "",popup=focusedWindow and {focusedWindow.title} or {},drawing=focusedWindow~=nil})
end
local busy=false
local function refresh()
    if busy then return end
    busy=true
    bar.async(function()
        local ok,value=pcall(bar.wm,"query")
        if ok then render(value) end
        busy=false
    end)
end
bar.on("init",refresh)
bar.on("tick",refresh)
bar.on("wm.changed",render)
bar.on("mouse.entered",function(event)
    if targets[event.item] then
        if opened~=event.item then close();opened=event.item;page=1 end
        hovered=true;hover_version=hover_version+1
        bar.set(opened,{popup_display=event.display or 0});popup()
    elseif opened and event.item and event.item:sub(1,#opened+8)==opened..".window." then
        hovered=true;hover_version=hover_version+1
    else close() end
end)
bar.on("mouse.exited",function(event)
    if not opened then return end
    hovered=false;hover_version=hover_version+1
    local version=hover_version
    bar.async(function() bar.sleep(250);if version==hover_version and not hovered then close() end end)
end)
bar.on("popup.closed",function(event) if event.item==opened then close() end end)
bar.on("mouse.clicked",function(event)
    if event.button==1 and targets[event.item] then
        close();opened=event.item;page=1;hovered=true
        bar.set(opened,{popup_display=event.display or 0});popup();return
    end
    local action=actions[event.item]
    if event.button==0 and action and opened then
        if action.page then page=action.page;popup();return end
        bar.async(function()
            local ok,value=pcall(bar.wm,"minimize-window "..action.id)
            if ok then render(value) else latest.window_error=tostring(value);popup() end
        end)
        return
    end
    if event.button==0 and targets[event.item] then
        bar.async(function() local ok,err=pcall(bar.wm,"workspace " .. targets[event.item]);if not ok then bar.log(tostring(err)) end end)
    end
end)
