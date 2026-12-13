-- Multi-Team Support - scripts/team_surfaces.lua
-- Author: bits-orio
-- License: MIT
--
-- create / retire an EPHEMERAL, caller-seeded surface for a team, for the
-- mts-v1 API (warp-style consumers like MTS Dimension Warp).
--
-- Create path: the caller supplies the full map_gen_settings (including a
-- deterministic per-warp seed) and a NON-VARIANT name (must NOT match
-- mts-<planet>-N or team-N-<planet>, so normalize_variant_seed leaves the
-- caller's seed intact). We register force<->surface ownership, then
-- game.create_surface with the caller's settings. The engine then fires
-- on_surface_created, whose handler (events/ticks.lua) runs the existing flow
-- — normalize (skips it, non-variant) -> visibility -> spawn_labels.draw ->
-- raise_team_surface_created — against the ownership we registered first. Works
-- with or without Space Age (game.create_surface needs no planet).
--
-- Retire path: delete ONLY the named surface and unwind only its bookkeeping
-- (map entries + player_surfaces). It must NOT use cleanup_force_surfaces, which
-- deletes the WHOLE force's surfaces -- during a warp the team also owns the
-- just-created destination surface, which that would wrongly wipe. No event is
-- raised, so setup/teardown stay a predictable matched pair.

-- No cycle now: remote_api injects this module (set_deferred_deps) rather than
-- requiring it, so team_surfaces -> surface_utils is a one-way edge.
local surface_utils = require("scripts.surface_utils")
local helpers       = require("scripts.helpers")
local chunk_trim    = require("scripts.chunk_trim")
local pause_control = require("scripts.pause.control")
local engine_features = require("scripts.engine_features")
local spawn_labels  = require("scripts.spawn_labels")

local team_surfaces = {}

-- Surface names whose on_team_surface_created raise is deferred until
-- create_team_surface finishes planet association + spawn-chunk pre-gen. Set and
-- cleared within a single synchronous create_team_surface call, so a plain
-- upvalue is desync-safe (every peer runs the same code path in the same tick).
local deferred = {}

-- remote_api.raise_team_surface_created, injected at load time (this module must
-- NOT require remote_api -- see header). Doing the re-raise here rather than in
-- the mts-v1 wrapper means BOTH callers of create_team_surface get it (the wrapper
-- and the internal compat/mts_dimension_warp path).
local raise_hook = nil

function team_surfaces.set_raise_hook(fn) raise_hook = fn end

--- True while create_team_surface is mid-build for this surface name. The
--- events/ticks.lua on_surface_created handler checks this to SUPPRESS its inline
--- on_team_surface_created raise, so consumers don't see the surface before it has
--- a planet or any generated chunks; we re-raise once it is fully formed.
function team_surfaces.is_deferring(name)
    return deferred[name] == true
end

local is_team_force = helpers.is_team_force

--- Apply the spec's optional allow_chunk_trim: false exempts the surface from
--- /mts-trim, true makes it trimmable again, absent leaves it as it is.
local function apply_trim_policy(name, spec)
    if type(spec.allow_chunk_trim) == "boolean" then
        chunk_trim.set_exempt(name, not spec.allow_chunk_trim)
    end
end

-- The display name a consumer gives its surface. The spawn label was drawn the
-- moment the surface was created, under its internal name, so the team's labels
-- are rewritten here instead of ten seconds later by the periodic refresh. A
-- name the engine refuses is the caller's mistake and is left out, not thrown.
local function apply_display_name(force_name, surface, spec)
    local name = spec.localised_name
    if type(name) ~= "string" and type(name) ~= "table" then return end
    if pcall(function() surface.localised_name = name end) then
        spawn_labels.refresh_for_force(force_name)
    end
end

-- ─── Planet association ───────────────────────────────────────────────
--
-- A planet holds one surface at a time. A team surface made for a planet that
-- is held (by the game's own surface for it, or by the surface the team is
-- about to leave) cannot be tied to it yet. Until it can, it stands in for the
-- planet: it gets the planet's surface properties and pollutant, which is what
-- buildings, recipes, solar panels, robots and the day length go by. Whatever
-- the game runs only on a planet's own surface (freezing, lightning) starts
-- with the tie, which tie_waiting_surfaces makes once a surface deletion has
-- freed the planet. Measured on Factorio 2.1.25, the copy and the tie also on
-- 2.1.23 (dev/spikes/surface-props).

local LOG = "[multi-team-support:team_surfaces] "

local function quoted(kind, object) return kind .. " '" .. object.name .. "'" end

--- "surface 'gleba'" for the surface a planet holds, for a log line.
local function holder_text(planet)
    local holder = planet.surface
    if holder and holder.valid then return quoted("surface", holder) end
    return "no surface"
end

-- The surface property that carries the day length: writing it sets
-- ticks_per_day as well.
local DAY_LENGTH = "day-night-cycle"

--- Write the planet's surface properties (pressure, gravity, magnetic field,
--- solar power, robot energy, day length) to a surface that is not tied to it.
--- A written value stays for good: the game cannot unset one, and a later tie
--- does not replace it. It is the planet's own value, so the surface reads the
--- same after the tie. With keep_day the day length is not written: a tie
--- sets it on a surface whose day length no script has set, and leaves one
--- that a script did set.
local function copy_properties(planet, surface, keep_day)
    for name, value in pairs(planet.prototype.surface_properties or {}) do
        if not (keep_day and name == DAY_LENGTH) then surface.set_property(name, value) end
    end
