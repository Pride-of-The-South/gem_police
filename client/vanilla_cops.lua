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
local lethalAuthorized    = false
local lastWantedSyncAt    = 0
local lastEscalationSent  = 0
local lastCalloutAt       = 0
local tunedCops           = {} -- [ped] = { mode = 'nonlethal'|'lethal', drawnOnFoot = bool, stance = 'advance'|'perimeter' }

RegisterNetEvent('gem_police:setLethalAuthorized', function(pId, authorized)
    local pursuit = GemPoliceClient.GetPursuit()
    if pId and pursuit.id and pursuit.id ~= pId then return end
    local nextVal = (authorized == true)
    if nextVal and not lethalAuthorized and GemPoliceClient.Notify then
        GemPoliceClient.Notify('Police authorized lethal force!')
    end
    lethalAuthorized = nextVal
end)

local function isLethalForceActive(stars)
    if lethalAuthorized then return true end
    return (tonumber(stars) or 0) > (Config.NonLethalMaxStars or 2)
end

local LETHAL_COP_WEAPONS = {
    `WEAPON_PISTOL`,
    `WEAPON_COMBATPISTOL`,
    `WEAPON_PUMPSHOTGUN`,
    `WEAPON_CARBINERIFLE`,
    `WEAPON_SMG`,
    `WEAPON_HEAVYPISTOL`,
    `WEAPON_NIGHTSTICK`,
}

local function copHasLethalWeapon(cop)
    for i = 1, #LETHAL_COP_WEAPONS do
        if HasPedGotWeapon(cop, LETHAL_COP_WEAPONS[i], false) then
            return true
        end
    end
    return false
end

local function stripLethalWeapons(cop)
    for i = 1, #LETHAL_COP_WEAPONS do
        if HasPedGotWeapon(cop, LETHAL_COP_WEAPONS[i], false) then
            RemoveWeaponFromPed(cop, LETHAL_COP_WEAPONS[i])
        end
    end
end

local PERIMETER_CALLOUTS = {
    'CRIMINAL_WARNING',
    'STOP_THE_CAR',
    'SUSPECT_SPOTTED',
}

