-- tests/test_milestone_turns.lua
-- Headless tests for the milestone poll in milestones/engine.lua.
--
-- Production has no event, so the engine polls it. On a server with many teams
-- the poll used to check every team in one tick and read each team's
-- production statistics again for every tracked item: with 17 teams that tick
-- took several times as long as the others, for every player. These tests pin
-- what replaced it: every occupied team is checked once in a round of 300
-- ticks, on a turn of its own, and a check reads each of the team's surfaces
-- once however many items are tracked.

local W = require("tests.agent_world")

local report, check, eq = W.new_report()

local TEAMS = 17
local reads          -- force name -> production statistics read for it
local recorded       -- records.update calls, in order: {key, team, tick}
local broadcasts
local produced       -- force name -> surface name -> {item = {...}, fluid = {...}}

local function force(index, name, players)
    local f = { index = index, name = name, valid = true, players = players }
    local function stats(kind)
        return function(surface)
            reads[name] = (reads[name] or 0) + 1
            local counts = ((produced[name] or {})[surface.name] or {})[kind] or {}
            return { input_counts = counts, get_input_count = function(item) return counts[item] or 0 end }
        end
    end
    f.get_item_production_statistics = stats("item")
    f.get_fluid_production_statistics = stats("fluid")
    return f
end

