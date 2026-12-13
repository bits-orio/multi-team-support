-- Multi-Team Support - milestones/engine.lua
-- Author: bits-orio
-- License: MIT
--
-- Generic milestone tracking engine. Polls production counters and
-- announces first/fastest records when teams cross configured thresholds.
--
-- Production has no event, so the counters are polled: each team once in 300
-- ticks (5 seconds), on its own turn (see "Tick Handler"), from the on_nth_tick
-- in events/ticks.lua. Uses the shared records module for first/fastest logic.

local records     = require("scripts.records")
local helpers     = require("scripts.helpers")
local force_utils = require("scripts.force_utils")
local surface_utils = require("scripts.surface_utils")
local config      = require("milestones.config")
local pop_text    = require("scripts.pop_text")
local team_modifiers = require("scripts.team_modifiers")
local remote_api  = require("scripts.remote_api")
local external_keys = require("milestones.external_keys")
local shadow_recorder = require("shadow_race.recorder")

--- Strip Factorio rich-text tags (e.g. "[item=foo]" -> "foo") so milestone text
--- reads cleanly in Discord, which can't render them.
local function plain(s)
    return (s:gsub("%[%a+=([%w%-_./]+)%]", "%1"))
end

local engine = {}

-- Special threshold marker for "first to produce" (count >= 1).
-- Stored under this key in milestone_records and milestone_reached.
local FIRST_THRESHOLD = 0

-- A team's turn comes once in a round. Checking every team in one tick made
-- that tick several times as long as the others on a server with many teams,
-- for every player at once.
local POLL_TICKS  = 25                         -- between turns; a period of its own in events/ticks.lua
local ROUND_TICKS = 300                        -- every team is checked once in this many ticks
local TURNS       = ROUND_TICKS / POLL_TICKS

engine.POLL_TICKS = POLL_TICKS

-- ─── Storage Initialization ───────────────────────────────────────────

function engine.init_storage()
    storage.milestone_records  = storage.milestone_records  or {}
    storage.milestone_reached  = storage.milestone_reached  or {}
    storage.milestone_items    = storage.milestone_items    or {}
    storage.milestone_external = storage.milestone_external or {}
end

--- Build the two-line popup LocalisedString for the milestone overlay.
---   is_first + first-threshold  → "First!\n[item=X]"
---   is_first + count-threshold  → "First!\n100x [item=X]"
---   fastest  + any threshold    → "New record!\n[same]"
local function build_popup(is_first, item_name, threshold)
    local item_tag = helpers.item_rich_name(item_name)
    if threshold == FIRST_THRESHOLD then
        return is_first and {"mts-milestone.popup-first", item_tag}
            or {"mts-milestone.popup-record", item_tag}
    end
    return is_first and {"mts-milestone.popup-first-count", threshold, item_tag}
        or {"mts-milestone.popup-record-count", threshold, item_tag}
end

--- Run each tracker's discover_items function to build the item set.
--- Called on_init and on_configuration_changed, which covers every way the
--- trackers or the prototypes can change: a new version of this mod, another
--- mod added, removed or updated.
function engine.discover_items()
    engine.init_storage()
    storage.milestone_items = {}
    for _, tracker in ipairs(config.trackers) do
        local items = tracker.discover_items() or {}
        storage.milestone_items[tracker.category] = items
    end
end

-- ─── Announcement Helpers ─────────────────────────────────────────────
-- The in-game broadcasts use whole-sentence locale keys (locale/en/
-- milestones.cfg); the Discord bridge keeps plain English built by the
-- build_*_achievement functions below — a LocalisedString cannot leave the
-- game, so the two paths never share a value. In every broadcast the leading
-- records_tag() parameter carries a non-competitive tag while that mode is
-- on — records earned under uneven per-team settings stay visible but wear
-- an asterisk.

--- Build the plain-English description of what was achieved. BRIDGE PATH ONLY.
---   first threshold + science → "produce their first [item=automation-science-pack]"
---   100 threshold + landfill  → "produce 100 [item=landfill]"
local function build_achievement_desc(tracker, item_name, threshold)
    if threshold == FIRST_THRESHOLD then
        return "produce their first " .. helpers.item_rich_name(item_name)
    end
    return string.format("produce %d %s", threshold, helpers.item_rich_name(item_name))
