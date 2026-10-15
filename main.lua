local mod = RegisterMod("Ascend from Mother & Delirium", 1)
local json = require("json")

-- Room:GetBossID() values (vanilla has no BossType enum)
local BOSS_DELIRIUM = 70
local BOSS_MOTHER = 88

-- Frames between picking up the note and the beam, and between the beam and the floor change
local BEAM_DELAY = 45
local TRAVEL_DELAY = 30

-- Default settings
local config = {
    dropChanceMother = 100,
    dropChanceDelirium = 100,
}

-- ==================== Settings Persistence ====================
local function saveConfig()
    mod:SaveData(json.encode(config))
end

local function loadConfig()
    if not mod:HasData() then return end

    local ok, data = pcall(json.decode, mod:LoadData())
    if not ok or type(data) ~= "table" then return end

    for key in pairs(config) do
        if type(data[key]) == "number" then
            config[key] = data[key]
        end
    end
end

-- ==================== Mod Config Menu Support ====================
-- Registered on game start instead of at load time, so it works no matter
-- whether MCM loads before or after this mod.
local mcmRegistered = false

local function registerMCM()
    if mcmRegistered or not ModConfigMenu then return end
    mcmRegistered = true

    local category = "Ascend M&D"

    -- Clear out old buggy category if it exists
    ModConfigMenu.RemoveCategory(category)

    ModConfigMenu.AddSetting(category, "General", {
        Type = ModConfigMenu.OptionType.NUMBER,
        CurrentSetting = function() return config.dropChanceMother end,
        Minimum = 0,
        Maximum = 100,
        Step = 5,
        Display = function() return "Mother Drop: " .. config.dropChanceMother .. "%" end,
        OnChange = function(val)
            config.dropChanceMother = val
            saveConfig()
        end,
        Info = { "Chance (0-100%) for Mother to drop Dad's Note." }
    })

    ModConfigMenu.AddSetting(category, "General", {
        Type = ModConfigMenu.OptionType.NUMBER,
        CurrentSetting = function() return config.dropChanceDelirium end,
        Minimum = 0,
        Maximum = 100,
        Step = 5,
        Display = function() return "Delirium Drop: " .. config.dropChanceDelirium .. "%" end,
        OnChange = function(val)
            config.dropChanceDelirium = val
            saveConfig()
        end,
        Info = { "Chance (0-100%) for Delirium to drop Dad's Note." }
    })
end

-- ==================== Run State & R-Key Protection ====================
local run = {
    noteSpawned = false,
    countdown = -1,
    notesBaseline = -1,
}

-- Helper: Counts exactly how many Dad's Notes the party currently owns
-- This completely fixes R-Key, Spindown Dice, and multiplayer co-op!
local function getTotalNotesInParty()
    local total = 0
    for i = 0, Game():GetNumPlayers() - 1 do
        local player = Isaac.GetPlayer(i)
        total = total + player:GetCollectibleNum(CollectibleType.COLLECTIBLE_DADS_NOTE)
    end
    return total
end

local function resetRunState()
    run.noteSpawned = false
    run.countdown = -1
    run.notesBaseline = getTotalNotesInParty()
end

-- Corpse II (Mother) or The Void (Delirium), outside of Greed Mode and the Ascent
local function isOnEligibleFloor()
    local game = Game()
    local level = game:GetLevel()
    if game:IsGreedMode() or level:IsAscent() or level:IsPreAscent() then return false end

    local stage = level:GetStage()
    local stageType = level:GetStageType()
    local onCorpse = stage == LevelStage.STAGE4_2
        and (stageType == StageType.STAGETYPE_REPENTANCE or stageType == StageType.STAGETYPE_REPENTANCE_B)

    return onCorpse or stage == LevelStage.STAGE7
end

mod:AddCallback(ModCallbacks.MC_POST_GAME_STARTED, function()
    loadConfig()
    registerMCM()
    resetRunState()
end)

mod:AddCallback(ModCallbacks.MC_PRE_GAME_EXIT, saveConfig)
mod:AddCallback(ModCallbacks.MC_POST_NEW_LEVEL, resetRunState)

-- Re-baseline on every room so notes owned before entering can't trigger the Ascent
mod:AddCallback(ModCallbacks.MC_POST_NEW_ROOM, function()
    run.notesBaseline = getTotalNotesInParty()
end)

