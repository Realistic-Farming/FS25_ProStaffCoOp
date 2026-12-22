-- PS-41-flush_no_control_test.lua - the disease flush and a disease no product controls.
--
-- Soil Fertilizer's scout report now carries recommend.noControl (SoilFertilizer #1261) when even
-- the best product is under the control floor (lucerne verticillium wilt, ergot). The flush used
-- to run a pass with that product anyway and bill the C5 fee for it. This bar goes through the
-- real flush entry (_doFarmFlush and requestFarmFlush) and the quote against a mock SF that
-- gates its report the way SF does: no recommendation until the field has been scouted.
--
-- The rules pinned here: on the treat path a field no product controls gets no pass and no fee,
-- the scout still happens first (it is what reveals the field and names the product), the fund
-- check stays against every diseased field, an SF without the flag and an unscouted field behave
-- as before, and the clear path (easy presets) still clears and bills every field.
--!load: src/ProStaffConstants.lua, src/OptionScalingResolver.lua, src/ProStaffManager.lua, src/ProStaffAPI.lua, src/ProStaffDiseaseFlush.lua

local m = ProStaffManager.new()
m.settings.enabled = true

local applied, cleared, scoutLog, debits = {}, {}, {}, {}
local fieldData = {}
local noControlDiseases = {}   -- disease id -> true: SF names no product that controls it
local explicitFalse = {}       -- disease id -> true: SF says noControl = false outright
local flagPresent = true       -- false models an older SF that has no noControl flag at all
local reportRaises = false

local function farmOwns(farmId, fieldId)
  if type(farmId) ~= "number" then return false end
  for _, id in ipairs(g_farmlandManager:getOwnedFarmlandIdsByFarmId(farmId)) do
    if id == fieldId then return true end
  end
  return false
end

