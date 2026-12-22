-- ps_server_switch_test.lua
--
-- The Co-Op's own switch, on the server, for a request that arrives from a client.
--
-- requestFarmFlush and requestAdminClear refuse when settings.enabled is false, but on a
-- joined client that is the CLIENT's copy. ProStaff registers its settings with Settings
-- Hub as selfPersisted, so the hub never calls onChange on a client and the client's copy
-- stays at the default (on) after an admin switches the Co-Op off. The request reaches the
-- server, whose handlers must check the server's own switch.
--
-- The bar goes the way the game goes: the switch is thrown through the onChange ProStaff
-- hands the hub on the server, the request is a pure client's, and it is delivered by the
-- real RealisticFarmingActionEvent writeStream and readStream into NetworkSync and the
-- registered handler (the transport is the fixture PR-199 uses).
--
--!load: tools/test/lua/networksync_fixture/engine_stubs.lua, tools/test/lua/networksync_fixture/Logger.lua, tools/test/lua/networksync_fixture/RealisticFarmingSyncEvent.lua, tools/test/lua/networksync_fixture/NetworkSync.lua, src/Logger.lua, src/ProStaffConstants.lua, src/OptionScalingResolver.lua, src/ProStaffManager.lua, src/ProStaffAPI.lua, src/ProStaffDiseaseFlush.lua

PSLogger.warning = function() end
PSLogger.info = function() end
PSLogger.debug = function() end
NSLogger.warning = function() end
NSLogger.debug = function() end
NSLogger.error = function() end

local function group(name, fn)
    local ok, err = pcall(fn)
    if not ok then T.ok(name .. " [group raised: " .. tostring(err) .. "]", false) end
end

local ADMIN = { farmId = 1,
    getId = function() return 1 end,
    getIsMasterUser = function() return true end,
    getNickname = function() return "admin" end }

local W = {}
local PRESET = "realistic"   -- the admin clear is granted on the easy presets only

--- A settings hub that keeps the spec ProStaff registers, so the bar can throw the switch
--- the way the hub does on the server.
local function hubFor(store)
    return {
        registerModule = function(_, modId, spec) store[modId] = spec return true end,
        getValue = function(_, mod, key)
            if mod ~= OptionScalingResolver.MODULE then return nil end
            if key == OptionScalingResolver.PRESET_KEY then return PRESET end
            if key == OptionScalingResolver.dialKey("economy") then return 1.0 end
            if key == OptionScalingResolver.switchKey("economy") then return true end
            return nil
        end,
    }
end