end

-- ─── Milestone Check Logic ────────────────────────────────────────────

--- Check a single (tracker, item, force, threshold) combination.
--- If the force has crossed the threshold and not yet recorded it:
---   - Mark as reached (prevents re-announcing)
---   - Update records (first/fastest)
---   - Announce as appropriate
--- Returns true if a new milestone was recorded, false if already reached.
local function check_milestone(tracker, item_name, force, threshold)
    local key = tracker.category .. ":" .. item_name

    -- Track per-team "reached" state so we only announce each crossing once
    storage.milestone_reached[force.name] = storage.milestone_reached[force.name] or {}
    storage.milestone_reached[force.name][key] = storage.milestone_reached[force.name][key] or {}
    if storage.milestone_reached[force.name][key][threshold] then return false end

    storage.milestone_reached[force.name][key][threshold] = true

    -- The team's first of a science pack is a mark on its Shadow Race run.
    if tracker.category == "science" and threshold == FIRST_THRESHOLD then
        shadow_recorder.mark(force.name, "pack:" .. item_name)
    end

    -- Record key includes threshold so "first-to-produce" and "first-to-100" are separate
    local record_key = key .. "@" .. threshold
    local result = records.update(storage.milestone_records, record_key, force.name, game.tick)

    local team_tag    = helpers.team_tag(force.name)
    local achievement = build_achievement_desc(tracker, item_name, threshold)
    local team_name   = (storage.team_names or {})[force.name] or force.name
    local item_tag    = helpers.item_rich_name(item_name)

    if result.is_first then
        if threshold == FIRST_THRESHOLD then
            helpers.broadcast({"mts-milestone.first-produce-item",
                team_modifiers.ls_records_tag(), team_tag, item_tag})
        else
            helpers.broadcast({"mts-milestone.first-produce-count",
                team_modifiers.ls_records_tag(), team_tag, threshold, item_tag})
        end
        pop_text.milestone(force, build_popup(true, item_name, threshold))
        remote_api.emit_to_bridge("mts.milestone_first", {
            team        = team_name,
            achievement = plain(achievement),
            text        = string.format("%s was the first to %s", team_name, plain(achievement)),
        })
    elseif result.is_fastest then
        local prev = result.previous_fastest
        local new_entry = storage.milestone_records[record_key].fastest
        local prev_tag  = helpers.team_tag(prev.team)
        if threshold == FIRST_THRESHOLD then
            helpers.broadcast({"mts-milestone.record-produce-item",
                team_modifiers.ls_records_tag(), team_tag, item_tag,
                helpers.ls_elapsed(new_entry.elapsed), prev_tag,
                helpers.ls_elapsed(prev.elapsed)})
        else
            helpers.broadcast({"mts-milestone.record-produce-count",
                team_modifiers.ls_records_tag(), team_tag, threshold, item_tag,
                helpers.ls_elapsed(new_entry.elapsed), prev_tag,
                helpers.ls_elapsed(prev.elapsed)})
        end
        pop_text.milestone(force, build_popup(false, item_name, threshold))
        local prev_team = (storage.team_names or {})[prev.team] or prev.team
        remote_api.emit_to_bridge("mts.milestone_record", {
            team             = team_name,
            achievement      = plain(achievement),
            elapsed          = new_entry.elapsed,
            previous_team    = prev_team,
            previous_elapsed = prev.elapsed,
            text             = string.format(
                "%s is now fastest to %s in %s (previous: %s in %s)",
                team_name, plain(achievement),
                helpers.format_elapsed(new_entry.elapsed),
                prev_team, helpers.format_elapsed(prev.elapsed)
            ),
        })
    end
    return true
end

