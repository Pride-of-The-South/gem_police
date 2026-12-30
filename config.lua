Config = {}

-- =============================================================================
-- HYBRID NPC -> PLAYER POLICE TRANSITION
-- =============================================================================
-- Below MinPlayerCops online -> NPC police units respond automatically.
-- At or above MinPlayerCops -> NPC cops immediately stand down/despawn and
-- real player officers receive live dispatches & blips.
Config.MinPlayerCops = 2

-- EWE character job names counted as on-duty law enforcement
Config.PoliceJobs = {
    police = true,
    lspd   = true,
    bcso   = true,
    sasp   = true,
}

-- NPC cop driving/pursuit backend when copMode == 'npc':
--   'vanilla' -> Rockstar native C++ police dispatch/pursuits synced to our
--                GTA 6 star HUD, 7 evidence badges, crew sync, & red Heat Zone
--   'custom'  -> Scripted Lua cruisers spawned from Config.PoliceStations
Config.NpcCopEngine = 'vanilla'

-- Only used when Config.NpcCopEngine == 'custom'
Config.DisableVanillaCops = false

-- =============================================================================
-- COP AGGRESSION & LESS-LETHAL FORCE ESCALATION (TASERS -> LETHAL)
-- =============================================================================
-- Up to NonLethalMaxStars (default 2★), responding patrol cops use Tasers &
-- Nightsticks, do NOT shoot from cruisers, and have calmer accuracy/shoot rate.
-- Lethal firearms unlock automatically at 3★+ OR if a suspect opens fire near
-- responding officers during the chase.
Config.NonLethalMaxStars      = 2     -- 1★ & 2★ = Taser / Nightstick patrol response
Config.NonLethalWeapon        = `WEAPON_STUNGUN`
Config.NonLethalBackupWeapon  = `WEAPON_NIGHTSTICK`
Config.NonLethalStunMs        = 4200  -- Fair taser ground stun duration (ms) so officers can close in to cuff

-- =============================================================================
-- BUSTED / ARREST ENDGAME SEQUENCE
-- =============================================================================
Config.Busted = {
    enabled          = true,
    stunWindowMs     = 6200,  -- Window after getting tased where a closing officer can bust you
    arrestSearchDist = 26.0,  -- Distance (m) within which the nearest officer rushes in to arrest
    bustDist         = 2.65,  -- Distance (m) at which the officer grabs & handcuffs you
    cornerBustSec    = 2.8,   -- Seconds standing cornered/stationary beside an officer before arrest
    bustedHoldMs     = 5000,  -- How long the custom BUSTED screen stays visible before station TP (5s)
}
Config.LethalEscalatesOnShots = true  -- Shooting a firearm near cops authorizes lethal force
Config.LethalShotDetectDist   = 80.0  -- Distance (m) to cops for gunfire to escalate force

-- Calmed combat tuning (prevents instant laser-beam mag dumping on arrival)
Config.CopNonLethalAccuracy   = 34    -- Fair taser accuracy (0-100)
Config.CopLethalAccuracy      = 35    -- Fair gunfight accuracy at 3★+ / lethal
Config.CopNonLethalShootRate  = 200   -- Responsive taser trigger (stun gun has its own native recharge)
Config.CopLethalShootRate     = 155   -- Realistic burst cadence when lethal is authorized
Config.CopWantedDifficulty    = {     -- Scales Rockstar native dispatch aggression (0.0-1.0)
    [1] = 0.20,
    [2] = 0.30,
    [3] = 0.55,
    [4] = 0.75,
    [5] = 0.92,
}

-- =============================================================================
-- GTA 6 WANTED / HEAT TIMERS & MAP ZONE
-- =============================================================================
Config.ShowCopBlips         = false  -- Hide individual cop/chopper blips from suspects (true = show classic blips)
Config.LostVisualDelaySec   = 5      -- Out of LOS before pursuit shifts to 'lost'
Config.EscapeOutsideZoneSec = 30     -- Out of LOS & outside red search zone to shift pursuit -> heat
Config.EscapeInsideZoneSec  = 60     -- Out of LOS while still hiding inside the red search zone
Config.HeatOutsideClearSec  = 30     -- Time outside the red Heat Zone before heat clears completely
Config.CrewSplitDist        = 65.0   -- Meters between partners to count as split up
Config.CrewSplitSec         = 10     -- Seconds separated out of LOS before 'crew' badge clears
Config.SearchDurationSec    = 30     -- Fallback search timer (player-cop mode)
Config.HeatDurationSec      = 90     -- Max duration red Hot Zone stays active if lingering inside
Config.HotZoneRadius        = 185.0  -- Meters around last known location
Config.DispatchBlipSec      = 60     -- How long player-cop dispatch blips remain on map

