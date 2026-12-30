-- =============================================================================
-- gem_police :: Networked Classic GTA Cop Car Chase Engine (Option A)
-- =============================================================================
-- • 0.00 ms idle / non-controller players | ~0.01–0.03 ms active chase
-- • Fully networked (`isNetwork = true`) cruisers, SWAT, & Police Maverick
-- • One server-owned fleet shared across the entire crew (no duplicate spawns)
-- • Seamless Car <-> On-Foot transitions, PIT maneuvers, drive-bys, searchlight
-- • Preserves all 6 GTA 6 wanted states, 7 evidence badges, & player-cop handoff
-- • Never deletes killed cops' cruisers (released naturally to the world)
-- =============================================================================

local units       = {} -- Controller-managed units: { kind, veh, vehNet, blip, cops, copNets, mode, targetPed, reenterSent }
local remoteUnits = {} -- Server-synced unit descriptors for non-controller crew blips
local crewBlips   = {} -- [vehNet] = blip
local lastWaveAt  = 0

local _, copGroupHash = AddRelationshipGroup('GEM_POLICE_COP')
SetRelationshipBetweenGroups(0, copGroupHash, copGroupHash)
SetRelationshipBetweenGroups(3, copGroupHash, `PLAYER`)

-- =============================================================================
-- HELPERS
-- =============================================================================
local function loadModel(mdl)
    RequestModel(mdl)
    local cap = GetGameTimer() + 4500
    while not HasModelLoaded(mdl) and GetGameTimer() < cap do
        Wait(10)
    end
    return HasModelLoaded(mdl)
end

local function isVehicleOccupiedByPlayer(veh)
    if not veh or veh == 0 or not DoesEntityExist(veh) then return false end
    local maxSeats = GetVehicleMaxNumberOfPassengers(veh)
    for seat = -1, maxSeats - 1 do
        local p = GetPedInVehicleSeat(veh, seat)
        if p ~= 0 and DoesEntityExist(p) and IsPedAPlayer(p) then
            return true
        end
    end
    return false
end

local function createUnitBlip(veh, kind)
    if not Config.ShowCopBlips then return nil end
    if not veh or veh == 0 or not DoesEntityExist(veh) then return nil end
    local blip = AddBlipForEntity(veh)
    SetBlipSprite(blip, kind == 'heli' and 43 or 56)
    SetBlipColour(blip, 38)
    SetBlipScale(blip, kind == 'heli' and 0.80 or 0.72)
    SetBlipFlashes(blip, true)
    return blip
end

local function clearCrewBlips()
    for vehNet, blip in pairs(crewBlips) do
        if blip and DoesBlipExist(blip) then
            RemoveBlip(blip)
        end
        crewBlips[vehNet] = nil
    end
end

local function refreshCrewBlips()
    if not Config.ShowCopBlips then
        clearCrewBlips()
        return
    end
    local pursuit = GemPoliceClient.GetPursuit()
    if pursuit.isController or not pursuit.id then
        clearCrewBlips()
        return
    end

    local seen = {}
    for i = 1, #remoteUnits do
        local info = remoteUnits[i]
        local vn = info.vehNet
        if vn then
            seen[vn] = true
            local existing = crewBlips[vn]
            if existing and not DoesBlipExist(existing) then
                crewBlips[vn] = nil
                existing = nil
            end
            if not existing and NetworkDoesEntityExistWithNetworkId(vn) then
                local veh = NetToVeh(vn)
                if veh ~= 0 and DoesEntityExist(veh) then
                    crewBlips[vn] = createUnitBlip(veh, info.kind)
                end
            end
        end
    end

    for vn, blip in pairs(crewBlips) do
        if not seen[vn] then
            if blip and DoesBlipExist(blip) then RemoveBlip(blip) end
            crewBlips[vn] = nil
        end
    end
end

local function releaseUnitToWorld(u)
    if u.blip and DoesBlipExist(u.blip) then
        RemoveBlip(u.blip)
        u.blip = nil
    end
    for _, p in ipairs(u.cops or {}) do
        if DoesEntityExist(p) then
            SetEntityAsNoLongerNeeded(p)
        end
    end
    if u.veh and DoesEntityExist(u.veh) then
        SetEntityAsNoLongerNeeded(u.veh)
    end
end