end

--- Make the planet's pollutant the surface's (spores for Gleba, none for
--- Vulcanus); a surface without a planet has Nauvis pollution. An override
--- that is already set is someone else's and stays.
local function copy_pollutant(planet, surface)
    if not engine_features.POLLUTANT_OVERRIDE then return end
    if surface.override_pollution_type then return end
    surface.override_pollution_type = { pollutant = planet.prototype.pollutant_type }
end

--- The tie gives the surface the planet's pollutant, so the override written
--- by copy_pollutant goes. One for another pollutant is someone else's.
local function drop_copied_pollutant(planet, surface)
    if not engine_features.POLLUTANT_OVERRIDE then return end
    local override = surface.override_pollution_type
    if not override then return end
    local copied, own = override.pollutant, planet.prototype.pollutant_type
    if (copied and copied.name) == (own and own.name) then surface.override_pollution_type = nil end
end

--- Have a surface stand in for a planet it is not tied to.
local function stand_in(planet, surface, keep_day)
    copy_properties(planet, surface, keep_day)
    copy_pollutant(planet, surface)
end

--- What a surface standing in for a planet has and lacks, for a log line.
local function stand_in_text(planet, keep_day)
    local text = "It has the planet's surface properties"
        .. (engine_features.POLLUTANT_OVERRIDE and " and pollutant" or " but Nauvis pollution") .. " until it is tied."
    if keep_day then text = text .. " Its day length is left as it was." end
    if planet.prototype.entities_require_heating then
        text = text .. " Nothing freezes on it until then."
    end
    return text .. " What the game runs only on a planet's own surface, such as lightning, starts with the tie."
end

--- Ask the engine to tie a surface to a planet, so the planet's own mechanics
--- apply to it. Returns true, or false and the engine's refusal.
local function try_tie(planet, surface)
    return pcall(planet.associate_surface, surface)
end

