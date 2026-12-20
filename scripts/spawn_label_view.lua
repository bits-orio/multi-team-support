-- Multi-Team Support - spawn_label_view.lua
-- Author: bits-orio
-- License: MIT
--
-- How the team name at each spawn (scripts/spawn_labels.lua) looks and who
-- sees it. Two settings decide: the admin's size for the whole server
-- (Normal, Small or Hidden) and each player's own "Show team names at
-- spawns". Players asked for both: on a busy server the name sat on top of
-- every starter base.

local view = {}

local SIZE_SETTING = "mts_spawn_label_size"
local SHOW_SETTING = "mts_show_spawn_labels"

-- Render colours are premultiplied by alpha: a white the ground shows through.
local SEE_THROUGH_WHITE = {r = 0.8, g = 0.8, b = 0.8, a = 0.8}

local STYLES = {
    normal = {scale = 2,    color = SEE_THROUGH_WHITE},
    small  = {scale = 1.25, color = SEE_THROUGH_WHITE},
}

--- The settings that change a label's look or audience.
view.SETTINGS = {[SIZE_SETTING] = true, [SHOW_SETTING] = true}

--- The look for the server's size setting, or nil when labels are hidden.
function view.style()
    return STYLES[settings.global[SIZE_SETTING].value]
end

--- Who sees the labels: nil for everyone, otherwise the players who kept
--- them on (an empty list when nobody did).
function view.audience()
    local shown, everyone = {}, true
    for _, player in pairs(game.players) do
        if settings.get_player_settings(player)[SHOW_SETTING].value then
            shown[#shown + 1] = player
        else
            everyone = false
        end
    end
    if everyone then return nil end
    return shown
end

--- Give one label render object its look and audience.
function view.apply(obj, audience)
    local style = view.style()
    obj.visible = style ~= nil and (audience == nil or #audience > 0)
    if not style then return end
    obj.scale = style.scale
    obj.color = style.color
    -- Writing an empty list shows the object to everyone, so "nobody" is
    -- handled by visible above, never by this list.
    obj.players = audience or {}
end

return view