--- The engine loaded against a world of TEAMS occupied teams with two surfaces
--- each, one team nobody plays in, and the forces that are not teams.
local function load()
    reads, recorded, broadcasts, produced = {}, {}, 0, {}
    storage = {}
    game = { tick = 0, forces = {}, surfaces = {} }
    game.forces.player = force(1, "player", { {} })
    game.forces.enemy = force(2, "enemy", {})
    game.forces.spectator = force(3, "spectator", { {} })
    for n = 1, TEAMS do
        local name = "team-" .. n
        game.forces[name] = force(3 + n, name, { {} })
        for _, floor in ipairs({ "home", "factory" }) do
            local s = { name = name .. "-" .. floor, valid = true, owner = name }
            game.surfaces[s.name] = s
        end
    end
    game.forces["team-18"] = force(3 + 18, "team-18", {})   -- a free slot

    package.loaded["scripts.records"] = { update = function(_, key, team, tick)
        local first = true
        for _, r in ipairs(recorded) do if r.key == key then first = false end end
        recorded[#recorded + 1] = { key = key, team = team, tick = tick }
        return { is_first = first, is_fastest = false }
    end }
    package.loaded["scripts.helpers"] = {
        team_tag = function(n) return n end, item_rich_name = function(n) return n end,
        broadcast = function() broadcasts = broadcasts + 1 end,
        ls_elapsed = function() return "" end, format_elapsed = function() return "" end,
    }
    package.loaded["scripts.force_utils"] = { is_team_force = function(n) return type(n) == "string" and n:find("^team%-") ~= nil end }
    package.loaded["scripts.surface_utils"] = { owned_surfaces_by_force = function(name)
        local out = {}
        for _, s in pairs(game.surfaces) do if s.owner == name then out[#out + 1] = s end end
        table.sort(out, function(a, b) return a.name < b.name end)
        return out
    end }
    package.loaded["scripts.science_packs"] = { lab_input_set = function()
        return { ["automation-science-pack"] = true, ["logistic-science-pack"] = true }
    end }
    package.loaded["scripts.pop_text"] = { milestone = function() end }
    package.loaded["scripts.team_modifiers"] = { ls_records_tag = function() return "" end }
    package.loaded["scripts.remote_api"] = { emit_to_bridge = function() end }
    package.loaded["shadow_race.recorder"] = { mark = function() end }
    prototypes = { item = { ["space-platform-foundation"] = {} } }
    package.loaded["milestones.config"] = nil
    package.loaded["milestones.external_keys"] = nil
    package.loaded["milestones.engine"] = nil
    local engine = require("milestones.engine")
    engine.discover_items()
    return engine
end

--- Run the poll over `ticks` ticks, as events/ticks.lua does; returns how many
--- teams were checked on the busiest tick and whether anything was recorded.
local function run(engine, from, ticks)
    local busiest, changed = 0, false
    for tick = from, from + ticks - 1, engine.POLL_TICKS do
        game.tick = tick
        local before = 0
        for _ in pairs(reads) do before = before + 1 end
        local seen = {}
        for name, n in pairs(reads) do seen[name] = n end
        if engine.tick(tick) then changed = true end
        local now = 0
        for name, n in pairs(reads) do if n ~= seen[name] then now = now + 1 end end
        if now > busiest then busiest = now end
    end
    return busiest, changed
end

-- ─── one round checks every occupied team once ────────────────────────

do
    local engine = load()
    eq("the poll has a period of its own", engine.POLL_TICKS, 25)
    local busiest = run(engine, 0, 300)
    local checked, wrong = 0, nil
    for n = 1, TEAMS do
        local name = "team-" .. n
        -- two surfaces, item and fluid statistics of each: four reads a check
        if reads[name] == 4 then checked = checked + 1 else wrong = name .. "=" .. tostring(reads[name]) end
    end
    eq("every occupied team is checked once in 300 ticks", checked, TEAMS)
    check("each check reads a surface's statistics once", wrong == nil, wrong)
    check("no tick carries more than two of 17 teams", busiest <= 2, "busiest tick checked " .. busiest)
    eq("a team nobody plays in is not checked", reads["team-18"], nil)
    eq("the spectator force is not checked", reads["spectator"], nil)
    eq("the player force is not checked", reads["player"], nil)
    run(engine, 300, 300)
    eq("the next round checks each team once more", reads["team-9"], 8)
end

-- ─── thresholds ───────────────────────────────────────────────────────

do
    local engine = load()
    -- 60 on one surface and 50 on the other: only the sum is over 100
    produced["team-3"] = {
        ["team-3-home"]    = { item = { ["automation-science-pack"] = 60, ["iron-ore"] = 400 }, fluid = { ["crude-oil"] = 600 } },
        ["team-3-factory"] = { item = { ["automation-science-pack"] = 50, ["iron-ore"] = 700 }, fluid = { ["crude-oil"] = 500 } },
    }
    produced["team-5"] = { ["team-5-home"] = { item = { ["logistic-science-pack"] = 1 } } }
    local _, changed = run(engine, 0, 300)
    eq("a crossed threshold reports a change", changed, true)
    local reached = storage.milestone_reached["team-3"] or {}
    check("a team's surfaces are summed (60 + 50 packs reach 100)",
        (reached["science:automation-science-pack"] or {})[100] == true)
    check("the first-to-produce mark is set with it", (reached["science:automation-science-pack"] or {})[0] == true)
    check("200 packs are not reached", (reached["science:automation-science-pack"] or {})[200] == nil)
    check("ore is counted from the item statistics (400 + 700 reach 1000)", (reached["iron-ore:iron-ore"] or {})[1000] == true)
    check("crude oil is counted from the fluid statistics (600 + 500 reach 1000)", (reached["crude-oil:crude-oil"] or {})[1000] == true)
    check("another team's first pack is its own milestone",
        ((storage.milestone_reached["team-5"] or {})["science:logistic-science-pack"] or {})[0] == true)
    local n = #recorded
    check("each crossing is announced", broadcasts > 0, "broadcasts=" .. broadcasts)
    local _, again = run(engine, 300, 300)
    eq("a second round records nothing new", #recorded, n)
    eq("and reports no change", again, false)
end

-- ─── the tracked items come from discover_items only ──────────────────

do
    local engine = load()
    storage.milestone_items = { science = { ["automation-science-pack"] = true } }
    local kept = storage.milestone_items
    run(engine, 0, 300)
    check("a poll does not rebuild the tracked items", storage.milestone_items == kept)
    engine.discover_items()
    check("discover_items does", storage.milestone_items ~= kept and storage.milestone_items.landfill ~= nil)
end

return report
