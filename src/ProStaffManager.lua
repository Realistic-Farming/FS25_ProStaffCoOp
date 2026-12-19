-- =========================================================
-- FS25_ProStaffCoOp - central manager (per-farm progression state)
-- =========================================================
-- Author: TisonK
-- =========================================================
-- Owns the per-farm Co-Op level + investment state, the level-cost formula with
-- the wealth-bracket escalator, and ProStaff's OWN server-authoritative money
-- write for every rung cost / rebate / fee (routed through NetworkSync's action
-- channel in MP; direct on the server). TaxMod recordExpense is audit-only.
-- Recurring money (the agronomy fee, the L14 fleet rebate) settles on the Time
-- Guard calendar tick. The getters live in ProStaffAPI.lua (extends this class).
-- =========================================================

ProStaffManager = ProStaffManager or {}
local ProStaffManager_mt = Class(ProStaffManager)

-- The five admin settings, their defaults and the ranges the hub registers them with.
ProStaffManager.SETTING_RANGES = {
    baseCost    = { min = 50, max = 2000 },
    agronomyFee = { min = 0,  max = 10000 },
}
ProStaffManager.SETTINGS_LEDGER_MODULE = "ProStaffCoOp_Settings"

local function clampInt(v, range, default)
    v = tonumber(v)
    if v == nil or v ~= v then return default end
    v = math.floor(v + 0.5)
    return math.max(range.min, math.min(range.max, v))
end

function ProStaffManager.defaultSettings()
    return {
        enabled = true,
        baseCost = ProStaffConstants.DEFAULT_BASE_COST,
        subscriptionFeeEnabled = false,
        agronomyFee = ProStaffConstants.AGRONOMY_FEE.DEFAULT,
        experimentalSystems = false,
    }
end

function ProStaffManager.new()
    local self = setmetatable({}, ProStaffManager_mt)
    self.farms = {}          -- farmId -> { level, investmentTotal, levelHistory, membershipActive }
    self.pfActive = false
    self.bedrockBound = false
    self.clockBound = false
    self.clockFallbackBound = false   -- subscribed to the game's own PERIOD_CHANGED
    self.clockSource = "none"          -- none | timeguard | calendar
    self.lastSettled = {}              -- key (fee | rebate) -> { day = monotonic day, dpp = days per month }
    -- Release-gate opt-in (experimentalSystems, default false) is orthogonal to difficulty:
    -- the experimental lock set is off unless the player turns this on. See ReleaseGate.lua.
    self.settings = ProStaffManager.defaultSettings()
    -- Disease-flush (C2): per-farm concurrent-invocation guard (a transient flag,
    -- set on entry, cleared on resolution) + the NetworkSync action bind flag.
    self.flushGuard = {}
    self.diseaseFlushBound = false
    return self
end

-- =========================================================
-- Lifecycle
-- =========================================================

function ProStaffManager:onMissionLoaded()
    -- PF disables ONLY the soil-related (fertilizer/fungicide) modifiers; the
    -- progression and every other modifier stay active.
    self.pfActive = (g_modIsLoaded ~= nil and g_modIsLoaded["FS25_precisionFarming"]) or false
    if self.pfActive then
        PSLogger.info("Precision Farming detected - soil-related modifiers disabled, progression active")
    end

    self:_bindBedrock()
    local ledger = self:_getLedger()
    if ledger == nil then self:_loadOwnFile() end

    self:_subscribeClock()
    PSLogger.info("ProStaff active (%d farm record(s))", self:_countFarms())
end

function ProStaffManager:update(dt)
    if not self.bedrockBound then self:_bindBedrock() end
    if not self.clockBound then self:_subscribeClock() end
    if not self.diseaseFlushBound then self:bindDiseaseFlush() end
end

function ProStaffManager:onMissionDelete()
    local tg = self:_getTimeGuard()
    if tg ~= nil and tg.unregisterAccrual ~= nil then
        tg:unregisterAccrual("ProStaffCoOp_agronomyFee")
        tg:unregisterAccrual("ProStaffCoOp_fleetRebate")
    end
    self:_unsubscribeClockFallback()
    self.clockSource = "none"
    self.lastSettled = {}   -- belongs to the save that is closing
    self.bedrockBound = false
    self.clockBound = false
    self.diseaseFlushBound = false
    self.flushGuard = {}
