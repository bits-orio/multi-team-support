-- tests/test_respawn_items.lua
-- Headless tests for scripts/respawn_items.lua: what a player holds after a
-- respawn. MTS takes the freeplay scenario's respawn list over and hands it
-- out itself, so that one player can opt out of the pistol and its magazines
-- (the per-player setting mts_no_respawn_pistol). The engine does not promise
-- whether the scenario's handler or the mod's runs first on a respawn, and
-- freeplay refills its list in its own on_init: every case is therefore run
-- in both orders. A real respawn in a real game is in dev/run-scenarios.sh.

local W = require("tests.agent_world")

local report, check, eq = W.new_report()

--- A freeplay scenario that keeps one respawn list, as the base game's does.
local function install_freeplay(list)
    local held = list
    remote = { interfaces = { freeplay = { get_respawn_items = true, set_respawn_items = true } } }
    function remote.call(interface, fn, arg)
        assert(interface == "freeplay", "unexpected interface " .. tostring(interface))
        if fn == "set_respawn_items" then held = arg return end
        assert(fn == "get_respawn_items", "unexpected call " .. tostring(fn))
        local copy = {}
        for name, count in pairs(held) do copy[name] = count end
        return copy
    end
    local freeplay = {}
    function freeplay.list() return held end
    function freeplay.set(new) held = new end
    --- What freeplay's own handler does on a respawn: it adds its list.
    function freeplay.hand_out(player)
        for name, count in pairs(held) do player.insert{ name = name, count = count } end
    end
    return freeplay
end

local function make_player(opted_out, items)
    local player = { index = 1, valid = true, character = {}, items = items or {}, opted_out = opted_out }
    function player.get_item_count(name) return player.items[name] or 0 end
    function player.insert(stack) player.items[stack.name] = player.get_item_count(stack.name) + stack.count end
    function player.remove_item(stack) player.items[stack.name] = player.get_item_count(stack.name) - stack.count end
    return player
end

--- A fresh world and a freshly loaded module. list: the scenario's respawn
--- list, or nil for a scenario that keeps none.
local function setup(list, player)
    storage = {}
    prototypes = { item = setmetatable({}, { __index = function(_, name) return name ~= "gone-item" and {} or nil end }) }
    game = { get_player = function() return player end }
    settings = { get_player_settings = function(p) return { mts_no_respawn_pistol = { value = p.opted_out } } end }
    remote = { interfaces = {} }
    local freeplay = list and install_freeplay(list) or nil
    package.loaded["scripts.respawn_items"] = nil
    return require("scripts.respawn_items"), freeplay
end

local function kit() return { pistol = 1, ["firearm-magazine"] = 10 } end

--- One respawn with both handlers, in either order.
local function respawn(module, freeplay, player, scenario_first)
    if scenario_first then freeplay.hand_out(player) end
    module.on_player_respawned({ player_index = 1 })
    if not scenario_first then freeplay.hand_out(player) end
end

for _, scenario_first in ipairs({ false, true }) do
    local order = scenario_first and "scenario first: " or "mod first: "

    -- Nobody opted out: the pistol and ten magazines, once, on every respawn.
    do
        local player = make_player(false)
        local module, freeplay = setup(kit(), player)
        respawn(module, freeplay, player, scenario_first)
        eq(order .. "one pistol", player.items.pistol, 1)
        eq(order .. "ten magazines", player.items["firearm-magazine"], 10)
        eq(order .. "the scenario's list is emptied", next(freeplay.list()), nil)
        eq(order .. "the list is kept", storage.respawn_items.pistol, 1)
        player.items = {}
        respawn(module, freeplay, player, scenario_first)
        eq(order .. "one pistol on the next respawn", player.items.pistol, 1)
        eq(order .. "ten magazines on the next respawn", player.items["firearm-magazine"], 10)
    end

    -- Opted out: no pistol, no magazines, on the first respawn and after.
    do
        local player = make_player(true)
        local module, freeplay = setup(kit(), player)
        respawn(module, freeplay, player, scenario_first)
        eq(order .. "opted out: no pistol", player.get_item_count("pistol"), 0)
        eq(order .. "opted out: no magazines", player.get_item_count("firearm-magazine"), 0)
        respawn(module, freeplay, player, scenario_first)
        eq(order .. "opted out: none on the next respawn", player.get_item_count("pistol"), 0)
    end

    -- Only the pistol and its magazines are left out: the rest still comes.
    do
        local list = kit()
        list["light-armor"] = 1
        local player = make_player(true)
        local module, freeplay = setup(list, player)
        respawn(module, freeplay, player, scenario_first)
        eq(order .. "opted out: the armour still comes", player.get_item_count("light-armor"), 1)
        eq(order .. "opted out: still no pistol beside it", player.get_item_count("pistol"), 0)
    end

    -- Another mod adds to the scenario's list after MTS took it over: its
    -- entries join the kept list, the pistol stays on it, nothing comes twice.
    do
        local player = make_player(false)
        local module, freeplay = setup(kit(), player)
        respawn(module, freeplay, player, scenario_first)
        freeplay.set({ ["repair-pack"] = 5 })
        player.items = {}
        respawn(module, freeplay, player, scenario_first)
        eq(order .. "added later: the new item comes", player.items["repair-pack"], 5)
        eq(order .. "added later: the pistol still comes", player.items.pistol, 1)
        eq(order .. "added later: once", player.items["firearm-magazine"], 10)
        eq(order .. "added later: the scenario's list is emptied again", next(freeplay.list()), nil)
    end
end

-- What an opted-out player carries is theirs: magazines they hold at a later
-- respawn (a mod that keeps the inventory through death) are not taken.
do
    local player = make_player(true)
    local module, freeplay = setup(kit(), player)
    respawn(module, freeplay, player, false)
    player.items = { ["firearm-magazine"] = 3 }
    respawn(module, freeplay, player, false)
    eq("opted out: own magazines are kept", player.items["firearm-magazine"], 3)
end

-- A player who kept a pistol through death is not handed a second one.
do
    local player = make_player(false)
    local module, freeplay = setup(kit(), player)
    respawn(module, freeplay, player, false)
    respawn(module, freeplay, player, false)
    eq("kept inventory: still one pistol", player.items.pistol, 1)
    eq("kept inventory: still ten magazines", player.items["firearm-magazine"], 10)
end

-- An item whose mod is gone is skipped, and the rest of the list still comes.
do
    local list = kit()
    list["gone-item"] = 2
    local player = make_player(false)
    local module, freeplay = setup(list, player)
    local ok, err = pcall(respawn, module, freeplay, player, false)
    check("removed item: no error", ok, tostring(err))
    eq("removed item: not handed out", player.items["gone-item"], nil)
    eq("removed item: the pistol still comes", player.items.pistol, 1)
end

-- A scenario that keeps no respawn list is left alone.
do
    local player = make_player(false)
    local module = setup(nil, player)
    local ok, err = pcall(module.on_player_respawned, { player_index = 1 })
    check("no freeplay: no error", ok, tostring(err))
    eq("no freeplay: nothing handed out", next(player.items), nil)
    eq("no freeplay: no list kept", storage.respawn_items, nil)
end

-- No body to hand anything to (a spectator view): nothing happens.
do
    local player = make_player(false)
    player.character = nil
    local module, freeplay = setup(kit(), player)
    module.on_player_respawned({ player_index = 1 })
    eq("no character: nothing handed out", next(player.items), nil)
    eq("no character: the scenario's list is untouched", freeplay.list().pistol, 1)
end

return report
