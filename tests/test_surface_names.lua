-- tests/test_surface_names.lua
-- Headless tests for the names a surface is shown under (scripts/helpers.lua):
-- the Teams list, the in-world spawn label and /mts-teams all go through
-- ls_display_surface_name. A team's copy of a planet shows the planet's own
-- name. A surface a consumer mod registered with create_team_surface has no
-- planet in its name and shows under the display name that mod gave it
-- (LuaSurface.localised_name), never under its raw internal name when there
-- is one.

local W = require("tests.agent_world")

local report, check, eq = W.new_report()

local function load(surfaces)
    game = { surfaces = surfaces }
    package.loaded["scripts.helpers"] = nil
    return require("scripts.helpers")
end

-- A team's copy of a planet: the planet's localised name, with the plain
-- English form as the fallback of the "?" group.
do
    local helpers = load({})
    local shown = helpers.ls_display_surface_name("mts-gleba-3")
    eq("planet copy: a fallback group", shown[1], "?")
    eq("planet copy: asks for the planet's own name", shown[2][1], "space-location-name.gleba")
    eq("planet copy: falls back to the plain form", shown[3], "Gleba")
    eq("planet copy: plain twin", helpers.display_surface_name("mts-gleba-3"), "Gleba")
end

-- A consumer's surface with a display name: that name, whatever its form.
do
    local dock = { valid = true, localised_name = {"dw-gui.dock-surface-name"} }
    local floor = { valid = true, localised_name = "Produstia" }
    local helpers = load({ ["mdw-team-1-dock-w0"] = dock, ["mdw-team-1-factory"] = floor })
    eq("consumer surface: the localised name it was given", helpers.ls_display_surface_name("mdw-team-1-dock-w0"), dock.localised_name)
    eq("consumer surface: a plain display name too", helpers.ls_display_surface_name("mdw-team-1-factory"), "Produstia")
end

-- Without a display name, a surface that is gone or not valid: the raw name,
-- as before, and never an error.
do
    local helpers = load({ ["mdw-team-1-power"] = { valid = true }, ["stale"] = { valid = false, localised_name = "Old" } })
    eq("no display name: the internal name", helpers.ls_display_surface_name("mdw-team-1-power"), "mdw-team-1-power")
    eq("invalid surface: the internal name", helpers.ls_display_surface_name("stale"), "stale")
    eq("unknown surface: the internal name", helpers.ls_display_surface_name("nowhere"), "nowhere")
    eq("no name at all: the placeholder", helpers.ls_display_surface_name(nil), "?")
end

return report
