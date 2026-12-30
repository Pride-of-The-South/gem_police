-- =============================================================================
-- gem_police :: Client GTA 6 Wanted State Machine, Evidence & Dispatches
-- =============================================================================
-- Supports all 6 GTA 6 star states:
--   responding | unknown | pursuit | lost | heat | heat_unknown
-- And all 7 crimson circular evidence badges:
--   vehicle | clothing | face | weapon | crew | cctv_cloud | cctv_local
-- =============================================================================

local copMode      = 'npc'
local copCount     = 0
local isLocalCop   = false
local isBusting    = false

local wanted = {
    stars         = 0,
    state         = 'none', -- 'none' | 'responding' | 'unknown' | 'pursuit' | 'lost' | 'heat' | 'heat_unknown'
    evidence      = {
        vehicle    = false,
        clothing   = false,
        face       = false,
        weapon     = false,
        crew       = false,
        cctv_cloud = false,
        cctv_local = false,
    },
    evidenceSrc   = {},     -- tracks which evidence keys came solely from local CCTV
    lastCoords    = nil,
    taggedVeh     = 0,
    taggedOutfit  = nil,
    lastSightAt      = 0,
    heatEndsAt       = 0,
    heatOutsideSince = nil,
    outsideZoneSince = nil,
    crewSplitSince   = nil,
    crimeActiveAt    = 0,
    hasSeenPlayer    = false,
}

local hotZoneBlip         = nil
local hotZoneCenterBlip   = nil
local hotZoneCenterCoords = nil
local hotZoneState        = nil
local dispatchBlips       = {}
local pursuit             = { id = nil, isController = false, members = {} }
local lastCrewCheckAt     = 0
local maskHintShown       = false
local savedMask           = { drawable = 52, texture = 0 }

-- Shared table for sibling client scripts (vanilla_cops.lua, npc_cops.lua, busted.lua)
GemPoliceClient = {
    GetCopMode = function() return copMode end,
    GetWanted  = function() return wanted end,
    GetPursuit = function() return pursuit end,
    IsBusting  = function() return isBusting end,
    SetBusting = function(val)
        isBusting = (val == true)
    end,
    SetPursuit = function(info)
        if type(info) == 'table' then
            pursuit = info
        end
    end,
}

-- =============================================================================
-- HELPERS: MASK, OUTFIT HASH, NOTIFY, HOT ZONE BLIP & HUD SYNC
-- =============================================================================
local function notify(msg)
    if GetResourceState('ewe-ui') == 'started' then
        local clean = tostring(msg):gsub('~[a-zA-Z]~', '')
        pcall(function()
            exports['ewe-ui']:Notify({
                title    = 'Police Dispatch',
                message  = clean,
                type     = 'warning',
                duration = 5000,
            })
        end)
        return
    end
    BeginTextCommandThefeedPost('STRING')
    AddTextComponentSubstringPlayerName(msg)
    EndTextCommandThefeedPostTicker(false, true)
end

local function isPlayerMasked()
    local ped = PlayerPedId()
    return GetPedDrawableVariation(ped, 1) > 0
end

local function getCurrentOutfitHash()
    local ped = PlayerPedId()
    return ('%d:%d:%d:%d:%d:%d:%d'):format(
        GetPedDrawableVariation(ped, 11), GetPedTextureVariation(ped, 11),
        GetPedDrawableVariation(ped, 4),  GetPedTextureVariation(ped, 4),
        GetPedDrawableVariation(ped, 6),
        GetPedDrawableVariation(ped, 1),
        GetPedPropIndex(ped, 0)
    )
end

local function removeHotZoneBlip()
    if hotZoneBlip and DoesBlipExist(hotZoneBlip) then
        RemoveBlip(hotZoneBlip)
        hotZoneBlip = nil
    end
    if hotZoneCenterBlip and DoesBlipExist(hotZoneCenterBlip) then
        RemoveBlip(hotZoneCenterBlip)
        hotZoneCenterBlip = nil
    end
    hotZoneCenterCoords = nil
    hotZoneState = nil
end

