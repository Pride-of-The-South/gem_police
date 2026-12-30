-- =============================================================================
-- gem_police :: BUSTED Endgame Sequence (Tased -> Move In -> Cuff -> Station TP)
-- =============================================================================
-- Flow:
--   1. Wanted suspect gets tased (or stands cornered right next to an officer).
--   2. Nearest officer rushes in to arrest while nearby cops hold fire.
--   3. Officer reaches bust range -> paired handcuffing animation + metallic
--      cuff click SFX + smooth collision-safe cinematic arrest camera.
--   4. Custom GTA 6-style BUSTED screen + bass sting displays nearest station.
--   5. Screen fades out -> clears wanted (preserving teammates' pursuit) ->
--      teleports suspect to nearest station booking entrance for processing.
-- =============================================================================

local arrestCam       = nil
local activeBustCop   = nil
local spawnedTempCop  = false
local movingInCop     = 0
local heldBackupCops  = {} -- [cop] = true

local function releaseMovingInCop()
    if movingInCop ~= 0 and DoesEntityExist(movingInCop) then
        if NetworkHasControlOfEntity(movingInCop) then
            SetBlockingOfNonTemporaryEvents(movingInCop, false)
            SetPedMoveRateOverride(movingInCop, 1.0)
            local taser = Config.NonLethalWeapon or `WEAPON_STUNGUN`
            if HasPedGotWeapon(movingInCop, taser, false) then
                SetCurrentPedWeapon(movingInCop, taser, true)
            end
            ClearPedTasks(movingInCop)
            SetEntityAsNoLongerNeeded(movingInCop)
        end
    end
    movingInCop = 0
end

local function releaseHeldBackupCops()
    for cop in pairs(heldBackupCops) do
        if DoesEntityExist(cop) and NetworkHasControlOfEntity(cop) then
            SetBlockingOfNonTemporaryEvents(cop, false)
            ClearPedTasks(cop)
        end
        heldBackupCops[cop] = nil
    end
end

local function loadAnimDict(dict, timeoutMs)
    RequestAnimDict(dict)
    local cap = GetGameTimer() + (timeoutMs or 2500)
    while not HasAnimDictLoaded(dict) and GetGameTimer() < cap do
        Wait(10)
    end
    return HasAnimDictLoaded(dict)
end

local function loadModel(mdl, timeoutMs)
    if not mdl or not IsModelInCdimage(mdl) then return false end
    RequestModel(mdl)
    local cap = GetGameTimer() + (timeoutMs or 3000)
    while not HasModelLoaded(mdl) and GetGameTimer() < cap do
        Wait(10)
    end
    return HasModelLoaded(mdl)
end

local function findNearestStation(pos)
    local stations = Config.PoliceStations or {}
    local best = stations[1]
    local bestD = 999999.0
    for i = 1, #stations do
        local st = stations[i]
        if st and st.center then
            local d = #(pos - st.center)
            if d < bestD then
                best, bestD = st, d
            end
        end
    end
    return best or {
        name       = 'Mission Row PD',
        center     = vector3(428.9, -981.1, 30.7),
        bookingPos = vector4(434.74, -981.61, 30.71, 90.0),
    }
end

local function findNearestAliveCop(origin, maxDist)
    local peds = GetGamePool('CPed')
    local bestCop, bestDist = 0, maxDist or 26.0
    for i = 1, #peds do
        local cop = peds[i]
        if DoesEntityExist(cop) and not IsEntityDead(cop) and not IsPedAPlayer(cop) and GetPedType(cop) == 6 then
            if not IsPedInAnyHeli(cop) then
                local d = #(GetEntityCoords(cop) - origin)
                if d < bestDist then
                    bestCop, bestDist = cop, d
                end
            end
        end
    end
    return bestCop, bestDist
end

local function taskOfficerMoveIn(cop, suspectPed)
    if not cop or cop == 0 or not DoesEntityExist(cop) or IsEntityDead(cop) then return end
    if not NetworkHasControlOfEntity(cop) then
        NetworkRequestControlOfEntity(cop)
        if not NetworkHasControlOfEntity(cop) then return end
    end

    local veh = GetVehiclePedIsIn(cop, false)
    if veh ~= 0 and DoesEntityExist(veh) then
        SetEntityAsMissionEntity(cop, true, true)
        SetBlockingOfNonTemporaryEvents(cop, true)
        TaskLeaveVehicle(cop, veh, 256)
        movingInCop = cop
        return
    end

    local firstAssign = (movingInCop ~= cop)
    if firstAssign then
        if movingInCop ~= 0 and movingInCop ~= cop then
            releaseMovingInCop()
        end
        movingInCop = cop
        SetEntityAsMissionEntity(cop, true, true)
        -- Block Rockstar's vanilla combat AI from overriding our sprint-in-to-arrest task!
        SetBlockingOfNonTemporaryEvents(cop, true)
        ClearPedTasks(cop)
        -- Lower weapon briefly so GTA actually lets the officer FULL-SPRINT instead of slow-aim-walking!
        SetCurrentPedWeapon(cop, `WEAPON_UNARMED`, true)
        pcall(PlayPedAmbientSpeechNative, cop, 'STOP_ON_FOOT_MEGAPHONE', 'SPEECH_PARAMS_FORCE_SHOUTED')
    end

    SetPedMoveRateOverride(cop, 1.25)
    -- Only re-issue GoTo if the ped isn't already actively running the GoToEntity task (0x4924437D)
    local st = GetScriptTaskStatus(cop, 0x4924437D)
    if firstAssign or (st ~= 0 and st ~= 1) then
        TaskGoToEntity(cop, suspectPed, -1, 0.75, 3.0, 0.0, 0)
    end
end

local function taskBackupCopsHoldFire(assignedCop, suspectPed, origin)
    local peds = GetGamePool('CPed')
    for i = 1, #peds do
        local cop = peds[i]
        if cop ~= assignedCop and DoesEntityExist(cop) and not IsEntityDead(cop) and not IsPedAPlayer(cop) and GetPedType(cop) == 6 then
            if not IsPedInAnyVehicle(cop, false) and #(GetEntityCoords(cop) - origin) <= 16.0 and NetworkHasControlOfEntity(cop) then
                if not heldBackupCops[cop] then
                    heldBackupCops[cop] = true
                    SetBlockingOfNonTemporaryEvents(cop, true)
                    ClearPedTasks(cop)
                    TaskAimGunAtEntity(cop, suspectPed, 5000, false)
                end
            end
        end
    end
end

local function cleanupArrestScene(restoreFade)
    releaseHeldBackupCops()
    if movingInCop ~= 0 and movingInCop ~= activeBustCop then
        releaseMovingInCop()
    else
        movingInCop = 0
    end
    SendNUIMessage({ action = 'busted', show = false })
    ClearTimecycleModifier()

    if arrestCam and DoesCamExist(arrestCam) then
        RenderScriptCams(false, false, 0, true, false)
        DestroyCam(arrestCam, false)
    end
    arrestCam = nil

    if activeBustCop and DoesEntityExist(activeBustCop) then
        if spawnedTempCop then
            DeleteEntity(activeBustCop)
        else
            SetEntityInvincible(activeBustCop, false)
            SetBlockingOfNonTemporaryEvents(activeBustCop, false)
            SetEntityAsNoLongerNeeded(activeBustCop)
        end
    end
    activeBustCop  = nil
    spawnedTempCop = false

    local ped = PlayerPedId()
    if DoesEntityExist(ped) then
        SetEntityInvincible(ped, false)
        SetEnableHandcuffs(ped, false)
        ClearPedTasks(ped)
    end

    if restoreFade and IsScreenFadedOut() then
        DoScreenFadeIn(400)
    end

    if GemPoliceClient.SetBusting then
        GemPoliceClient.SetBusting(false)
    end
end

local function createSafeArrestCam(ped)
    local focus = GetPedBoneCoords(ped, 24818, 0.0, 0.0, 0.05)
    local desired = GetOffsetFromEntityInWorldCoords(ped, 1.75, -1.55, 0.55)

    -- Pull camera inward if an interior wall/shelf sits between focus and desired cam pos
    local probe = StartExpensiveSynchronousShapeTestLosProbe(
        focus.x, focus.y, focus.z,
        desired.x, desired.y, desired.z,
        1, ped, 7
    )
    local _, hit, hitPos = GetShapeTestResult(probe)
    local camPos = desired
    if hit == 1 and hitPos then
        camPos = focus + (hitPos - focus) * 0.80
    end

    local cam = CreateCam('DEFAULT_SCRIPTED_CAMERA', true)
    SetCamCoord(cam, camPos.x, camPos.y, camPos.z)
    PointCamAtPedBone(cam, ped, 24818, 0.0, 0.0, 0.05, true)
    SetCamFov(cam, 42.0)
    SetCamActive(cam, true)
    RenderScriptCams(true, true, 550, true, false)
    return cam
end

local function teleportToStationBooking(ped, station)
    local bp = station.bookingPos or vector4(station.center.x, station.center.y, station.center.z, 0.0)
    RequestCollisionAtCoord(bp.x, bp.y, bp.z)
    SetEntityCoordsNoOffset(ped, bp.x, bp.y, bp.z, false, false, false)
    SetEntityHeading(ped, bp.w or 0.0)
    FreezeEntityPosition(ped, true)

    local deadline = GetGameTimer() + 2500
    while not HasCollisionLoadedAroundEntity(ped) and GetGameTimer() < deadline do
        RequestCollisionAtCoord(bp.x, bp.y, bp.z)
        Wait(25)
    end

    local okG, gz = GetGroundZFor_3dCoord(bp.x, bp.y, bp.z + 2.0, false)
    if okG then
        SetEntityCoordsNoOffset(ped, bp.x, bp.y, gz + 0.05, false, false, false)
    end
    FreezeEntityPosition(ped, false)
end

local function startBustedSequence(arrestingCop)
    if GemPoliceClient.IsBusting and GemPoliceClient.IsBusting() then return end
    if GemPoliceClient.SetBusting then
        GemPoliceClient.SetBusting(true)
    end
    releaseHeldBackupCops()
    if movingInCop ~= 0 and movingInCop ~= arrestingCop then
        releaseMovingInCop()
    else
        movingInCop = 0
    end

    local ped = PlayerPedId()
    local pid = PlayerId()
    local wanted = GemPoliceClient.GetWanted()
    local bustedStars = math.max(1, math.min(5, wanted.stars or 1))
    local station = findNearestStation(GetEntityCoords(ped))

    -- Immediately halt all incoming police gunfire / tasers from other cops!
    SetPoliceIgnorePlayer(pid, true)
    SetDispatchCopsForPlayer(pid, false)
    SetMaxWantedLevel(0)
    if GetPlayerWantedLevel(pid) ~= 0 then
        SetPlayerWantedLevel(pid, 0, false)
        SetPlayerWantedLevelNow(pid, false)
        ClearPlayerWantedLevel(pid)
    end
    SendNUIMessage({ action = 'wanted', stars = 0, state = 'none', evidence = {} })

    -- Lock player controls cleanly for the entire arrest & transport sequence
    CreateThread(function()
        while GemPoliceClient.IsBusting and GemPoliceClient.IsBusting() do
            DisableAllControlActions(0)
            HideHudComponentThisFrame(1)
            Wait(0)
        end
    end)

    SetEntityInvincible(ped, true)
    SetCurrentPedWeapon(ped, `WEAPON_UNARMED`, true)

    -- If somehow inside a vehicle, pull out cleanly
    if IsPedInAnyVehicle(ped, false) then
        local veh = GetVehiclePedIsIn(ped, false)
        TaskLeaveVehicle(ped, veh, 16)
        Wait(450)
    end

    -- Wait briefly for taser ragdoll to settle, then bring suspect cleanly upright for cuffing
    local ragDeadline = GetGameTimer() + 900
    while IsPedRagdoll(ped) and GetGameTimer() < ragDeadline do
        Wait(50)
    end
    ClearPedTasksImmediately(ped)
    Wait(80)

    -- Prepare arresting officer (reuse real chasing cop or spawn local LSPD backup if needed)
    local cop = arrestingCop
    spawnedTempCop = false
    if cop and cop ~= 0 and DoesEntityExist(cop) and not IsEntityDead(cop) then
        NetworkRequestControlOfEntity(cop)
        local ctrlCap = GetGameTimer() + 400
        while not NetworkHasControlOfEntity(cop) and GetGameTimer() < ctrlCap do
            Wait(25)
        end
        if not NetworkHasControlOfEntity(cop) then
            cop = 0
        end
    else
        cop = 0
    end

    local behindPos = GetOffsetFromEntityInWorldCoords(ped, -0.08, -0.76, 0.0)
    local pPos = GetEntityCoords(ped)
    local pHdg = GetEntityHeading(ped)
    local okGz, gz = GetGroundZFor_3dCoord(behindPos.x, behindPos.y, pPos.z + 1.2, false)
    local copZ = okGz and gz or (pPos.z - 0.95)

    if cop == 0 then
        local copMdl = `s_m_y_cop_01`
        if loadModel(copMdl) then
            cop = CreatePed(6, copMdl, behindPos.x, behindPos.y, copZ, pHdg, false, true)
            spawnedTempCop = true
            SetModelAsNoLongerNeeded(copMdl)
        end
    else
        SetEntityAsMissionEntity(cop, true, true)
        SetEntityCoordsNoOffset(cop, behindPos.x, behindPos.y, pPos.z, false, false, false)
        SetEntityHeading(cop, pHdg)
    end

    activeBustCop = cop
    if cop ~= 0 and DoesEntityExist(cop) then
        SetBlockingOfNonTemporaryEvents(cop, true)
        SetEntityInvincible(cop, true)
        ClearPedTasksImmediately(cop)
        SetCurrentPedWeapon(cop, `WEAPON_UNARMED`, true)
        pcall(PlayPedAmbientSpeechNative, cop, 'ARREST_PLAYER', 'SPEECH_PARAMS_FORCE_NORMAL')
    end

    -- Launch smooth collision-safe cinematic arrest camera
    arrestCam = createSafeArrestCam(ped)

    -- Play authentic paired Rockstar handcuffing choreography!
    local okPaired = loadAnimDict('mp_arrest_paired')
    local okIdle   = loadAnimDict('mp_arresting')

    if okPaired then
        TaskPlayAnim(ped, 'mp_arrest_paired', 'crook_p2_back_right', 8.0, -8.0, 3800, 33, 0.0, false, false, false)
        if cop ~= 0 and DoesEntityExist(cop) then
            TaskPlayAnim(cop, 'mp_arrest_paired', 'cop_p2_back_right', 8.0, -8.0, 3800, 33, 0.0, false, false, false)
        end
    elseif okIdle then
        TaskPlayAnim(ped, 'mp_arresting', 'idle', 8.0, -8.0, -1, 49, 0.0, false, false, false)
    end
    SetEnableHandcuffs(ped, true)

    -- Subtle cinematic camera slow push-in during the arrest
    local camStart = GetGameTimer()
    local cuffsPlayed = false
    local bustedShown = false
    local bustedAt = camStart + 2250
    local fadeAt   = bustedAt + ((Config.Busted and Config.Busted.bustedHoldMs) or 3400)

    while GetGameTimer() < fadeAt do
        local now = GetGameTimer()

        -- Metallic handcuff click right as officer snaps cuffs behind suspect's back
        if not cuffsPlayed and (now - camStart) >= 1550 then
            cuffsPlayed = true
            SendNUIMessage({ action = 'busted_sfx', name = 'cuffs' })
        end

        -- Switch to cuffed idle pose + dramatic BUSTED overlay & bass sting!
        if not bustedShown and now >= bustedAt then
            bustedShown = true
            if okIdle then
                TaskPlayAnim(ped, 'mp_arresting', 'idle', 8.0, -8.0, -1, 49, 0.0, false, false, false)
            end
            SetTimecycleModifier('hud_def_desat_Trevor')
            SetTimecycleModifierStrength(0.62)
            SendNUIMessage({
                action  = 'busted',
                show    = true,
                station = station.name,
                stars   = bustedStars,
            })
        end

        if arrestCam and DoesCamExist(arrestCam) then
            local progress = math.min(1.0, (now - camStart) / 5200.0)
            SetCamFov(arrestCam, 42.0 - progress * 5.0)
        end

        Wait(15)
    end

    -- Fade to black -> transport to nearest police station -> clear wanted & restore player
    DoScreenFadeOut(750)
    while not IsScreenFadedOut() do
        Wait(25)
    end

    -- Clear wanted level on client & notify server (preserves teammates' chase if in a crew!)
    TriggerServerEvent('gem_police:playerBusted', station.name, bustedStars)
    if GemPoliceClient.ClearAllWanted then
        GemPoliceClient.ClearAllWanted(true)
    end

    cleanupArrestScene(false)

    -- Restore health if roughed up during chase & teleport to station front entrance
    ped = PlayerPedId()
    if GetEntityHealth(ped) < 160 then
        SetEntityHealth(ped, 160)
    end
    teleportToStationBooking(ped, station)

    Wait(350)
    DoScreenFadeIn(800)

    if GemPoliceClient.Notify then
        GemPoliceClient.Notify(('Booked at %s — awaiting processing.'):format(station.name))
    end
    TriggerEvent('gem_police:playerBooked', station, bustedStars)
end

-- =============================================================================
-- ARREST MONITOR LOOP (TASED -> COP SPRINTS IN -> BUSTED! | 0.00 ms IDLE)
-- =============================================================================
CreateThread(function()
    local stunnedUntil   = 0
    local stunnedPos     = nil
    local assignedCop    = 0
    local lastMoveTaskAt = 0
    local corneredSince  = 0

    while true do
        local bCfg   = Config.Busted
        local wanted = GemPoliceClient.GetWanted()
        local ped    = PlayerPedId()

        if not bCfg or bCfg.enabled == false
            or (GemPoliceClient.IsBusting and GemPoliceClient.IsBusting())
            or GemPoliceClient.GetCopMode() ~= 'npc'
            or wanted.stars <= 0
            or wanted.state == 'none'
            or wanted.state == 'heat'
            or wanted.state == 'heat_unknown'
            or IsEntityDead(ped)
            or IsPedFatallyInjured(ped) then
            stunnedUntil  = 0
            stunnedPos    = nil
            assignedCop   = 0
            corneredSince = 0
            releaseMovingInCop()
            releaseHeldBackupCops()
            Wait(500)
            goto continue_bust
        end

        local now = GetGameTimer()
        local pPos = GetEntityCoords(ped)
        local isStunned = IsPedBeingStunned(ped, 0) or IsPedRagdoll(ped)

        -- 1. Player just got tased! Open arrest window & dispatch closest officer to SPRINT IN!
        if IsPedBeingStunned(ped, 0) then
            if stunnedUntil < now then
                stunnedPos = pPos
            end
            stunnedUntil = now + (bCfg.stunWindowMs or 6200)
        end

        -- If suspect recovered from stun and bolted > 4m away, cancel rush-in and release cops back to chase!
        if stunnedUntil > 0 and not isStunned and stunnedPos and #(pPos - stunnedPos) > 4.0 then
            stunnedUntil = 0
            stunnedPos   = nil
            assignedCop  = 0
            releaseMovingInCop()
            releaseHeldBackupCops()
        end

        if now <= stunnedUntil then
            if assignedCop == 0 or not DoesEntityExist(assignedCop) or IsEntityDead(assignedCop) then
                assignedCop = findNearestAliveCop(pPos, bCfg.arrestSearchDist or 26.0)
            end

            if assignedCop ~= 0 and DoesEntityExist(assignedCop) and not IsEntityDead(assignedCop) then
                local dist = #(GetEntityCoords(assignedCop) - pPos)
                if dist <= (bCfg.bustDist or 2.65) and not IsPedInAnyVehicle(assignedCop, false) then
                    stunnedUntil  = 0
                    stunnedPos    = nil
                    corneredSince = 0
                    local bustCop = assignedCop
                    assignedCop   = 0
                    startBustedSequence(bustCop)
                    goto continue_bust
                elseif (now - lastMoveTaskAt) >= 400 then
                    lastMoveTaskAt = now
                    taskOfficerMoveIn(assignedCop, ped)
                    if isStunned then
                        taskBackupCopsHoldFire(assignedCop, ped, pPos)
                    else
                        releaseHeldBackupCops()
                    end
                end
            end
        else
            if movingInCop ~= 0 or next(heldBackupCops) ~= nil then
                releaseMovingInCop()
                releaseHeldBackupCops()
            end
            assignedCop = 0
            stunnedPos  = nil

            -- 2. Cornered / stationary on foot right next to an officer -> officer arrests you
            if not IsPedInAnyVehicle(ped, false) and GetEntitySpeed(ped) < 0.85 then
                local nearCop, nearDist = findNearestAliveCop(pPos, (bCfg.bustDist or 2.65) + 0.15)
                if nearCop ~= 0 and not IsPedInAnyVehicle(nearCop, false) and nearDist <= (bCfg.bustDist or 2.65) then
                    corneredSince = (corneredSince == 0) and now or corneredSince
                    if (now - corneredSince) >= ((bCfg.cornerBustSec or 2.8) * 1000) then
                        corneredSince = 0
                        startBustedSequence(nearCop)
                        goto continue_bust
                    end
                else
                    corneredSince = 0
                end
            else
                corneredSince = 0
            end
        end

        Wait(120)
        ::continue_bust::
    end
end)

AddEventHandler('onResourceStop', function(res)
    if res ~= GetCurrentResourceName() then return end
    releaseMovingInCop()
    releaseHeldBackupCops()
    if GemPoliceClient.IsBusting and GemPoliceClient.IsBusting() then
        cleanupArrestScene(true)
    end
end)
