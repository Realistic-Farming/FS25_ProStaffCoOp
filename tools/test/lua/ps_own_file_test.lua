-- ps_own_file_test.lua - the admin settings and farm membership survive a save and load.
--
-- Pro Staff registers its five admin settings with Settings Hub as selfPersisted ("the
-- companion saves them itself"), and the hub then skips them. Pro Staff saved none of them,
-- so every load started from the defaults: a Co-Op the admin turned off turned itself back
-- on, a changed level price returned to 260. Its own file also lacked membershipActive, so a
-- farm that left the Co-Op rejoined after a load. Every row goes through the real
-- onMissionLoaded, save(), the hub's onChange and the registered ledger functions, with a
-- fake XML file and a fake ledger and hub that keep what they are given.
--
--!load: src/ProStaffConstants.lua, src/OptionScalingResolver.lua, src/ProStaffManager.lua, src/ProStaffAPI.lua, src/ProStaffDiseaseFlush.lua

-- ── fake XMLFile: flat key store per path ─────────────────────────────────────
local files = {}
local XF = {}
XF.__index = XF
local function mk(path, fresh)
  local f = setmetatable({ path = path, kv = {} }, XF)
  if not fresh then for k, v in pairs(files[path]) do f.kv[k] = v end end
  return f
end
XMLFile = {
  create = function(_, path) return mk(path, true) end,
  loadIfExists = function(_, path) if files[path] == nil then return nil end return mk(path, false) end,
}
function XF:save() files[self.path] = {}; for k, v in pairs(self.kv) do files[self.path][k] = v end end
function XF:delete() end
for _, n in ipairs({ "Int", "Bool", "Float", "String" }) do
  XF["set" .. n] = function(self, k, v) self.kv[k] = v end
  XF["get" .. n] = function(self, k, d) local v = self.kv[k]; if v == nil then return d end return v end
end
function XF:hasProperty(k)
  for key in pairs(self.kv) do
    if key == k or key:sub(1, #k + 1) == k .. "#" or key:sub(1, #k + 1) == k .. "." or key:sub(1, #k + 1) == k .. "(" then return true end
  end
  return false
end
function XF:iterate(base, cb)
  local seen, order = {}, {}
  for key in pairs(self.kv) do
    local idx = key:match("^" .. base:gsub("%.", "%%.") .. "%((%d+)%)")
    if idx and not seen[idx] then seen[idx] = true; order[#order + 1] = tonumber(idx) end
  end
  table.sort(order)
  for n, idx in ipairs(order) do cb(n, base .. "(" .. idx .. ")") end
end

-- ── fake mission, ledger, hub ─────────────────────────────────────────────────
local isServer, isValid = true, true
local money = {}
local balance = 10 ^ 9
g_currentMission = {
  missionInfo = { savegameDirectory = "/save1", isValid = true },
  getIsServer = function() return isServer end,
  addMoney = function(_, amount, farmId) money[#money + 1] = { amount = amount, farmId = farmId } end,
}
g_farmManager = { getFarmById = function() return { getBalance = function() return balance end } end }
MoneyType = { OTHER = 1 }
g_messageCenter = nil

local SETTINGS_MOD = "ProStaffCoOp_Settings"
local ledger, hub
local function newWorld(withLedger)
  ledger = nil
  if withLedger then
    ledger = { mods = {}, order = {} }
    function ledger:registerModule(name, spec) self.mods[name] = spec; self.order[#self.order + 1] = name end
  end
  g_stateLedger = ledger
  hub = { mods = {} }
  function hub:registerModule(name, spec) self.mods[name] = spec end
  g_settingsHub = hub
end
local function ledgerSave()
  local blocks = {}
  for _, name in ipairs(ledger.order) do blocks[name] = ledger.mods[name].serialize() end
  return blocks
end
local function ledgerDeliver(blocks)
  for _, name in ipairs(ledger.order) do ledger.mods[name].deserialize(blocks[name]) end
end
local function hubRead(k) local r = hub.mods.ProStaffCoOp.read; if r == nil then return "no read function" end return r(k) end
local function hubSet(key, value) hub.mods.ProStaffCoOp.onChange(key, value) end
local function load()
  local m = ProStaffManager.new()
  m:onMissionLoaded()
  return m
end
local function freshSettings() return { enabled = true, baseCost = 260, subscriptionFeeEnabled = false, agronomyFee = 800, experimentalSystems = false } end
local SET = { enabled = false, baseCost = 500, subscriptionFeeEnabled = true, agronomyFee = 1200, experimentalSystems = true }
local function setAll(m)
  for k, v in pairs(SET) do hubSet(k, v) end
end
local function same(name, m, want)
  for _, k in ipairs({ "enabled", "baseCost", "subscriptionFeeEnabled", "agronomyFee", "experimentalSystems" }) do
    T.eq(name .. " " .. k, m.settings[k], want[k])
  end
end
local DEFAULTS = { enabled = true, baseCost = 260, subscriptionFeeEnabled = false, agronomyFee = 800, experimentalSystems = false }
T.eq("0 [reached: the constants are the defaults this bar assumes]", ProStaffConstants.DEFAULT_BASE_COST, 260)

-- A: no ledger: the five values come back from the own file
files = {}
newWorld(false)
local a = load()
setAll(a)
a:save()
newWorld(false)
local a2 = load()
same("A1 own file", a2, SET)
T.eq("A2 hub shows the loaded value", hubRead("baseCost"), 500)
T.eq("A3 hub shows the loaded switch", hubRead("enabled"), false)
T.eq("A4 the module is selfPersisted", hub.mods.ProStaffCoOp.selfPersisted, true)

-- B: ledger: the five values come back through their own module
files = {}
newWorld(true)
local b = load()
setAll(b)
local blocks = ledgerSave()
T.ok("B0 the settings are a module of their own", blocks[SETTINGS_MOD] ~= nil)
newWorld(true)
local b2 = load()
ledgerDeliver(blocks)
same("B1 ledger", b2, SET)
T.eq("B2 hub shows the loaded value", hubRead("agronomyFee"), 1200)

-- C: out of range loads at the limit; junk loads as the default
files = {}
newWorld(true)
local c = load()
ledgerDeliver({ [SETTINGS_MOD] = { baseCost = 5000, agronomyFee = -5, enabled = true } })
T.eq("C1 baseCost 5000 loads as 2000", c.settings.baseCost, 2000)
T.eq("C2 agronomyFee -5 loads as 0", c.settings.agronomyFee, 0)
ledgerDeliver({ [SETTINGS_MOD] = { baseCost = 10, agronomyFee = 99999 } })
T.eq("C3 baseCost 10 loads as 50", c.settings.baseCost, 50)
T.eq("C4 agronomyFee 99999 loads as 10000", c.settings.agronomyFee, 10000)
ledgerDeliver({ [SETTINGS_MOD] = { baseCost = "x", agronomyFee = 0 / 0 } })
T.eq("C5 a non-number baseCost loads as the default", c.settings.baseCost, DEFAULTS.baseCost)
T.eq("C6 a NaN agronomyFee loads as the default", c.settings.agronomyFee, DEFAULTS.agronomyFee)
ledgerDeliver({ [SETTINGS_MOD] = { baseCost = 300 } })
T.eq("C6b a block without the fee switch reads it as off", c.settings.subscriptionFeeEnabled, false)
T.eq("C6c a block without the experimental switch reads it as off", c.settings.experimentalSystems, false)
T.eq("C6d a block without the Co-Op switch reads it as on", c.settings.enabled, true)
local reg = hub.mods.ProStaffCoOp.adminSettings
local function regOf(id) for _, d in ipairs(reg) do if d.id == id then return d end end end
T.eq("C7 the hub range of baseCost is 50 to 2000", regOf("baseCost").min * 100000 + regOf("baseCost").max, 50 * 100000 + 2000)
T.eq("C8 the hub range of agronomyFee is 0 to 10000", regOf("agronomyFee").min * 100000 + regOf("agronomyFee").max, 10000)
T.eq("C9 registered defaults are the manager defaults", regOf("baseCost").default, DEFAULTS.baseCost)
T.eq("C10 registered fee default is the manager default", regOf("agronomyFee").default, DEFAULTS.agronomyFee)

-- C12: a live hub edit is held to the range, and a load keeps the same table
files = {}
newWorld(false)
local cc = load()
hubSet("baseCost", 5000)
T.eq("C12 a hub edit above the range is held at the limit", cc.settings.baseCost, 2000)
hubSet("agronomyFee", 500.4)
T.eq("C13 a fractional hub edit is a whole number", cc.settings.agronomyFee, 500)
local held = cc.settings
cc:_loadOwnFile()
T.ok("C14 a load keeps the settings table it had", cc.settings == held)

-- D: old saves load the defaults; one process, two saves
files = {}
newWorld(false)
local d0 = load()
d0.farms[1] = { level = 7, investmentTotal = 900, levelHistory = {}, membershipActive = true }
d0:save()
-- strip the settings element: an own file written before this fix
for k in pairs(files["/save1/FS25_ProStaffCoOp.xml"]) do
  if k:find("^proStaff%.settings") then files["/save1/FS25_ProStaffCoOp.xml"][k] = nil end
end
newWorld(false)
local d = ProStaffManager.new()
d.settings.baseCost = 500   -- save A left this behind in the same process
d:onMissionLoaded()
T.eq("D1 an own file with no settings element loads the defaults", d.settings.baseCost, DEFAULTS.baseCost)
T.eq("D2 farm levels are unchanged", d.farms[1].level, 7)
newWorld(true)
local d3 = ProStaffManager.new()
d3.settings.baseCost = 500
d3:onMissionLoaded()
ledgerDeliver({})
T.eq("D3 a ledger with no settings block loads the defaults", d3.settings.baseCost, DEFAULTS.baseCost)
files = {}
newWorld(false)
local d4 = ProStaffManager.new()
d4.settings.enabled = false
d4:onMissionLoaded()
T.eq("D4 no file at all loads the defaults", d4.settings.enabled, true)

-- D2: a saved "off" holds on the server, for the fee and for a purchase
files = {}
newWorld(false)
local e = load()
e.farms[1] = { level = 9, investmentTotal = 0, levelHistory = {}, membershipActive = true }
e.farms[2] = { level = 3, investmentTotal = 0, levelHistory = {}, membershipActive = true }
hubSet("subscriptionFeeEnabled", true)
money = {}
e:_settleAgronomyFee({ boundariesCrossed = 1 })
T.eq("E0 [reached: with the Co-Op on the fee is charged to the level 9 farm]", #money, 1)
hubSet("enabled", false)
money = {}
e:_settleAgronomyFee({ boundariesCrossed = 1 })
T.eq("E1 a Co-Op that is off charges no agronomy fee", #money, 0)
T.eq("E2 a purchase request is refused on the server", e:_doPurchase(2), false)
T.eq("E3 and the level did not move", e.farms[2].level, 3)
T.eq("E4 buyLevel on the server is refused too", e:buyLevel(2), false)
hubSet("enabled", true)
T.eq("E5 [reached: with the Co-Op on the same purchase works]", e:_doPurchase(2), true)

-- F: the farm payload of the ledger keeps its shape (an older build reads every key as a farm)
files = {}
newWorld(true)
local f = load()
f.farms[1] = { level = 4, investmentTotal = 10, levelHistory = {}, membershipActive = false }
f.farms[2] = { level = 1, investmentTotal = 5, levelHistory = {}, membershipActive = true }
local fb = ledgerSave()[ProStaffConstants.LEDGER_STATE]
local keys = 0
-- development (decision 5 on #36) adds one underscore key, _lastSettled, to this payload; it is not a farm
for k in pairs(fb) do
  if k ~= "_lastSettled" then keys = keys + 1; T.ok("F1 key " .. k .. " is a farm id", tonumber(k) ~= nil) end
end
T.eq("F2 two farms, two keys", keys, 2)

-- G: membership survives the own file, and equals the ledger view (parity)
files = {}
newWorld(false)
local g = load()
g.farms[1] = { level = 4, investmentTotal = 10, levelHistory = {}, membershipActive = false }
g.farms[2] = { level = 1, investmentTotal = 5, levelHistory = {}, membershipActive = true }
g:save()
newWorld(false)
local g2 = load()
T.eq("G1 a farm that left the Co-Op stays out after a load", g2.farms[1].membershipActive, false)
T.eq("G2 a member stays a member", g2.farms[2].membershipActive, true)
T.eq("G3 level kept", g2.farms[1].level, 4)
newWorld(true)
local g3 = ProStaffManager.new()
g3:_deserialize(g:_serialize())
for _, id in ipairs({ 1, 2 }) do
  T.eq("G4 parity membership farm " .. id, g2.farms[id].membershipActive, g3.farms[id].membershipActive)
  T.eq("G5 parity level farm " .. id, g2.farms[id].level, g3.farms[id].level)
  T.eq("G6 parity investment farm " .. id, g2.farms[id].investmentTotal, g3.farms[id].investmentTotal)
end
-- an own file written before this fix has no membership attribute: reads as a member
local p = "/save1/FS25_ProStaffCoOp.xml"
for k in pairs(files[p]) do if k:find("#membershipActive$") then files[p][k] = nil end end
newWorld(false)
local g4 = load()
T.eq("G7 an old own file reads as a member", g4.farms[1].membershipActive, true)

-- H: only the server saves
files = {}
newWorld(false)
local h = load()
setAll(h)
isServer = false
h:save()
isServer = true
T.eq("H1 a client writes no file", files[p], nil)

-- I: a value outside the range cannot stop the own-file write, and is saved clamped
files = {}
newWorld(false)
local i = load()
i.farms[1] = { level = 3, investmentTotal = 10, levelHistory = {}, membershipActive = true }
i.settings.baseCost = nil
i.settings.agronomyFee = 50000
T.ok("I1 the save does not throw on a nil price", pcall(function() i:save() end))
T.ok("I2 the farm record is still written", files[p] ~= nil and files[p]["proStaff.farm(0)#level"] == 3)
T.eq("I3 a nil price is saved as the default", files[p] and files[p]["proStaff.settings#baseCost"], 260)
T.eq("I4 a fee of 50000 is saved as 10000", files[p] and files[p]["proStaff.settings#agronomyFee"], 10000)