end

function ProStaffManager:save()
    if self:_getLedger() ~= nil then return end
    if g_currentMission == nil or not g_currentMission:getIsServer() then return end
    self:_saveOwnFile()
end

function ProStaffManager:_isServer()
    return g_currentMission ~= nil and g_currentMission:getIsServer()
end

function ProStaffManager:_countFarms()
    local n = 0
    for _ in pairs(self.farms) do n = n + 1 end
    return n
end

function ProStaffManager:_getFarmRecord(farmId)
    local rec = self.farms[farmId]
    if rec == nil then
        rec = { level = 0, investmentTotal = 0, levelHistory = {}, membershipActive = true }
        self.farms[farmId] = rec
    end
    return rec
end

-- =========================================================
-- Handles
-- =========================================================
function ProStaffManager:_getLedger()      return (g_currentMission and g_currentMission.stateLedger) or g_stateLedger end
function ProStaffManager:_getNetworkSync()  return (g_currentMission and g_currentMission.networkSync) or g_networkSync end
function ProStaffManager:_getSettingsHub()  return (g_currentMission and g_currentMission.settingsHub) or g_settingsHub end
function ProStaffManager:_getTimeGuard()    return (g_currentMission and g_currentMission.timeGuard) or g_timeGuard end

-- =========================================================
-- Release gate
-- =========================================================

--- Release-gate opt-in. True when the player has explicitly enabled experimental
--- (LOCKED) systems. Orthogonal to difficulty: the two locks stack, see ReleaseGate.lua.
---@return boolean
function ProStaffManager:allowsExperimentalSystems()
    return self.settings.experimentalSystems == true
end

function ProStaffManager:consoleCommandRelease()
    if not ReleaseGate then return "Release gate not loaded" end
    local optIn = self:allowsExperimentalSystems()
    return ReleaseGate.status(optIn)
end

-- =========================================================
-- Level cost + wealth bracket
-- =========================================================

-- Farm net worth read (balance + assets). Asset-value read is best-effort; the
-- balance is the reliable component, assets a refinement (base-game asset-sum API
-- is not consistently exposed). Cannot be gamed by spending down cash (F5-F).
function ProStaffManager:_netWorth(farmId)
    local worth = 0
    pcall(function()
        local farm = g_farmManager ~= nil and g_farmManager:getFarmById(farmId) or nil
        if farm ~= nil then
            if farm.getBalance ~= nil then
                worth = farm:getBalance()
            else
                worth = farm.money or 0
            end
            if type(farm.getFinanceStats) == "function" then
                local ok, assets = pcall(function() return farm:getFinanceStats("assets") end)
                if ok and type(assets) == "number" then worth = worth + assets end
            end
        end
    end)
    return worth
end

