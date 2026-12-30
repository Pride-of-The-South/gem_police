-- =============================================================================
-- gem_police :: Hybrid Vanilla GTA Cops + GTA 6 Brain / Evidence / Heat Engine
-- =============================================================================
-- Active when Config.NpcCopEngine == 'vanilla' and copMode == 'npc'.
--
-- • Uses Rockstar's native C++ police dispatch, road-graph pursuit AI, PIT
--   maneuvers, roadblocks, SWAT, and choppers (zero scripted driving jank).
-- • Hides vanilla GTA stars (`HideHudComponentThisFrame(1)`) and optional
--   vanilla cop blips (`SetPoliceRadarBlips(false)`) so ONLY our GTA 6 stars,
--   7 evidence badges, and red Search/Heat Zone appear.
-- • Keeps vanilla wanted suppressed at 0 whenever NOT wanted, during Heat
--   cooldown, after death, or when real player officers are online (`players`).
-- • Syncs stars, escalations, LOS, & Heat transitions across the whole crew.
-- =============================================================================

local POLICE_DISPATCH_SERVICES = {
    [1]  = true,  -- PoliceAutomobile
    [2]  = true,  -- PoliceHelicopter
    [3]  = false, -- FireDepartment
    [4]  = true,  -- SwatAutomobile
    [5]  = false, -- AmbulanceDepartment
    [6]  = true,  -- PoliceRiders
    [7]  = true,  -- PoliceVehicleRequest
    [8]  = true,  -- PoliceRoadBlock
    [9]  = true,  -- PoliceAutomobileWaitPulledOver
    [10] = true,  -- PoliceAutomobileWaitCruising
    [11] = false, -- Gangs
    [12] = true,  -- SwatHelicopter
    [13] = true,  -- PoliceBoat
    [14] = false, -- ArmyVehicle
    [15] = false, -- BikerBackup
}

local vanillaActive       = false
local hasEngagedThisChase = false
local lastWantedSyncAt    = 0
local lastEscalationSent  = 0

local function configureDispatchServices(enablePolice)
    for id, isPoliceService in pairs(POLICE_DISPATCH_SERVICES) do
        EnableDispatchService(id, enablePolice and isPoliceService)
    end
    SetCreateRandomCops(enablePolice)
    SetCreateRandomCopsNotOnScenarios(false)
    SetCreateRandomCopsOnScenarios(false)
    SetPoliceRadarBlips(Config.ShowCopBlips == true)
end

local function disengageVanillaCops()
    local pid = PlayerId()
    SetPoliceIgnorePlayer(pid, true)
    SetDispatchCopsForPlayer(pid, false)
    SetMaxWantedLevel(0)
    if GetPlayerWantedLevel(pid) ~= 0 then
        SetPlayerWantedLevel(pid, 0, false)
        SetPlayerWantedLevelNow(pid, false)
        ClearPlayerWantedLevel(pid)
    end
    if vanillaActive then
        vanillaActive = false
        configureDispatchServices(false)
    end
    hasEngagedThisChase = false
end

local function engageVanillaCops(stars)
    local pid = PlayerId()
    local targetStars = math.max(1, math.min(5, math.floor(stars or 1)))

    if not vanillaActive then
        vanillaActive = true
        configureDispatchServices(true)
    end

    SetMaxWantedLevel(5)
    SetPoliceIgnorePlayer(pid, false)
    SetDispatchCopsForPlayer(pid, true)
    SetPoliceRadarBlips(Config.ShowCopBlips == true)

    local nativeStars = GetPlayerWantedLevel(pid)
    if nativeStars < targetStars then
        SetPlayerWantedLevelNoDrop(pid, targetStars, false)
        SetPlayerWantedLevelNow(pid, false)
    elseif nativeStars == 0 then
        SetPlayerWantedLevel(pid, targetStars, false)
        SetPlayerWantedLevelNow(pid, false)
    end
    hasEngagedThisChase = true
end