local function ensureHotZoneBlip(coords, state)
    if not coords or not state or state == 'none' then
        removeHotZoneBlip()
        return
    end
    removeHotZoneBlip()

    local c = vector3(coords.x, coords.y, coords.z)
    hotZoneCenterCoords = c
    hotZoneState = state

    local isHeat = (state == 'heat' or state == 'heat_unknown')
    hotZoneBlip = AddBlipForRadius(c.x, c.y, c.z, Config.HotZoneRadius)
    SetBlipHighDetail(hotZoneBlip, true)
    SetBlipColour(hotZoneBlip, 1)
    SetBlipAlpha(hotZoneBlip, isHeat and 78 or 110)
    SetBlipFlashes(hotZoneBlip, not isHeat)

    if isHeat then
        hotZoneCenterBlip = AddBlipForCoord(c.x, c.y, c.z)
        SetBlipSprite(hotZoneCenterBlip, 161)
        SetBlipColour(hotZoneCenterBlip, 1)
        SetBlipScale(hotZoneCenterBlip, 0.65)
        BeginTextCommandSetBlipName('STRING')
        AddTextComponentSubstringPlayerName('Police Heat Zone')
        EndTextCommandSetBlipName(hotZoneCenterBlip)
    end
end

local function refreshZoneBlip(coords)
    if not coords then return end
    if wanted.state ~= 'pursuit' and wanted.state ~= 'unknown' then return end
    local c = vector3(coords.x, coords.y, coords.z)
    if not hotZoneCenterCoords or hotZoneState ~= wanted.state or #(c - hotZoneCenterCoords) > 22.0 then
        ensureHotZoneBlip(c, wanted.state)
    end
end

local function pushHud()
    local paused = IsPauseMenuActive()
    if paused or isBusting then
        SendNUIMessage({ action = 'wanted', stars = 0, state = 'none', evidence = {} })
        return
    end
    SendNUIMessage({
        action   = 'wanted',
        stars    = wanted.stars,
        state    = wanted.state,
        evidence = wanted.evidence,
    })
end

local function clearAllWanted(fromServer)
    if not fromServer and pursuit.id then
        TriggerServerEvent('gem_police:requestClearWanted')
    end
    pursuit = { id = nil, isController = false, members = {} }
    wanted.stars = 0
    wanted.state = 'none'
    for k in pairs(wanted.evidence) do
        wanted.evidence[k] = false
    end
    wanted.evidenceSrc   = {}
    wanted.lastCoords    = nil
    wanted.taggedVeh     = 0
    wanted.taggedOutfit  = nil
    wanted.lastSightAt      = 0
    wanted.heatEndsAt       = 0
    wanted.heatOutsideSince = nil
    wanted.outsideZoneSince = nil
    wanted.crewSplitSince   = nil
    wanted.crimeActiveAt    = 0
    wanted.hasSeenPlayer    = false
    maskHintShown           = false
    removeHotZoneBlip()
    pushHud()
    TriggerEvent('gem_police:localCleared')
end

local function isSuspectIdentified()
    return wanted.evidence.face or wanted.evidence.clothing or wanted.evidence.vehicle or wanted.evidence.cctv_cloud
end

local function setWantedState(nextState, coords, fromServer)
    if coords then
        wanted.lastCoords = vector3(coords.x, coords.y, coords.z)
    end
    if wanted.state ~= nextState then
        wanted.state = nextState
        if nextState == 'heat' or nextState == 'heat_unknown' then
            wanted.heatEndsAt = GetGameTimer() + (Config.HeatDurationSec * 1000)
            wanted.heatOutsideSince = nil
            wanted.outsideZoneSince = nil
            ensureHotZoneBlip(wanted.lastCoords, nextState)
        elseif nextState == 'none' then
            removeHotZoneBlip()
        else
            ensureHotZoneBlip(wanted.lastCoords, nextState)
        end
        if (nextState == 'lost' or nextState == 'heat' or nextState == 'heat_unknown') and isPlayerMasked() and not maskHintShown then
            maskHintShown = true
            notify('Take off your mask (/mask) — wearing it in public draws police attention.')
        end
        if not fromServer and pursuit.id and pursuit.isController then
            local c = wanted.lastCoords and { x = wanted.lastCoords.x, y = wanted.lastCoords.y, z = wanted.lastCoords.z } or nil
            TriggerServerEvent('gem_police:updatePursuitState', pursuit.id, nextState, c)
        end
    elseif wanted.lastCoords and (nextState == 'pursuit' or nextState == 'unknown') then
        refreshZoneBlip(wanted.lastCoords)
    end
    pushHud()
end