local function deleteUnit(u, forceDelete)
    if u.blip and DoesBlipExist(u.blip) then
        RemoveBlip(u.blip)
        u.blip = nil
    end
    for _, p in ipairs(u.cops or {}) do
        if DoesEntityExist(p) then
            if forceDelete then
                DeleteEntity(p)
            else
                SetEntityAsNoLongerNeeded(p)
            end
        end
    end
    if u.veh and DoesEntityExist(u.veh) then
        local playerInside = isVehicleOccupiedByPlayer(u.veh)
        local dist = #(GetEntityCoords(u.veh) - GetEntityCoords(PlayerPedId()))
        if playerInside or (not forceDelete and dist <= 45.0) then
            SetEntityAsNoLongerNeeded(u.veh)
        else
            DeleteEntity(u.veh)
        end
    end
end

local function unregisterUnit(u)
    local pursuit = GemPoliceClient.GetPursuit()
    if pursuit.id and pursuit.isController and u.vehNet then
        TriggerServerEvent('gem_police:unregisterUnit', pursuit.id, u.vehNet)
    end
end

local function despawnAllNpcUnits(forceDelete)
    clearCrewBlips()
    remoteUnits = {}
    for i = #units, 1, -1 do
        deleteUnit(units[i], forceDelete == true)
        units[i] = nil
    end
end

local function countActiveUnits()
    local ground, hasHeli = 0, false
    for i = 1, #units do
        if units[i].kind == 'heli' then
            hasHeli = true
        else
            ground = ground + 1
        end
    end
    return ground, hasHeli
end

local function getAliveMemberPeds()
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

local function getClosestMember(origin, memberPeds)
    local bestPed, bestDist = memberPeds[1], 99999.0
    for i = 1, #memberPeds do
        local p = memberPeds[i]
        local d = #(GetEntityCoords(p) - origin)
        if d < bestDist then
            bestPed, bestDist = p, d
        end
    end
    return bestPed, bestDist
end

local function configureCopPed(cop, stars, isHeliCrew)
    local isLethal = (stars or 1) > (Config.NonLethalMaxStars or 2)
    SetEntityAsMissionEntity(cop, true, true)
    SetPedRelationshipGroupHash(cop, copGroupHash)
    SetPedAsCop(cop, true)
    SetBlockingOfNonTemporaryEvents(cop, true)
    SetPedFleeAttributes(cop, 0, false)
    SetPedCombatAttributes(cop, 46, true)      -- Always fight/pursue
    SetPedCombatAttributes(cop, 5, true)       -- Fight armed peds
    SetPedCombatAttributes(cop, 2, isLethal)   -- Drive-bys only when lethal authorized
    SetPedCombatAttributes(cop, 1, true)       -- Can use vehicles
    SetPedCombatAbility(cop, isLethal and 2 or 1)
    SetPedCombatRange(cop, isLethal and 1 or 0)
    SetPedAccuracy(cop, isLethal and (Config.CopLethalAccuracy or 35) or (Config.CopNonLethalAccuracy or 22))
    SetPedShootRate(cop, isLethal and (Config.CopLethalShootRate or 155) or (Config.CopNonLethalShootRate or 85))
    SetPedFiringPattern(cop, isLethal and `FIRING_PATTERN_BURST_FIRE` or `FIRING_PATTERN_SINGLE_SHOT`)
    SetPedCanSwitchWeapon(cop, true)
    if not isLethal and not isHeliCrew then
        RemoveAllPedWeapons(cop, true)
        GiveWeaponToPed(cop, Config.NonLethalBackupWeapon or `WEAPON_NIGHTSTICK`, 1, false, false)
        GiveWeaponToPed(cop, Config.NonLethalWeapon or `WEAPON_STUNGUN`, 100, false, true)
        SetCurrentPedWeapon(cop, Config.NonLethalWeapon or `WEAPON_STUNGUN`, true)
    end
    if not isHeliCrew then
        SetDriverAbility(cop, 1.0)
        SetDriverAggressiveness(cop, 0.85)
        SetDriveTaskMaxCruiseSpeed(cop, 60.0)
    end
end

-- =============================================================================
-- SHARED PURSUIT HOOKS (EXPOSED TO client/main.lua)
-- =============================================================================
GemPoliceClient.DespawnAllNpcUnits = despawnAllNpcUnits

GemPoliceClient.OnPursuitUnitsSync = function(unitsList)
    remoteUnits = type(unitsList) == 'table' and unitsList or {}
    refreshCrewBlips()
end

GemPoliceClient.OnPursuitEnded = function(releaseOnly)
    if releaseOnly then
        clearCrewBlips()
        remoteUnits = {}
        for i = #units, 1, -1 do
            releaseUnitToWorld(units[i])
            units[i] = nil
        end
    else
        despawnAllNpcUnits(false)
    end
end

