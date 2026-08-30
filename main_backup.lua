local mod = RegisterMod("Ascend from Mother & Delirium", 1)

-- Default settings
local config = {
    dropChanceMother = 100,
    dropChanceDelirium = 100,
}

-- ==================== Mod Config Menu Support ====================
if ModConfigMenu then
    local category = "Ascend M&D"
    
    -- Clear out old buggy category if it exists
    ModConfigMenu.RemoveCategory(category)

    ModConfigMenu.AddSetting(category, "General", {
        Type = ModConfigMenu.OptionType.NUMBER,
        CurrentSetting = function() return config.dropChanceMother end,
        Minimum = 0,
        Maximum = 100,
        Step = 5,
        -- FIXED: Used 'Display' instead of 'Format' so the text actually shows up
        Display = function() return "Mother Drop: " .. config.dropChanceMother .. "%" end,
        OnChange = function(val) config.dropChanceMother = val end,
        Info = { "Chance (0-100%) for Mother to drop Dad's Note." }
    })

    ModConfigMenu.AddSetting(category, "General", {
        Type = ModConfigMenu.OptionType.NUMBER,
        CurrentSetting = function() return config.dropChanceDelirium end,
        Minimum = 0,
        Maximum = 100,
        Step = 5,
        Display = function() return "Delirium Drop: " .. config.dropChanceDelirium .. "%" end,
        OnChange = function(val) config.dropChanceDelirium = val end,
        Info = { "Chance (0-100%) for Delirium to drop Dad's Note." }
    })
end

-- ==================== Run State & R-Key Protection ====================
local run = {
    noteSpawned = false,
    pickedUp = false,
    countdown = -1,
    deliriumPresent = false,
    totalNotesBeforeSpawn = 0
}

local function resetRunState()
    run.noteSpawned = false
    run.pickedUp = false
    run.countdown = -1
    run.deliriumPresent = false
    run.totalNotesBeforeSpawn = 0
end

mod:AddCallback(ModCallbacks.MC_POST_GAME_STARTED, resetRunState)
mod:AddCallback(ModCallbacks.MC_POST_NEW_LEVEL, resetRunState)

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
local function spawnDadsNote(bossEntity)
    if run.noteSpawned then return end

    local game = Game()
    local level = game:GetLevel()
    if game:IsGreedMode() or level:IsAscent() or level:IsPreAscent() then return end

    run.noteSpawned = true
    
    -- Record how many notes we have BEFORE picking up the new one
    run.totalNotesBeforeSpawn = getTotalNotesInParty()

    local room = game:GetRoom()
    local notePosition = findDadsNoteSpawnPosition(room)

    game:Spawn(
        EntityType.ENTITY_PICKUP,
        PickupVariant.PICKUP_COLLECTIBLE,
        notePosition,
        Vector.Zero,
        bossEntity,
        CollectibleType.COLLECTIBLE_DADS_NOTE,
        room:GetSpawnSeed()
    )
end

-- ==================== Boss Kill Detection ====================
mod:AddCallback(ModCallbacks.MC_POST_NPC_INIT, function(_, npc)
    if npc.Type == EntityType.ENTITY_DELIRIUM then
        run.deliriumPresent = true
    end
end)

mod:AddCallback(ModCallbacks.MC_POST_ENTITY_KILL, function(_, entity)
    if run.noteSpawned then return end

    -- Mother (Phase 2 Head only)
    if entity.Type == EntityType.ENTITY_MOTHER and entity.Variant == 10 then
        if math.random(100) <= config.dropChanceMother then
            spawnDadsNote(entity)
        end
    end

    -- Delirium Direct Kill
    if entity.Type == EntityType.ENTITY_DELIRIUM then
        if math.random(100) <= config.dropChanceDelirium then
            spawnDadsNote(entity)
        end
    end
end)

-- ==================== Ascent Trigger & Update Loop ====================
mod:AddCallback(ModCallbacks.MC_POST_UPDATE, function()
    local game = Game()
    local room = game:GetRoom()

    -- Delirium Shape-Shift Kill Fallback
    if run.deliriumPresent and not run.noteSpawned and room:IsClear() then
        run.deliriumPresent = false
        if math.random(100) <= config.dropChanceDelirium then
            spawnDadsNote(nil)
        end
    end

    -- Check if the amount of Dad's Notes we own has increased
    if run.noteSpawned and not run.pickedUp then
        if getTotalNotesInParty() > run.totalNotesBeforeSpawn then
            run.pickedUp = true
            run.countdown = 45 -- 1.5 second delay before beam
        end
    end

    -- Ascent Transition Countdown
    if run.countdown > 0 then
        run.countdown = run.countdown - 1
        if run.countdown == 0 then
            run.countdown = -1
            
            game:SetStateFlag(GameStateFlag.STATE_BACKWARDS_PATH, true)
            
            local player = Isaac.GetPlayer(0)
            if player then
                player:AnimateLightTravel()
            end

            Isaac.ExecuteCommand("stage 6a")
        end
    end
end)