local function addEvidence(key, meta)
    if wanted.evidence[key] == nil then return false end
    local ped = PlayerPedId()
    meta = meta or {}

    -- Masked players do NOT leak their face to witnesses or cameras!
    if key == 'face' and isPlayerMasked() then
        return false
    end

    wanted.evidence[key] = true
    if meta.fromLocalCctv then
        wanted.evidenceSrc[key] = 'cctv_local'
    else
        wanted.evidenceSrc[key] = 'direct'
    end

    if key == 'vehicle' then
        local veh = meta.vehicle or GetVehiclePedIsIn(ped, false)
        if veh and veh ~= 0 and DoesEntityExist(veh) then
            wanted.taggedVeh = veh
        end
    elseif key == 'clothing' then
        wanted.taggedOutfit = getCurrentOutfitHash()
    end

    pushHud()
    return true
end

local function clearEvidence(key)
    if wanted.evidence[key] == nil then return false end
    wanted.evidence[key] = false
    wanted.evidenceSrc[key] = nil

    -- Wiping local CCTV also clears appearance evidence that was ONLY captured by local CCTV!
    if key == 'cctv_local' then
        for k, src in pairs(wanted.evidenceSrc) do
            if src == 'cctv_local' then
                wanted.evidence[k] = false
                wanted.evidenceSrc[k] = nil
            end
        end
        if wanted.state == 'pursuit' and not wanted.hasSeenPlayer and not isSuspectIdentified() then
            setWantedState('unknown')
        elseif wanted.state == 'heat' and not isSuspectIdentified() then
            setWantedState('heat_unknown')
        end
    end

    pushHud()
    return true
end

GemPoliceClient.SetWantedState      = setWantedState
GemPoliceClient.ClearAllWanted      = clearAllWanted
GemPoliceClient.IsSuspectIdentified = isSuspectIdentified
GemPoliceClient.IsPlayerMasked      = isPlayerMasked
GemPoliceClient.AddEvidence         = addEvidence
GemPoliceClient.Notify              = notify
GemPoliceClient.RefreshZoneBlip     = refreshZoneBlip

-- =============================================================================
-- DISABLE VANILLA GTA V COPS & WANTED STARS (ONLY IN 'custom' ENGINE MODE)
-- =============================================================================
CreateThread(function()
    if (Config.NpcCopEngine or 'vanilla') == 'vanilla' then return end
    if not Config.DisableVanillaCops then return end
    for i = 1, 15 do
        EnableDispatchService(i, false)
    end
    SetMaxWantedLevel(0)
    SetCreateRandomCops(false)
    SetCreateRandomCopsNotOnScenarios(false)
    SetCreateRandomCopsOnScenarios(false)

    while true do
        local pid = PlayerId()
        SetPoliceIgnorePlayer(pid, true)
        SetDispatchCopsForPlayer(pid, false)
        if GetPlayerWantedLevel(pid) ~= 0 then
            ClearPlayerWantedLevel(pid)
        end
        Wait(1000)
    end
end)