--- The surfaces waiting for a planet (surface index -> planet name) and the
--- refusal last logged for each (surface index -> the engine's text).
local function waiting_lists()
    storage.surfaces_waiting_for_planet = storage.surfaces_waiting_for_planet or {}
    storage.planet_tie_refusals = storage.planet_tie_refusals or {}
    return storage.surfaces_waiting_for_planet, storage.planet_tie_refusals
end

local function stop_waiting(index)
    local waiting, refusals = waiting_lists()
    waiting[index], refusals[index] = nil, nil
end

--- Remember the engine's refusal for a surface. Returns true when it is not
--- the one remembered already: the tie is tried again on every surface
--- deletion, and logging the same refusal each time would fill the log.
local function note_refusal(surface, refusal)
    local _, refusals = waiting_lists()
    if refusals[surface.index] == refusal then return false end
    refusals[surface.index] = refusal
    return true
end

--- "The planet is held by ...", after the engine's own words when it refused.
local function held_text(planet, refusal)
    return (refusal and (refusal .. " ") or "") .. "The planet is held by " .. holder_text(planet) .. "."
end

--- Tie a new surface to its planet. When the planet is held, or the engine
--- refuses, the surface stands in for the planet and waits for the tie.
local function tie_or_wait(planet, surface)
    local refusal
    if not planet.surface then
        local tied, err = try_tie(planet, surface)
        if tied then return end
        refusal = tostring(err)
        note_refusal(surface, refusal)
    end
    stand_in(planet, surface)
    waiting_lists()[surface.index] = planet.name
    log(LOG .. quoted("surface", surface) .. " waits for " .. quoted("planet", planet) .. ". "
        .. held_text(planet, refusal) .. " " .. stand_in_text(planet))
end

--- Tie a waiting surface whose planet reads free. A refusal leaves it waiting.
local function tie_waiting(planet, surface)
    local tied, err = try_tie(planet, surface)
    if tied then
        stop_waiting(surface.index)
        drop_copied_pollutant(planet, surface)
        log(LOG .. quoted("surface", surface) .. " is tied to " .. quoted("planet", planet) .. " now.")
    elseif note_refusal(surface, tostring(err)) then
        log(LOG .. quoted("surface", surface) .. " is still not tied to " .. quoted("planet", planet) .. ": "
            .. held_text(planet, tostring(err)) .. " The tie is tried again when a surface is deleted.")
    end
end

-- ─── Create ───────────────────────────────────────────────────────────

local DEFAULT_SPAWN_CHUNK_RADIUS = 3
local MAX_SPAWN_CHUNK_RADIUS = 8

--- How many chunks around the origin a new surface gets before the caller
--- sees it: the caller's spawn_chunk_radius, else the default.
local function spawn_chunk_radius(spec)
    local radius = spec.spawn_chunk_radius
    if type(radius) ~= "number" or radius ~= radius then return DEFAULT_SPAWN_CHUNK_RADIUS end
    return math.max(0, math.min(MAX_SPAWN_CHUNK_RADIUS, math.floor(radius)))
end

--- Create an ephemeral, caller-seeded surface for a team.
--- @param force_name string
--- @param spec table  { name = "mdw-vulcanus-w5", planet = "vulcanus", map_gen_settings = {...} }
---   name              REQUIRED, must be non-variant (not mts-<planet>-N / team-N-<planet>)
---   planet            base planet name; used only for Space Age association
---   map_gen_settings  the surface's settings, including the caller's seed
---   allow_chunk_trim  optional; false exempts the surface from /mts-trim
---   spawn_chunk_radius  optional; how many chunks around the origin to
---                     generate before returning (default 3, from 0 to 8)
---
--- Registering a surface that already exists (the caller made it) to a team
--- that is paused freezes it with the rest of the team. A surface created here
--- is not frozen: the caller sets it up after this returns, and registers it
--- again once it is ready.
--- @return string|nil  the created surface name, or nil on failure
function team_surfaces.create_team_surface(force_name, spec)
    if not is_team_force(force_name) then return nil end
    spec = spec or {}
    local name = spec.name
    local base = spec.planet or "nauvis"
    if type(name) ~= "string" or name == "" then return nil end

    local force = game.forces[force_name]
    if not (force and force.valid) then return nil end

    -- Ownership of these ephemeral surfaces lives in a DEDICATED map that
    -- planet_map.build() never rewrites (the variant maps it does rewrite are
    -- regenerated from scratch on every on_configuration_changed, which used to
    -- orphan every surface registered here). See surface_utils.get_owner.
    storage.surface_owner_overrides = storage.surface_owner_overrides or {}

    -- Idempotent: if the surface already exists, RE-ASSERT ownership and return.
    -- Re-asserting is what lets a consumer (e.g. MTS Dimension Warp) HEAL
    -- ownership that an earlier wipe dropped -- the old early-return wrote nothing,
    -- so a re-call could never repair a lost entry.
    if game.surfaces[name] then
        -- Only (re-)assert ownership when the surface is unowned or already ours.
        -- Refusing when another force owns it stops a consumer call with a
        -- colliding name from silently hijacking (and later deleting, via retire
        -- or the disband sweep) another team's surface. A dropped-override heal
        -- still works: that surface reports no owner, so cur == nil.
        local cur = surface_utils.get_owner(game.surfaces[name])
        if cur ~= nil and cur ~= force_name then return nil end
        storage.surface_owner_overrides[name] = force_name
        apply_trim_policy(name, spec)
        apply_display_name(force_name, game.surfaces[name], spec)
        pause_control.cover_surface(force_name, game.surfaces[name])
        return name
    end

    -- Register ownership BEFORE creation so the engine's on_surface_created
    -- handler resolves get_owner -> this force (driving visibility/labels).
    storage.surface_owner_overrides[name] = force_name

    -- Defer the on_team_surface_created event: game.create_surface raises
    -- on_surface_created synchronously (events/ticks.lua), which would otherwise
    -- fire on_team_surface_created right now -- before the surface has a planet
    -- or any generated chunks. The marker makes the ticks.lua handler skip that
    -- inline raise; we re-raise below once the surface is fully formed.
    deferred[name] = true

    -- Create with the caller's settings (seed included). The non-variant name
    -- means normalize_variant_seed leaves that seed untouched.
    local ok, surface = pcall(function() return game.create_surface(name, spec.map_gen_settings) end)
    if not (ok and surface and surface.valid) then
        deferred[name] = nil
        storage.surface_owner_overrides[name] = nil
        return nil
    end

    -- Tie to the planet (non-nauvis) so Space Age planet mechanics apply. A
    -- consumer that replaces a surface with a new one on the same planet (MTS
    -- Dimension Warp warping twice in a row to the same world) creates the new
    -- one while the old one still holds the planet; the new one then stands in
    -- for the planet until the old one is deleted (see "Planet association").
    local planet = game.planets and game.planets[base]
    if planet and planet.valid and base ~= "nauvis" then
        tie_or_wait(planet, surface)
    end

    apply_trim_policy(name, spec)
    apply_display_name(force_name, surface, spec)

    -- Pre-generate the spawn area so a later clone/teleport lands on real terrain.
    -- These chunks are generated inside this call, in one tick, on the server
    -- and on every player's machine: a caller that needs fewer says so.
    surface.request_to_generate_chunks({0, 0}, spawn_chunk_radius(spec))
    surface.force_generate_chunk_requests()

    -- Surface now has its planet + spawn chunks: raise the deferred event so
    -- consumers (e.g. MTS Dimension Warp) see a fully-formed surface.
    deferred[name] = nil
    if raise_hook then raise_hook(surface.name, force_name) end

    return surface.name
end

--- A surface was deleted, which may have freed a planet: tie every surface
--- that waits for a planet that is free now. Entries whose surface is gone, or
--- was tied by someone else, are dropped. Ones whose planet is still held, or
--- whose tie the engine refused, keep waiting for the next deletion.
function team_surfaces.tie_waiting_surfaces()
    local waiting = storage.surfaces_waiting_for_planet
    if not waiting then return end
    for index, base in pairs(waiting) do
        local surface, planet = game.surfaces[index], game.planets[base]
        if not (surface and surface.valid and planet and planet.valid) then
            stop_waiting(index)
        elseif surface.planet then
            stop_waiting(index)
            drop_copied_pollutant(planet, surface)
        elseif not planet.surface then
            tie_waiting(planet, surface)
        end
    end
end

--- Have every waiting surface stand in for its planet again, on
--- on_configuration_changed: a save made before waiting surfaces stood in has
--- them on Nauvis properties, and a mod update can change a planet's values.
--- The day length stays as it is. These surfaces are in use, and the mod that
--- made one may have set its own (MTS Dimension Warp does).
function team_surfaces.refresh_waiting_surfaces()
    for index, base in pairs(storage.surfaces_waiting_for_planet or {}) do
        local surface, planet = game.surfaces[index], game.planets[base]
        if surface and surface.valid and planet and planet.valid and not surface.planet then
            stand_in(planet, surface, true)
            log(LOG .. quoted("surface", surface) .. " still waits for " .. quoted("planet", planet) .. ". "
                .. held_text(planet) .. " " .. stand_in_text(planet, true))
        end
    end
end

--- A surface was deleted: ownership and the trim exemption end with it.
--- Registered by name, so a surface someone else deleted would otherwise hand
--- its old owner a later surface that reuses the name. Swept here rather than
--- in on_pre_surface_deleted, so every mod's pre-delete handler still sees the
--- owner. Leaves map_planet_to_force alone: consumers rely on a planet copy's
--- mapping surviving its deletion.
function team_surfaces.forget_deleted_surfaces()
    for name in pairs(storage.surface_owner_overrides or {}) do
        if not game.surfaces[name] and not deferred[name] then
            storage.surface_owner_overrides[name] = nil
        end
    end
    for name in pairs(storage.chunk_trim_exempt or {}) do
        if not game.surfaces[name] then chunk_trim.forget(name) end
    end
end

-- ─── Retire ───────────────────────────────────────────────────────────

--- Retire one surface owned by a team: delete it and unwind its bookkeeping.
--- @param force_name   string
--- @param surface_name string
--- @return boolean  true on success, false if the surface is invalid/not owned
---
--- Validate ownership, unwind ONLY this surface's bookkeeping, then delete just
--- this surface (game.delete_surface, async). Deliberately does NOT call
--- cleanup_force_surfaces, which deletes every surface the force owns --
--- including the destination surface the team just warped to.
-- Injected by control.lua at parse time (this module cannot require the
-- reaper). Called with (force_name, surface) BEFORE ownership is unwound.
local retire_hook = function(_force_name, _surface) end
function team_surfaces.set_retire_hook(fn) retire_hook = fn end

function team_surfaces.retire_team_surface(force_name, surface_name)
    if not is_team_force(force_name) then return false end
    if type(surface_name) ~= "string" then return false end  -- AT-5: game.surfaces[<table>] errors
    local surface = game.surfaces[surface_name]
    if not (surface and surface.valid) then return false end
    if surface_utils.get_owner(surface) ~= force_name then return false end

    -- Bank this surface's production for the inactive-team reaper while it can
    -- still be attributed. The unwind below strips ownership, and the engine's
    -- on_pre_surface_deleted fires only after the ASYNC delete, by which time
    -- get_owner already answers nil, so the event cannot do this job.
    retire_hook(force_name, surface)

    -- Unwind ownership for THIS surface only. The override map is where ephemeral
    -- ownership now lives; the legacy variant-map unwinds are kept defensively for
    -- old saves that still have stray entries.
    if storage.surface_owner_overrides then storage.surface_owner_overrides[surface_name] = nil end
    if storage.map_planet_to_force then storage.map_planet_to_force[surface_name] = nil end
    local per_team = (storage.map_force_to_planets or {})[force_name]
    if per_team then
        for base, variant in pairs(per_team) do
            if variant == surface_name then per_team[base] = nil end
        end
    end

    -- Drop any player home references to the retired surface.
    storage.player_surfaces = storage.player_surfaces or {}
    for idx, ps in pairs(storage.player_surfaces) do
        if ps.name == surface_name then storage.player_surfaces[idx] = nil end
    end

    -- Delete ONLY this surface (async; fires on_surface_deleted later).
    game.delete_surface(surface)
    return true
end

return team_surfaces