--- Check all thresholds for a single (tracker, item, force) that has produced
--- `count` so far. Returns true if any milestone was newly recorded.
local function check_all_thresholds(tracker, item_name, force, count)
    if count < 1 then return false end

    local changed = false

    -- "First to produce" milestone (threshold 0 marker)
    if tracker.announce_first then
        if check_milestone(tracker, item_name, force, FIRST_THRESHOLD) then
            changed = true
        end
    end

    -- Numeric thresholds
    for _, threshold in ipairs(tracker.thresholds) do
        if count >= threshold then
            if check_milestone(tracker, item_name, force, threshold) then
                changed = true
            end
        end
    end

    return changed
end

-- ─── Tick Handler ─────────────────────────────────────────────────────

local function add_counts(totals, counts)
    for name, count in pairs(counts) do totals[name] = (totals[name] or 0) + count end
end

--- What a team has produced so far, by name: {item = {...}, fluid = {...}}.
--- The statistics are per surface, and a team produces only on the surfaces
--- it owns, so those are summed. Read once per check: input_counts builds a
--- table of everything the surface ever produced, which is far too much to
--- ask for again for every tracked item.
--- input_counts merges an item's qualities; get_input_count with a bare name
--- is normal quality only and under-counted quality production (measured 108
--- against the true 208, see docs/PRODUCTION_STATS_PLAN.md).
local function produced(force)
    local totals = {item = {}, fluid = {}}
    for _, surface in ipairs(surface_utils.owned_surfaces_by_force(force.name)) do
        add_counts(totals.item, force.get_item_production_statistics(surface).input_counts)
        add_counts(totals.fluid, force.get_fluid_production_statistics(surface).input_counts)
    end
    return totals
end

--- Check every tracker and item for one team. Returns true if any milestone
--- was newly recorded.
local function check_team(force)
    local totals = produced(force)
    local changed = false
    for _, tracker in ipairs(config.trackers) do
        local counts = totals[tracker.source]
        for item_name in pairs(storage.milestone_items[tracker.category] or {}) do
            if check_all_thresholds(tracker, item_name, force, counts[item_name] or 0) then
                changed = true
            end
        end
    end
    return changed
end

--- Is it this force's turn on this tick? Turns go by force index, so that the
--- teams of a full server spread evenly over the round.
local function has_turn(force, tick)
    return force.index % TURNS == math.floor(tick / POLL_TICKS) % TURNS
end

--- Called every POLL_TICKS from events/ticks.lua: checks the occupied teams
--- whose turn it is. Returns true if any new milestone was recorded this tick
--- (so the caller can refresh dependent GUIs without re-polling storage).
function engine.tick(tick)
    engine.init_storage()
    local changed = false
    for _, force in pairs(game.forces) do
        if has_turn(force, tick) and force_utils.is_team_force(force.name) and #force.players > 0 then
            if check_team(force) then changed = true end
        end
    end
    return changed
end

-- ─── External (consumer-reported) milestones ──────────────────────────
-- A mod reports a per-team counter (e.g. Expanse cells unlocked) via
-- remote.call("mts-v1","report_milestone",...); we announce first/fastest using the same
-- records + broadcast + Discord machinery as the built-in trackers. The registry is
-- persisted; reporting is event-driven (no polling). remote_api requires this module, not
-- the reverse, so the interface entries are injected at the bottom.

--- Plain-English achievement description. BRIDGE PATH ONLY (see the
--- announcement-helpers note above). verb/noun are English data supplied by
--- the consumer mod over the frozen mts-v1 interface, so the noun's "s"
--- plural is appended here in Lua — the in-game sentence keys receive the
--- already-pluralised noun as a parameter for the same reason.
local function build_external_achievement(spec, threshold, first_only)
    local verb = spec.verb or "reach"
    if first_only then
        return verb .. " their first " .. spec.noun
    end
    return string.format("%s %d %s", verb, threshold, spec.noun .. "s")
end

