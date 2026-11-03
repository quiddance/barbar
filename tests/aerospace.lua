local items, handlers, watched, commands = {}, {}, {}, {}
local online, has_stream, empty_focus = true, true, false
local workspaces = {
    {workspace = "1", ["monitor-appkit-nsscreen-screens-id"] = 2, ["workspace-is-focused"] = true, ["workspace-is-visible"] = true},
    {workspace = "web & chat", ["monitor-appkit-nsscreen-screens-id"] = 1, ["workspace-is-focused"] = false, ["workspace-is-visible"] = false},
    {workspace = "empty", ["monitor-appkit-nsscreen-screens-id"] = 1, ["workspace-is-focused"] = "false", ["workspace-is-visible"] = "false"},
}
local windows = {
    {workspace = "1", ["app-name"] = "Terminal"},
    {workspace = "1", ["app-name"] = "Terminal"},
    {workspace = "1", ["app-name"] = "Safari"},
    {workspace = "web & chat", ["app-name"] = "Slack"},
}
bar = {
    settings = {hide_empty = true},
    add = function(item) assert(not items[item.name]); items[item.name] = item end,
    set = function(name, patch)
        assert(items[name], "unknown item " .. name)
        for k, v in pairs(patch) do items[name][k] = v end
    end,
    remove = function(name) items[name] = nil end,
    on = function(event, fn) handlers[event] = fn end,
    watch = function(args, event) watched[#watched + 1] = {args, event} end,
    log = function() end,
    json = function(token)
        if token == "workspaces" then return workspaces end
        if token == "windows" then return windows end
        if token == "focused" then return {{["app-name"] = "Terminal", ["window-title"] = "hello"}} end
        error("unexpected JSON token " .. token)
    end,
    exec = function(args)
        commands[#commands + 1] = args
        assert(args[1] == "aerospace")
        if args[2] == "subscribe" then assert(has_stream); return "help" end
        assert(online, "disconnected")
        if args[2] == "workspace" then return "" end
        if args[2] == "list-workspaces" then return "workspaces" end
        if args[2] == "list-windows" then
            if args[3] == "--focused" then assert(not empty_focus); return "focused" end
            return "windows"
        end
        error("unexpected command")
    end,
}
assert(load(AEROSPACE_SOURCE))()
handlers.init()
assert(#watched == 1)
assert(items["aerospace.space.1"].display == 2)
assert(items["aerospace.space.1"].highlight)
assert(items["aerospace.space.1"].label == "Safari · Terminal")
assert(not items["aerospace.space.empty"].drawing)
assert(items["aerospace.active"].label == "Terminal")
handlers["mouse.clicked"]({item = "aerospace.space.web & chat", button = 0})
local switched = false
for _, command in ipairs(commands) do
    if command[2] == "workspace" then
        assert(command[3] == "--" and command[4] == "web & chat" and #command == 4)
        switched = true
    end
end
assert(switched)
empty_focus = true
handlers.tick()
assert(not items["aerospace.active"].drawing)
assert(#items["aerospace.active"].popup == 0)
table.remove(workspaces, 2)
handlers.tick()
assert(items["aerospace.space.web & chat"] == nil)
online = false
handlers.tick()
assert(not items["aerospace.space.1"].drawing)
online = true
handlers["aerospace.changed"]()
assert(items["aerospace.space.1"].drawing)
has_stream = false
handlers.init()
assert(#watched == 1, "legacy AeroSpace must not spawn an unsupported stream")
