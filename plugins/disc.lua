local name = bar.settings.item or bar.name
bar.add({name=name, position="right", icon="symbol:internaldrive", label="Disc …"})
local pending = false
local function update()
    if pending then return end
    pending = true
    bar.async(function()
        local ok, value = pcall(bar.sample, "disc", bar.settings.path or "/")
        pending = false
        if not ok then bar.log(tostring(value)); return end
        if value.available then
            local label = bar.settings.format == "free" and string.format("%.0f GiB free", value.available_bytes / 1073741824)
                or string.format("%.0f%%", value.percent)
            bar.set(name, {label=label, color="@foreground"})
        else bar.set(name, {label="Unavailable", color="@muted"}) end
    end)
end
bar.on("init", update)
bar.on("tick", update)
bar.on("system.woke", update)