-- =============================================================================
-- AUTO EVIDENCE EXPIRY (SWAP CAR, CHANGE CLOTHES, HOLSTER GUN, HEAT DECAY)
-- =============================================================================
CreateThread(function()
    while true do
        Wait(500)
        local ped = PlayerPedId()
        local now = GetGameTimer()

        if wanted.stars <= 0 then
            local anyEv = false
            for _, v in pairs(wanted.evidence) do if v then anyEv = true; break end end
            if anyEv then pushHud() end
            goto continue_ev
        end

        -- Clear wanted level immediately upon player death (mirrors EWE death/respawn lifecycle)
        if IsEntityDead(ped) or IsPedFatallyInjured(ped) then
            clearAllWanted(false)
            goto continue_ev
        end

        -- Allow player to shed vehicle/clothing/weapon tags when OUT of police LOS
        local outOfSight = (wanted.state ~= 'pursuit')
        if outOfSight then
            if wanted.evidence.clothing and wanted.taggedOutfit and getCurrentOutfitHash() ~= wanted.taggedOutfit then
                wanted.evidence.clothing = false
                wanted.taggedOutfit = nil
                notify('~g~Changed outfit — police lost your clothing description.~s~')
                pushHud()
            end

            if wanted.evidence.vehicle and wanted.taggedVeh ~= 0 then
                local curVeh = GetVehiclePedIsIn(ped, false)
                local distOld = DoesEntityExist(wanted.taggedVeh) and #(GetEntityCoords(ped) - GetEntityCoords(wanted.taggedVeh)) or 999.0
                if (curVeh ~= 0 and curVeh ~= wanted.taggedVeh) or distOld > 45.0 then
                    wanted.evidence.vehicle = false
                    wanted.taggedVeh = 0
                    notify('~g~Ditched the hot vehicle.~s~')
                    pushHud()
                end
            end

            if wanted.evidence.weapon and GetSelectedPedWeapon(ped) == `WEAPON_UNARMED` then
                wanted.evidence.weapon = false
                pushHud()
            end

            -- Crew split: lose the 'crew' tag once separated from partners out of LOS
            if wanted.evidence.crew then
                local partnerNearby = false
                local myPos = GetEntityCoords(ped)
                local mySid = GetPlayerServerId(PlayerId())
                local splitDist = Config.CrewSplitDist or 65.0
                for _, sid in ipairs(pursuit.members or {}) do
                    if sid ~= mySid then
                        local pIdx = GetPlayerFromServerId(sid)
                        if pIdx and pIdx ~= -1 then
                            local oPed = GetPlayerPed(pIdx)
                            if oPed ~= 0 and DoesEntityExist(oPed) and #(GetEntityCoords(oPed) - myPos) <= splitDist then
                                partnerNearby = true
                                break
                            end
                        end
                    end
                end
                if not partnerNearby then
                    wanted.crewSplitSince = wanted.crewSplitSince or now
                    if (now - wanted.crewSplitSince) >= ((Config.CrewSplitSec or 10) * 1000) then
                        wanted.evidence.crew = false
                        wanted.crewSplitSince = nil
                        notify('Split up from your crew — police lost track of your partner.')
                        if wanted.state == 'heat' and not isSuspectIdentified() then
                            setWantedState('heat_unknown')
                        else
                            pushHud()
                        end
                    end
                else
                    wanted.crewSplitSince = nil
                end
            end
        end

        -- Heat decay after chase ends (stay outside red Heat Zone for ~30s or wait out HeatDurationSec)
        if wanted.state == 'heat' or wanted.state == 'heat_unknown' then
            local outsideZone = wanted.lastCoords and #(GetEntityCoords(ped) - wanted.lastCoords) > Config.HotZoneRadius
            if outsideZone then
                wanted.heatOutsideSince = wanted.heatOutsideSince or now
                if (now - wanted.heatOutsideSince) >= ((Config.HeatOutsideClearSec or 30) * 1000) then
                    clearAllWanted()
                end
            else
                wanted.heatOutsideSince = nil
            end
            if now >= wanted.heatEndsAt then
                clearAllWanted()
            end
        elseif wanted.state == 'responding' and copMode == 'players' then
            -- In player-cop mode without live NPC sight tracking, cool down after search timer
            if (now - wanted.crimeActiveAt) > (Config.SearchDurationSec * 1000) then
                setWantedState(isSuspectIdentified() and 'heat' or 'heat_unknown')
            end
        end

        -- Sync getaway-vehicle passengers into the shared crew pursuit every ~1.5s
        if pursuit.id and (now - lastCrewCheckAt) >= 1500 then
            lastCrewCheckAt = now
            local veh = GetVehiclePedIsIn(ped, false)
            if veh ~= 0 and DoesEntityExist(veh) then
                local memberLookup = {}
                for i = 1, #(pursuit.members or {}) do
                    memberLookup[pursuit.members[i]] = true
                end
                local newIds = {}
                local mySid = GetPlayerServerId(PlayerId())
                local maxSeats = GetVehicleMaxNumberOfPassengers(veh)
                for seat = -1, maxSeats - 1 do
                    local p = GetPedInVehicleSeat(veh, seat)
                    if p ~= 0 and p ~= ped and DoesEntityExist(p) and IsPedAPlayer(p) then
                        local pIdx = NetworkGetPlayerIndexFromPed(p)
                        if pIdx and pIdx ~= -1 then
                            local sid = GetPlayerServerId(pIdx)
                            if sid and sid ~= mySid and not memberLookup[sid] then
                                newIds[#newIds + 1] = sid
                            end
                        end
                    end
                end
                if #newIds > 0 then
                    TriggerServerEvent('gem_police:syncVehicleCrew', newIds)
                end
            end
        end

        -- Pause menu hiding sync
        pushHud()

        ::continue_ev::
    end
end)

-- =============================================================================
-- NETWORK EVENTS FROM gem_police SERVER
-- =============================================================================
RegisterNetEvent('gem_police:modeChanged', function(newMode, count)
    copMode  = newMode or 'npc'
    copCount = count or 0
    if copMode == 'players' and GemPoliceClient.DespawnAllNpcUnits then
        GemPoliceClient.DespawnAllNpcUnits(false)
    end
end)

RegisterNetEvent('gem_police:copDutyState', function(isCop)
    isLocalCop = (isCop == true)
end)

RegisterNetEvent('gem_police:crimeReported', function(payload)
    if type(payload) ~= 'table' then return end
    local now = GetGameTimer()
    wanted.stars = math.max(wanted.stars, payload.stars or 1)
    wanted.crimeActiveAt = now

    if payload.coords then
        wanted.lastCoords = vector3(payload.coords.x, payload.coords.y, payload.coords.z)
    end

    if type(payload.evidence) == 'table' then
        for k, v in pairs(payload.evidence) do
            if v then
                addEvidence(k, { fromLocalCctv = (payload.evidence.cctv_local == true and k ~= 'cctv_cloud' and not payload.suspectKnown) })
            end
        end
    end

    -- Set initial star state if not already actively pursued
    if wanted.state == 'none' or wanted.state == 'heat' or wanted.state == 'heat_unknown' then
        setWantedState('responding', payload.coords, true)
    else
        pushHud()
    end
end)

RegisterNetEvent('gem_police:joinPursuit', function(pId, isCtrl, stars, state, coords, unitsList, members)
    pursuit = {
        id           = pId,
        isController = (isCtrl == true),
        members      = type(members) == 'table' and members or {},
    }
    if stars then
        wanted.stars = math.max(wanted.stars, stars)
    end
    if state and state ~= 'none' then
        setWantedState(state, coords, true)
    else
        pushHud()
    end
    if GemPoliceClient.OnPursuitUnitsSync then
        GemPoliceClient.OnPursuitUnitsSync(unitsList or {})
    end
end)

RegisterNetEvent('gem_police:syncPursuitState', function(pId, stars, state, coords, members)
    if not pursuit.id or pursuit.id ~= pId then return end
    if type(members) == 'table' then
        pursuit.members = members
    end
    if stars then
        wanted.stars = math.max(wanted.stars, stars)
    end
    if not pursuit.isController and state and state ~= 'none' then
        setWantedState(state, coords, true)
    else
        pushHud()
    end
end)

RegisterNetEvent('gem_police:setPursuitController', function(pId, stars, state, coords, unitsList, members)
    pursuit = {
        id           = pId,
        isController = true,
        members      = type(members) == 'table' and members or {},
    }
    if stars then
        wanted.stars = math.max(wanted.stars, stars)
    end
    if state and state ~= 'none' then
        setWantedState(state, coords, true)
    end
    if GemPoliceClient.AdoptPursuitUnits then
        GemPoliceClient.AdoptPursuitUnits(unitsList or {})
    end
end)

RegisterNetEvent('gem_police:pursuitEnded', function(pId, releaseOnly)
    if pursuit.id and pId and pursuit.id ~= pId then return end
    if GemPoliceClient.OnPursuitEnded then
        GemPoliceClient.OnPursuitEnded(releaseOnly == true)
    end
    pursuit = { id = nil, isController = false, members = {} }
end)

RegisterNetEvent('gem_police:clearWanted', function()
    clearAllWanted(true)
end)

-- Live dispatch alert & pulsing map blip for real player police officers!
RegisterNetEvent('gem_police:playerDispatch', function(payload)
    if not payload or not payload.coords then return end
    local c = payload.coords
    local evTags = {}
    if type(payload.evidence) == 'table' then
        for k, v in pairs(payload.evidence) do
            if v then evTags[#evTags + 1] = k:upper() end
        end
    end
    local summary = ('%s @ %s'):format(payload.type or 'CRIME', payload.location or 'Unknown')
    if #evTags > 0 then
        summary = summary .. ' [' .. table.concat(evTags, ', ') .. ']'
    end
    notify('~b~DISPATCH:~s~ ' .. summary)
    PlaySoundFrontend(-1, 'Beep_Red', 'DLC_HEIST_HACKING_SNAKE_SOUNDS', true)

    local blip = AddBlipForCoord(c.x, c.y, c.z)
    SetBlipSprite(blip, 161)
    SetBlipColour(blip, 1)
    SetBlipScale(blip, 1.15)
    SetBlipFlashes(blip, true)
    BeginTextCommandSetBlipName('STRING')
    AddTextComponentSubstringPlayerName('Dispatch: ' .. (payload.type or 'CRIME'))
    EndTextCommandSetBlipName(blip)
    dispatchBlips[#dispatchBlips + 1] = blip

    SetTimeout(Config.DispatchBlipSec * 1000, function()
        if DoesBlipExist(blip) then RemoveBlip(blip) end
    end)
end)

-- =============================================================================
-- PUBLIC CLIENT EXPORTS
-- =============================================================================
exports('ReportCrime', function(data)
    TriggerServerEvent('gem_police:reportCrime', data or {})
end)

exports('AddEvidence', function(key, meta)
    return addEvidence(key, meta)
end)

exports('ClearEvidence', function(key)
    return clearEvidence(key)
end)

exports('SetStars', function(stars, state)
    wanted.stars = math.max(0, math.min(5, math.floor(stars or 0)))
    if wanted.stars == 0 then
        clearAllWanted()
    else
        setWantedState(state or 'responding')
    end
end)

exports('GetWantedState', function()
    return {
        stars    = wanted.stars,
        state    = wanted.state,
        evidence = wanted.evidence,
        copMode  = copMode,
    }
end)

exports('ClearWanted',    clearAllWanted)
exports('IsPlayerMasked', isPlayerMasked)
exports('GetCopMode',     function() return copMode end)

-- Command event handlers (registered server-side via ewe-core:RegisterCommand)
local function togglePlayerMask()
    local ped = PlayerPedId()
    local dict = 'mp_masks@standard_car@ds@'
    RequestAnimDict(dict)
    local cap = GetGameTimer() + 1500
    while not HasAnimDictLoaded(dict) and GetGameTimer() < cap do Wait(10) end
    if HasAnimDictLoaded(dict) then
        TaskPlayAnim(ped, dict, 'put_on_mask', 6.0, -6.0, 800, 49, 0.0, false, false, false)
    end
    Wait(350)
    local curDraw = GetPedDrawableVariation(ped, 1)
    if curDraw > 0 then
        savedMask = { drawable = curDraw, texture = GetPedTextureVariation(ped, 1) }
        SetPedComponentVariation(ped, 1, 0, 0, 0)
        notify('Mask removed.')
    else
        SetPedComponentVariation(ped, 1, savedMask.drawable or 52, savedMask.texture or 0, 0)
        notify('Mask equipped.')
    end
end

RegisterNetEvent('gem_police:toggleMask', function()
    CreateThread(togglePlayerMask)
end)

RegisterNetEvent('gem_police:cmdTestCrime', function(stars)
    local p = GetEntityCoords(PlayerPedId())
    TriggerServerEvent('gem_police:reportCrime', {
        type     = 'TEST_ROBBERY',
        stars    = tonumber(stars) or 2,
        coords   = { x = p.x, y = p.y, z = p.z },
        location = 'Test Location',
        evidence = { clothing = true, weapon = true, cctv_local = true, face = not isPlayerMasked() },
    })
end)

-- Fallback client commands only if ewe-core is not running
CreateThread(function()
    Wait(800)
    if GetResourceState('ewe-core') ~= 'started' then
        RegisterCommand('clearwanted', function()
            TriggerServerEvent('gem_police:requestClearWanted')
            clearAllWanted(true)
        end, false)
        RegisterCommand('testcrime', function(_, args)
            TriggerEvent('gem_police:cmdTestCrime', tonumber(args and args[1]) or 2)
        end, false)
        RegisterCommand('mask', function()
            CreateThread(togglePlayerMask)
        end, false)
    end
end)

-- Clear wanted level on EWE death / revive / character respawn events
AddEventHandler('ewe:player:killing', function()
    if wanted.stars > 0 or wanted.state ~= 'none' then
        clearAllWanted(false)
    end
end)

AddEventHandler('ewe:player:healed', function(wasDead)
    if wasDead and (wanted.stars > 0 or wanted.state ~= 'none') then
        clearAllWanted(false)
    end
end)

AddEventHandler('ewe:player:ready', function()
    if wanted.stars > 0 or wanted.state ~= 'none' then
        clearAllWanted(false)
    end
end)

CreateThread(function()
    Wait(500)
    TriggerServerEvent('gem_police:requestModeSync')
end)

AddEventHandler('onResourceStop', function(res)
    if res ~= GetCurrentResourceName() then return end
    removeHotZoneBlip()
    for _, b in ipairs(dispatchBlips) do
        if DoesBlipExist(b) then RemoveBlip(b) end
    end
end)
