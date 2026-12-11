# ProStaff clock fallback (Class A theme 1, PS-E6): does the bar catch the versions that
# would ship the fallback clock wrong? Each mutant edits ONE file and must make
# tools/test/lua/ps_clock_fallback_test.lua fail.
#
# Every anchor must apply EXACTLY once; restore is proved by sha256. "ANCHOR
# MISMATCH" never counts as a kill.
# Run from the repo root:  python3 tools/test/mutate_ps_clock.py [id-prefix ...]
import hashlib, os, re, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
def p(rel): return os.path.join(ROOT, rel)

MAIN = "src/ProStaffManager.lua"

MUTATIONS = [
 ("M01-fallback-never-subscribes", MAIN,
  [("    if self.clockFallbackBound then return end\n    if g_messageCenter == nil or MessageType == nil", "    if true then return end\n    if g_messageCenter == nil or MessageType == nil", 1)],
  "without Time Guard nothing settles, silently (the original bug)"),
 ("M02-no-rebate", MAIN,
  [("    self:_settleFleetRebate(sctx)\nend\n\n", "end\n\n", 1)],
  "the fee settles, the rebate does not"),
 ("M03-no-fee", MAIN,
  [("    self:_settleAgronomyFee(sctx)\n    self:_settleFleetRebate(sctx)", "    self:_settleFleetRebate(sctx)", 1)],
  "the rebate settles, the fee does not"),
 ("M04-skip-pays-one-month", MAIN,
  [("        crossed = index - self._fallbackLastPeriod\n", "        crossed = 1\n", 1)],
  "a sleep over several months pays one"),
 ("M05-last-period-stored-first", MAIN,
  [("    local crossed = 1\n    -- The month index is comparable", "    self._fallbackLastPeriod = index\n    local crossed = 1\n    -- The month index is comparable", 1)],
  "the crossed count is always 1"),
 ("M06-days-per-month-ignored", MAIN,
  [("    return math.floor((day - 1) / dpp), dpp", "    return math.floor((day - 1) / 1), dpp", 1)],
  "a month is one day, whatever the setting"),
 ("M07-zero-days-not-clamped", MAIN,
  [("    if dpp == nil or dpp ~= dpp or dpp < 1 then return nil, nil end", "    if dpp == nil or dpp ~= dpp or dpp < 1 then dpp = 1 end", 1)],
  "days per month 0 divides by zero"),
 ("M08-handover-keeps-fallback", MAIN,
  [("    self:_unsubscribeClockFallback()\n    self.clockBound = true", "    self.clockBound = true", 1)],
  "Time Guard and the game message both settle"),
 ("M09-delete-keeps-subscription", MAIN,
  [("    self:_unsubscribeClockFallback()\n    self.clockSource = \"none\"\n    self.bedrockBound = false", "    self.clockSource = \"none\"\n    self.bedrockBound = false", 1)],
  "a closed mission keeps its game message subscription"),
 ("M10-client-pays", MAIN,
  [("function ProStaffManager:onFallbackPeriod()\n    if not self:_isServer() then return end\n", "function ProStaffManager:onFallbackPeriod()\n", 1),
   ("function ProStaffManager:_settleFleetRebate(sctx)\n    if not self:_isServer() then return end\n", "function ProStaffManager:_settleFleetRebate(sctx)\n", 1)],
  "a client credits money from the period message"),
 ("M11-no-notice", MAIN,
  [("    PSLogger.info(\"Time Guard not found: the monthly fee and fleet rebate settle from the game calendar\")\n", "", 1)],
  "the fallback runs without saying so"),
 ("M12-fallback-not-idempotent", MAIN,
  [("    if self.clockFallbackBound then return end\n    if g_messageCenter == nil or MessageType == nil", "    if g_messageCenter == nil or MessageType == nil", 1)],
  "every frame stacks another subscription"),
 ("M13-fallback-with-timeguard", MAIN,
  [("    self:_unsubscribeClockFallback()\n    self.clockBound = true", "    self:_unsubscribeClockFallback()\n    self:_subscribeClockFallback()\n    self.clockBound = true", 1)],
  "the fallback binds even with Time Guard present"),
 ("M14-unsubscribe-leaves-flag", MAIN,
  [("    self.clockFallbackBound = false\n    self._fallbackLastPeriod = nil\n    self._fallbackLastDpp = nil", "    self._fallbackLastPeriod = nil\n    self._fallbackLastDpp = nil", 1)],
  "the bound flag survives, so the next mission never rebinds"),
 ("M15-no-currentday-fallback", MAIN,
  [("local day = env.currentMonotonicDay or env.currentDay", "local day = env.currentMonotonicDay", 1)],
  "a mission without currentMonotonicDay settles nothing"),
 ("M17-failed-handover-drops-fallback", MAIN,
  [("    if not okReg then\n        self:_subscribeClockFallback()\n        return\n    end\n", "", 1)],
  "a failing Time Guard leaves no clock"),
 ("M18-dpp-change-not-detected", MAIN,
  [("and self._fallbackLastDpp == dpp\n", "\n", 1)],
  "a changed month length is read as months crossed"),
 ("M16-status-hides-clock", MAIN,
  [('    table.insert(lines, string.format("  clock=%s%s"', '    local _ = (string.format("  clock=%s%s"', 1)],
  "proStaffStatus no longer names the clock source"),
]

BAR = "ps_clock_fallback_test.lua"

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
    for l in [x for x in fails if "clock" in x.lower() or "RWE-clock" in x][:2]:
        print("        " + l[:170].encode("ascii", "replace").decode("ascii"))

print("\nkilled %d, survived %d, bad anchors %d" % (len(killed), len(survived), len(badedit)))
for mid, why in survived: print("  SURVIVED: %s (%s)" % (mid, why))
sys.exit(1 if survived or badedit else 0)
