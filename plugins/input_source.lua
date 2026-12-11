local name = bar.settings.item or bar.name
bar.add({name=name, position="right", icon="symbol:keyboard", show_icon=bar.settings.show_icon == true, label="…"})
local function update(source)
    if not source then return end
    local label = bar.settings.full_name and source.name or string.upper(source.language ~= "" and source.language or source.name)
    if bar.settings.labels and bar.settings.labels[source.id] then label = bar.settings.labels[source.id] end
    bar.set(name, {label=label})
end
bar.on("init", function() update(bar.sensor("input_source")) end)
bar.on("input_source.changed", update)
bar.on("resync", function() update(bar.sensor("input_source")) end)
