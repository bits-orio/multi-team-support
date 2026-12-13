-- Multi-Team Support - milestones/config.lua
-- Author: bits-orio
-- License: MIT
--
-- Milestone tracker configuration. Edit this file to add or modify
-- tracked categories, thresholds, and item discovery logic.
--
-- Each tracker has:
--   category       - unique key for this tracker (e.g. "science", "landfill")
--   announce_first - whether to announce "first to produce" at count >= 1
--   thresholds     - array of count milestones (e.g. {100, 500, 1000})
--   discover_items - function returning a set of names to track
--   source         - "item" or "fluid": which production statistics count it
--                    (crude oil is a fluid; fluids have statistics of their own)
--
-- The engine reads a team's production once per check and looks every
-- tracker's names up in it (milestones/engine.lua).
--
-- To add a new tracker, append a new table to config.trackers.

local science_packs = require("scripts.science_packs")

local config = {}

config.trackers = {
    -- ═══ Science Packs ═══════════════════════════════════════════════════
    -- Auto-detects science packs from what the labs accept (works with any mod
    -- combo; 2.1 science packs are no longer type "tool").
    -- announce_first = true means we announce first team to produce any science.
    {
        category       = "science",
        announce_first = true,
        thresholds     = { 100, 200, 500, 1000, 2000, 5000, 10000, 20000, 50000, 100000, 500000, 1000000, 5000000  },
        discover_items = function()
            return science_packs.lab_input_set()
        end,
        source = "item",
    },

    -- ═══ Landfill ═══════════════════════════════════════════════════════
    -- Tracks only the basic "landfill" item; too trivial to announce first-ever.
    {
        category       = "landfill",
        announce_first = false,
        thresholds     = { 100, 200, 500, 1000, 2000, 5000, 10000, 20000, 50000, 100000, 500000, 1000000, 5000000  },
        discover_items = function() return { ["landfill"] = true } end,
        source         = "item",
    },

    -- ═══ Space Platform Foundation ══════════════════════════════════════
    -- Only relevant with Space Age. Skipped at runtime if prototype missing.
    {
        category       = "space_platform",
        announce_first = false,
        thresholds     = { 100, 200, 500, 1000, 2000, 5000, 10000, 20000, 50000, 100000 },
        discover_items = function()
            if prototypes.item["space-platform-foundation"] then
                return { ["space-platform-foundation"] = true }
            end
            return {}
        end,
        source = "item",
    },

    -- ═══ Raw resources ══════════════════════════════════════════════════
    -- Mined ores and pumped crude oil, like landfill. Crude oil is a fluid, so it
    -- is counted from the fluid production statistics instead of the item statistics.
    {
        category       = "iron-ore",
        announce_first = false,
        thresholds     = { 1000, 5000, 10000, 20000, 50000, 100000, 500000, 1000000, 5000000 },
        discover_items = function() return { ["iron-ore"] = true } end,
        source         = "item",
    },
    {
        category       = "copper-ore",
        announce_first = false,
        thresholds     = { 1000, 5000, 10000, 20000, 50000, 100000, 500000, 1000000, 5000000 },
        discover_items = function() return { ["copper-ore"] = true } end,
        source         = "item",
    },
    {
        category       = "uranium-ore",
        announce_first = false,
        thresholds     = { 100, 500, 1000, 2000, 5000, 10000, 20000, 50000 },
        discover_items = function() return { ["uranium-ore"] = true } end,
        source         = "item",
    },
    {
        category       = "crude-oil",
        announce_first = false,
        thresholds     = { 1000, 10000, 50000, 100000, 500000, 1000000, 5000000, 10000000, 50000000 },
        discover_items = function() return { ["crude-oil"] = true } end,
        source         = "fluid",
    },
}

return config