local soilSystem = {
  fieldData = fieldData,
  getScoutReport = function(_, fieldId)
    if reportRaises then error("report raised") end
    local f = fieldData[fieldId]
    if not f or not f.activeDisease then
      return { fieldId = fieldId, enabled = true, discovered = false, pressure = (f and f.diseasePressure) or 0, tier = "none" }
    end
    if not f.discovered then
      return { fieldId = fieldId, enabled = true, discovered = false, pressure = f.diseasePressure, tier = "unknown" }
    end
    local rec = { best = "TEBUCONAZOLE", second = "PROPICONAZOLE", budget = "MANCOZEB" }
    if flagPresent and noControlDiseases[f.activeDisease] then
      rec = { best = "MANCOZEB", noControl = true }   -- best is still returned so readers that need an id keep working
    elseif flagPresent and explicitFalse[f.activeDisease] then
      rec.noControl = false
    end
    return { fieldId = fieldId, enabled = true, discovered = true, pressure = f.diseasePressure, tier = "mild",
             diseaseId = f.activeDisease, recommend = rec }
  end,
  scoutField = function(self, fieldId, farmId)
    scoutLog[#scoutLog + 1] = { fieldId = fieldId, farmId = farmId }
    if farmOwns(farmId, fieldId) then
      local f = fieldData[fieldId]
      if f then f.discovered = true end
    end
    return self:getScoutReport(fieldId)
  end,
  applyNamedFungicide = function(_, fieldId, chemId, opts)
    applied[#applied + 1] = { fieldId = fieldId, chemId = chemId, opts = opts }
    return true, "sf_treat_done", {}
  end,
  debugSetDisease = function(_, fieldId, pressure)
    cleared[#cleared + 1] = { fieldId = fieldId, pressure = pressure }
    return true, {}
  end,
}

local preset, dial = "realistic", 1.5
local hub = {
  getValue = function(_, mod, key)
    if mod ~= OptionScalingResolver.MODULE then return nil end
    if key == OptionScalingResolver.PRESET_KEY then return preset end
    if key == OptionScalingResolver.dialKey("economy") then return dial end
    if key == OptionScalingResolver.switchKey("economy") then return true end
    return nil
  end,
}

local balance = 50000
local mission = {
  getFarmId = function() return 1 end,
  getIsServer = function() return true end,
  addMoney = function(_, amount, farmId, moneyType)
    debits[#debits + 1] = { amount = amount, farmId = farmId, moneyType = moneyType }
  end,
  soilFertilityManager = { soilSystem = soilSystem },
  settingsHub = hub,
}
local prevMission, prevFarmland, prevFarm = g_currentMission, g_farmlandManager, g_farmManager
g_currentMission = mission
g_farmlandManager = { getOwnedFarmlandIdsByFarmId = function(_, farmId) if farmId == 1 then return { 101, 103, 105 } end return {} end }
g_farmManager = { getFarmById = function() return { money = balance, getBalance = function() return balance end } end }

-- Field 101: a disease a product controls (severity 60, fee 730 x 1.875 = 1368).
-- Field 103: verticillium wilt, no product controls it (severity 30, fee 490 x 1.875 = 918).
-- Field 105: ergot, no product controls it (severity 40, fee 570 x 1.875 = 1068).
local function reset()
  applied, cleared, scoutLog, debits = {}, {}, {}, {}
  noControlDiseases = { verticillium_wilt = true, ergot = true }
  explicitFalse = {}
  flagPresent, reportRaises, balance = true, false, 50000
  fieldData[101] = { activeDisease = "septoria_tritici", diseasePressure = 60, fungicideDaysLeft = 0 }
  fieldData[103] = { activeDisease = "verticillium_wilt", diseasePressure = 30, fungicideDaysLeft = 0 }
  fieldData[105] = { activeDisease = nil, diseasePressure = 5, fungicideDaysLeft = 0 }
  m.flushGuard = {}
end

local function setSpine(p, d) preset, dial = p, d end

-- the summary the flush hands back: treated / skipped / fee actually booked
local function fmtSum(s)
  if type(s) ~= "table" then return "nil" end
  return tostring(s.treated) .. "/" .. tostring(s.skipped) .. "/" .. tostring(s.fee)
end

-- ---- the treat path: a field no product controls gets no pass and no fee ----
setSpine("realistic", 1.5)
reset()
local ok, reason, sum = m:_doFarmFlush(1)
T.eq("N1 flush with one controllable and one uncontrollable field is ok", tostring(ok) .. "/" .. tostring(reason), "true/done")
T.eq("N1b the summary names what was done: 1 treated, 1 skipped, 1368 booked", fmtSum(sum), "1/1/1368")
T.eq("N2 only the controllable field gets a pass", #applied, 1)
T.eq("N3 that pass is field 101 with the reported product", applied[1].fieldId .. "/" .. applied[1].chemId, "101/TEBUCONAZOLE")
T.eq("N4 the pass is not charged by SF", applied[1].opts.charge, false)
T.eq("N5 one fee is booked", #debits, 1)
T.eq("N6 the fee is the controllable field only (1368), not 1368 + 918", debits[1].amount, -1368)
T.eq("N7 both fields were scouted, once each (the treat does not scout again)", #scoutLog, 2)
T.eq("N8 the uncontrollable field was still revealed by the scout", tostring(fieldData[103].discovered), "true")
T.eq("N9 the guard is released", m.flushGuard[1], nil)

-- every diseased field uncontrollable: nothing to pay for, nothing to run
reset()
fieldData[101].activeDisease = "ergot"
ok, reason, sum = m:_doFarmFlush(1)
T.eq("N10 all fields uncontrollable: the flush reports nocontrol", tostring(ok) .. "/" .. tostring(reason), "false/nocontrol")
T.eq("N10b the summary: 0 treated, 2 skipped, nothing booked", fmtSum(sum), "0/2/0")
T.eq("N11 no pass is run", #applied, 0)
T.eq("N12 no fee is booked", #debits, 0)
T.eq("N13 the fields were still scouted", #scoutLog, 2)

-- the entry a player's button reaches on the server or in single player
reset()
fieldData[101].activeDisease = "ergot"
ok, reason, sum = m:requestFarmFlush(1)
T.eq("N14 requestFarmFlush returns the same answer", tostring(ok) .. "/" .. tostring(reason), "false/nocontrol")
T.eq("N14b and the same summary (the note a player reads is built from it)", fmtSum(sum), "0/2/0")

-- three fields, two uncontrollable
reset()
fieldData[105] = { activeDisease = "ergot", diseasePressure = 40, fungicideDaysLeft = 0 }
ok, reason = m:_doFarmFlush(1)
T.eq("N15 two uncontrollable fields: still one pass", #applied, 1)
T.eq("N16 and one fee of 1368", #debits == 1 and debits[1].amount or "no fee", -1368)

-- ---- an older SoilFertilizer has no flag: behaves as before ----
reset()
flagPresent = false
ok, reason = m:_doFarmFlush(1)
T.eq("O1 no flag: both fields treated", #applied, 2)
T.eq("O2 no flag: both fees booked (1368 + 918)", debits[1] and debits[1].amount, -2286)
T.eq("O3 no flag: the result is done", tostring(ok) .. "/" .. tostring(reason), "true/done")

-- a report that says noControl = false outright is a field a product controls
reset()
explicitFalse = { late_blight = true }
fieldData[103].activeDisease = "late_blight"
ok, reason = m:_doFarmFlush(1)
T.eq("O7 noControl = false: both fields treated", #applied, 2)
T.eq("O8 noControl = false: the full fee", debits[1] and debits[1].amount, -2286)

-- a report that raises reads as 'a product controls it'
reset()
reportRaises = true
ok, reason = m:_doFarmFlush(1)
T.eq("O4 report raises: both fields treated as before", #applied, 2)
T.eq("O5 report raises: the full fee", debits[1] and debits[1].amount, -2286)

-- an SF with no getScoutReport at all
reset()
local savedReport = soilSystem.getScoutReport
soilSystem.getScoutReport = nil
T.eq("O6 no getScoutReport: no field reads uncontrollable", m:_noProductControls(103), false)
soilSystem.getScoutReport = savedReport

-- ---- an unscouted field names no product, so it is not skipped before the scout ----
reset()
local okU, valU = pcall(function() return m:_noProductControls(103) end)
T.eq("U1 unscouted uncontrollable field reads false, no error (no recommendation yet)", tostring(okU) .. "/" .. tostring(valU), "true/false")
fieldData[103].discovered = true
T.eq("U2 the same field once scouted reads true", m:_noProductControls(103), true)
T.eq("U3 a controllable scouted field reads false", (function() fieldData[101].discovered = true; return m:_noProductControls(101) end)(), false)

-- ---- the funds check stays against every diseased field, before any scout ----
reset()
balance = 2000   -- more than the 1368 the flush would bill, less than the 2286 ceiling
ok, reason = m:_doFarmFlush(1)
T.eq("F1 balance under the ceiling: denied on funds", tostring(ok) .. "/" .. tostring(reason), "false/funds")
T.eq("F2 denied before anything is scouted (the scout is part of what is paid for)", #scoutLog, 0)
T.eq("F3 no fee", #debits, 0)
T.eq("F4 no pass", #applied, 0)
balance = 50000

-- ---- the quote ----
reset()
local q = m:diseaseFlushQuote(1)
T.eq("Q1 unscouted: both fields quoted in full", q.totalCost, 2286)
T.eq("Q2 unscouted: treatedCount is every diseased field", q.treatedCount .. "/" .. q.diseasedCount, "2/2")
T.eq("Q3 unscouted: the uncontrollable field is not flagged yet", tostring(q.fields[2].noControl), "false")
fieldData[101].discovered = true
fieldData[103].discovered = true
q = m:diseaseFlushQuote(1)
T.eq("Q4 scouted: the uncontrollable field is flagged", q.fields[2].fieldId .. "/" .. tostring(q.fields[2].noControl), "103/true")
T.eq("Q5 scouted: its fee is 0", q.fields[2].fee, 0)
T.eq("Q6 scouted: it names no product", tostring(q.fields[2].chemId), "nil")
T.eq("Q7 scouted: the total is the controllable field only", q.totalCost, 1368)
T.eq("Q8 scouted: treatedCount 1 of 2", q.treatedCount .. "/" .. q.diseasedCount, "1/2")
T.eq("Q9 scouted: the controllable field keeps its product and fee", q.fields[1].chemId .. "/" .. q.fields[1].fee, "TEBUCONAZOLE/1368")
T.eq("Q10 the quote is a pure read: nothing booked or run", #debits + #applied, 0)

-- ---- the clear path (easy presets) clears and bills every field ----
setSpine("relaxed", 0.0)
reset()
fieldData[101].discovered = true
fieldData[103].discovered = true
q = m:diseaseFlushQuote(1)
T.eq("C1 clear quote: the uncontrollable field is not flagged", tostring(q.fields[2].noControl), "false")
T.eq("C2 clear quote: full fee (146 + 98)", q.totalCost, 244)
ok, reason, sum = m:_doFarmFlush(1)
T.eq("C3 clear flush ok", tostring(ok) .. "/" .. tostring(reason), "true/done")
T.eq("C3b clear summary: 2 treated, none skipped, 244 booked", fmtSum(sum), "2/0/244")
T.eq("C4 both fields cleared", #cleared, 2)
T.eq("C5 the full clear fee is booked", debits[1] and debits[1].amount, -244)
T.eq("C6 the clear path scouts nothing (as before)", #scoutLog, 0)

-- restore the prelude globals
g_currentMission, g_farmlandManager, g_farmManager = prevMission, prevFarmland, prevFarm
