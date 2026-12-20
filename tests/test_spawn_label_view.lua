-- tests/test_spawn_label_view.lua
-- Headless tests for the size and audience of the team name at each spawn
-- (scripts/spawn_label_view.lua, applied by scripts/spawn_labels.lua). The
-- admin's map setting picks Normal, Small or Hidden for everyone; each player
-- can turn the names off for themselves. The engine shows a render object to
-- everyone when its player list is empty, so "nobody wants them" must hide the
-- object, never hand it an empty list. A real label in a real game, with the
-- settings changed while it is up, is in dev/run-scenarios.sh (session labels).

local W = require("tests.agent_world")

local report, check, eq = W.new_report()

--- A world with labels on `n_labels` surfaces and players whose own setting
--- is `shows[i]`. The objects record what was written to them.
local function world(size, shows, n_labels)
    local player_settings = {}
    game = {players = {}}
    for i, show in ipairs(shows) do
        local player = {index = i, valid = true}
        game.players[i] = player
        player_settings[player] = {mts_show_spawn_labels = {value = show}}
    end
    settings = {
        global = {mts_spawn_label_size = {value = size}},
        get_player_settings = function(player) return player_settings[player] end,
    }
    local objects = {}
    storage = {spawn_labels = {["team-1"] = {}}}
    for i = 1, n_labels or 1 do
        objects[i] = {valid = true, visible = true, scale = 3}
        storage.spawn_labels["team-1"][i] = i
    end
    rendering = {get_object_by_id = function(id) return objects[id] end}
    for _, name in ipairs({"scripts.helpers", "scripts.spawn_label_view", "scripts.spawn_labels"}) do
        package.loaded[name] = nil
    end
    return require("scripts.spawn_labels"), objects, player_settings
end

local function indices(players)
    if players == nil then return "nil" end
    local out = {}
    for _, p in ipairs(players) do out[#out + 1] = tostring(p.index) end
    return "{" .. table.concat(out, ",") .. "}"
end

-- The defaults: Normal, everyone sees it, a smaller and see-through name
-- than the old solid white at scale 3.
do
    local labels, objects = world("normal", {true, true}, 2)
    labels.restyle_all()
    for i, obj in ipairs(objects) do
        eq("normal " .. i .. ": shown", obj.visible, true)
        eq("normal " .. i .. ": scale 2", obj.scale, 2)
        eq("normal " .. i .. ": shown to everyone (empty list)", indices(obj.players), "{}")
        check("normal " .. i .. ": see-through", obj.color.a < 1, "alpha " .. tostring(obj.color.a))
        eq("normal " .. i .. ": premultiplied white", obj.color.r, obj.color.a)
    end
end

do
    local labels, objects = world("small", {true}, 1)
    labels.restyle_all()
    eq("small: shown", objects[1].visible, true)
    eq("small: scale 1.25", objects[1].scale, 1.25)
end

do
    local labels, objects = world("hidden", {true, true}, 2)
    labels.restyle_all()
    eq("hidden: label 1 not shown", objects[1].visible, false)
    eq("hidden: label 2 not shown", objects[2].visible, false)
end

-- One of three players turned the names off: the other two still see them.
do
    local labels, objects = world("normal", {true, false, true}, 1)
    labels.restyle_all()
    eq("one opted out: shown", objects[1].visible, true)
    eq("one opted out: only to the others", indices(objects[1].players), "{1,3}")
end

-- Everybody turned them off: hidden, not shown to all through an empty list.
do
    local labels, objects = world("normal", {false, false}, 1)
    labels.restyle_all()
    eq("all opted out: not shown", objects[1].visible, false)
end

-- A change of either setting restyles every label at once; others are ignored.
do
    local labels, objects, player_settings = world("normal", {true, true}, 2)
    labels.restyle_all()
    settings.global.mts_spawn_label_size.value = "small"
    labels.on_setting_changed({setting = "mts_spawn_label_size"})
    eq("size changed: label 1 small", objects[1].scale, 1.25)
    eq("size changed: label 2 small", objects[2].scale, 1.25)

    player_settings[game.players[2]].mts_show_spawn_labels.value = false
    labels.on_setting_changed({setting = "mts_show_spawn_labels", player_index = 2})
    eq("player 2 opted out: label 1 for player 1 only", indices(objects[1].players), "{1}")
    eq("player 2 opted out: label 2 for player 1 only", indices(objects[2].players), "{1}")

    settings.global.mts_spawn_label_size.value = "hidden"
    labels.on_setting_changed({setting = "mts_discord_url"})
    eq("another setting: labels left alone", objects[1].visible, true)
end

-- Labels whose render object is gone are skipped, not an error.
do
    local labels, objects = world("normal", {true}, 2)
    objects[1].valid = false
    labels.restyle_all()
    eq("stale object: the live one is still styled", objects[2].scale, 2)
end

return report