-- =============================================================================
-- NPC POLICE UNIT SCALING (USED WHEN copMode == 'npc')
-- =============================================================================
Config.NpcMaxUnitsByStars = {
    [1] = 2,
    [2] = 3,
    [3] = 4,
    [4] = 4,
    [5] = 5,
}

Config.NpcHeliMinStars    = 3      -- Police Maverick chopper joins at 3★+
Config.NpcDriveByMinStars = 2      -- Passenger cops fire from cruisers at 2★+
Config.NpcPitMinStars     = 2      -- Aggressive PIT / ramming maneuvers at 2★+
Config.NpcWaveCooldownMs  = 14000  -- Minimum ms between reinforcement spawns
Config.NpcRecycleDist     = 265.0  -- Ground cruisers farther than this get recycled ahead

-- Nearest real GTA V police stations (cruisers roll out of bays; bookingPos = BUSTED drop-off)
Config.PoliceStations = {
    {
        name       = 'Davis Sheriff Station',
        center     = vector3(360.8, -1584.2, 29.3),
        bookingPos = vector4(359.57, -1584.57, 29.29, 230.0),
        spawns     = {
            vector4(383.5, -1613.5, 29.3, 230.0),
            vector4(392.2, -1620.8, 29.3, 230.0),
            vector4(373.4, -1606.2, 29.3, 50.0),
        },
    },
    {
        name       = 'Mission Row PD',
        center     = vector3(428.9, -981.1, 30.7),
        bookingPos = vector4(434.74, -981.61, 30.71, 90.0),
        spawns     = {
            vector4(407.5, -993.5, 29.3, 90.0),
            vector4(407.5, -986.2, 29.3, 90.0),
            vector4(436.2, -1019.0, 28.7, 90.0),
        },
    },
    {
        name       = 'La Mesa PD',
        center     = vector3(825.8, -1290.1, 28.2),
        bookingPos = vector4(826.80, -1290.00, 28.24, 90.0),
        spawns     = {
            vector4(831.4, -1264.8, 26.3, 270.0),
            vector4(822.1, -1258.5, 26.3, 180.0),
            vector4(844.5, -1272.2, 26.3, 270.0),
        },
    },
    {
        name       = 'Vespucci PD',
        center     = vector3(-1096.9, -849.6, 4.9),
        bookingPos = vector4(-1107.56, -846.92, 19.32, 310.0),
        spawns     = {
            vector4(-1115.6, -862.5, 13.5, 35.0),
            vector4(-1121.8, -856.2, 13.5, 35.0),
            vector4(-1062.4, -852.0, 4.9, 215.0),
        },
    },
    {
        name       = 'Del Perro PD',
        center     = vector3(-1631.9, -1016.2, 13.1),
        bookingPos = vector4(-1632.24, -1015.48, 13.12, 320.0),
        spawns     = {
            vector4(-1622.4, -1001.2, 13.0, 320.0),
            vector4(-1631.8, -994.6, 13.0, 320.0),
        },
    },
    {
        name       = 'Vinewood PD',
        center     = vector3(639.0, 1.5, 82.8),
        bookingPos = vector4(638.50, 1.75, 82.79, 250.0),
        spawns     = {
            vector4(615.5, 13.2, 82.7, 160.0),
            vector4(624.1, 22.8, 82.7, 70.0),
            vector4(548.2, -29.5, 70.6, 200.0),
        },
    },
    {
        name       = 'Sandy Shores Sheriff',
        center     = vector3(1853.4, 3687.2, 34.3),
        bookingPos = vector4(1855.10, 3683.50, 34.27, 210.0),
        spawns     = {
            vector4(1867.5, 3695.0, 33.7, 210.0),
            vector4(1856.2, 3706.8, 33.2, 120.0),
        },
    },
    {
        name       = 'Paleto Bay Sheriff',
        center     = vector3(-448.1, 6012.7, 31.7),
        bookingPos = vector4(-443.50, 6016.30, 31.72, 315.0),
        spawns     = {
            vector4(-463.8, 6025.2, 31.3, 225.0),
            vector4(-472.4, 6017.1, 31.3, 315.0),
        },
    },
}

Config.NpcVehiclesByTier = {
    patrol      = { `police`, `police2`, `police3` },
    interceptor = { `police3`, `police2`, `sheriff` },
    heavy       = { `fbi`, `fbi2`, `police3` },
}

Config.NpcHeliModel = `polmav`
Config.NpcSwatModel = `s_m_y_swat_01`

-- Kept for backwards compatibility
Config.NpcCopVehicles = {
    `police`,
    `police2`,
    `police3`,
}

Config.NpcCopModels = {
    `s_m_y_cop_01`,
    `s_f_y_cop_01`,
}

Config.NpcSpawnMinDist  = 115.0
Config.NpcSpawnMaxDist  = 175.0
Config.NpcSightDist     = 48.0
Config.NpcHeliSightDist = 125.0
Config.NpcArriveDist    = 24.0