-- Single-pass CPed scanner: tunes cop weapons/tactical interior perimeter stance AND checks crew LOS
-- in ONE GetGamePool('CPed') pass per 400ms tick (halves active pursuit resmon!).
local function processVanillaCopsPass(isLethal, stars, memberPeds, checkSight)
    local peds         = GetGamePool('CPed')
    local me           = PlayerPedId()
    local pPos         = GetEntityCoords(me)
    local myInterior   = GetInteriorFromEntity(me)
    local inStandoff   = (myInterior ~= 0) and not isLethal
    local nonLethalWep = Config.NonLethalWeapon or `WEAPON_STUNGUN`
    local groundSight  = Config.NpcSightDist or 52.0
    local heliSight    = Config.NpcHeliSightDist or 130.0
    local now          = GetGameTimer()
    local seen         = {}
    local anySeen      = false
    local seenPed      = nil
    local didCallout   = false

    -- Pre-cache crew member positions once outside the ped loop
    local memberCoords = nil
    if checkSight and memberPeds and #memberPeds > 0 then
        memberCoords = {}
        for m = 1, #memberPeds do
            memberCoords[m] = GetEntityCoords(memberPeds[m])
        end
    end

    for i = 1, #peds do
        local cop = peds[i]
        if DoesEntityExist(cop) and not IsEntityDead(cop) and not IsPedAPlayer(cop) and GetPedType(cop) == 6 then
            seen[cop] = true
            local cPos = GetEntityCoords(cop)
            local dist = #(cPos - pPos)

            -- 1. Tactical loadout & interior-standoff perimeter tuning
            if dist <= 145.0 then
                if not NetworkHasControlOfEntity(cop) then
                    if not isLethal and dist <= 45.0 and copHasLethalWeapon(cop) then
                        NetworkRequestControlOfEntity(cop)
                    end
                else
                    local state = tunedCops[cop]
                    local inVeh = IsPedInAnyVehicle(cop, false)
                    local copOutsideStandoff = inStandoff and not inVeh and (GetInteriorFromEntity(cop) ~= myInterior) and dist <= 32.0
                    local wantStance = copOutsideStandoff and 'perimeter' or 'advance'

                    if not isLethal then
                        local hasTaser = HasPedGotWeapon(cop, nonLethalWep, false)
                        local hasGun   = copHasLethalWeapon(cop)

                        if not state or state.mode ~= 'nonlethal' or hasGun or not hasTaser then
                            -- Strip ONLY lethal guns (NEVER call RemoveAllPedWeapons in a loop!)
                            stripLethalWeapons(cop)
                            if not hasTaser then
                                GiveWeaponToPed(cop, nonLethalWep, 100, false, not inVeh)
                            end
                            SetPedInfiniteAmmo(cop, true, nonLethalWep)
                            SetPedInfiniteAmmoClip(cop, true)
                            SetPedCanSwitchWeapon(cop, false)      -- Stops AI oscillating unarmed <-> taser!
                            SetPedCombatAttributes(cop, 2, false)  -- No drive-by shooting from cruisers
                            SetPedCombatAttributes(cop, 5, true)   -- Engage armed/unarmed suspects
                            SetPedCombatAttributes(cop, 46, true)  -- Always pursue/fight
                            SetPedAccuracy(cop, Config.CopNonLethalAccuracy or 34)
                            SetPedShootRate(cop, Config.CopNonLethalShootRate or 240)
                            if not inVeh then
                                SetCurrentPedWeapon(cop, nonLethalWep, true)
                            end
                            state = { mode = 'nonlethal', drawnOnFoot = not inVeh, stance = nil }
                            tunedCops[cop] = state
                        elseif not inVeh and not state.drawnOnFoot then
                            SetCurrentPedWeapon(cop, nonLethalWep, true)
                            state.drawnOnFoot = true
                        end

                        -- Dynamic stance flip: hold cruiser/doorframe cover outside an active store robbery
                        -- instead of conga-lining blindly into the doorway; sprint & pursue once suspect exits!
                        if state.stance ~= wantStance then
                            state.stance = wantStance
                            if wantStance == 'perimeter' then
                                SetPedCombatAttributes(cop, 0, true)  -- Use cover behind cruisers/doorframes
                                SetPedCombatAttributes(cop, 1, true)  -- Use vehicle as cover
                                SetPedCombatMovement(cop, 1)          -- CM_Defensive: hold perimeter outside entrance
                                SetPedCombatRange(cop, 1)             -- CR_Medium: hold perimeter line
                            else
                                SetPedCombatAttributes(cop, 0, false) -- Advance cleanly in open-world chase
                                SetPedCombatAttributes(cop, 1, false)
                                SetPedCombatMovement(cop, 2)          -- CM_WillAdvance
                                SetPedCombatRange(cop, 0)             -- CR_Near: close into ~6-8m stun-gun range
                            end
                        end

                        -- Periodic authentic police standoff warning callout outside the store
                        if wantStance == 'perimeter' and not didCallout and dist <= 26.0 and (now - lastCalloutAt) >= 9500 then
                            lastCalloutAt = now
                            didCallout = true
                            local line = PERIMETER_CALLOUTS[math.random(1, #PERIMETER_CALLOUTS)]
                            pcall(PlayPedAmbientSpeechNative, cop, line, 'SPEECH_PARAMS_FORCE_SHOUTED')
                        end
                    elseif not state or state.mode ~= 'lethal' then
                        if state and state.mode == 'nonlethal' then
                            RemoveWeaponFromPed(cop, nonLethalWep)
                            local lethalWep = ((stars or 3) >= 4) and `WEAPON_CARBINERIFLE` or `WEAPON_COMBATPISTOL`
                            GiveWeaponToPed(cop, lethalWep, 180, false, true)
                            SetCurrentPedWeapon(cop, lethalWep, true)
                        end
                        SetPedCanSwitchWeapon(cop, true)
                        SetPedCombatAttributes(cop, 0, true)
                        SetPedCombatAttributes(cop, 1, true)
                        SetPedCombatAttributes(cop, 2, (stars or 3) >= 3)
                        SetPedCombatMovement(cop, 2)
                        SetPedCombatRange(cop, 1)
                        SetPedAccuracy(cop, Config.CopLethalAccuracy or 35)
                        SetPedShootRate(cop, Config.CopLethalShootRate or 155)
                        SetPedFiringPattern(cop, `FIRING_PATTERN_BURST_FIRE`)
                        tunedCops[cop] = { mode = 'lethal', drawnOnFoot = true, stance = 'advance' }
                    end
                end
            end

            -- 2. Crew sight check (in the exact same CPed loop -> zero duplicate pool scan!)
            if checkSight and not anySeen and memberCoords then
                local inHeli  = IsPedInAnyHeli(cop)
                local maxDist = inHeli and heliSight or groundSight
                for m = 1, #memberPeds do
                    if #(cPos - memberCoords[m]) <= maxDist and HasEntityClearLosToEntity(cop, memberPeds[m], 17) then
                        anySeen = true
                        seenPed = memberPeds[m]
                        break
                    end
                end
            end
        end
    end

    -- Prune despawned ped handles so table never grows
    for cop in pairs(tunedCops) do
        if not seen[cop] then
            tunedCops[cop] = nil
        end
    end

    return anySeen, seenPed
end

local function hasCopWithinDist(origin, maxDist)
    local peds = GetGamePool('CPed')
    for i = 1, #peds do
        local cop = peds[i]
        if DoesEntityExist(cop) and not IsEntityDead(cop) and not IsPedAPlayer(cop) and GetPedType(cop) == 6 then
            if #(GetEntityCoords(cop) - origin) <= maxDist then
                return true
            end
        end
    end
    return false
end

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
    lethalAuthorized    = false
    tunedCops           = {}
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
    local diff = (Config.CopWantedDifficulty and Config.CopWantedDifficulty[targetStars]) or 0.35
    SetWantedLevelDifficulty(pid, diff)
    SetPedMinGroundTimeForStungun(PlayerPedId(), Config.NonLethalStunMs or 3200)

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

-- Escalate from Taser -> Lethal if a wanted suspect fires a real firearm near responding cops
CreateThread(function()
    if (Config.NpcCopEngine or 'vanilla') ~= 'vanilla' then return end
    while true do
        local wanted = GemPoliceClient.GetWanted()
        local ped    = PlayerPedId()
        if GemPoliceClient.GetCopMode() ~= 'npc'
            or wanted.stars <= 0
            or wanted.state == 'none'
            or wanted.state == 'heat'
            or wanted.state == 'heat_unknown'
            or not Config.LethalEscalatesOnShots
            or isLethalForceActive(wanted.stars) then
            Wait(400)
        elseif not IsPedArmed(ped, 4) then
            Wait(200)
        else
            if IsPedShooting(ped) and GetSelectedPedWeapon(ped) ~= (Config.NonLethalWeapon or `WEAPON_STUNGUN`) then
                if hasCopWithinDist(GetEntityCoords(ped), Config.LethalShotDetectDist or 80.0) then
                    lethalAuthorized = true
                    local pursuit = GemPoliceClient.GetPursuit()
                    if pursuit.id then
                        TriggerServerEvent('gem_police:authorizeLethal', pursuit.id)
                    elseif GemPoliceClient.Notify then
                        GemPoliceClient.Notify('Shots fired — police authorized lethal force!')
                    end
                    Wait(500)
                else
                    Wait(150)
                end
            else
                Wait(0)
            end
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

        -- Standby when busted cutscene is playing, real player cops are handling calls, dead, or not wanted
        if (GemPoliceClient.IsBusting and GemPoliceClient.IsBusting())
            or copMode ~= 'npc'
            or wanted.stars <= 0
            or wanted.state == 'none'
            or IsEntityDead(ped)
            or IsPedFatallyInjured(ped) then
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

        -- Single-pass tuning + crew LOS sight check (halves active pursuit GetGamePool cost!)
        local drivesState = (not pursuit.id) or (pursuit.isController == true)
        local memberPeds  = drivesState and getCrewPeds() or nil
        local anySeen, seenPed = processVanillaCopsPass(isLethalForceActive(wanted.stars), wanted.stars, memberPeds, drivesState)

        -- Pursuit controller (or solo player) drives the GTA 6 LOS / Search Perimeter -> Heat transition
        if drivesState then
            local primaryPed = seenPed or (memberPeds and memberPeds[1]) or ped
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
