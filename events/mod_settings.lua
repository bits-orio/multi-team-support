-- events/mod_settings.lua
-- on_runtime_mod_setting_changed: an admin changed a map setting, or a player
-- one of their own.

local spawn_labels = require("scripts.spawn_labels")

local M = {}

function M.register()
    script.on_event(defines.events.on_runtime_mod_setting_changed, spawn_labels.on_setting_changed)
end

return M
