# ProStaff own file and settings (D1, D2 of the persistence inventory): does the bar catch the
# versions that would ship the save wrong? Each mutant edits ONE file and must make
# tools/test/lua/ps_own_file_test.lua fail.
#
# Every anchor must apply EXACTLY once; restore is proved by sha256. "ANCHOR
# MISMATCH" never counts as a kill.
# Run from the repo root:  python3 tools/test/mutate_ps_own_file.py [id-prefix ...]
import hashlib, os, re, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
def p(rel): return os.path.join(ROOT, rel)

MAIN = "src/ProStaffManager.lua"

MUTATIONS = [
 ("M01-own-file-no-baseCost", MAIN,
  [('    xml:setInt("proStaff.settings#baseCost", st.baseCost)\n', "", 1)],
  "the level price is not written to the own file"),
 ("M02-own-file-settings-not-read", MAIN,
  [('        if xml:hasProperty("proStaff.settings#enabled") then', "        if false then", 1)],
  "the own file loader ignores the settings element"),
 ("M03-ledger-settings-not-applied", MAIN,
  [("            deserialize = function(data) self:_applySettings(data) end,", "            deserialize = function(data) end,", 1)],
  "the ledger module delivers settings that nothing applies"),
 ("M04-nil-keeps-previous-settings", MAIN,
  [("    local new = d\n    if type(data) == \"table\" then", "    if type(data) ~= \"table\" then return end\n    local new = d\n    if type(data) == \"table\" then", 1)],
  "save B inherits save A's settings"),
 ("M05-own-load-no-reset", MAIN,
  [("    self:_applySettings(nil)   -- no file, or a file with no settings element: the defaults\n", "", 1)],
  "a save with no own file inherits the last save's settings"),
 ("M06-no-upper-clamp", MAIN,
  [("    return math.max(range.min, math.min(range.max, v))", "    return math.max(range.min, v)", 1)],
  "a stored 5000 level price loads as 5000"),
 ("M07-no-lower-clamp", MAIN,
  [("    return math.max(range.min, math.min(range.max, v))", "    return math.min(range.max, v)", 1)],
  "a stored fee below the minimum loads below it"),
 ("M08-hub-read-missing", MAIN,
  [("            read = function(key) return self.settings[key] end,\n", "", 1)],
  "the hub shows its default, not the loaded value"),
 ("M09-membership-not-written", MAIN,
  [('        xml:setBool(key .. "#membershipActive", rec.membershipActive ~= false)\n', "", 1)],
  "a farm that left the Co-Op rejoins after a load"),
 ("M10-membership-not-read", MAIN,
  [('membershipActive = xml:getBool(key .. "#membershipActive", true), levelHistory', "membershipActive = true, levelHistory", 1)],
  "the own file loader forces membership true"),
 ("M11-fee-ignores-switch", MAIN,
  [("    if not self:_isServer() or not self.settings.enabled then return end\n    local n = self:_newMonths(\"fee\"", "    if not self:_isServer() then return end\n    local n = self:_newMonths(\"fee\"", 1),
   ("self:_farmLevel(farmId) >= ProStaffConstants.FLAGS.hasForecastAccess", "self.farms[farmId].level >= ProStaffConstants.FLAGS.hasForecastAccess", 1)],
  "a Co-Op that is off still charges the agronomy fee"),
 ("M12-purchase-ignores-switch", MAIN,
  [("    if not self.settings.enabled then return false end\n    local rec = self:_getFarmRecord(farmId)\n    if rec.level >= ProStaffConstants.MAX_LEVEL", "    local rec = self:_getFarmRecord(farmId)\n    if rec.level >= ProStaffConstants.MAX_LEVEL", 1)],
  "the server sells a level while the Co-Op is off"),
 ("M13-enabled-always-true", MAIN,
  [("            enabled = data.enabled ~= false,\n            baseCost = clampInt", "            enabled = true,\n            baseCost = clampInt", 1)],
  "an admin's off switch resets on load"),
 ("M14-experimental-defaults-on", MAIN,
  [("            experimentalSystems = data.experimentalSystems == true,\n        }\n    end", "            experimentalSystems = data.experimentalSystems ~= false,\n        }\n    end", 1)],
  "a missing experimental value reads as on"),
 ("M15-fee-switch-defaults-on", MAIN,
  [("            subscriptionFeeEnabled = data.subscriptionFeeEnabled == true,\n            agronomyFee = clampInt", "            subscriptionFeeEnabled = data.subscriptionFeeEnabled ~= false,\n            agronomyFee = clampInt", 1)],
  "a missing fee switch reads as on (every farm is charged)"),
 ("M16-nan-not-caught", MAIN,
  [("    if v == nil or v ~= v then return default end", "    if v == nil then return default end", 1)],
  "a NaN value loads as a number"),
 ("M17-settings-inside-farm-payload", MAIN,
  [("    out._lastSettled = ls\n    return out", "    out._lastSettled = ls\n    out.settings = self:_serializeSettings()\n    return out", 1)],
  "an older build reads a farm called settings"),
 ("M19-hub-change-not-clamped", MAIN,
  [("self.settings.baseCost = clampInt(value, ProStaffManager.SETTING_RANGES.baseCost, self.settings.baseCost)", "self.settings.baseCost = value", 1)],
  "a live hub edit holds a value the save then changes"),
 ("M20-settings-table-replaced", MAIN,
  [("    for k, v in pairs(new) do self.settings[k] = v end", "    self.settings = new", 1)],
  "a holder of the settings table keeps a stale copy"),
 ("M21-save-unclamped", MAIN,
  [("             agronomyFee = clampInt(s.agronomyFee, R.agronomyFee, d.agronomyFee),\n             experimentalSystems", "             agronomyFee = s.agronomyFee,\n             experimentalSystems", 1)],
  "an out of range fee is saved as is"),
 ("M22-save-nil-price", MAIN,
  [("baseCost = clampInt(s.baseCost, R.baseCost, d.baseCost),", "baseCost = s.baseCost,", 1)],
  "a nil price makes the own-file write throw and skips the farms"),
 ("M23-client-saves", MAIN,
  [("    if self:_getLedger() ~= nil then return end\n    if g_currentMission == nil or not g_currentMission:getIsServer() then return end\n    self:_saveOwnFile()", "    if self:_getLedger() ~= nil then return end\n    self:_saveOwnFile()", 1)],
  "a client writes the own file"),
]