local function serverWorld()
    W.debits, W.applied, W.cleared, W.scouted, W.sent, W.specs = {}, {}, {}, {}, {}, {}
    local fd = { [101] = { activeDisease = "septoria_tritici", diseasePressure = 60 } }
    W.field = fd[101]
    local soil = {
        fieldData = fd,
        getScoutReport = function(_, fieldId)
            if fd[fieldId] and fd[fieldId].discovered then
                return { recommend = { best = "TEBUCONAZOLE" } }
            end
            return {}
        end,
        scoutField = function(_, fieldId)
            W.scouted[#W.scouted + 1] = fieldId
            fd[fieldId].discovered = true
        end,
        applyNamedFungicide = function(_, fieldId) W.applied[#W.applied + 1] = fieldId return true end,
        debugSetDisease = function(_, fieldId) W.cleared[#W.cleared + 1] = fieldId return true end,
    }
    local ns = NetworkSync.new()
    W.serverMission = {
        getIsServer = function() return true end,
        getFarmId = function() return 1 end,
        userManager = { getUserByConnection = function(_, c) return c and c.user or nil end },
        addMoney = function(_, amount, farmId) W.debits[#W.debits + 1] = farmId .. ":" .. amount end,
        soilFertilityManager = { soilSystem = soil },
        settingsHub = hubFor(W.specs), networkSync = ns,
    }
    g_currentMission = W.serverMission
    g_networkSync = ns
    g_server = { broadcastEvent = function() end }
    g_client = nil
    g_farmManager = {
        getFarmById = function(_, id) return { farmId = id, getBalance = function() return 50000 end } end,
        getFarmByUserId = function() return { farmId = 1 } end,
    }
    g_farmlandManager = { getOwnedFarmlandIdsByFarmId = function(_, farmId) if farmId == 1 then return { 101 } end return {} end }
    local ms = ProStaffManager.new()
    ms:_bindBedrock()
    W.ms = ms
    return ms
end

--- The admin's change as Settings Hub applies it on the server.
local function switch(on) W.specs.ProStaffCoOp.onChange("enabled", on) end

--- A pure client with a manager nobody has changed: the default settings.
local function asClient(fn)
    local nsClient = NetworkSync.new()
    local mission = { getIsServer = function() return false end, getFarmId = function() return 1 end,
                      settingsHub = hubFor({}), networkSync = nsClient }
    local saved = { g_currentMission, g_networkSync, g_server, g_client }
    g_currentMission, g_networkSync, g_server = mission, nsClient, nil
    g_client = { getServerConnection = function() return { sendEvent = function(_, ev) W.sent[#W.sent + 1] = ev end } end }
    local ok, a, b = pcall(fn, ProStaffManager.new())
    g_currentMission, g_networkSync, g_server, g_client = saved[1], saved[2], saved[3], saved[4]
    if not ok then error(a, 0) end
    return a, b
end

--- Deliver the last request the client sent.
local function deliver()
    local s = NewTypedStream()
    W.sent[#W.sent]:writeStream(s, nil)
    local rx = RealisticFarmingActionEvent.emptyNew()
    rx:readStream(s, { user = ADMIN })
    return TypedStreamFaults(s)
end

local function done()
    return "scouted " .. #W.scouted .. ", treated " .. #W.applied .. ", cleared " .. #W.cleared .. ", charged " .. #W.debits
end

group("A flush, Co-Op off on the server", function()
    PRESET = "realistic"
    serverWorld()
    switch(false)
    T.eq("A1 [reached: the hub's onChange switches the server's Co-Op off]", W.ms.settings.enabled, false)
    local ok, reason = asClient(function(mc) return mc:requestFarmFlush(1) end)
    T.eq("A2 [reached: the client, on default settings, sends the request]", tostring(ok) .. "/" .. tostring(reason) .. "/" .. #W.sent, "true/requested/1")
    T.eq("A3 the event arrives whole", deliver(), 0)
    T.eq("A4 the server does nothing for it: no scout, no pass, no fee", done(), "scouted 0, treated 0, cleared 0, charged 0")
    T.eq("A5 the disease stays unrevealed", W.field.discovered, nil)
    local sOk, sReason = W.ms:_doFarmFlush(1)
    T.eq("A6 the server's flush answers disabled", tostring(sOk) .. "/" .. tostring(sReason), "false/disabled")
    switch(true)
    deliver()
    T.eq("A7 [reached: switched on again, the same request is served and charged]", done(), "scouted 1, treated 1, cleared 0, charged 1")
end)

group("B admin clear, Co-Op off on the server", function()
    PRESET = "relaxed"
    serverWorld()
    switch(false)
    asClient(function(mc) return mc:requestAdminClear(1) end)
    T.eq("B1 [reached: the client, on default settings, sends the clear]", #W.sent, 1)
    deliver()
    T.eq("B2 the server clears nothing", done(), "scouted 0, treated 0, cleared 0, charged 0")
    local ok, reason = W.ms:_doAdminClear(1)
    T.eq("B3 the server's clear answers disabled", tostring(ok) .. "/" .. tostring(reason), "false/disabled")
    switch(true)
    deliver()
    T.eq("B4 [reached: switched on again, the same clear is served]", done(), "scouted 0, treated 0, cleared 1, charged 0")
    PRESET = "realistic"
end)

group("C the flush on an easy preset", function()
    PRESET = "relaxed"
    serverWorld()
    switch(false)
    asClient(function(mc) return mc:requestFarmFlush(1) end)
    deliver()
    T.eq("C1 the clear path of the flush does nothing either", done(), "scouted 0, treated 0, cleared 0, charged 0")
    PRESET = "realistic"
end)