function ProStaffManager:wealthBracket(farmId, targetLevel)
    if targetLevel < ProStaffConstants.WEALTH_BRACKET.ACTIVATES_AT_LEVEL then
        return 1.0
    end
    local worth = self:_netWorth(farmId)
    for _, tier in ipairs(ProStaffConstants.WEALTH_BRACKET.TIERS) do
        if worth < tier.max then return tier.mult end
    end
    return ProStaffConstants.WEALTH_BRACKET.TIERS[#ProStaffConstants.WEALTH_BRACKET.TIERS].mult
end

function ProStaffManager:levelCost(farmId, targetLevel)
    if targetLevel > ProStaffConstants.MAX_LEVEL then return nil end
    local base = (targetLevel ^ ProStaffConstants.COST_EXPONENT) * self.settings.baseCost
    return math.floor(base * self:wealthBracket(farmId, targetLevel))
end

function ProStaffManager:getNextLevelCost(farmId)
    farmId = self:_resolveFarm(farmId)
    local rec = self:_getFarmRecord(farmId)
    if rec.level >= ProStaffConstants.MAX_LEVEL then return nil end
    return self:levelCost(farmId, rec.level + 1)
end

-- =========================================================
-- Purchase (ProStaff's own server-authoritative money write)
-- =========================================================

-- Entry point. On the server (incl. SP) it purchases directly; a MP client
-- routes the request through NetworkSync's action channel.
function ProStaffManager:buyLevel(farmId)
    farmId = self:_resolveFarm(farmId)
    if not self.settings.enabled then return false end
    if self:_isServer() then
        return self:_doPurchase(farmId)
    end
    local ns = self:_getNetworkSync()
    if ns ~= nil and ns.requestAction ~= nil then
        -- A POSITIONAL ARRAY: NetworkSync's action event writes args[1..#args]
        -- (RealisticFarmingSyncEvent.lua:209-216), so a keyed table has length zero and
        -- arrives empty; that is how a pure client's purchase silently did nothing
        -- (PLAYER-REPORTS row 199). A host never sees it: requestAction applies in memory.
        ns:requestAction(ProStaffConstants.ACTION_BUY, { farmId })
        return true
    end
    PSLogger.warning("buyLevel: no server authority and NetworkSync absent - cannot purchase on a pure client")
    return false
end

-- Server-side actual purchase: validate funds, debit, level up, audit, sync.
function ProStaffManager:_doPurchase(farmId)
    if not self:_isServer() then return false end
    -- The server's own switch: a client's copy of the setting is its default.
    if not self.settings.enabled then return false end
    local rec = self:_getFarmRecord(farmId)
    if rec.level >= ProStaffConstants.MAX_LEVEL then return false end

    local targetLevel = rec.level + 1
    local cost = self:levelCost(farmId, targetLevel)
    if cost == nil then return false end

    -- Fund check.
    local balance = 0
    pcall(function()
        local farm = g_farmManager ~= nil and g_farmManager:getFarmById(farmId) or nil
        if farm ~= nil then
            if farm.getBalance ~= nil then
                balance = farm:getBalance()
            else
                balance = farm.money or 0
            end
        end
    end)
    if balance < cost then
        PSLogger.info("Purchase denied for farm %d: cost %d exceeds balance %d", farmId, cost, balance)
        return false
    end

    -- Debit via base-game addMoney (server-authoritative). Then audit via TaxMod.
    local debitOk = false
    pcall(function()
        g_currentMission:addMoney(-cost, farmId, MoneyType.OTHER, true, true)
        debitOk = true
    end)
    if not debitOk then
        PSLogger.warning("Purchase failed for farm %d: addMoney threw for cost %d", farmId, cost)
        return false
    end
    self:_taxAudit(farmId, -cost, ProStaffConstants.LABELS.INVESTMENT)

    rec.level = targetLevel
    rec.investmentTotal = (rec.investmentTotal or 0) + cost
    table.insert(rec.levelHistory, { level = targetLevel, cost = cost })
    PSLogger.info("Farm %d reached Co-Op Level %d (%s), cost %d",
        farmId, targetLevel, ProStaffConstants.LEVEL_NAMES[targetLevel] or "?", cost)

    self:_markDirty()
    return true
end

function ProStaffManager:_taxAudit(farmId, amount, label)
    pcall(function()
        local tm = g_currentMission ~= nil and g_currentMission.taxManager
        if tm ~= nil and tm.recordExpense ~= nil then
            tm:recordExpense(farmId, amount, label)
        end
    end)
end

-- =========================================================
-- Recurring money (Time Guard accrue-and-settle)
-- =========================================================

function ProStaffManager:_subscribeClock()
    if self.clockBound then return end
    local tg = self:_getTimeGuard()
    if tg == nil or tg.registerAccrual == nil then
        self:_subscribeClockFallback()
        return
    end
    -- Time Guard is here (it may arrive after the fallback started): hand over. The
    -- fallback is released only after both accruals registered, so a failing Time Guard
    -- leaves the calendar clock running.
    local okReg = pcall(function()
        -- Agronomy report subscription (difficulty-gated; monthly cadence).
        tg:registerAccrual("ProStaffCoOp_agronomyFee", {
            cadence = ProStaffConstants.AGRONOMY_FEE.CADENCE, flowClass = "calendar",
            firstPeriodPolicy = "skip", priority = ProStaffConstants.SETTLE_PRIORITY,
            onSettle = function(sctx) self:_settleAgronomyFee(sctx) end,
        })
        -- L14 fleet rebate (credit), monthly cadence.
        tg:registerAccrual("ProStaffCoOp_fleetRebate", {
            cadence = "month", flowClass = "calendar",
            firstPeriodPolicy = "skip", priority = ProStaffConstants.SETTLE_PRIORITY,
            onSettle = function(sctx) self:_settleFleetRebate(sctx) end,
        })
    end)
    if not okReg then
        self:_subscribeClockFallback()
        return
    end
    self:_unsubscribeClockFallback()
    self.clockBound = true
    self.clockSource = "timeguard"
end

-- Without Time Guard the monthly agronomy fee and the L14 fleet rebate settle from the
-- game's own PERIOD_CHANGED message (the one Time Guard relays), one settle for every
-- game month crossed. Retried every frame while Time Guard is absent, so a Time Guard
-- that comes up later takes over. Differences from Time Guard, on purpose: it keeps no
-- "first period" skip (it has no saved settle counter to know the period was partial;
-- a farm holds its level at the boundary or does not), and a month crossed while the
-- game was not running is not back-billed. Idempotent.
function ProStaffManager:_subscribeClockFallback()
    if self.clockFallbackBound then return end
    if g_messageCenter == nil or MessageType == nil or MessageType.PERIOD_CHANGED == nil then return end
    g_messageCenter:subscribe(MessageType.PERIOD_CHANGED, self.onFallbackPeriod, self)
    self.clockFallbackBound = true
    self.clockSource = "calendar"
    self._fallbackLastPeriod = nil
    PSLogger.info("Time Guard not found: the monthly fee and fleet rebate settle from the game calendar")
end

--- Returns true when a fallback subscription was removed.
function ProStaffManager:_unsubscribeClockFallback()
    if not self.clockFallbackBound then return false end
    if g_messageCenter ~= nil and MessageType ~= nil then
        pcall(function() g_messageCenter:unsubscribe(MessageType.PERIOD_CHANGED, self) end)
    end
    self.clockFallbackBound = false
    self._fallbackLastPeriod = nil
    self._fallbackLastDpp = nil
    self.clockSource = "none"
    return true
end

--- Index of the game month the calendar is in (monotonic; days per month from the game).
function ProStaffManager:_fallbackPeriodIndex()
    local env = g_currentMission ~= nil and g_currentMission.environment or nil
    if env == nil then return nil end
    local day = env.currentMonotonicDay or env.currentDay
    if type(day) ~= "number" then return nil end
    local dpp = tonumber(env.daysPerPeriod)
    -- No usable month length: no month index, so each message counts as one month.
    -- (Reading a missing length as 1 would count every day as a month.)
    if dpp == nil or dpp ~= dpp or dpp < 1 then return nil, nil end
    return math.floor((day - 1) / dpp), dpp
end

function ProStaffManager:onFallbackPeriod()
    if not self:_isServer() then return end
    local index, dpp = self:_fallbackPeriodIndex()
    local crossed = 1
    -- The month index is comparable only at the same month length: a changed length
    -- restarts the count (one month for this message).
    if index ~= nil and self._fallbackLastPeriod ~= nil and self._fallbackLastDpp == dpp
       and index > self._fallbackLastPeriod then
        crossed = index - self._fallbackLastPeriod
    end
    self._fallbackLastPeriod = index
    self._fallbackLastDpp = dpp
    local sctx = { boundariesCrossed = crossed, cadence = "month" }
    self:_settleAgronomyFee(sctx)
    self:_settleFleetRebate(sctx)
end

--- Double-settle guard (decision 5 on #36): how many of the n months a settle claims
--- are really new. The last settled day (and the month length then) is saved, so a Time
--- Guard installed after months were paid from the game calendar cannot pay them again,
--- whatever cursor it brings. A changed month length counts as one month.
function ProStaffManager:_newMonths(key, n)
    local env = g_currentMission ~= nil and g_currentMission.environment or nil
    local today = env ~= nil and (env.currentMonotonicDay or env.currentDay) or nil
    if type(today) ~= "number" then return n end
    local dpp = env.daysPerPeriod and tonumber(env.daysPerPeriod) or nil
    if dpp ~= nil and (dpp ~= dpp or dpp < 1) then dpp = nil end
    local last = self.lastSettled[key]
    local allowed = n
    if last ~= nil then
        if today <= last.day then
            allowed = 0
        elseif dpp ~= nil and last.dpp == dpp then
            allowed = math.floor((today - 1) / dpp) - math.floor((last.day - 1) / dpp)
        else
            allowed = 1
        end
    end
    n = math.min(n, allowed)
    if n > 0 then self.lastSettled[key] = { day = today, dpp = dpp } end
    return n
end

function ProStaffManager:_settleAgronomyFee(sctx)
    if not self:_isServer() or not self.settings.enabled then return end
    local n = self:_newMonths("fee", (sctx and sctx.boundariesCrossed) or 1)
    if n <= 0 or not self.settings.subscriptionFeeEnabled then return end
    for farmId in pairs(self.farms) do
        -- _farmLevel honours the admin switch and the farm's membership (both give 0); it also
        -- reads id 0 as the local farm, so id 0 (no farm) is skipped here
        if farmId ~= 0 and self:_farmLevel(farmId) >= ProStaffConstants.FLAGS.hasForecastAccess then
            local fee = self.settings.agronomyFee * n
            pcall(function() g_currentMission:addMoney(-fee, farmId, MoneyType.OTHER, true, true) end)
            self:_taxAudit(farmId, -fee, ProStaffConstants.AGRONOMY_FEE.LABEL)
        end
    end
end

function ProStaffManager:_settleFleetRebate(sctx)
    if not self:_isServer() then return end
    local n = self:_newMonths("rebate", (sctx and sctx.boundariesCrossed) or 1)
    if n <= 0 then return end
    for farmId in pairs(self.farms) do
        -- _farmLevel honours the admin switch and the farm's membership (both give 0); it also
        -- reads id 0 as the local farm, so id 0 (no farm) is skipped here
        if farmId ~= 0 and self:_farmLevel(farmId) >= 14 then
            local credit = ProStaffConstants.L14_FLEET_REBATE * n
            pcall(function() g_currentMission:addMoney(credit, farmId, MoneyType.OTHER, true, true) end)
            self:_taxAudit(farmId, credit, ProStaffConstants.LABELS.FLEET_REBATE)
        end
    end
end

-- =========================================================
-- Bedrock (delegate-when-present)
-- =========================================================

function ProStaffManager:_markDirty()
    local ns = self:_getNetworkSync()
    if ns ~= nil and self:_isServer() and ns.markDirty ~= nil then
        ns:markDirty(ProStaffConstants.NETWORK_CHANNEL)
    end
end

function ProStaffManager:_bindBedrock()
    if self.bedrockBound then return end
    local bound = false

    local ledger = self:_getLedger()
    if ledger ~= nil then
        ledger:registerModule(ProStaffConstants.LEDGER_STATE, {
            serialize   = function() return self:_serialize() end,
            deserialize = function(data) self:_deserialize(data) end,
        })
        -- The admin settings: a module of their own, so the farm payload keeps its shape
        -- (an older build reads every key of ProStaffCoOp_State as a farm id).
        ledger:registerModule(ProStaffManager.SETTINGS_LEDGER_MODULE, {
            serialize   = function() return self:_serializeSettings() end,
            deserialize = function(data) self:_applySettings(data) end,
        })
        bound = true
    end

    local ns = self:_getNetworkSync()
    if ns ~= nil then
        ns:registerModule(ProStaffConstants.NETWORK_CHANNEL, {
            channel      = ProStaffConstants.NETWORK_CHANNEL,
            onWriteState = function() return self:_onWriteState() end,
            onReadState  = function(arr) self:_onReadState(arr) end,
        })
        -- The sanctioned client-to-server purchase action (server-authorized).
        if ns.registerAction ~= nil then
            ns:registerAction(ProStaffConstants.ACTION_BUY, {
                adminOnly = false,
                onAction = function(userId, args)
                    -- The farm is args[1] (the sender's positional array), a positive number:
                    -- getFarmByUserId answers farm 0 for a user in no farm (FarmManager.lua:201),
                    -- so a spectator's 0 would otherwise pass the ownership equality below.
                    local farmId = type(args) == "table" and args[1] or nil
                    if type(farmId) ~= "number" or farmId <= 0 then return end
                    -- Ownership: buying a level is not an admin act (adminOnly stays false),
                    -- but a client may only buy for a farm it belongs to. Without this a
                    -- client on a server could send ACTION_BUY carrying another farm's id
                    -- and spend that farm's money. The requester's userId is resolved by
                    -- NetworkSync; require it to map to the target farm.
                    local farm = g_farmManager ~= nil and g_farmManager:getFarmByUserId(userId) or nil
                    if farm == nil or farm.farmId ~= farmId then
                        PSLogger.warning("ACTION_BUY rejected: userId %s is not a member of farm %s",
                            tostring(userId), tostring(farmId))
                        return
                    end
                    self:_doPurchase(farmId)
                end,
            })
        end
        bound = true
    end

    -- The Co-Op disease flush (C2) rides the same action channel (member flush +
    -- admin-gated clear). Registered once NetworkSync is present; update() retries.
    self:bindDiseaseFlush()

    local hub = self:_getSettingsHub()
    if hub ~= nil then
        hub:registerModule("ProStaffCoOp", {
            selfPersisted = true,
            -- The hub does not restore a selfPersisted module: it shows the value this mod loaded.
            read = function(key) return self.settings[key] end,
            adminSettings = {
                { id = "enabled", type = "bool", default = true, adminOnly = true, label = "Pro Staff Co-Op Enabled" },
                { id = "baseCost", type = "int", default = ProStaffConstants.DEFAULT_BASE_COST,
                  min = ProStaffManager.SETTING_RANGES.baseCost.min, max = ProStaffManager.SETTING_RANGES.baseCost.max, adminOnly = true,
                  label = "Level Base Cost" },
                { id = "subscriptionFeeEnabled", type = "bool", default = false, adminOnly = true,
                  label = "Agronomy Report Sub Fee" },
                { id = "agronomyFee", type = "int", default = ProStaffConstants.AGRONOMY_FEE.DEFAULT,
                  min = ProStaffManager.SETTING_RANGES.agronomyFee.min, max = ProStaffManager.SETTING_RANGES.agronomyFee.max, adminOnly = true,
                  label = "Agronomy Fee (per month)" },
                { id = "experimentalSystems", type = "bool", default = false, adminOnly = true,
                  label = "Experimental Systems" },
            },
            onChange = function(key, value)
                if key == "enabled" then self.settings.enabled = value ~= false
                elseif key == "baseCost" then self.settings.baseCost = clampInt(value, ProStaffManager.SETTING_RANGES.baseCost, self.settings.baseCost)
                elseif key == "subscriptionFeeEnabled" then self.settings.subscriptionFeeEnabled = value ~= false
                elseif key == "agronomyFee" then self.settings.agronomyFee = clampInt(value, ProStaffManager.SETTING_RANGES.agronomyFee, self.settings.agronomyFee)
                elseif key == "experimentalSystems" then self.settings.experimentalSystems = value ~= false end
            end,
        })
        bound = true
    end

    if bound then self.bedrockBound = true end
end

-- =========================================================
-- Serialization
-- =========================================================

function ProStaffManager:_serialize()
    local out = {}
    for farmId, rec in pairs(self.farms) do
        out[tostring(farmId)] = { level = rec.level, investmentTotal = rec.investmentTotal,
                                  membershipActive = rec.membershipActive ~= false }
    end
    -- The last settled month of each monthly accrual (underscore key: not a farm).
    local ls = {}
    for key, v in pairs(self.lastSettled) do ls[key] = { day = v.day, dpp = v.dpp } end
    out._lastSettled = ls
    return out
end

function ProStaffManager:_deserialize(data)
    if type(data) ~= "table" then return end
    for key, s in pairs(data) do
        if key == "_lastSettled" then
            self:_restoreLastSettled(s)
        else
            local farmId = tonumber(key) or key
            self.farms[farmId] = { level = s.level or 0, investmentTotal = s.investmentTotal or 0,
                                   membershipActive = s.membershipActive ~= false, levelHistory = {} }
        end
    end
end

--- Two restore paths (ledger record, own file) can both hold a stamp: the later day wins.
function ProStaffManager:_keepLaterSettled(key, day, dpp)
    if type(day) ~= "number" then return end
    local cur = self.lastSettled[key]
    if cur == nil or day > cur.day then
        self.lastSettled[key] = { day = day, dpp = tonumber(dpp) }
    end
end

function ProStaffManager:_restoreLastSettled(ls)
    if type(ls) ~= "table" then return end
    for _, key in ipairs({ "fee", "rebate" }) do
        local v = ls[key]
        self:_keepLaterSettled(key, v and v.day, v and v.dpp)
    end
end

-- The admin settings as a plain table (ledger module and own file carry the same view).
-- Clamped as a load clamps, so an out-of-range or nil value (a console write) cannot make
-- the own-file write throw and skip the farm records.
function ProStaffManager:_serializeSettings()
    local s = self.settings
    local d = ProStaffManager.defaultSettings()
    local R = ProStaffManager.SETTING_RANGES
    return { enabled = s.enabled ~= false, baseCost = clampInt(s.baseCost, R.baseCost, d.baseCost),
             subscriptionFeeEnabled = s.subscriptionFeeEnabled == true,
             agronomyFee = clampInt(s.agronomyFee, R.agronomyFee, d.agronomyFee),
             experimentalSystems = s.experimentalSystems == true }
end

-- Apply a saved settings table. Nothing saved (an old save, or a ledger with no block) means
-- the defaults: the manager is built once per process, so the previous save's values must not
-- carry over. A value out of range loads at the nearest limit.
function ProStaffManager:_applySettings(data)
    local d = ProStaffManager.defaultSettings()
    local new = d
    if type(data) == "table" then
        local R = ProStaffManager.SETTING_RANGES
        new = {
            enabled = data.enabled ~= false,
            baseCost = clampInt(data.baseCost, R.baseCost, d.baseCost),
            subscriptionFeeEnabled = data.subscriptionFeeEnabled == true,
            agronomyFee = clampInt(data.agronomyFee, R.agronomyFee, d.agronomyFee),
            experimentalSystems = data.experimentalSystems == true,
        }
    end
    -- In place: whoever holds self.settings keeps the live table.
    for k, v in pairs(new) do self.settings[k] = v end
end

function ProStaffManager:_onWriteState()
    local arr = {}
    for farmId, rec in pairs(self.farms) do
        arr[#arr + 1] = tostring(farmId)
        arr[#arr + 1] = rec.level or 0
    end
    return arr
end

function ProStaffManager:_onReadState(arr)
    if type(arr) ~= "table" then return end
    local i = 1
    while i + 1 <= #arr do
        local farmId = tonumber(arr[i]) or arr[i]
        local rec = self:_getFarmRecord(farmId)
        rec.level = arr[i + 1]
        i = i + 2
    end
end

-- =========================================================
-- Own-file persistence fallback (only when StateLedger absent)
-- =========================================================

function ProStaffManager:_savePath()
    if g_currentMission == nil or g_currentMission.missionInfo == nil
        or g_currentMission.missionInfo.savegameDirectory == nil then return nil end
    return g_currentMission.missionInfo.savegameDirectory .. "/FS25_ProStaffCoOp.xml"
end

function ProStaffManager:_saveOwnFile()
    local path = self:_savePath()
    if path == nil then return end
    local xml = XMLFile.create("ps_SaveXML", path, "proStaff")
    if xml == nil then return end
    for _, key in ipairs({ "fee", "rebate" }) do
        local v = self.lastSettled[key]
        xml:setInt("proStaff#" .. key .. "Day", v ~= nil and math.floor(v.day) or -1)
        xml:setInt("proStaff#" .. key .. "Dpp", (v ~= nil and v.dpp ~= nil) and math.floor(v.dpp) or -1)
    end
    local i = 0
    for farmId, rec in pairs(self.farms) do
        local key = string.format("proStaff.farm(%d)", i)
        xml:setInt(key .. "#id", tonumber(farmId) or 0)
        xml:setInt(key .. "#level", rec.level or 0)
        xml:setInt(key .. "#investment", math.floor(rec.investmentTotal or 0))
        xml:setBool(key .. "#membershipActive", rec.membershipActive ~= false)
        i = i + 1
    end
    local st = self:_serializeSettings()
    xml:setBool("proStaff.settings#enabled", st.enabled)
    xml:setInt("proStaff.settings#baseCost", st.baseCost)
    xml:setBool("proStaff.settings#subscriptionFeeEnabled", st.subscriptionFeeEnabled)
    xml:setInt("proStaff.settings#agronomyFee", st.agronomyFee)
    xml:setBool("proStaff.settings#experimentalSystems", st.experimentalSystems)
    xml:save()
    xml:delete()
end

function ProStaffManager:_loadOwnFile()
    self:_applySettings(nil)   -- no file, or a file with no settings element: the defaults
    local path = self:_savePath()
    if path == nil then return end
    local ok, xml = pcall(XMLFile.loadIfExists, "ps_SaveXML", path, "proStaff")
    if not ok or xml == nil then
        if not ok then PSLogger.warning("XML load failed for %s: %s", path, tostring(xml)) end
        return
    end
    pcall(function()
        for _, key in ipairs({ "fee", "rebate" }) do
            local day = xml:getInt("proStaff#" .. key .. "Day", -1)
            local dpp = xml:getInt("proStaff#" .. key .. "Dpp", -1)
            if day >= 0 then self:_keepLaterSettled(key, day, dpp >= 1 and dpp or nil) end
        end
    end)
    local iterOk, iterErr = pcall(function()
        xml:iterate("proStaff.farm", function(_, key)
            local id = xml:getInt(key .. "#id", nil)
            if id ~= nil then
                self.farms[id] = { level = xml:getInt(key .. "#level", 0),
                                   investmentTotal = xml:getInt(key .. "#investment", 0),
                                   membershipActive = xml:getBool(key .. "#membershipActive", true), levelHistory = {} }
            end
        end)
        if xml:hasProperty("proStaff.settings#enabled") then
            self:_applySettings({
                enabled = xml:getBool("proStaff.settings#enabled", true),
                baseCost = xml:getInt("proStaff.settings#baseCost", nil),
                subscriptionFeeEnabled = xml:getBool("proStaff.settings#subscriptionFeeEnabled", false),
                agronomyFee = xml:getInt("proStaff.settings#agronomyFee", nil),
                experimentalSystems = xml:getBool("proStaff.settings#experimentalSystems", false),
            })
        end
    end)
    if not iterOk then
        PSLogger.warning("XML iterate failed for %s: %s", path, tostring(iterErr))
    end
    xml:delete()
end

-- =========================================================
-- Console
-- =========================================================

function ProStaffManager:consoleCommandBuy()
    local farmId = self:_resolveFarm(nil)
    local rec = self:_getFarmRecord(farmId)
    local before = rec.level
    local ok = self:buyLevel(farmId)
    if ok and self:_isServer() then
        return string.format("Farm %d: L%d -> L%d", farmId, before, rec.level)
    elseif ok then
        return "Purchase requested from the server."
    end
    return "Purchase failed (funds, max level, or disabled)."
end

function ProStaffManager:consoleCommandStatus()
    local lines = {}
    table.insert(lines, string.format("ProStaff: %s, pfActive=%s, farms=%d, baseCost=%d, bedrock=%s",
        self.settings.enabled and "enabled" or "disabled", tostring(self.pfActive),
        self:_countFarms(), self.settings.baseCost, tostring(self.bedrockBound)))
    -- Theme 1: say where the monthly fee and rebate clock comes from (timeguard | calendar | none).
    table.insert(lines, string.format("  clock=%s%s", tostring(self.clockSource or "none"),
        self.clockSource == "calendar" and " (no Time Guard: game calendar message)" or ""))
    for farmId, rec in pairs(self.farms) do
        local nextCost = self:getNextLevelCost(farmId)
        table.insert(lines, string.format("  farm %s: L%d (%s), invested=%d, next=%s",
            tostring(farmId), rec.level, ProStaffConstants.LEVEL_NAMES[rec.level] or "-",
            math.floor(rec.investmentTotal or 0), nextCost ~= nil and tostring(nextCost) or "MAX"))
    end
    return table.concat(lines, "\n")
end