BAR = "ps_own_file_test.lua"

def sha(b): return hashlib.sha256(b).hexdigest()

def run_suite():
    r = subprocess.run(["node", "run-tests.mjs"], cwd=os.path.join(ROOT, "tools", "test"),
                       capture_output=True, text=True, encoding="utf-8", errors="replace")
    out = r.stdout + r.stderr
    bar_failed = any(l.startswith("✗") and BAR in l for l in out.splitlines())
    fails = [l.strip() for l in out.splitlines() if "FAIL" in l]
    return r.returncode, bar_failed, fails

only = sys.argv[1:]
rc, bar_failed, fails = run_suite()
if rc != 0:
    print("BASELINE IS NOT GREEN; fix that before trusting any mutation result.")
    for l in fails[:10]: print("   " + l)
    sys.exit(2)
print("baseline green")

killed, survived, badedit = [], [], []
for mid, rel, edits, why in MUTATIONS:
    if only and not any(mid.startswith(o) for o in only): continue
    path = p(rel)
    with open(path, "rb") as f: original = f.read()
    ok, mutated = True, original
    for old, new, want in edits:
        ob, nb = old.encode("utf-8"), new.encode("utf-8")
        n = mutated.count(ob)
        if n != want:
            badedit.append((mid, "anchor matched %dx, expected %d" % (n, want)))
            print("  !! %s: ANCHOR MISMATCH (%d != %d), mutation NOT applied" % (mid, n, want))
            ok = False; break
        mutated = mutated.replace(ob, nb, want)
    if not ok: continue
    with open(path, "wb") as f: f.write(mutated)
    try:
        rc, bar_failed, fails = run_suite()
    finally:
        with open(path, "wb") as f: f.write(original)
    with open(path, "rb") as f:
        if sha(f.read()) != sha(original):
            print("  !! %s: RESTORE FAILED, stopping" % mid); sys.exit(3)
    if rc != 0 and bar_failed:
        killed.append(mid); tag = "KILLED  "
    elif rc != 0:
        killed.append(mid); tag = "KILLED* "   # killed by another file only
    else:
        survived.append((mid, why)); tag = "SURVIVED"
    print("  %s %s" % (tag, mid)); print("        (%s)" % why)
    for l in [x for x in fails if True][:2]:
        print("        " + l[:170].encode("ascii", "replace").decode("ascii"))

print("\nkilled %d, survived %d, bad anchors %d" % (len(killed), len(survived), len(badedit)))
for mid, why in survived: print("  SURVIVED: %s (%s)" % (mid, why))
sys.exit(1 if survived or badedit else 0)
