local prefix = bar.settings.prefix or "spaces"
local known = {}
local function update(state)
    if not state or not state.available then return end
    local seen = {}
    for index, space in ipairs(state.spaces) do
        if space.type == 0 or bar.settings.fullscreen then
            local name = prefix .. "." .. tostring(space.id)
            if not known[name] then
                bar.add({name=name, kind="space", space=space.id, position=bar.settings.position or "left"})
                known[name] = true
            end
            bar.set(name, {icon=tostring(index), display=space.display or 0, highlight=space.visible,
                label=bar.settings.show_apps and table.concat(space.apps or {}, " · ") or ""})
            seen[name] = true
        end
    end
    for name in pairs(known) do if not seen[name] then bar.remove(name); known[name] = nil end end
end
bar.on("init", function() update(bar.sensor("spaces")) end)
bar.on("spaces.changed", update)
