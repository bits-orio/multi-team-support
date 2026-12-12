-- tests/test_starter_armor.lua
-- Headless tests for admin_flags.insert_starter_item: a starter-kit armor with
-- a captured equipment grid (FasterStart's pre-filled modular armor) must
-- arrive loaded, whatever view the player is in when the kit is granted.
--
-- The engine behaviour mocked here was read on a 2.1.25 server: a player in
-- remote view (controller "remote") gets nil from LuaPlayer.get_inventory for
-- character_armor and character_main, while LuaPlayer.insert still lands in the
-- character, and a plain insert of an armor goes into the empty armor slot
-- without any equipment. An offline player has no character entity but its
-- LuaPlayer.get_inventory still works.

local W = require("tests.agent_world")

local report, check, eq = W.new_report()

local INV = { main = 1, guns = 3, ammo = 4, armor = 5 }

local CAPTURED = {
    { name = "simple-exoskeleton-equipment",     position = { x = 0, y = 0 }, quality = "normal", energy = 10 },
    { name = "simple-fission-reactor-equipment", position = { x = 2, y = 0 }, quality = "normal" },
    { name = "personal-roboport-equipment",      position = { x = 2, y = 4 }, quality = "normal" },
    { name = "night-vision-equipment",           position = { x = 4, y = 4 }, quality = "normal" },
}

local function armor_entry()
    return { name = "simple-modular-armor", count = 1, quality = "normal", grid = CAPTURED }
end

local function new_grid()
    local grid = { equipment = {} }
    function grid.put(spec)
        local eq = { name = spec.name, position = spec.position, energy = 0 }
        grid.equipment[#grid.equipment + 1] = eq
        return eq
    end
    return grid
end

local function new_slot()
    local slot = { valid_for_read = false }
    function slot.set_stack(spec)
        slot.valid_for_read = true
        slot.name, slot.count, slot.quality = spec.name, spec.count, spec.quality
        -- Only grid items come through here in these tests: a fresh one has an
        -- empty grid, as in the engine.
        slot.grid = new_grid()
        return true
    end
    return slot
end

local function new_inventory(size, armor_only)
    local inv = {}
    for i = 1, size do inv[i] = new_slot() end
    function inv.is_empty()
        for i = 1, size do if inv[i].valid_for_read then return false end end
        return true
    end
    function inv.find_empty_stack()
        for i = 1, size do if not inv[i].valid_for_read then return inv[i], i end end
        return nil
    end
    function inv.can_insert(spec)
        if armor_only and not spec.name:find("armor") then return false end
        return inv.find_empty_stack() ~= nil
    end
    --- A plain insert: no grid content, the engine has nothing to restore it from.
    function inv.insert(spec)
        local slot = inv.find_empty_stack()
        if not slot then return 0 end
        slot.valid_for_read = true
        slot.name, slot.count, slot.quality = spec.name, spec.count, spec.quality
        if spec.name:find("armor") then slot.grid = new_grid() end
        return spec.count
    end
    return inv
end

--- A character with its inventories, reachable whatever the controller.
local function new_character()
    local inventories = { [INV.main] = new_inventory(10), [INV.armor] = new_inventory(1, true) }
    local character = { valid = true }
    function character.get_inventory(t) return inventories[t] end
    function character.insert(spec)
        local armor = inventories[INV.armor]
        if spec.name:find("armor") and armor.is_empty() then return armor.insert(spec) end
        return inventories[INV.main].insert(spec)
    end
    return character
end

--- view: "character" (connected, own body), "remote" (connected, in the map)
--- or "offline" (no character entity, inventories kept on the player).
local function make_player(view)
    local body = new_character()
    local player = { index = 1, valid = true }
    if view ~= "offline" then player.character = body end
    function player.get_inventory(t)
        if view == "remote" then return nil end
        return body.get_inventory(t)
    end
    function player.insert(spec) return body.insert(spec) end
    return player, body
end

local function load_module()
    defines = { inventory = {
        character_main = INV.main, character_guns = INV.guns,
        character_ammo = INV.ammo, character_armor = INV.armor,
    } }
    storage = {}
    package.loaded["scripts.helpers"] = {}
    package.loaded["scripts.starter_scope"] = {}
    package.loaded["scripts.admin_flags"] = nil
    return require("scripts.admin_flags")
end

local function equipment_names(stack)
    local names = {}
    for _, eq in ipairs(stack.grid.equipment) do names[#names + 1] = eq.name end
    return table.concat(names, ",")
end

local FULL = "simple-exoskeleton-equipment,simple-fission-reactor-equipment,"
    .. "personal-roboport-equipment,night-vision-equipment"

for _, view in ipairs({ "character", "remote", "offline" }) do
    -- Kit granted into an emptied character: the armor is worn, fully loaded.
    do
        local af = load_module()
        local player, body = make_player(view)
        af.insert_starter_item(player, armor_entry())
        local worn = body.get_inventory(INV.armor)[1]
        check(view .. ": the armor is worn", worn.valid_for_read)
        eq(view .. ": the worn armor carries the captured equipment",
            worn.valid_for_read and equipment_names(worn), FULL)
        local first = worn.grid and worn.grid.equipment[1]
        eq(view .. ": stored energy is restored", first and first.energy, 10)
        check(view .. ": no second armor in the main inventory",
            not body.get_inventory(INV.main)[1].valid_for_read)
    end

    -- Armor slot already taken (an admin top-up to a spawned player): the kit
    -- armor goes to the main inventory, loaded, and the worn one is untouched.
    do
        local af = load_module()
        local player, body = make_player(view)
        body.get_inventory(INV.armor).insert({ name = "heavy-armor", count = 1 })
        af.insert_starter_item(player, armor_entry())
        local worn = body.get_inventory(INV.armor)[1]
        eq(view .. ": the worn armor stays", worn.name, "heavy-armor")
        local carried = body.get_inventory(INV.main)[1]
        eq(view .. ": the kit armor goes to the main inventory", carried.name, "simple-modular-armor")
        eq(view .. ": the carried armor carries the captured equipment",
            carried.valid_for_read and equipment_names(carried), FULL)
    end
end

-- "Copy from my inventory" and the first-join capture read the same
-- inventories: with the map open the list must come out as it does without.
for _, view in ipairs({ "character", "remote" }) do
    local af = load_module()
    local player, body = make_player(view)
    body.get_inventory(INV.main).insert({ name = "iron-plate", count = 8 })
    local worn = body.get_inventory(INV.armor)[1]
    worn.set_stack({ name = "simple-modular-armor", count = 1 })
    worn.grid.put({ name = "night-vision-equipment", position = { x = 0, y = 0 } })
    local items = af.collect_character_items(player)
    eq(view .. ": the captured list holds both items", #items, 2)
    local armor = items[2]
    eq(view .. ": the armor is in the list", armor and armor.name, "simple-modular-armor")
    eq(view .. ": with its equipment", armor and armor.grid and armor.grid[1] and armor.grid[1].name, "night-vision-equipment")
end

return report