-- first_only: announce first-to-reach only (no speed record). Used for the smallest
-- threshold, where a "fastest" race isn't wanted (e.g. the very first unlock). The
-- agent tools count such a record as first only (milestones/external_keys.lua).
local function check_external(spec, force, threshold, first_only)
    local key = external_keys.reached_key(spec.category)
    storage.milestone_reached[force.name] = storage.milestone_reached[force.name] or {}
    storage.milestone_reached[force.name][key] = storage.milestone_reached[force.name][key] or {}
    if storage.milestone_reached[force.name][key][threshold] then return end
    storage.milestone_reached[force.name][key][threshold] = true

    local record_key   = external_keys.record_key(spec.category, threshold)
    local result       = records.update(storage.milestone_records, record_key, force.name, game.tick)
    local team_tag     = helpers.team_tag(force.name)
    local team_name    = (storage.team_names or {})[force.name] or force.name
    local achievement  = build_external_achievement(spec, threshold, first_only)
    local verb         = spec.verb or "reach"
    local noun_many    = spec.noun .. "s"
    local popup_detail = first_only and spec.noun or (threshold .. " " .. noun_many)

    if result.is_first then
        if first_only then
            helpers.broadcast({"mts-milestone.first-external-item",
                team_modifiers.ls_records_tag(), team_tag, verb, spec.noun})
        else
            helpers.broadcast({"mts-milestone.first-external-count",
                team_modifiers.ls_records_tag(), team_tag, verb, threshold, noun_many})
        end
        pop_text.milestone(force, {"mts-milestone.popup-first", popup_detail})
        remote_api.emit_to_bridge("mts.milestone_first", {
            team        = team_name,
            achievement = achievement,
            text        = string.format("%s was the first to %s", team_name, achievement),
        })
    elseif not first_only and result.is_fastest then
        local prev      = result.previous_fastest
        local new_entry = storage.milestone_records[record_key].fastest
        helpers.broadcast({"mts-milestone.record-external-count",
            team_modifiers.ls_records_tag(), team_tag, verb, threshold, noun_many,
            helpers.ls_elapsed(new_entry.elapsed), helpers.team_tag(prev.team),
            helpers.ls_elapsed(prev.elapsed)})
        pop_text.milestone(force, {"mts-milestone.popup-record", popup_detail})
        local prev_team = (storage.team_names or {})[prev.team] or prev.team
        remote_api.emit_to_bridge("mts.milestone_record", {
            team             = team_name,
            achievement      = achievement,
            elapsed          = new_entry.elapsed,
            previous_team    = prev_team,
            previous_elapsed = prev.elapsed,
            text             = string.format(
                "%s is now fastest to %s in %s (previous: %s in %s)",
                team_name, achievement, helpers.format_elapsed(new_entry.elapsed),
                prev_team, helpers.format_elapsed(prev.elapsed)),
        })
    end
end

--- Register a consumer milestone. spec = { category, verb, noun, first_threshold, thresholds }.
--- first_threshold (optional) gets a first-to-reach announcement only; each entry in
--- thresholds gets both first AND fastest.
function engine.register_external(spec)
    if type(spec) ~= "table" or type(spec.category) ~= "string" then return end
    engine.init_storage()
    storage.milestone_external[spec.category] = {
        category        = spec.category,
        verb            = spec.verb or "reach",
        noun            = spec.noun or spec.category,
        first_threshold = type(spec.first_threshold) == "number" and spec.first_threshold or nil,
        thresholds      = spec.thresholds or {},
    }
end

--- Report a team's current value for a registered consumer milestone.
function engine.report_external(force_name, category, count)
    if type(count) ~= "number" then return end
    engine.init_storage()
    local spec = storage.milestone_external[category]
    if not spec then return end
    -- Guard force_name before indexing game.forces with it: a non-string key
    -- (LuaForce/number/table) errors otherwise (AT-1). is_team_force is now
    -- type-safe, so this rejects bad input without crashing.
    if not force_utils.is_team_force(force_name) then return end
    local force = game.forces[force_name]
    if not (force and force.valid) then return end

    if spec.first_threshold and count >= spec.first_threshold then
        check_external(spec, force, spec.first_threshold, true)
    end
    for _, threshold in ipairs(spec.thresholds) do
        if count >= threshold then
            check_external(spec, force, threshold, false)
        end
    end
end

remote_api.register_milestone_impl = engine.register_external
remote_api.report_milestone_impl   = engine.report_external

return engine
