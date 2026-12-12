# ProStaff settle by farm level (PS-T4): does the bar catch the versions that would ship the
# monthly fee or the fleet rebate wrong? Each mutant edits ONE file and must make
# tools/test/lua/ps_settle_farm_level_test.lua fail.
#
# Every anchor must apply EXACTLY once; restore is proved by sha256. "ANCHOR
# MISMATCH" never counts as a kill.
# Run from the repo root:  python3 tools/test/mutate_ps_settle_level.py [id-prefix ...]
import hashlib, os, re, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
def p(rel): return os.path.join(ROOT, rel)

MAIN = "src/ProStaffManager.lua"

MUTATIONS = [
 ('M01-fee-reads-rec-level', MAIN,
  [('        if farmId ~= 0 and self:_farmLevel(farmId) >= ProStaffConstants.FLAGS.hasForecastAccess then', '        if farmId ~= 0 and self.farms[farmId].level >= ProStaffConstants.FLAGS.hasForecastAccess then', 1)],
  'the fee ignores membership again (the original bug)'),
 ('M02-rebate-reads-rec-level', MAIN,
  [('        if farmId ~= 0 and self:_farmLevel(farmId) >= 14 then', '        if farmId ~= 0 and self.farms[farmId].level >= 14 then', 1)],
  'the rebate ignores enabled and membership again (the original bug)'),
 ('M03-rebate-ignores-membership', MAIN,
  [('        if farmId ~= 0 and self:_farmLevel(farmId) >= 14 then', '        if farmId ~= 0 and (self.settings.enabled and self.farms[farmId].level or 0) >= 14 then', 1)],
  'the rebate honours enabled but not membership'),
 ('M04-rebate-ignores-enabled', MAIN,
  [('        if farmId ~= 0 and self:_farmLevel(farmId) >= 14 then', '        if farmId ~= 0 and (self.farms[farmId].membershipActive == false and 0 or self.farms[farmId].level) >= 14 then', 1)],
  'the rebate honours membership but not enabled'),
 ('M05-fee-ignores-membership', MAIN,
  [('        if farmId ~= 0 and self:_farmLevel(farmId) >= ProStaffConstants.FLAGS.hasForecastAccess then', '        if farmId ~= 0 and (self.settings.enabled and self.farms[farmId].level or 0) >= ProStaffConstants.FLAGS.hasForecastAccess then', 1)],
  'the fee honours enabled but not membership'),
 ('M06-rebate-threshold-15', MAIN,
  [('        if farmId ~= 0 and self:_farmLevel(farmId) >= 14 then', '        if farmId ~= 0 and self:_farmLevel(farmId) >= 15 then', 1)],
  'a farm at exactly L14 gets no rebate'),
 ('M07-rebate-threshold-13', MAIN,
  [('        if farmId ~= 0 and self:_farmLevel(farmId) >= 14 then', '        if farmId ~= 0 and self:_farmLevel(farmId) >= 13 then', 1)],
  'a farm at L13 gets a rebate'),
 ('M08-fee-threshold-8', MAIN,
  [('        if farmId ~= 0 and self:_farmLevel(farmId) >= ProStaffConstants.FLAGS.hasForecastAccess then', '        if farmId ~= 0 and self:_farmLevel(farmId) >= 8 then', 1)],
  'a farm at exactly L7 pays no fee'),
 ('M09-fee-threshold-6', MAIN,
  [('        if farmId ~= 0 and self:_farmLevel(farmId) >= ProStaffConstants.FLAGS.hasForecastAccess then', '        if farmId ~= 0 and self:_farmLevel(farmId) >= 6 then', 1)],
  'a farm at L6 pays the fee'),
 ('M10-rebate-uses-resolve-default', MAIN,
  [('        if farmId ~= 0 and self:_farmLevel(farmId) >= 14 then', '        if farmId ~= 0 and self:_farmLevel(nil) >= 14 then', 1)],
  'the rebate reads the local farm, not the farm in the loop'),
 ('M11-fee-uses-resolve-default', MAIN,
  [('        if farmId ~= 0 and self:_farmLevel(farmId) >= ProStaffConstants.FLAGS.hasForecastAccess then', '        if farmId ~= 0 and self:_farmLevel() >= ProStaffConstants.FLAGS.hasForecastAccess then', 1)],
  'the fee reads the local farm, not the farm in the loop'),
 ('M12-rebate-id0', MAIN,
  [('        if farmId ~= 0 and self:_farmLevel(farmId) >= 14 then', '        if self:_farmLevel(farmId) >= 14 then', 1)],
  "an id 0 record is paid the local farm's rebate"),
 ('M13-fee-id0', MAIN,
  [('        if farmId ~= 0 and self:_farmLevel(farmId) >= ProStaffConstants.FLAGS.hasForecastAccess then', '        if self:_farmLevel(farmId) >= ProStaffConstants.FLAGS.hasForecastAccess then', 1)],
  "an id 0 record is charged the local farm's fee"),
 ('M14-rebate-pays-non-member-via-or', MAIN,
  [('        if farmId ~= 0 and self:_farmLevel(farmId) >= 14 then', '        if farmId ~= 0 and (self:_farmLevel(farmId) >= 14 or self.farms[farmId].membershipActive == false) then', 1)],
  'a farm that left the Co-Op is paid'),
 ("M15-rebate-one-month-only", MAIN,
  [("    local credit = ProStaffConstants.L14_FLEET_REBATE * n\n", "    local credit = ProStaffConstants.L14_FLEET_REBATE\n", 1)],
  "a skip of months pays one rebate"),
 ("M16-fee-one-month-only", MAIN,
  [("    local fee = self.settings.agronomyFee * n\n", "    local fee = self.settings.agronomyFee\n", 1)],
  "a skip of months charges one fee"),
]

BAR = "ps_settle_farm_level_test.lua"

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
    for l in [x for x in fails if "settle" in x.lower()][:2]:
        print("        " + l[:170].encode("ascii", "replace").decode("ascii"))

print("\nkilled %d, survived %d, bad anchors %d" % (len(killed), len(survived), len(badedit)))
for mid, why in survived: print("  SURVIVED: %s (%s)" % (mid, why))
sys.exit(1 if survived or badedit else 0)
