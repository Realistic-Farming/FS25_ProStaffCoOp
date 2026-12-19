-- ps_clock_fallback_test.lua - THEME 1 CLOCK: ProStaff without Time Guard (PS-E6).
--
-- The fleet rebate (level 14 and up) and the optional agronomy fee settled only through
-- Time Guard accruals: without Time Guard they never settled, and nothing said so.
-- They now settle from the game's own PERIOD_CHANGED message, one settle per game month
-- crossed, and a Time Guard that arrives later takes over. Every row drives the real
-- ProStaffManager:update (the per-frame bind) and publishes the engine message; no row
-- calls a settle handler directly. Nothing here reads real time.
--
--!load: src/ProStaffConstants.lua, src/OptionScalingResolver.lua, src/ProStaffManager.lua, src/ProStaffAPI.lua, src/ProStaffDiseaseFlush.lua

local REBATE = ProStaffConstants.L14_FLEET_REBATE

local env = { currentMonotonicDay = 61, currentDay = 61, daysPerPeriod = 3 }
g_currentMission = { _isServer = true, environment = env, money = {} }
function g_currentMission:getIsServer() return self._isServer end
function g_currentMission:addMoney(amount, farmId) self.money[#self.money + 1] = { amount = amount, farmId = farmId } end
MoneyType = { OTHER = 1 }
g_timeGuard = nil

MessageType = { PERIOD_CHANGED = "PERIOD_CHANGED" }
local subs = {}
g_messageCenter = {
  subscribe = function(_, msg, fn, target) subs[#subs + 1] = { msg = msg, fn = fn, target = target } end,
  unsubscribe = function(_, msg, target)
    for i = #subs, 1, -1 do if subs[i].msg == msg and subs[i].target == target then table.remove(subs, i) end end
  end,
  publish = function(_, msg, ...)
    local list = {}
    for _, s in ipairs(subs) do if s.msg == msg then list[#list + 1] = s end end
    for _, s in ipairs(list) do s.fn(s.target, ...) end
  end,
}
local function subCount(target)
  local n = 0
  for _, s in ipairs(subs) do if s.target == target then n = n + 1 end end
  return n
end
local infoLines = {}
PSLogger.info = function(fmt, ...) local ok, s = pcall(string.format, fmt, ...); infoLines[#infoLines + 1] = ok and s or tostring(fmt) end
local function noticeCount()
  local n = 0
  for _, l in ipairs(infoLines) do if string.find(l, "Time Guard not found", 1, true) then n = n + 1 end end
  return n
end

local function newMgr()
  for i = #subs, 1, -1 do table.remove(subs, i) end   -- a fresh mission: the old manager's subscriptions are gone
  local m = ProStaffManager.new()
  m.farms[1] = { level = 14, investmentTotal = 0, levelHistory = {}, membershipActive = true }
  m.farms[2] = { level = 5,  investmentTotal = 0, levelHistory = {}, membershipActive = true }
  return m
end
local function setDay(d) env.currentMonotonicDay = d; env.currentDay = d end
local function publishPeriod() g_messageCenter:publish(MessageType.PERIOD_CHANGED) end
local function moneyFor(farmId)
  local sum = 0
  for _, e in ipairs(g_currentMission.money) do if e.farmId == farmId then sum = sum + e.amount end end
  return sum
end
local function clearMoney() g_currentMission.money = {} end

-- ══════════════════════════════════════════════════════════
-- A: no Time Guard: the rebate binds the game calendar and says so
-- ══════════════════════════════════════════════════════════
local m = newMgr()
T.eq("A0 [reached: no Time Guard in this world]", m:_getTimeGuard(), nil)
T.eq("A1 before the first frame nothing is bound", subCount(m), 0)
m:update(16)
T.eq("A2 the first frame binds the period message", subCount(m), 1)
T.eq("A3 the clock source is the game calendar", m.clockSource, "calendar")
T.eq("A4 the mod says it runs without Time Guard, once", noticeCount(), 1)
for _ = 1, 5 do m:update(16) end
T.eq("A5 more frames do not stack subscriptions", subCount(m), 1)
T.eq("A6 and do not repeat the notice", noticeCount(), 1)
T.ok("A7 proStaffStatus names the clock source", string.find(m:consoleCommandStatus(), "clock=calendar", 1, true) ~= nil)

local m1 = m
-- ══════════════════════════════════════════════════════════
-- B: the monthly rebate settles from PERIOD_CHANGED
-- ══════════════════════════════════════════════════════════
publishPeriod()
T.eq("B1 a month message pays the L14 fleet rebate", moneyFor(1), REBATE)
T.eq("B2 a farm below L14 gets nothing", moneyFor(2), 0)
clearMoney()
setDay(61 + 3 * 4)                              -- a sleep skips four months of 3 days; one message arrives
publishPeriod()
T.eq("B3 a skip of four months pays four rebates, not one", moneyFor(1), 4 * REBATE)
clearMoney()
setDay(61 + 3 * 4 + 1)                          -- same month still: no second pay
T.eq("B4 days inside a month pay nothing (no message)", moneyFor(1), 0)

-- the same game month length on any days-per-month setting: a month is a message, not a day count
clearMoney()
env.daysPerPeriod = 28
setDay(61 + 3 * 4 + 28 * 2)
publishPeriod()
T.ok("B5 [reached: months at 28 days a month pay too]", moneyFor(1) > 0)
env.daysPerPeriod = 3

-- ══════════════════════════════════════════════════════════
-- C: the agronomy fee follows its setting
-- ══════════════════════════════════════════════════════════
local mFee = newMgr()
mFee.farms[1].level = ProStaffConstants.FLAGS.hasForecastAccess
mFee.farms[2].level = 1
mFee:update(16)
clearMoney()
mFee.settings.subscriptionFeeEnabled = false
setDay(env.currentMonotonicDay + 3)
publishPeriod()
T.eq("C1 fee off: no fee", moneyFor(1), 0)
mFee.settings.subscriptionFeeEnabled = true
mFee.settings.agronomyFee = 800
setDay(env.currentMonotonicDay + 3)
publishPeriod()
T.eq("C2 fee on: a farm at the forecast level pays the monthly fee", moneyFor(1), -800)
T.eq("C3 a farm below the forecast level pays none", moneyFor(2), 0)

-- ══════════════════════════════════════════════════════════
-- D: Time Guard present: it is the clock, the fallback never binds
-- ══════════════════════════════════════════════════════════
local accruals = {}
local tg = {
  registerAccrual = function(_, id, spec) accruals[id] = spec end,
  unregisterAccrual = function(_, id) accruals[id] = nil end,
}
g_timeGuard = tg
local before = noticeCount()
local m2 = newMgr()
m2:update(16)
T.ok("D1 the fleet rebate is a Time Guard accrual", accruals["ProStaffCoOp_fleetRebate"] ~= nil)
T.ok("D2 the agronomy fee is a Time Guard accrual", accruals["ProStaffCoOp_agronomyFee"] ~= nil)
T.eq("D3 no game message is bound", subCount(m2), 0)
T.eq("D4 the clock source is Time Guard", m2.clockSource, "timeguard")
T.eq("D5 no 'not found' notice when Time Guard is there", noticeCount(), before)
clearMoney()
setDay(env.currentMonotonicDay + 3)
publishPeriod()
T.eq("D6 a game message pays nothing (Time Guard settles)", moneyFor(1), 0)

-- ══════════════════════════════════════════════════════════
-- E: Time Guard arrives after the fallback started: hand over, no double pay
-- ══════════════════════════════════════════════════════════
g_timeGuard = nil
for k in pairs(accruals) do accruals[k] = nil end
local m3 = newMgr()
m3:update(16)
T.eq("E1 [reached: the fallback is bound]", m3.clockSource, "calendar")
g_timeGuard = tg
m3:update(16)
T.eq("E2 Time Guard takes over", m3.clockSource, "timeguard")
T.eq("E3 the game message is released", subCount(m3), 0)
T.ok("E4 the accruals are registered", accruals["ProStaffCoOp_fleetRebate"] ~= nil)
clearMoney()
setDay(env.currentMonotonicDay + 3)
publishPeriod()
T.eq("E5 after hand-over a period message does not pay", moneyFor(1), 0)
g_timeGuard = nil

-- ══════════════════════════════════════════════════════════
-- F: gates and teardown
-- ══════════════════════════════════════════════════════════
local m4 = newMgr()
m4:update(16)
clearMoney()
g_currentMission._isServer = false
setDay(env.currentMonotonicDay + 3)
publishPeriod()
T.eq("F1 a client pays no rebate from the message", moneyFor(1), 0)
g_currentMission._isServer = true
m4:onMissionDelete()
T.eq("F2 mission delete releases the message", subCount(m4), 0)
T.eq("F3 and clears the bound flag so the next mission binds again", m4.clockFallbackBound, false)
m4:update(16)
T.eq("F4 the next mission binds the calendar again", subCount(m4), 1)

-- ══════════════════════════════════════════════════════════
-- G: edges (and the hand-over that fails)
-- ══════════════════════════════════════════════════════════
local m5 = newMgr()
local savedMC = g_messageCenter
g_messageCenter = nil
local ok = pcall(function() m5:update(16) end)
T.ok("G1 no message center: the frame does not throw", ok and m5.clockSource == "none")
g_messageCenter = savedMC

local m6 = newMgr()
m6:update(16)
clearMoney()
env.daysPerPeriod = 0                           -- bad value: a month of 1 day, no divide by zero
setDay(500)
publishPeriod()
setDay(502)
publishPeriod()
T.eq("G2 days per month 0: no month index, each message is one month (not one per day)", moneyFor(1), REBATE * 2)
env.daysPerPeriod = 3
local m7 = newMgr()
m7:update(16)
setDay(100)
publishPeriod()                                  -- last month index 33
clearMoney()
env.currentMonotonicDay = nil                    -- a mission with only currentDay
env.currentDay = 112                             -- month index 37: four months on
publishPeriod()
T.eq("G3 a mission without currentMonotonicDay reads currentDay (four months, four rebates)", moneyFor(1), 4 * REBATE)

-- a month length that changes between two messages restarts the count: one month, not a guess
local m8 = newMgr()
m8:update(16)
env.daysPerPeriod = 15
setDay(100)
publishPeriod()
clearMoney()
env.daysPerPeriod = 3
setDay(400)
publishPeriod()
T.eq("G4 a changed days per month pays one month for the message", moneyFor(1), REBATE)
env.daysPerPeriod = 3

-- Time Guard whose accrual registration fails: the calendar clock keeps running
local m9 = newMgr()
m9:update(16)
g_timeGuard = { registerAccrual = function() error("register failed") end }
m9:update(16)
T.eq("G5 a failing Time Guard leaves the calendar clock bound", m9.clockSource, "calendar")
T.eq("G6 and the message subscription is kept", subCount(m9), 1)
g_timeGuard = nil
m9:onMissionDelete()
T.eq("G7 mission delete resets the clock source", m9.clockSource, "none")

-- a mission torn down while Time Guard is the clock reports no clock
g_timeGuard = tg
local m10 = newMgr()
m10:update(16)
T.eq("G8 [reached: Time Guard is the clock]", m10.clockSource, "timeguard")
m10:onMissionDelete()
T.eq("G9 mission delete resets the clock source", m10.clockSource, "none")
g_timeGuard = nil

-- ══════════════════════════════════════════════════════════
-- J: no double pay. Months paid from the calendar are saved; a Time Guard installed
-- later cannot pay them again, whatever cursor it brings.
-- ══════════════════════════════════════════════════════════
local savedXMLFile = XMLFile
local DISK = {}
local XF = {}
XF.__index = XF
XMLFile = {}
function XMLFile.create(_, path, _) return setmetatable({ path = path, data = {} }, XF) end
function XMLFile.loadIfExists(_, path, _)
  if DISK[path] == nil then return nil end
  local copy = {}
  for k, v in pairs(DISK[path]) do copy[k] = v end
  return setmetatable({ path = path, data = copy }, XF)
end
function XF:setString(k, v) self.data[k] = tostring(v) end
function XF:setInt(k, v)    self.data[k] = math.floor(v) end
function XF:setBool(k, v)   self.data[k] = (v and true or false) end
function XF:getString(k, d) local v = self.data[k]; if v == nil then return d end return tostring(v) end
function XF:getInt(k, d)    local v = self.data[k]; if v == nil then return d end return math.floor(tonumber(v)) end
function XF:getBool(k, d)   local v = self.data[k]; if v == nil then return d end return v == true end
function XF:save()
  local snap = {}
  for k, v in pairs(self.data) do snap[k] = v end
  DISK[self.path] = snap
end
function XF:delete() end
function XF:iterate(base, fn)
  local i = 0
  while true do
    local prefix = string.format("%s(%d)#", base, i)
    local found = false
    for k in pairs(self.data) do
      if k:sub(1, #prefix) == prefix then found = true break end
    end
    if not found then break end
    fn(i + 1, string.format("%s(%d)", base, i))
    i = i + 1
  end
end
g_currentMission.missionInfo = { savegameDirectory = "savegameJ" }

g_timeGuard = nil
env.daysPerPeriod = 3
setDay(1000)
local mj = newMgr()
mj.farms[1].level = ProStaffConstants.FLAGS.hasForecastAccess
mj.farms[1].level = 14
mj.settings.subscriptionFeeEnabled = true
mj:update(16)
clearMoney()
publishPeriod()
setDay(1006)
publishPeriod()                                 -- two months on (month length 3)
T.eq("J0 [reached: the calendar paid the months]", moneyFor(1), 3 * (REBATE - mj.settings.agronomyFee))
T.eq("J1 the rebate remembers its last settled day", ((mj.lastSettled or {}).rebate or {}).day, 1006)
T.eq("J2 and the fee does too", ((mj.lastSettled or {}).fee or {}).day, 1006)
mj:_saveOwnFile()
local ledgerRec = mj:_serialize()

-- later: Time Guard installed, with a cursor claiming 24 months
local tgAcc = {}
g_timeGuard = {
  registerAccrual = function(_, id, spec) tgAcc[id] = spec end,
  unregisterAccrual = function() end,
}
local function afterLoad(loader)
  local mk = newMgr()
  mk.farms = {}
  loader(mk)
  mk.farms[1] = mk.farms[1] or { level = 14, investmentTotal = 0, levelHistory = {}, membershipActive = true }
  mk.farms[1].level = 14
  mk.settings.subscriptionFeeEnabled = true
  mk:update(16)
  return mk
end
local mk = afterLoad(function(m) m:_loadOwnFile() end)
T.eq("J3 the own file carries the last settled months", ((mk.lastSettled or {}).rebate or {}).day, 1006)
T.ok("J4 [reached: Time Guard is the clock after the reload]", mk.clockSource == "timeguard" and tgAcc["ProStaffCoOp_fleetRebate"] ~= nil)
clearMoney()
tgAcc["ProStaffCoOp_fleetRebate"].onSettle({ boundariesCrossed = 24 })
tgAcc["ProStaffCoOp_agronomyFee"].onSettle({ boundariesCrossed = 24 })
T.eq("J5 Time Guard cannot pay months the calendar already paid", moneyFor(1), 0)
setDay(1009)
tgAcc["ProStaffCoOp_fleetRebate"].onSettle({ boundariesCrossed = 24 })
tgAcc["ProStaffCoOp_agronomyFee"].onSettle({ boundariesCrossed = 24 })
T.eq("J6 the one new month pays once (rebate and fee), not 24 times", moneyFor(1), REBATE - mk.settings.agronomyFee)
tgAcc["ProStaffCoOp_fleetRebate"].onSettle({ boundariesCrossed = 1 })
T.eq("J7 a repeat in the same month pays nothing", moneyFor(1), REBATE - mk.settings.agronomyFee)

-- the ledger record carries the same state (and a farm loop does not read it as a farm)
local ml = afterLoad(function(m) m:_deserialize(ledgerRec) end)
T.eq("J8 the ledger record carries the last settled months", ((ml.lastSettled or {}).fee or {}).day, 1006)
T.eq("J9 and the underscore key is not a farm", ml.farms["_lastSettled"], nil)
setDay(1006)
clearMoney()
tgAcc["ProStaffCoOp_fleetRebate"].onSettle({ boundariesCrossed = 24 })
T.eq("J10 the ledger-restored guard blocks the same months", moneyFor(1), 0)

-- a month length that changed since: one month, not a guess
env.daysPerPeriod = 28
setDay(1006 + 28 * 5)
clearMoney()
tgAcc["ProStaffCoOp_fleetRebate"].onSettle({ boundariesCrossed = 9 })
T.eq("J11 a changed days per month counts one month", moneyFor(1), REBATE)
env.daysPerPeriod = 3

-- an old own file (no saved months) pays what Time Guard claims, as before; fee off still stamps
DISK["savegameJ/FS25_ProStaffCoOp.xml"]["proStaff#rebateDay"] = nil
DISK["savegameJ/FS25_ProStaffCoOp.xml"]["proStaff#feeDay"] = nil
local mo = afterLoad(function(m) m:_loadOwnFile() end)
T.eq("J12 an old own file loads with no saved month", (mo.lastSettled or {}).rebate, nil)
local mf = newMgr()
mf:update(16)
mf.settings.subscriptionFeeEnabled = false
setDay(2000)
tgAcc["ProStaffCoOp_agronomyFee"].onSettle({ boundariesCrossed = 1 })
T.eq("J13 a month with the fee off is still recorded (a later switch-on cannot pay it)", ((mf.lastSettled or {}).fee or {}).day, 2000)

-- a closed mission leaves no stamp for the next save; two restore paths keep the later day
mf:onMissionDelete()
T.eq("J14 mission delete clears the saved months", next(mf.lastSettled), nil)
local mg = newMgr()
mg:_restoreLastSettled({ fee = { day = 1500, dpp = 3 } })
mg:_restoreLastSettled({ fee = { day = 900, dpp = 3 } })
T.eq("J15 an older stamp does not replace a later one", mg.lastSettled.fee.day, 1500)
mg:_restoreLastSettled({ fee = { day = 1600, dpp = 3 } })
T.eq("J16 a later stamp replaces an older one", mg.lastSettled.fee.day, 1600)
g_timeGuard = nil
XMLFile = savedXMLFile