GemPoliceClient.AdoptPursuitUnits = function(unitsList)
    clearCrewBlips()
    remoteUnits = {}
    units = {}
    if type(unitsList) ~= 'table' then return end

    local stars = GemPoliceClient.GetWanted().stars
    for i = 1, #unitsList do
        local info = unitsList[i]
        if info.vehNet and NetworkDoesEntityExistWithNetworkId(info.vehNet) then
            local veh = NetToVeh(info.vehNet)
            if veh ~= 0 and DoesEntityExist(veh) then
                NetworkRequestControlOfEntity(veh)
                local cops = {}
                local copNets = info.copNets or {}
                for j = 1, #copNets do
                    local cn = copNets[j]
                    if cn and NetworkDoesEntityExistWithNetworkId(cn) then
                        local p = NetToPed(cn)
                        if p ~= 0 and DoesEntityExist(p) then
                            NetworkRequestControlOfEntity(p)
                            configureCopPed(p, stars, info.kind == 'heli')
                            cops[#cops + 1] = p
                        end
                    end
                end
                if #cops > 0 then
                    units[#units + 1] = {
                        kind        = info.kind or 'ground',
                        veh         = veh,
                        vehNet      = info.vehNet,
                        blip        = createUnitBlip(veh, info.kind),
                        cops        = cops,
                        copNets     = copNets,
                        mode        = 'none',
                        targetPed   = 0,
                        reenterSent = false,
                    }
                end
            end
        end
    end
end

RegisterNetEvent('gem_police:syncPursuitUnits', function(pId, unitsList)
    local pursuit = GemPoliceClient.GetPursuit()
    if not pursuit.id or pursuit.id ~= pId then return end
    GemPoliceClient.OnPursuitUnitsSync(unitsList)
end)

AddEventHandler('gem_police:localCleared', function()
    despawnAllNpcUnits(false)
end)

-- =============================================================================
-- NEAREST POLICE STATION SPAWNING (ZERO POP-IN) & HELICOPTER SPAWNER
-- =============================================================================
local function findNearestStation(targetPos)
    local stations = Config.PoliceStations
    if not stations or #stations == 0 then return nil, 9999.0 end
    local best, bestDist = nil, 99999.0
    for i = 1, #stations do
        local st = stations[i]
        local d = #(st.center - targetPos)
        if d < bestDist then
            best, bestDist = st, d
        end
    end
    return best, bestDist
end

local function pickStationSpawnPoint(targetPos, slotIdx)
    local station, stationDist = findNearestStation(targetPos)
    local spawnPos, spawnHdg, rollingEntry = nil, 0.0, false

    if station and stationDist <= 310.0 and station.spawns and #station.spawns > 0 then
        -- Station is inside streaming/collision range: roll right out of the real station bay!
        local bay = station.spawns[((slotIdx - 1) % #station.spawns) + 1]
        spawnPos = vector3(bay.x, bay.y, bay.z)
        spawnHdg = bay.w
        RequestCollisionAtCoord(spawnPos.x, spawnPos.y, spawnPos.z)
    elseif station then
        -- Station is farther out: approach down the road corridor FROM that police station, out of camera view!
        local delta = vector3(station.center.x - targetPos.x, station.center.y - targetPos.y, 0.0)
        local dLen = #delta
        local dirToStation = (dLen > 0.1) and (delta / dLen) or vector3(1.0, 0.0, 0.0)
        local side = vector3(-dirToStation.y, dirToStation.x, 0.0) * (((slotIdx % 3) - 1) * 18.0)

        local distAlong = 225.0 + ((slotIdx - 1) % 3) * 18.0
        local chosenPos, chosenHdg = nil, 0.0
        for attempt = 0, 2 do
            local probeDist = distAlong + attempt * 35.0
            local probeX = targetPos.x + dirToStation.x * probeDist + side.x
            local probeY = targetPos.y + dirToStation.y * probeDist + side.y
            local found, nodePos, nodeHdg = GetClosestVehicleNodeWithHeading(probeX, probeY, targetPos.z, 1, 3.0, 0)
            local cand = found and nodePos or vector3(probeX, probeY, targetPos.z)
            if not IsSphereVisible(cand.x, cand.y, cand.z + 1.0, 4.0) then
                chosenPos = cand
                chosenHdg = found and nodeHdg or GetHeadingFromVector_2d(-dirToStation.x, -dirToStation.y)
                break
            end
            chosenPos = cand
            chosenHdg = found and nodeHdg or GetHeadingFromVector_2d(-dirToStation.x, -dirToStation.y)
        end

        spawnPos = chosenPos
        spawnHdg = GetHeadingFromVector_2d(targetPos.x - spawnPos.x, targetPos.y - spawnPos.y)
        rollingEntry = true
    else
        local angle = math.random() * math.pi * 2.0
        local dist = 215.0 + math.random() * 45.0
        local probeX = targetPos.x + math.cos(angle) * dist
        local probeY = targetPos.y + math.sin(angle) * dist
        local found, nodePos, nodeHdg = GetClosestVehicleNodeWithHeading(probeX, probeY, targetPos.z, 1, 3.0, 0)
        spawnPos = found and nodePos or vector3(probeX, probeY, targetPos.z)
        spawnHdg = found and nodeHdg or GetHeadingFromVector_2d(targetPos.x - spawnPos.x, targetPos.y - spawnPos.y)
        rollingEntry = true
    end

    return spawnPos, spawnHdg, rollingEntry, stationDist
end

local function pickVehicleForStars(stars)
    local tiers = Config.NpcVehiclesByTier
    if tiers then
        local pool = tiers.patrol
        if stars >= 4 then
            pool = tiers.heavy
        elseif stars >= 2 then
            pool = tiers.interceptor
        end
        if pool and #pool > 0 then
            return pool[math.random(1, #pool)]
        end
    end
    return Config.NpcCopVehicles[math.random(1, #Config.NpcCopVehicles)]
end

local function spawnGroundUnit(targetPed, stars, slotIdx)
    local pursuit = GemPoliceClient.GetPursuit()
    if not pursuit.id or not pursuit.isController then return false end
    if not targetPed or targetPed == 0 or not DoesEntityExist(targetPed) then return false end

    local groundCount = countActiveUnits()
    local maxGround = math.min(5, Config.NpcMaxUnitsByStars[stars] or 2)
    if groundCount >= maxGround then return false end

    local pPos = GetEntityCoords(targetPed)
    local inVeh = IsPedInAnyVehicle(targetPed, false)
    local targetVeh = inVeh and GetVehiclePedIsIn(targetPed, false) or 0
    local vel = (targetVeh ~= 0) and GetEntityVelocity(targetVeh) or vector3(0.0, 0.0, 0.0)
    local speed = #vel

    local nodePos, nodeHdg, rollingEntry = pickStationSpawnPoint(pPos, slotIdx or (groundCount + 1))

    local vehModel = pickVehicleForStars(stars)
    local pedModel = (stars >= 4 and Config.NpcSwatModel) or Config.NpcCopModels[math.random(1, #Config.NpcCopModels)]
    if not loadModel(vehModel) or not loadModel(pedModel) then return false end

    local veh = CreateVehicle(vehModel, nodePos.x, nodePos.y, nodePos.z + 0.5, nodeHdg, true, true)
    if not veh or veh == 0 or not DoesEntityExist(veh) then
        SetModelAsNoLongerNeeded(vehModel)
        SetModelAsNoLongerNeeded(pedModel)
        return false
    end

    local vehNet = VehToNet(veh)
    SetNetworkIdCanMigrate(vehNet, true)
    SetEntityAsMissionEntity(veh, true, true)
    SetVehicleOnGroundProperly(veh)
    SetVehicleSiren(veh, true)
    SetVehicleEngineOn(veh, true, true, false)

    if stars >= 2 then
        SetVehicleModKit(veh, 0)
        ToggleVehicleMod(veh, 18, true) -- Turbo
        SetVehicleMod(veh, 11, 2, false) -- Engine tune
    end

    if rollingEntry then
        local rollSpeed = (inVeh and speed > 12.0) and math.min(speed * 0.85, 28.0) or 18.0
        SetVehicleForwardSpeed(veh, rollSpeed)
    end

    local cops, copNets = {}, {}
    for seat = -1, 0 do
        local cop = CreatePedInsideVehicle(veh, 6, pedModel, seat, true, true)
        if cop and cop ~= 0 and DoesEntityExist(cop) then
            local cn = PedToNet(cop)
            SetNetworkIdCanMigrate(cn, true)
            configureCopPed(cop, stars, false)

            local weapon = `WEAPON_COMBATPISTOL`
            if stars >= 4 then
                weapon = `WEAPON_CARBINERIFLE`
            elseif stars >= 3 and seat == 0 then
                weapon = `WEAPON_PUMPSHOTGUN`
            end
            GiveWeaponToPed(cop, weapon, 240, false, true)
            cops[#cops + 1] = cop
            copNets[#copNets + 1] = cn
        end
    end

    SetModelAsNoLongerNeeded(vehModel)
    SetModelAsNoLongerNeeded(pedModel)

    if #cops == 0 then
        DeleteEntity(veh)
        return false
    end

    local u = {
        kind        = 'ground',
        veh         = veh,
        vehNet      = vehNet,
        blip        = createUnitBlip(veh, 'ground'),
        cops        = cops,
        copNets     = copNets,
        mode        = 'responding',
        targetPed   = targetPed,
        reenterSent = false,
    }
    units[#units + 1] = u

    if inVeh then
        TaskVehicleChase(cops[1], targetPed)
        SetTaskVehicleChaseIdealPursuitDistance(cops[1], stars >= 2 and 6.0 or 14.0)
    else
        TaskVehicleDriveToCoordLongrange(cops[1], veh, pPos.x, pPos.y, pPos.z, 30.0, 786988, 12.0)
    end

    TriggerServerEvent('gem_police:registerUnit', pursuit.id, {
        kind    = 'ground',
        vehNet  = vehNet,
        copNets = copNets,
    })
    return true
end

local function spawnHeliUnit(targetPed, stars)
    local pursuit = GemPoliceClient.GetPursuit()
    if not pursuit.id or not pursuit.isController then return false end
    local _, hasHeli = countActiveUnits()
    if hasHeli or not targetPed or not DoesEntityExist(targetPed) then return false end

    local heliModel = Config.NpcHeliModel or `polmav`
    local pedModel  = Config.NpcSwatModel or `s_m_y_swat_01`
    if not loadModel(heliModel) or not loadModel(pedModel) then return false end

    local pPos = GetEntityCoords(targetPed)
    local angle = math.random() * math.pi * 2.0
    local hx = pPos.x + math.cos(angle) * 145.0
    local hy = pPos.y + math.sin(angle) * 145.0
    local hz = pPos.z + 68.0

    local heli = CreateVehicle(heliModel, hx, hy, hz, 0.0, true, true)
    if not heli or heli == 0 or not DoesEntityExist(heli) then
        SetModelAsNoLongerNeeded(heliModel)
        SetModelAsNoLongerNeeded(pedModel)
        return false
    end

    local vehNet = VehToNet(heli)
    SetNetworkIdCanMigrate(vehNet, true)
    SetEntityAsMissionEntity(heli, true, true)
    SetHeliBladesFullSpeed(heli)
    SetVehicleSearchlight(heli, true, true)
    SetVehicleEngineOn(heli, true, true, false)

    local cops, copNets = {}, {}
    local pilot = CreatePedInsideVehicle(heli, 6, pedModel, -1, true, true)
    if pilot and pilot ~= 0 and DoesEntityExist(pilot) then
        local cn = PedToNet(pilot)
        SetNetworkIdCanMigrate(cn, true)
        configureCopPed(pilot, stars, true)
        cops[#cops + 1] = pilot
        copNets[#copNets + 1] = cn
    end

    local gunner = CreatePedInsideVehicle(heli, 6, pedModel, 1, true, true)
    if gunner and gunner ~= 0 and DoesEntityExist(gunner) then
        local cn = PedToNet(gunner)
        SetNetworkIdCanMigrate(cn, true)
        configureCopPed(gunner, stars, true)
        GiveWeaponToPed(gunner, `WEAPON_CARBINERIFLE`, 350, false, true)
        cops[#cops + 1] = gunner
        copNets[#copNets + 1] = cn
    end

    SetModelAsNoLongerNeeded(heliModel)
    SetModelAsNoLongerNeeded(pedModel)

    if #cops == 0 then
        DeleteEntity(heli)
        return false
    end

    TaskHeliChase(cops[1], targetPed, 0.0, 0.0, 42.0)

    units[#units + 1] = {
        kind        = 'heli',
        veh         = heli,
        vehNet      = vehNet,
        blip        = createUnitBlip(heli, 'heli'),
        cops        = cops,
        copNets     = copNets,
        mode        = 'pursuit',
        targetPed   = targetPed,
        reenterSent = false,
    }

    TriggerServerEvent('gem_police:registerUnit', pursuit.id, {
        kind    = 'heli',
        vehNet  = vehNet,
        copNets = copNets,
    })
    return true
end

-- =============================================================================
-- DISPATCH TRIGGER (CONTROLLER ONLY)
-- =============================================================================
RegisterNetEvent('gem_police:dispatchNpcUnits', function(payload)
    if (Config.NpcCopEngine or 'vanilla') ~= 'custom' then return end
    if GemPoliceClient.GetCopMode() ~= 'npc' then return end
    if not payload or not payload.coords then return end

    local pursuit = GemPoliceClient.GetPursuit()
    if payload.pursuitId then
        pursuit.id = payload.pursuitId
        pursuit.isController = true
        if type(payload.members) == 'table' then pursuit.members = payload.members end
        GemPoliceClient.SetPursuit(pursuit)
    end
    if not pursuit.isController then return end

    local stars = math.max(1, math.min(5, payload.stars or 1))
    local maxGround = math.min(5, Config.NpcMaxUnitsByStars[stars] or 2)
    local groundCount, hasHeli = countActiveUnits()
    local memberPeds = getAliveMemberPeds()
    local primaryTarget = memberPeds[1] or PlayerPedId()

    -- Distance-scaled dispatch delay when nearest station is outside streaming range
    local cPos = vector3(payload.coords.x or 0.0, payload.coords.y or 0.0, payload.coords.z or 0.0)
    local _, stationDist = findNearestStation(cPos)
    local baseDelayMs = 0
    if stationDist > 310.0 then
        baseDelayMs = math.max(2500, math.min(14000, math.floor(((stationDist - 240.0) / 24.0) * 1000)))
    end

    -- Immediate station dispatch wave (staggered exit from bays / road corridor)
    local needed = maxGround - groundCount
    if needed > 0 then
        lastWaveAt = GetGameTimer()
        for i = 1, needed do
            local slotIdx = groundCount + i
            CreateThread(function()
                Wait(baseDelayMs + (i - 1) * 2400)
                local curPursuit = GemPoliceClient.GetPursuit()
                if GemPoliceClient.GetCopMode() == 'npc' and curPursuit.isController and GemPoliceClient.GetWanted().stars > 0 then
                    local members = getAliveMemberPeds()
                    spawnGroundUnit(members[1] or PlayerPedId(), GemPoliceClient.GetWanted().stars, slotIdx)
                end
            end)
        end
    end

    if stars >= (Config.NpcHeliMinStars or 3) and not hasHeli then
        CreateThread(function()
            Wait(2500)
            local curPursuit = GemPoliceClient.GetPursuit()
            if GemPoliceClient.GetCopMode() == 'npc' and curPursuit.isController and GemPoliceClient.GetWanted().stars >= (Config.NpcHeliMinStars or 3) then
                spawnHeliUnit(primaryTarget, GemPoliceClient.GetWanted().stars)
            end
        end)
    end
end)

-- Lightweight blip streamer for non-controller crew members (0.00 ms when idle)
CreateThread(function()
    if (Config.NpcCopEngine or 'vanilla') ~= 'custom' then return end
    while true do
        local pursuit = GemPoliceClient.GetPursuit()
        if pursuit.isController or #remoteUnits == 0 then
            Wait(1200)
        else
            refreshCrewBlips()
            Wait(800)
        end
    end
end)

-- =============================================================================
-- CLASSIC GTA CHASE AI, LOS, REINFORCEMENTS & HEAT TRANSITION LOOP
-- =============================================================================
CreateThread(function()
    if (Config.NpcCopEngine or 'vanilla') ~= 'custom' then return end
    while true do
        local pursuit = GemPoliceClient.GetPursuit()
        local wanted  = GemPoliceClient.GetWanted()

        if GemPoliceClient.GetCopMode() ~= 'npc' then
            if #units > 0 then despawnAllNpcUnits(false) end
            Wait(900)
            goto continue_ai
        end

        if wanted.stars <= 0 or not pursuit.isController then
            Wait(650)
            goto continue_ai
        end

        local now = GetGameTimer()
        local memberPeds = getAliveMemberPeds()
        local anyCopSeesPlayer = false
        local closestSeenPed = nil

        -- Process all active units
        for i = #units, 1, -1 do
            local u = units[i]
            if not u.veh or not DoesEntityExist(u.veh) then
                unregisterUnit(u)
                releaseUnitToWorld(u)
                table.remove(units, i)
            else
                local vPos = GetEntityCoords(u.veh)
                local targetPed, targetDist = getClosestMember(vPos, memberPeds)
                local aliveCops = {}
                local sightDist = (u.kind == 'heli') and (Config.NpcHeliSightDist or 125.0) or (Config.NpcSightDist or 48.0)

                for j = 1, #u.cops do
                    local cop = u.cops[j]
                    if DoesEntityExist(cop) and not IsEntityDead(cop) then
                        aliveCops[#aliveCops + 1] = cop
                        local cPos = GetEntityCoords(cop)
                        for m = 1, #memberPeds do
                            local mp = memberPeds[m]
                            if #(cPos - GetEntityCoords(mp)) <= sightDist and HasEntityClearLosToEntity(cop, mp, 17) then
                                anyCopSeesPlayer = true
                                closestSeenPed = mp
                                break
                            end
                        end
                    end
                end

                if #aliveCops == 0 then
                    -- Never delete killed cops' cruiser — release cleanly to world & escalate!
                    unregisterUnit(u)
                    releaseUnitToWorld(u)
                    if pursuit.id then
                        TriggerServerEvent('gem_police:copKilled', pursuit.id)
                    end
                    table.remove(units, i)
                elseif u.kind == 'ground' and targetDist > (Config.NpcRecycleDist or 265.0) and not isVehicleOccupiedByPlayer(u.veh) then
                    -- Recycle overly distant ground unit so reinforcements spawn ahead
                    unregisterUnit(u)
                    deleteUnit(u, true)
                    table.remove(units, i)
                elseif u.kind == 'heli' then
                    local pilot = aliveCops[1]
                    local gunner = aliveCops[2]
                    if wanted.state == 'lost' and wanted.lastCoords then
                        if u.mode ~= 'searching' then
                            u.mode = 'searching'
                            TaskHeliMission(pilot, u.veh, 0, 0, wanted.lastCoords.x, wanted.lastCoords.y, wanted.lastCoords.z + 45.0, 9, 25.0, 35.0, -1.0, 55, 45, -1.0, 0)
                        end
                    elseif targetPed then
                        if u.mode ~= 'pursuit' or u.targetPed ~= targetPed then
                            u.mode = 'pursuit'
                            u.targetPed = targetPed
                            TaskHeliChase(pilot, targetPed, 0.0, 0.0, 42.0)
                        end
                        if gunner and wanted.stars >= 4 and (wanted.state == 'pursuit' or wanted.state == 'unknown') then
                            TaskDriveBy(gunner, targetPed, 0, 0.0, 0.0, 0.0, 110.0, 80, true, `FIRING_PATTERN_BURST_FIRE_DRIVEBY`)
                        end
                    end
                else
                    -- Ground cruiser unit: seamless Car <-> On-Foot chase behaviors
                    local driver = aliveCops[1]
                    local passenger = aliveCops[2]
                    local driverInVeh = (GetVehiclePedIsIn(driver, false) == u.veh)
                    local targetInVeh = targetPed and IsPedInAnyVehicle(targetPed, false)

                    if wanted.state == 'lost' and wanted.lastCoords then
                        if driverInVeh and u.mode ~= 'searching' then
                            u.mode = 'searching'
                            TaskVehicleDriveToCoordLongrange(driver, u.veh, wanted.lastCoords.x, wanted.lastCoords.y, wanted.lastCoords.z, 26.0, 786988, 15.0)
                        end
                    elseif targetPed and (wanted.state == 'pursuit' or wanted.state == 'unknown' or wanted.state == 'responding') then
                        local tPos = GetEntityCoords(targetPed)

                        if targetInVeh then
                            if driverInVeh then
                                u.reenterSent = false
                                if u.mode ~= 'chase_veh' or u.targetPed ~= targetPed then
                                    u.mode = 'chase_veh'
                                    u.targetPed = targetPed
                                    TaskVehicleChase(driver, targetPed)
                                    SetTaskVehicleChaseIdealPursuitDistance(driver, wanted.stars >= 2 and 6.0 or 14.0)
                                    SetTaskVehicleChaseBehaviorFlag(driver, 1, true)
                                    if wanted.stars >= (Config.NpcPitMinStars or 2) then
                                        SetTaskVehicleChaseBehaviorFlag(driver, 32, true) -- PIT maneuver
                                    end
                                    if wanted.stars >= 3 then
                                        SetTaskVehicleChaseBehaviorFlag(driver, 2, true) -- Aggressive ram
                                    end
                                end

                                -- Subtle highway catch-up assist when cruiser falls behind
                                if IsVehicleOnAllWheels(u.veh) then
                                    SetVehicleEnginePowerMultiplier(u.veh, targetDist > 60.0 and 24.0 or 10.0)
                                end

                                -- Passenger drive-by at 2★+
                                if passenger and GetVehiclePedIsIn(passenger, false) == u.veh and wanted.stars >= (Config.NpcDriveByMinStars or 2) and wanted.state == 'pursuit' then
                                    TaskDriveBy(passenger, targetPed, 0, 0.0, 0.0, 0.0, 75.0, 90, true, `FIRING_PATTERN_BURST_FIRE_DRIVEBY`)
                                end
                            else
                                -- Suspect drove off while cops were on foot -> re-enter cruiser!
                                local vehOk = IsVehicleDriveable(u.veh, false) and not isVehicleOccupiedByPlayer(u.veh)
                                if targetDist > 22.0 and vehOk and #(GetEntityCoords(driver) - vPos) <= 38.0 then
                                    if not u.reenterSent then
                                        u.reenterSent = true
                                        u.mode = 'reenter'
                                        TaskEnterVehicle(driver, u.veh, 8000, -1, 2.0, 1, 0)
                                        if passenger then
                                            TaskEnterVehicle(passenger, u.veh, 8000, 0, 2.0, 1, 0)
                                        end
                                    end
                                elseif u.mode ~= 'combat_foot' or u.targetPed ~= targetPed then
                                    u.mode = 'combat_foot'
                                    u.targetPed = targetPed
                                    for _, cop in ipairs(aliveCops) do
                                        TaskCombatPed(cop, targetPed, 0, 16)
                                    end
                                end
                            end
                        else
                            -- Suspect on foot
                            if driverInVeh then
                                if targetDist <= (Config.NpcArriveDist or 24.0) then
                                    u.mode = 'bail_foot'
                                    u.reenterSent = false
                                    for _, cop in ipairs(aliveCops) do
                                        TaskLeaveVehicle(cop, u.veh, 256)
                                        SetTimeout(900, function()
                                            if DoesEntityExist(cop) and not IsEntityDead(cop) and DoesEntityExist(targetPed) then
                                                TaskCombatPed(cop, targetPed, 0, 16)
                                            end
                                        end)
                                    end
                                elseif u.mode ~= 'drive_to_foot' or u.targetPed ~= targetPed then
                                    u.mode = 'drive_to_foot'
                                    u.targetPed = targetPed
                                    TaskVehicleDriveToCoordLongrange(driver, u.veh, tPos.x, tPos.y, tPos.z, 34.0, 786988, 12.0)
                                end
                            elseif u.mode ~= 'combat_foot' or u.targetPed ~= targetPed then
                                u.mode = 'combat_foot'
                                u.targetPed = targetPed
                                for _, cop in ipairs(aliveCops) do
                                    TaskCombatPed(cop, targetPed, 0, 16)
                                end
                            end
                        end
                    end
                end
            end
        end

        -- LOS state machine & GTA 6 Heat transition
        local primaryPed = closestSeenPed or memberPeds[1] or PlayerPedId()
        local pPos = GetEntityCoords(primaryPed)

        if anyCopSeesPlayer then
            local inHotZone = wanted.lastCoords and #(pPos - wanted.lastCoords) <= (Config.HotZoneRadius + 25.0)
            local suspicious = (GetSelectedPedWeapon(primaryPed) ~= `WEAPON_UNARMED`)
                or wanted.evidence.vehicle
                or wanted.evidence.clothing
                or wanted.evidence.face
                or GemPoliceClient.IsPlayerMasked()
                or (now - wanted.crimeActiveAt) < 18000

            if suspicious or wanted.state == 'pursuit' or wanted.state == 'lost' or inHotZone then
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
            end
        elseif wanted.state == 'pursuit' or wanted.state == 'unknown' or wanted.state == 'lost' then
            local lostMs = now - (wanted.lastSightAt or now)
            if wanted.state ~= 'lost' and lostMs >= (Config.LostVisualDelaySec * 1000) then
                -- Lock red search perimeter at last known position!
                GemPoliceClient.SetWantedState('lost', wanted.lastCoords)
            end

            local outsideZone = wanted.lastCoords and #(pPos - wanted.lastCoords) > Config.HotZoneRadius
            local escaped = false
            if outsideZone then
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
                GemPoliceClient.SetWantedState(heatState, wanted.lastCoords)
                despawnAllNpcUnits(false)
            end
        end

        -- Escalating reinforcement waves during active chase
        if (wanted.state == 'responding' or wanted.state == 'pursuit' or wanted.state == 'unknown')
            and (now - lastWaveAt) >= (Config.NpcWaveCooldownMs or 14000) then
            local groundCount, hasHeli = countActiveUnits()
            local maxGround = math.min(5, Config.NpcMaxUnitsByStars[wanted.stars] or 2)
            if groundCount < maxGround then
                lastWaveAt = now
                spawnGroundUnit(primaryPed, wanted.stars, groundCount + 1)
            elseif wanted.stars >= (Config.NpcHeliMinStars or 3) and not hasHeli then
                lastWaveAt = now
                spawnHeliUnit(primaryPed, wanted.stars)
            end
        end

        Wait(450)
        ::continue_ai::
    end
end)

AddEventHandler('onResourceStop', function(res)
    if res ~= GetCurrentResourceName() then return end
    despawnAllNpcUnits(true)
end)
