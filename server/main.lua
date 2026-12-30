-- =============================================================================
-- gem_police :: Server Authority & Hybrid NPC-to-Player Police Dispatcher
-- =============================================================================
-- Counts online players with an EWE police job (`Config.PoliceJobs`).
--   • < Config.MinPlayerCops  -> copMode = 'npc'     (AI cruisers respond)
--   • >= Config.MinPlayerCops -> copMode = 'players' (NPCs stand down; players dispatched)
--
-- Automatically listens to `gem_vehicles:policeAlert` so carjackings, alarms,
-- and Tier 3 150 kph GPS trackers flow straight into this police system!
-- =============================================================================

local devCopOverride = {} -- [src] = true (set via /testcop for solo testing)
local copMode        = 'npc'
local onlineCopCount = 0

-- Server-authoritative shared pursuit pool (one networked fleet per crew!)
local nextPursuitId  = 1
local pursuits       = {} -- [id] = { id, controller, members = { [src]=true }, stars, state, lastCoords, units = {}, copKills = 0 }
local playerPursuit  = {} -- [src] = pursuitId

local function getMemberList(p)
    local out = {}
    if not p then return out end
    for sid in pairs(p.members) do
        if GetPlayerPing(sid) > 0 then
            out[#out + 1] = sid
        end
    end
    return out
end

local function broadcastPursuit(p, eventName, ...)
    if not p then return end
    for sid in pairs(p.members) do
        if GetPlayerPing(sid) > 0 then
            TriggerClientEvent(eventName, sid, ...)
        end
    end
end

local function findNearbyPursuit(coords, radius)
    if not coords then return nil end
    local target = vector3(coords.x or 0.0, coords.y or 0.0, coords.z or 0.0)
    for _, p in pairs(pursuits) do
        if p.lastCoords then
            local pc = vector3(p.lastCoords.x or 0.0, p.lastCoords.y or 0.0, p.lastCoords.z or 0.0)
            if #(pc - target) <= radius then
                return p
            end
        end
    end
    return nil
end

local function syncCrewState(p)
    if not p then return end
    broadcastPursuit(p, 'gem_police:syncPursuitState', p.id, p.stars, p.state, p.lastCoords, getMemberList(p))
end

local function endPursuit(p, releaseOnly)
    if not p or not pursuits[p.id] then return end
    local id = p.id
    local ctrl = p.controller
    local members = p.members
    pursuits[id] = nil
    for sid in pairs(members) do
        if playerPursuit[sid] == id then
            playerPursuit[sid] = nil
        end
        if GetPlayerPing(sid) > 0 then
            TriggerClientEvent('gem_police:pursuitEnded', sid, id, releaseOnly == true)
        end
    end
    if ctrl and not members[ctrl] and GetPlayerPing(ctrl) > 0 then
        TriggerClientEvent('gem_police:pursuitEnded', ctrl, id, releaseOnly == true)
    end
end

local function migrateOrEndPursuit(p, leavingSrc)
    if not p then return end
    p.members[leavingSrc] = nil
    if playerPursuit[leavingSrc] == p.id then
        playerPursuit[leavingSrc] = nil
    end

    local remaining = getMemberList(p)
    if #remaining == 0 then
        endPursuit(p, true)
        return
    end

    if p.controller == leavingSrc then
        p.controller = remaining[1]
        TriggerClientEvent(
            'gem_police:setPursuitController',
            p.controller,
            p.id, p.stars, p.state, p.lastCoords, p.units, remaining
        )
    end
    syncCrewState(p)
end

local function isPlayerCop(src)
    if devCopOverride[src] then return true end
    if GetResourceState('ewe-core') == 'started' then
        local ok, char = pcall(function()
            return exports['ewe-core']:GetCharacter(src)
        end)
        if ok and type(char) == 'table' and type(char.job) == 'table' then
            local jName = char.job.name or char.job.Name
            if jName and Config.PoliceJobs[tostring(jName):lower()] then
                return true
            end
        end
    end
    return false
end

local function recomputeCopMode(forceBroadcast)
    local count = 0
    for _, sid in ipairs(GetPlayers()) do
        local src = tonumber(sid)
        if src and isPlayerCop(src) then
            count = count + 1
        end
    end

    local nextMode = (count >= Config.MinPlayerCops) and 'players' or 'npc'
    local changed = (nextMode ~= copMode) or (count ~= onlineCopCount)
    onlineCopCount = count
    copMode = nextMode

    if changed or forceBroadcast then
        if nextMode == 'players' then
            for _, p in pairs(pursuits) do
                endPursuit(p, true)
            end
        end
        TriggerClientEvent('gem_police:modeChanged', -1, copMode, onlineCopCount)
        print(('^4[gem_police]^7 Mode: ^3%s^7 | Online Player Cops: ^2%d/%d^7'):format(
            copMode:upper(), onlineCopCount, Config.MinPlayerCops
        ))
    end
end

local function isPlayerDeadServer(src)
    if GetResourceState('ewe-core') == 'started' then
        local ok, dead = pcall(function()
            return exports['ewe-core']:IsPlayerDead(src)
        end)
        if ok and dead ~= nil then
            return dead == true
        end
    end
    local ped = GetPlayerPed(src)
    return ped and ped ~= 0 and GetEntityHealth(ped) <= 0
end

-- Server-side EWE death watcher: clears wanted level & removes dead suspects from active pursuits
CreateThread(function()
    while true do
        if not next(playerPursuit) then
            Wait(2000)
        else
            local deadList = {}
            for src in pairs(playerPursuit) do
                if GetPlayerPing(src) > 0 and isPlayerDeadServer(src) then
                    deadList[#deadList + 1] = src
                end
            end
            for i = 1, #deadList do
                ClearWanted(deadList[i])
            end
            Wait(1500)
        end
    end
end)

CreateThread(function()
    Wait(500)
    recomputeCopMode(true)
    while true do
        Wait(5000)
        recomputeCopMode(false)
    end
end)

AddEventHandler('ewe:player:ready', function()
    SetTimeout(400, function() recomputeCopMode(false) end)
end)

AddEventHandler('playerDropped', function()
    local src = source
    devCopOverride[src] = nil
    local pid = playerPursuit[src]
    if pid and pursuits[pid] then
        migrateOrEndPursuit(pursuits[pid], src)
    end
    SetTimeout(100, function() recomputeCopMode(false) end)
end)

-- =============================================================================
-- REPORT CRIME (SERVER EXPORT + NETWORK EVENT + gem_vehicles BRIDGE)
-- =============================================================================
local function ReportCrime(src, data)
    if type(data) ~= 'table' then return false end
    recomputeCopMode(false)

    local payload = {
        source       = src,
        type         = tostring(data.type or 'CRIME'):upper(),
        stars        = math.max(1, math.min(5, math.floor(tonumber(data.stars) or 1))),
        coords       = data.coords or { x = 0.0, y = 0.0, z = 0.0 },
        location     = tostring(data.location or 'Unknown Location'),
        evidence     = type(data.evidence) == 'table' and data.evidence or {},
        vehicleDesc  = data.vehicleDesc,
        clothingDesc = data.clothingDesc,
        suspectKnown = data.suspectKnown == true,
        silent       = data.silent == true,
        copMode      = copMode,
    }

    -- Update offender's GTA 6 stars / evidence HUD
    if src and src > 0 then
        TriggerClientEvent('gem_police:crimeReported', src, payload)
    end

    -- Fire local server event for future MDT / CAD resources
    TriggerEvent('gem_police:dispatch', payload)

    if copMode == 'players' then
        -- Real players handle the call; NPCs stay off!
        for _, sid in ipairs(GetPlayers()) do
            local copSrc = tonumber(sid)
            if copSrc and isPlayerCop(copSrc) then
                TriggerClientEvent('gem_police:playerDispatch', copSrc, payload)
            end
        end
        print(('^4[gem_police]^7 Dispatched to %d player officer(s): %s @ %s'):format(
            onlineCopCount, payload.type, payload.location
        ))
    else
        -- Below MinPlayerCops -> join/create ONE shared server-tracked pursuit per crew
        if src and src > 0 then
            local p = (playerPursuit[src] and pursuits[playerPursuit[src]]) or findNearbyPursuit(payload.coords, 45.0)
            if p then
                p.members[src] = true
                playerPursuit[src] = p.id
                p.stars = math.max(p.stars, payload.stars)
                p.lastCoords = payload.coords
                if p.stars > (Config.NonLethalMaxStars or 2) then
                    p.lethalAuthorized = true
                end
                syncCrewState(p)
            else
                local id = nextPursuitId
                nextPursuitId = nextPursuitId + 1
                p = {
                    id               = id,
                    controller       = src,
                    members          = { [src] = true },
                    stars            = payload.stars,
                    state            = 'responding',
                    lastCoords       = payload.coords,
                    units            = {},
                    copKills         = 0,
                    lethalAuthorized = (payload.stars > (Config.NonLethalMaxStars or 2)),
                }
                pursuits[id] = p
                playerPursuit[src] = id
            end

            local members = getMemberList(p)
            TriggerClientEvent('gem_police:joinPursuit', src, p.id, p.controller == src, p.stars, p.state, p.lastCoords, p.units, members)
            if p.lethalAuthorized then
                TriggerClientEvent('gem_police:setLethalAuthorized', src, p.id, true)
            end

            if p.controller and GetPlayerPing(p.controller) > 0 then
                TriggerClientEvent('gem_police:dispatchNpcUnits', p.controller, {
                    pursuitId = p.id,
                    stars     = p.stars,
                    coords    = p.lastCoords,
                    members   = members,
                })
            end
        end
        print(('^4[gem_police]^7 NPC units responding (%d/%d player cops): %s @ %s'):format(
            onlineCopCount, Config.MinPlayerCops, payload.type, payload.location
        ))
    end

    return true
end

local function ClearWanted(src)
    if src and src > 0 then
        local pid = playerPursuit[src]
        if pid and pursuits[pid] then
            migrateOrEndPursuit(pursuits[pid], src)
        end
        TriggerClientEvent('gem_police:clearWanted', src)
    end
end

exports('ReportCrime',       ReportCrime)
exports('GetCopMode',        function() return copMode end)
exports('GetOnlineCopCount', function() return onlineCopCount end)
exports('IsPlayerCop',       isPlayerCop)
exports('ClearWanted',       ClearWanted)

RegisterNetEvent('gem_police:requestModeSync', function()
    local src = source
    TriggerClientEvent('gem_police:modeChanged', src, copMode, onlineCopCount)
    TriggerClientEvent('gem_police:copDutyState', src, isPlayerCop(src))
end)

RegisterNetEvent('gem_police:reportCrime', function(data)
    ReportCrime(source, data)
end)

RegisterNetEvent('gem_police:requestClearWanted', function()
    ClearWanted(source)
end)

-- Hook fired when a suspect completes the BUSTED arrest sequence and arrives at a station for processing
RegisterNetEvent('gem_police:playerBusted', function(stationName, stars)
    local src = source
    ClearWanted(src)
    local info = {
        source  = src,
        station = tostring(stationName or 'Mission Row PD'),
        stars   = math.max(1, math.min(5, math.floor(tonumber(stars) or 1))),
        time    = os.time(),
    }
    TriggerEvent('gem_police:suspectBusted', info)
    print(('^4[gem_police]^7 Suspect %s busted (%d★) -> booked at %s for processing'):format(
        GetPlayerName(src) or tostring(src), info.stars, info.station
    ))
end)

RegisterNetEvent('gem_police:registerUnit', function(pursuitId, unitInfo)
    local src = source
    local p = pursuits[pursuitId]
    if not p or p.controller ~= src or type(unitInfo) ~= 'table' or not unitInfo.vehNet then return end
    for i = 1, #p.units do
        if p.units[i].vehNet == unitInfo.vehNet then return end
    end
    p.units[#p.units + 1] = {
        kind    = unitInfo.kind or 'ground',
        vehNet  = unitInfo.vehNet,
        copNets = type(unitInfo.copNets) == 'table' and unitInfo.copNets or {},
    }
    broadcastPursuit(p, 'gem_police:syncPursuitUnits', p.id, p.units)
end)

RegisterNetEvent('gem_police:unregisterUnit', function(pursuitId, vehNet)
    local src = source
    local p = pursuits[pursuitId]
    if not p or p.controller ~= src or not vehNet then return end
    for i = #p.units, 1, -1 do
        if p.units[i].vehNet == vehNet then
            table.remove(p.units, i)
        end
    end
    broadcastPursuit(p, 'gem_police:syncPursuitUnits', p.id, p.units)
end)

RegisterNetEvent('gem_police:updatePursuitState', function(pursuitId, nextState, coords)
    local src = source
    local p = pursuits[pursuitId]
    if not p or p.controller ~= src or type(nextState) ~= 'string' then return end
    if nextState == 'none' then
        endPursuit(p, true)
        return
    end
    p.state = nextState
    if type(coords) == 'table' and coords.x and coords.y and coords.z then
        p.lastCoords = coords
    end
    local members = getMemberList(p)
    for sid in pairs(p.members) do
        if sid ~= src and GetPlayerPing(sid) > 0 then
            TriggerClientEvent('gem_police:syncPursuitState', sid, p.id, p.stars, p.state, p.lastCoords, members)
        end
    end
end)

RegisterNetEvent('gem_police:syncStarEscalation', function(pursuitId, newStars)
    local src = source
    local p = (pursuitId and pursuits[pursuitId]) or (playerPursuit[src] and pursuits[playerPursuit[src]])
    if not p or not p.members[src] then return end
    local s = math.max(1, math.min(5, math.floor(tonumber(newStars) or 1)))
    if s > p.stars then
        p.stars = s
        if p.stars > (Config.NonLethalMaxStars or 2) and not p.lethalAuthorized then
            p.lethalAuthorized = true
            broadcastPursuit(p, 'gem_police:setLethalAuthorized', p.id, true)
        end
        syncCrewState(p)
    end
end)

RegisterNetEvent('gem_police:authorizeLethal', function(pursuitId)
    local src = source
    local p = (pursuitId and pursuits[pursuitId]) or (playerPursuit[src] and pursuits[playerPursuit[src]])
    if not p or not p.members[src] then return end
    if not p.lethalAuthorized then
        p.lethalAuthorized = true
        broadcastPursuit(p, 'gem_police:setLethalAuthorized', p.id, true)
    end
end)

RegisterNetEvent('gem_police:copKilled', function(pursuitId)
    local src = source
    local p = pursuits[pursuitId]
    if not p or p.controller ~= src then return end
    p.copKills = (p.copKills or 0) + 1
    local escalated = p.stars
    if p.copKills >= 6 then
        escalated = 5
    elseif p.copKills >= 4 then
        escalated = math.max(escalated, 4)
    elseif p.copKills >= 2 then
        escalated = math.max(escalated, 3)
    elseif p.copKills >= 1 then
        escalated = math.max(escalated, 2)
    end
    p.stars = escalated
    syncCrewState(p)
end)

RegisterNetEvent('gem_police:syncVehicleCrew', function(passengerServerIds)
    local src = source
    local pid = playerPursuit[src]
    local p = pid and pursuits[pid]
    if not p or type(passengerServerIds) ~= 'table' then return end

    local srcPed = GetPlayerPed(src)
    local srcPos = (srcPed and srcPed ~= 0) and GetEntityCoords(srcPed) or nil
    local added = {}

    for i = 1, #passengerServerIds do
        local sid = tonumber(passengerServerIds[i])
        if sid and sid ~= src and not p.members[sid] and GetPlayerPing(sid) > 0 then
            local okDist = true
            if srcPos then
                local oPed = GetPlayerPed(sid)
                if oPed and oPed ~= 0 then
                    okDist = (#(GetEntityCoords(oPed) - srcPos) <= 25.0)
                end
            end
            if okDist then
                p.members[sid] = true
                playerPursuit[sid] = p.id
                added[#added + 1] = sid
            end
        end
    end

    if #added > 0 then
        local members = getMemberList(p)
        for i = 1, #added do
            local sid = added[i]
            TriggerClientEvent('gem_police:crimeReported', sid, {
                source   = src,
                type     = 'CREW_PURSUIT',
                stars    = p.stars,
                coords   = p.lastCoords,
                location = 'In Pursuit',
                evidence = { vehicle = true, crew = true },
                copMode  = copMode,
            })
            TriggerClientEvent('gem_police:joinPursuit', sid, p.id, false, p.stars, p.state, p.lastCoords, p.units, members)
        end
        syncCrewState(p)
    end
end)

-- Automatic bridge from gem_vehicles (carjacking, smashed windows, alarms, 150 kph tracker)
AddEventHandler('gem_vehicles:policeAlert', function(alert)
    if type(alert) ~= 'table' or not alert.source then return end
    local aType = tostring(alert.type or 'VEHICLE_THEFT'):upper()
    local stars = 1
    local ev = {
        vehicle  = true,
        clothing = true,
        face     = false,
    }
    if aType == 'CARJACKING' then
        stars = 1
        ev.face = true
    elseif aType == 'TIER3_ALARM_BREAK_IN' or aType == 'TIER3_GPS_TRACKER' then
        stars = 2
        ev.face = (aType == 'TIER3_ALARM_BREAK_IN')
    elseif aType == 'ALARM_BREAK_IN' then
        stars = 1
    elseif aType == 'WINDOW_SMASH_BREAK_IN' then
        stars = 1
    end

    local vehDesc = ('%s %s (%s)'):format(
        tostring(alert.make or ''),
        tostring(alert.model or 'Vehicle'),
        tostring(alert.plate or 'UNKNOWN')
    )
    ReportCrime(alert.source, {
        type         = aType,
        stars        = stars,
        coords       = alert.coords,
        location     = alert.location,
        evidence     = ev,
        vehicleDesc  = vehDesc,
        clothingDesc = alert.clothing,
        suspectKnown = ev.face,
    })
end)

-- =============================================================================
-- EWE-CORE COMMAND REGISTRATION (/testcop, /clearwanted, /testcrime, /mask)
-- =============================================================================
local function registerEweCommand(name, help, params, handler)
    local registered = false
    if GetResourceState('ewe-core') == 'started' then
        local ok, res = pcall(function()
            return exports['ewe-core']:RegisterCommand(name, {
                permission = nil,
                help       = help,
                params     = params or {},
            }, handler)
        end)
        registered = (ok and res == true)
    end
    if not registered then
        RegisterCommand(name, handler, false)
    end
end

CreateThread(function()
    Wait(300)
    registerEweCommand('testcop', 'Toggle solo police duty to test NPC <-> Player transition', {}, function(src)
        if not src or src == 0 then return end
        devCopOverride[src] = not devCopOverride[src] or nil
        local on = devCopOverride[src] == true
        TriggerClientEvent('gem_police:copDutyState', src, on)
        recomputeCopMode(false)
    end)

    registerEweCommand('clearwanted', 'Clear your wanted level and heat zone', {}, function(src)
        if not src or src == 0 then return end
        ClearWanted(src)
    end)

    registerEweCommand('testcrime', 'Trigger a test crime report (optional stars 1-5)', { { name = 'stars', help = 'Wanted stars (1-5)' } }, function(src, args)
        if not src or src == 0 then return end
        TriggerClientEvent('gem_police:cmdTestCrime', src, tonumber(args and args[1]) or 2)
    end)

    registerEweCommand('mask', 'Put on or remove your mask', {}, function(src)
        if not src or src == 0 then return end
        TriggerClientEvent('gem_police:toggleMask', src)
    end)
end)
