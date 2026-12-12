-- Multi-Team Support - scripts/respawn_items.lua
-- Author: bits-orio
-- License: MIT
--
-- What a player holds after a respawn, and a player's own way out of the pistol.
--
-- The freeplay scenario hands every respawning player the same list: a pistol
-- and ten magazines, unless another mod changed it. It keeps one list for the
-- whole server, so one player cannot be left out of it there. MTS therefore
-- takes the list over: the scenario's list is emptied, its entries are kept in
-- storage.respawn_items, and MTS hands them out itself. A player who turned on
-- the per-player setting "Disable pistol on respawn" gets the list without the
-- pistol and its magazines; everything else on the list still comes.
--
-- The take-over is repeated at every respawn. Freeplay fills its list again in
-- its own on_init, which may run after ours, and another mod may add to it at
-- any time: whatever the scenario holds then joins the kept list. Which script
-- the engine calls first on a respawn is not ours to choose, so the hand-out
-- never counts on it: items are topped up to the listed count instead of
-- added, and a pistol the scenario gave an opted-out player a moment earlier is
-- taken back.
--
-- A scenario without freeplay's respawn list is left alone. Removing MTS from a
-- save leaves the scenario's list empty: nobody is handed a pistol then.

local respawn_items = {}

local SETTING = "mts_no_respawn_pistol"
local PISTOL_KIT = { ["pistol"] = true, ["firearm-magazine"] = true }

--- The scenario's own respawn list, or nil when the scenario keeps none.
local function scenario_list()
    local freeplay = remote.interfaces["freeplay"]
    if not (freeplay and freeplay.get_respawn_items and freeplay.set_respawn_items) then return nil end
    return remote.call("freeplay", "get_respawn_items")
end

--- Moves what the scenario would hand out into the kept list and empties the
--- scenario's. True when the scenario still held something: it may then have
--- handed that out already, in this very respawn.
local function take_over()
    local list = scenario_list()
    if not (list and next(list)) then return false end
    storage.respawn_items = storage.respawn_items or {}
    for name, count in pairs(list) do storage.respawn_items[name] = count end
    remote.call("freeplay", "set_respawn_items", {})
    return true
end

--- True for a player who chose to respawn without the pistol.
function respawn_items.opted_out(player)
    local setting = settings.get_player_settings(player)[SETTING]
    return setting ~= nil and setting.value == true
end

local function top_up(player, name, count)
    local missing = count - player.get_item_count(name)
    if missing > 0 then player.insert{ name = name, count = missing } end
end

local function take_back(player, name, count)
    local held = math.min(count, player.get_item_count(name))
    if held > 0 then player.remove_item{ name = name, count = held } end
end

function respawn_items.on_player_respawned(event)
    local player = game.get_player(event.player_index)
    if not (player and player.valid and player.character) then return end
    local scenario_held_items = take_over()
    local no_pistol = respawn_items.opted_out(player)
    for name, count in pairs(storage.respawn_items or {}) do
        if not prototypes.item[name] then
            -- an item of a mod that has since been removed
        elseif no_pistol and PISTOL_KIT[name] then
            if scenario_held_items then take_back(player, name, count) end
        else
            top_up(player, name, count)
        end
    end
end

return respawn_items
