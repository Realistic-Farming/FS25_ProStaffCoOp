# ProStaffCoOp server switch battery: the server checks its own Co-Op switch for a flush and
# an admin clear that arrive from a client. Rows live in ps_server_switch_test.lua.
#
# A mutant is KILLED only by a named failing row in that file; a kill by a Lua error alone is
# treated as a failure. Every anchor must apply exactly once and the source is restored byte
# for byte.
#
# RUN IT ALONE, through the test lock. A battery edits production files in place.
#
# Usage: py tools/test/mutate_ps_server_switch.py

import hashlib, os, re, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DF = os.path.join(ROOT, "src", "ProStaffDiseaseFlush.lua")
BAR = "ps_server_switch_test.lua"

FLUSH = ('    -- The server\'s own switch: a client\'s copy of the setting is its default.\n'
         '    if not self.settings.enabled then\n'
         '        PSLogger.info("Flush refused for farm %s: the Co-Op is switched off", tostring(farmId))\n'
         '        return false, "disabled"\n'
         '    end\n')
CLEAR_HEAD = ('function ProStaffManager:_doAdminClear(farmId)\n'
              '    if not self:_isServer() then return false, "server_only" end\n')
CLEAR = (CLEAR_HEAD +
         '    if not self.settings.enabled then\n'
         '        PSLogger.info("Admin clear refused for farm %s: the Co-Op is switched off", tostring(farmId))\n'
         '        return false, "disabled"\n'
         '    end\n')
GUARD = '    self.flushGuard[farmId] = true\n    local results = { pcall(function() return self:_flushLocked(farmId) end) }\n'
ONACTION = '            self:_doFarmFlush(farmId)\n        end,\n'

MUTATIONS = [
 ("S1-flush-unchecked", [(FLUSH, "")]),
 ("S2-clear-unchecked", [(CLEAR, CLEAR_HEAD)]),
 ("S3-flush-check-inverted", [(FLUSH, FLUSH.replace("if not self.settings.enabled", "if self.settings.enabled"))]),
 ("S4-flush-wrong-reason", [(FLUSH, FLUSH.replace('"disabled"', '"blocked"'))]),
 ("S5-clear-wrong-reason", [(CLEAR, CLEAR.replace('"disabled"', '"blocked"'))]),
 ("S6-check-in-wire-handler-only", [(FLUSH, ""), (ONACTION, "            if not self.settings.enabled then return end\n" + ONACTION)]),
 ("S7-check-after-the-flush", [(FLUSH, ""), (GUARD, GUARD + '    if not self.settings.enabled then self.flushGuard[farmId] = nil return false, "disabled" end\n')]),
 ("S9-clear-check-inverted", [(CLEAR, CLEAR.replace("if not self.settings.enabled", "if self.settings.enabled"))]),
 ("S10-flush-reads-another-switch", [(FLUSH, FLUSH.replace("self.settings.enabled", "self.settings.subscriptionFeeEnabled"))]),
 ("S11-flush-reads-the-default", [(FLUSH, FLUSH.replace("if not self.settings.enabled", "if not ProStaffManager.new().settings.enabled"))]),
 ("S8-flush-guard-left-set", [(FLUSH, FLUSH.replace('        return false, "disabled"', '        self.flushGuard[self:_resolveFarm(farmId)] = true\n        return false, "disabled"'))]),
]


def run_suite():
    r = subprocess.run(["node", "run-tests.mjs"], cwd=os.path.join(ROOT, "tools", "test"),
                       capture_output=True, text=True, encoding="utf-8", errors="replace")
    fails, current, crashed = [], None, False
    for line in (r.stdout + r.stderr).splitlines():
        line = re.sub(r"\x1b\[[0-9;]*m", "", line)
        head = re.match(r"\S (\S+_test\.lua)", line)
        if head:
            current = head.group(1)
            crashed = crashed or (current == BAR and "Lua error" in line)
        elif current == BAR and line.strip().startswith("FAIL "):
            fails.append(line.strip()[5:].split(" ")[0])
    return r.returncode, fails, crashed


original = open(DF, "rb").read()
digest = hashlib.sha256(original).hexdigest()
rc, fails, _ = run_suite()
if rc != 0:
    sys.exit("suite is not green before the battery")
killed = 0
try:
    for name, edits in MUTATIONS:
        text = original.decode("utf-8")
        nl = "\r\n" if "\r\n" in text else "\n"
        for old, new in edits:
            old, new = old.replace("\n", nl), new.replace("\n", nl)
            if text.count(old) != 1:
                sys.exit("%s: anchor applies %d times" % (name, text.count(old)))
            text = text.replace(old, new)
        open(DF, "wb").write(text.encode("utf-8"))
        rc, fails, crashed = run_suite()
        ok = bool(fails) and not crashed
        killed += ok
        print("%-32s %s %s" % (name, "KILLED" if ok else "SURVIVED", ",".join(fails)))
        open(DF, "wb").write(original)
finally:
    open(DF, "wb").write(original)
if hashlib.sha256(open(DF, "rb").read()).hexdigest() != digest:
    sys.exit("source not restored")
print("%d/%d killed" % (killed, len(MUTATIONS)))
sys.exit(0 if killed == len(MUTATIONS) else 1)