local function getCrewPeds()
    local pursuit = GemPoliceClient.GetPursuit()
    local out = {}
    local seen = {}
    for i = 1, #(pursuit.members or {}) do
        local sid = pursuit.members[i]
        local pIdx = GetPlayerFromServerId(sid)
        if pIdx and pIdx ~= -1 then
            local p = GetPlayerPed(pIdx)
            if p ~= 0 and DoesEntityExist(p) and not IsEntityDead(p) and not seen[p] then
                seen[p] = true
                out[#out + 1] = p
            end
        end
    end
    if #out == 0 then
        local me = PlayerPedId()
        if not IsEntityDead(me) then out[1] = me end
    end
    return out
end

-- Detect whether any live GTA police officer (ground or chopper) has clear LOS to any crew member
local function checkVanillaCopSight(memberPeds)
    local peds = GetGamePool('CPed')
    local groundSight = Config.NpcSightDist or 52.0
    local heliSight   = Config.NpcHeliSightDist or 130.0

    for i = 1, #peds do
        local cop = peds[i]
        if DoesEntityExist(cop) and not IsEntityDead(cop) and not IsPedAPlayer(cop) and GetPedType(cop) == 6 then
            local inHeli = IsPedInAnyHeli(cop)
            local maxDist = inHeli and heliSight or groundSight
            local cPos = GetEntityCoords(cop)

            for m = 1, #memberPeds do
                local mp = memberPeds[m]
                if #(cPos - GetEntityCoords(mp)) <= maxDist and HasEntityClearLosToEntity(cop, mp, 17) then
                    return true, mp
                end
            end
        end
    end
    return false, nil
end

-- Hide GTA's vanilla star icons ONLY when native wanted level > 0 (0.00 ms when not wanted!)
CreateThread(function()
    if (Config.NpcCopEngine or 'vanilla') ~= 'vanilla' then return end
    while true do
        if GetPlayerWantedLevel(PlayerId()) > 0 then
            HideHudComponentThisFrame(1) -- Vanilla wanted stars
            Wait(0)
        else
            Wait(250)
        end
    end
end)

-- Main hybrid Vanilla Cops <-> GTA 6 Wanted / Heat Zone synchronization loop
CreateThread(function()
    if (Config.NpcCopEngine or 'vanilla') ~= 'vanilla' then return end

    configureDispatchServices(false)
    disengageVanillaCops()

    while true do
        local copMode = GemPoliceClient.GetCopMode()
        local wanted  = GemPoliceClient.GetWanted()
        local pursuit = GemPoliceClient.GetPursuit()
        local ped     = PlayerPedId()
        local pid     = PlayerId()
        local now     = GetGameTimer()

        -- Standby when real player cops are handling calls, player is dead, or not wanted
        if copMode ~= 'npc' or wanted.stars <= 0 or wanted.state == 'none' or IsEntityDead(ped) or IsPedFatallyInjured(ped) then
            disengageVanillaCops()
            Wait(650)
            goto continue_vanilla
        end

        -- Heat cooldown: vanilla cops disengage cleanly while red GTA 6 Heat Zone stays live!
        if wanted.state == 'heat' or wanted.state == 'heat_unknown' then
            disengageVanillaCops()

            -- Re-ignite chase if a passing cop spots you while still hot/masked/armed!
            local meList = { ped }
            local seen, seenPed = checkVanillaCopSight(meList)
            if seen and seenPed then
                local pPos = GetEntityCoords(seenPed)
                local inHotZone = wanted.lastCoords and #(pPos - wanted.lastCoords) <= (Config.HotZoneRadius + 20.0)
                local masked = GemPoliceClient.IsPlayerMasked and GemPoliceClient.IsPlayerMasked() or false
                local armed  = GetSelectedPedWeapon(seenPed) ~= `WEAPON_UNARMED`
                if GemPoliceClient.IsSuspectIdentified() or masked or armed or inHotZone then
                    wanted.lastSightAt      = now
                    wanted.lastCoords       = pPos
                    wanted.outsideZoneSince = nil
                    wanted.heatOutsideSince = nil
                    local nextState = GemPoliceClient.IsSuspectIdentified() and 'pursuit' or 'unknown'
                    GemPoliceClient.SetWantedState(nextState, pPos)
                end
            end

            Wait(500)
            goto continue_vanilla
        end

        -- Active chase states ('responding' | 'unknown' | 'pursuit' | 'lost'):
        -- Keep native GTA C++ police engaged at synced crew star level, without
        -- telepathically re-alerting cops onto a hiding player once GTA clears 'lost'.
        local nativeStars = GetPlayerWantedLevel(pid)
        local nativeEvadedInLost = (wanted.state == 'lost' and hasEngagedThisChase and nativeStars == 0)

        if nativeStars > wanted.stars and (now - lastEscalationSent) > 2500 then
            lastEscalationSent = now
            wanted.stars = nativeStars
            if pursuit.id then
                TriggerServerEvent('gem_police:syncStarEscalation', pursuit.id, nativeStars)
            end
        end

        if not nativeEvadedInLost and ((now - lastWantedSyncAt) >= 400 or nativeStars < wanted.stars or not vanillaActive) then
            lastWantedSyncAt = now
            engageVanillaCops(wanted.stars)
        end

        -- Pursuit controller (or solo player) drives the GTA 6 LOS / Search Perimeter -> Heat transition
        local drivesState = (not pursuit.id) or (pursuit.isController == true)
        if drivesState then
            local memberPeds = getCrewPeds()
            local anySeen, seenPed = checkVanillaCopSight(memberPeds)
            local primaryPed = seenPed or memberPeds[1] or ped
            local pPos = GetEntityCoords(primaryPed)

            if anySeen then
                wanted.lastSightAt      = now
                wanted.lastCoords       = pPos
                wanted.outsideZoneSince = nil

                local identified = GemPoliceClient.IsSuspectIdentified() or ((now - wanted.crimeActiveAt) < 12000)
                if identified then
                    wanted.hasSeenPlayer = true
                    GemPoliceClient.SetWantedState('pursuit', pPos)
                else
                    GemPoliceClient.SetWantedState('unknown', pPos)
                end
                if GemPoliceClient.RefreshZoneBlip then
                    GemPoliceClient.RefreshZoneBlip(pPos)
                end
            else
                -- Initialize sight timestamp on fresh crime so 'responding' gets a brief arrival window
                if wanted.lastSightAt == 0 then
                    wanted.lastSightAt = now
                end

                local lostMs = now - wanted.lastSightAt
                if wanted.state ~= 'lost' and wanted.state ~= 'responding' and lostMs >= (Config.LostVisualDelaySec * 1000) then
                    GemPoliceClient.SetWantedState('lost', wanted.lastCoords or pPos)
                elseif wanted.state == 'responding' and lostMs >= 16000 then
                    GemPoliceClient.SetWantedState('lost', wanted.lastCoords or pPos)
                end

                if wanted.state == 'lost' or wanted.state == 'pursuit' or wanted.state == 'unknown' then
                    local outsideZone = wanted.lastCoords and #(pPos - wanted.lastCoords) > Config.HotZoneRadius
                    local escaped = false
                    if nativeEvadedInLost and lostMs >= 10000 then
                        -- Vanilla GTA cops legitimately gave up searching -> enter GTA 6 Heat Zone!
                        escaped = true
                    elseif outsideZone then
                        wanted.outsideZoneSince = wanted.outsideZoneSince or now
                        if (now - wanted.outsideZoneSince) >= ((Config.EscapeOutsideZoneSec or 30) * 1000) then
                            escaped = true
                        end
                    else
                        wanted.outsideZoneSince = nil
                        if lostMs >= ((Config.EscapeInsideZoneSec or 60) * 1000) then
                            escaped = true
                        end
                    end

                    if escaped then
                        local heatState = GemPoliceClient.IsSuspectIdentified() and 'heat' or 'heat_unknown'
                        GemPoliceClient.SetWantedState(heatState, wanted.lastCoords or pPos)
                        disengageVanillaCops()
                    end
                end
            end
        end

        Wait(400)
        ::continue_vanilla::
    end
end)

AddEventHandler('gem_police:localCleared', function()
    if (Config.NpcCopEngine or 'vanilla') == 'vanilla' then
        disengageVanillaCops()
    end
end)

AddEventHandler('onResourceStop', function(res)
    if res ~= GetCurrentResourceName() then return end
    if (Config.NpcCopEngine or 'vanilla') == 'vanilla' then
        disengageVanillaCops()
        SetPoliceRadarBlips(true)
        SetPoliceIgnorePlayer(PlayerId(), false)
    end
end)
