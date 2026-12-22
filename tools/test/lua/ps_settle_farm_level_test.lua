-- ps_settle_farm_level_test.lua - the monthly fee and the fleet rebate follow the farm's
-- effective level (PS-T4).
--
-- _settleAgronomyFee and _settleFleetRebate read rec.level directly. The getters read
-- _farmLevel, which is 0 when the admin switched the Co-Op off or the farm left it
-- (membershipActive == false). So a farm that left the Co-Op still paid the agronomy fee
-- and still got the fleet rebate, and a Co-Op switched off still paid the rebate. Every
-- row drives the real entry, ProStaffManager:onFallbackPeriod through the game's
-- PERIOD_CHANGED message (the path that runs without Time Guard), and reads the money
-- the mission was asked to move.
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
  unsubscribe = function() end,
  publish = function(_, msg, ...)
    for _, s in ipairs(subs) do if s.msg == msg then s.fn(s.target, ...) end end
  end,
}

local function newMgr(farms)
  for i = #subs, 1, -1 do table.remove(subs, i) end
  g_currentMission.money = {}
  local m = ProStaffManager.new()
  m.settings.subscriptionFeeEnabled = true
  for id, spec in pairs(farms) do
    m.farms[id] = { level = spec.level, investmentTotal = 0, levelHistory = {}, membershipActive = spec.active ~= false }
  end
  m:update(16)   -- the first frame binds the period message
  return m
end
local function month() g_messageCenter:publish(MessageType.PERIOD_CHANGED) end
local function moneyFor(farmId)
  local sum, n = 0, 0
  for _, e in ipairs(g_currentMission.money) do
    if e.farmId == farmId then sum = sum + e.amount; n = n + 1 end
  end
  return sum, n
end
local FEE = ProStaffManager.new().settings.agronomyFee

-- A: a member farm at L14 with the Co-Op on: the rebate and the fee both settle
local m = newMgr({ [1] = { level = 14 } })
month()
T.eq("A1 [reached: control] a member L14 farm nets rebate minus fee", moneyFor(1), REBATE - FEE)
T.eq("A2 [reached: control] two money moves (fee and rebate)", select(2, moneyFor(1)), 2)

-- B: the farm left the Co-Op (membershipActive == false): nothing moves
m = newMgr({ [1] = { level = 14, active = false } })
month()
T.eq("B1 a farm that left the Co-Op gets no rebate and pays no fee", moneyFor(1), 0)
T.eq("B2 and no money call is made at all", select(2, moneyFor(1)), 0)

-- C: the admin switched the Co-Op off: no rebate (the fee was already gated)
m = newMgr({ [1] = { level = 14 } })
m.settings.enabled = false
month()
T.eq("C1 a Co-Op that is off pays no rebate", moneyFor(1), 0)
T.eq("C2 and charges no fee", select(2, moneyFor(1)), 0)

-- D: the fee alone, at L7, for a farm that left the Co-Op
m = newMgr({ [1] = { level = 7, active = false }, [2] = { level = 7 } })
month()
T.eq("D1 a farm at L7 that left the Co-Op pays no fee", moneyFor(1), 0)
T.eq("D2 a member farm at L7 still pays the fee", moneyFor(2), -FEE)

-- E: farms are judged one by one, and a rejoin restores both
m = newMgr({ [1] = { level = 14, active = false }, [2] = { level = 14 }, [3] = { level = 6 }, [4] = { level = 13 } })
month()
T.eq("E1 the farm that left gets nothing", moneyFor(1), 0)
T.eq("E2 the member farm gets rebate minus fee", moneyFor(2), REBATE - FEE)
T.eq("E3 a farm below the fee level gets nothing", moneyFor(3), 0)
m.farms[1].membershipActive = true
g_currentMission.money = {}
env.currentMonotonicDay = 64                     -- a second month really passes (the settled-month stamp refuses the same day twice)
month()
env.currentMonotonicDay = 61
T.eq("E3b a farm at L13 pays the fee and gets no rebate", moneyFor(4), -FEE)
T.eq("E4 after a rejoin the farm settles again", moneyFor(1), REBATE - FEE)

-- F: a skip of several months scales the member and still skips the non-member
m = newMgr({ [1] = { level = 14, active = false }, [2] = { level = 14 } })
month()                                          -- the first month message sets the cursor
g_currentMission.money = {}
env.currentMonotonicDay = 61 + 3 * 4             -- four months of 3 days pass in one message
month()
env.currentMonotonicDay = 61
T.eq("F1 a multi-month settle leaves a non-member at zero", moneyFor(1), 0)
T.eq("F2 a multi-month settle pays the member for every month", moneyFor(2), 4 * (REBATE - FEE))

-- G: a record under id 0 is not read as the local farm (the getters turn 0 into the local farm)
m = newMgr({ [1] = { level = 14 } })
m.farms[0] = { level = 14, investmentTotal = 0, levelHistory = {}, membershipActive = true }
month()
T.eq("G1 [reached: farm 1 settled] the member farm settles", moneyFor(1), REBATE - FEE)
T.eq("G2 a record under id 0 moves no money", select(2, moneyFor(0)), 0)