-- ==================== Safe Placement Logic ====================
local function findDadsNoteSpawnPosition(room)
    local center = room:GetCenterPos()
    local topLeft = room:GetTopLeftPos()
    local bottomRight = room:GetBottomRightPos()
    local inset = 80
    local middleX = (topLeft.X + bottomRight.X) / 2
    local middleY = (topLeft.Y + bottomRight.Y) / 2

    local candidates = {
        Vector(topLeft.X + inset, topLeft.Y + inset),
        Vector(bottomRight.X - inset, topLeft.Y + inset),
        Vector(topLeft.X + inset, bottomRight.Y - inset),
        Vector(bottomRight.X - inset, bottomRight.Y - inset),
        Vector(middleX, topLeft.Y + inset),
        Vector(middleX, bottomRight.Y - inset),
        Vector(topLeft.X + inset, middleY),
        Vector(bottomRight.X - inset, middleY),
    }

    local bestPosition = nil
    local bestDistance = -1

    for _, candidate in ipairs(candidates) do
        candidate = room:GetClampedPosition(candidate, inset)
        if room:IsPositionInRoom(candidate, 20) then
            local freePosition = room:FindFreePickupSpawnPosition(candidate, 0, true)
            if room:IsPositionInRoom(freePosition, 20)
               and room:GetGridCollisionAtPos(freePosition) == GridCollisionClass.COLLISION_NONE then
                local distance = freePosition:DistanceSquared(center)
                if distance > bestDistance then
                    bestPosition = freePosition
                    bestDistance = distance
                end
            end
        end
    end

    return bestPosition or room:FindFreePickupSpawnPosition(center, 0, true)
end

-- Function to spawn Dad's Note
local function spawnDadsNote()
    if run.noteSpawned or not isOnEligibleFloor() then return end

    run.noteSpawned = true

    local game = Game()
    local room = game:GetRoom()
    local notePosition = findDadsNoteSpawnPosition(room)

    game:Spawn(
        EntityType.ENTITY_PICKUP,
        PickupVariant.PICKUP_COLLECTIBLE,
        notePosition,
        Vector.Zero,
        nil,
        CollectibleType.COLLECTIBLE_DADS_NOTE,
        room:GetSpawnSeed()
    )
end

-- ==================== Boss Kill Detection ====================
-- Fires once when the boss room is cleared, so it doesn't depend on which
-- entity variant dies last (Mother's phases, Delirium's transformations).
mod:AddCallback(ModCallbacks.MC_PRE_SPAWN_CLEAN_AWARD, function()
    if run.noteSpawned then return end

    local room = Game():GetRoom()
    if room:GetType() ~= RoomType.ROOM_BOSS then return end

    local chance
    local bossID = room:GetBossID()
    if bossID == BOSS_MOTHER then
        chance = config.dropChanceMother
    elseif bossID == BOSS_DELIRIUM then
        chance = config.dropChanceDelirium
    else
        return
    end

    -- Own RNG so the vanilla clear reward isn't affected
    local rng = RNG()
    rng:SetSeed(room:GetAwardSeed(), 35)
    if rng:RandomInt(100) < chance then
        spawnDadsNote()
    end
end)

-- ==================== Ascent Trigger & Update Loop ====================
mod:AddCallback(ModCallbacks.MC_POST_UPDATE, function()
    local game = Game()

    -- Start the Ascent when the party picks up a new Dad's Note on Corpse II or The Void.
    -- Doesn't rely on run.noteSpawned, so it still works after Save & Quit.
    if run.countdown < 0 then
        local totalNotes = getTotalNotesInParty()
        if run.notesBaseline >= 0 and totalNotes > run.notesBaseline and isOnEligibleFloor() then
            run.countdown = BEAM_DELAY + TRAVEL_DELAY
        end
        run.notesBaseline = totalNotes
    end

    -- Ascent Transition Countdown
    if run.countdown > 0 then
        run.countdown = run.countdown - 1

        if run.countdown == TRAVEL_DELAY then
            game:SetStateFlag(GameStateFlag.STATE_BACKWARDS_PATH, true)

            for i = 0, game:GetNumPlayers() - 1 do
                Isaac.GetPlayer(i):AnimateLightTravel()
            end
        elseif run.countdown == 0 then
            run.countdown = -1

            -- Mausoleum II (STAGETYPE_REPENTANCE)
            Isaac.ExecuteCommand("stage 6c")
        end
    end
end)
