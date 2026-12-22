# ProStaffCoOp Disease Flush battery: a disease no product controls (ProStaff #41,
# SoilFertilizer #1261). Rows live in PS-41-flush_no_control_test.lua, whose SF stub gates its
# report the way SF does (no recommendation until the field is scouted) and can drop the
# noControl flag (an older SF) or answer noControl = false outright.
#
# KILLED* means killed only by a Lua error: a weak kill, treated as a failure.
#
# Anchors are written with "\n"; in a CRLF file they are matched as "\r\n". Every
# mutation is proven landed (anchor count asserted, the written bytes re-read).
#
# RUN IT ALONE, through the test lock. A battery edits production files in place.
#
# Usage: py tools/test/mutate_ps41_no_control.py [id-prefix ...]

import hashlib, os, re, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
def p(rel): return os.path.join(ROOT, rel)

DF = "src/ProStaffDiseaseFlush.lua"

MUTATIONS = [
 ("N01-flag-ignored", DF,
  [("        and report.recommend.noControl == true\n", "        and false\n", 1)],
  "SF's noControl flag is never read: every field is treated and billed"),
 ("N02-nonnil-counts", DF,
  [("        and report.recommend.noControl == true\n", "        and report.recommend.noControl ~= nil\n", 1)],
  "noControl = false counts as no control"),
 ("N03-fee-over-all-fields", DF,
  [("    local total = 0\n    for _, f in ipairs(work) do\n        total = total + self:_flushFee(f.pressure, mult)\n", "    local total = 0\n    for _, f in ipairs(fields) do\n        total = total + self:_flushFee(f.pressure, mult)\n", 1)],
  "the skipped field is still billed"),
 ("N04-funds-not-checked", DF,
  [("        ceiling = ceiling + self:_flushFee(f.pressure, mult)\n", "        ceiling = ceiling + 0\n", 1)],
  "the fund check no longer covers the diseased fields"),
 ("N05-no-scout-first", DF,
  [("            self:_sfScout(f.fieldId, farmId)\n            if self:_noProductControls", "            if self:_noProductControls", 1)],
  "no scout before the check, so no field is ever revealed as uncontrollable"),
 ("N06-treat-scouts-again", DF,
  [("            self:_sfTreat(f.fieldId, farmId, true)\n", "            self:_sfTreat(f.fieldId, farmId)\n", 1)],
  "each field is scouted a second time by the treat"),
 ("N07-skip-on-clear-too", DF,
  [("    if character ~= \"clear\" then\n        work = {}\n", "    if true then\n        work = {}\n", 1)],
  "the clear path skips and scouts too"),
 ("N08-empty-work-is-done", DF,
  [("    if #work == 0 then return false, \"nocontrol\", summary end\n", "    if #work == 0 then return true, \"done\", summary end\n", 1)],
  "an all-uncontrollable flush reports done"),
 ("N09-quote-flag-off", DF,
  [("        local noControl = character ~= \"clear\" and self:_noProductControls(f.fieldId)\n", "        local noControl = false\n", 1)],
  "the quote never flags a field"),
 ("N10-quote-flag-on-clear", DF,
  [("        local noControl = character ~= \"clear\" and self:_noProductControls(f.fieldId)\n", "        local noControl = self:_noProductControls(f.fieldId)\n", 1)],
  "the quote flags fields on the clear path too"),
 ("N11-quote-chem-kept", DF,
  [("            chemId = (not noControl) and self:_chemFor(f.fieldId) or nil,\n", "            chemId = self:_chemFor(f.fieldId),\n", 1)],
  "the quote names a product for a field none controls"),
 ("N12-quote-count-kept", DF,
  [("        if not noControl then treated = treated + 1 end\n", "        treated = treated + 1\n", 1)],
  "the quote counts the skipped field as treated"),
 ("N13-quote-fee-kept", DF,
  [("        local fee = noControl and 0 or self:_flushFee(f.pressure, mult)\n", "        local fee = self:_flushFee(f.pressure, mult)\n", 1)],
  "the quote prices the skipped field"),
 ("N14-pcall-dropped", DF,
  [("    local ok, report = pcall(soil.getScoutReport, soil, fieldId)\n    return ok == true", "    local ok, report = true, soil.getScoutReport(soil, fieldId)\n    return ok == true", 1)],
  "a raising report breaks the flush"),
 ("N15-recommend-guard-dropped", DF,
  [("    return ok == true and type(report) == \"table\" and type(report.recommend) == \"table\"\n", "    return ok == true and type(report) == \"table\"\n", 1)],
  "an unscouted report (no recommend) is indexed"),
 ("N16-summary-fee-ceiling", DF,
  [("    local summary = { treated = #work, skipped = #skipped, fee = total }\n", "    local summary = { treated = #work, skipped = #skipped, fee = ceiling }\n", 1)],
  "the summary names the quoted ceiling and not the fee booked"),
 ("N17-summary-not-returned", DF,
  [("    return results[2], results[3], results[4]\n", "    return results[2], results[3]\n", 1)],
  "the entry drops the summary, so a note falls back to the quote"),
 ("N18-summary-skipped-zero", DF,
  [("    local summary = { treated = #work, skipped = #skipped, fee = total }\n", "    local summary = { treated = #work, skipped = 0, fee = total }\n", 1)],
  "the summary hides the skipped fields"),
]


def sha(b): return hashlib.sha256(b).hexdigest()


def run_suite():
    r = subprocess.run(["node", "run-tests.mjs"], cwd=os.path.join(ROOT, "tools", "test"),
                       capture_output=True, text=True, encoding="utf-8", errors="replace")
    out = r.stdout + r.stderr
    strip = lambda l: (re.sub(r"\x1b\[[0-9;]*m", "", l).strip()
                       .encode("ascii", "replace").decode("ascii"))
    fails = [strip(l) for l in out.splitlines() if "FAIL" in l and "assertions passed" not in l]
    crashes = [strip(l) for l in out.splitlines() if "Lua error while loading/running" in l]
    return r.returncode, fails, crashes


only = sys.argv[1:]
rc, fails, crashes = run_suite()
if rc != 0:
    print("BASELINE IS NOT GREEN; fix that before trusting any mutation result.")
    for l in fails[:10]:
        print("   " + l)
    sys.exit(2)
print("baseline green")

killed, crashkills, survived, badedit = [], [], [], []

for mid, rel, edits, why in MUTATIONS:
    if only and not any(mid.startswith(o) for o in only):
        continue
    path = p(rel)
    with open(path, "rb") as f:
        original = f.read()
    crlf = b"\r\n" in original
    enc = lambda s: (s.replace("\n", "\r\n") if crlf else s).encode("utf-8")

    ok, mutated = True, original
    for old, new, want in edits:
        ob, nb = enc(old), enc(new)
        n = mutated.count(ob)
        if n != want:
            badedit.append((mid, "anchor matched %dx, expected %d" % (n, want)))
            print("  !! %s: ANCHOR MISMATCH (%d != %d), mutation NOT applied" % (mid, n, want))
            ok = False
            break
        mutated = mutated.replace(ob, nb, want)
    if not ok:
        continue

    with open(path, "wb") as f:
        f.write(mutated)
    with open(path, "rb") as f:
        landed = f.read()
    if landed == original or landed != mutated:
        with open(path, "wb") as f:
            f.write(original)
        badedit.append((mid, "edit did not land"))
        print("  !! %s: EDIT DID NOT LAND" % mid)
        continue

    try:
        rc, fails, crashes = run_suite()
    finally:
        with open(path, "wb") as f:
            f.write(original)
    with open(path, "rb") as f:
        if sha(f.read()) != sha(original):
            print("  !! %s: RESTORE FAILED, stopping" % mid)
            sys.exit(3)

    named = [l for l in fails if l.startswith("FAIL ")]
    if rc != 0:
        killed.append(mid)
        tag = "KILLED  "
        if crashes and not named:
            crashkills.append(mid)
            tag = "KILLED* "
    else:
        survived.append((mid, why))
        tag = "SURVIVED"
    print("  %s %s  [%s]" % (tag, mid, rel))
    print("        (%s)" % why)
    for l in named[:4]:
        print("        " + l[:170])
    for l in crashes[:2]:
        print("        CRASH " + l[:170])

print("\n==== MUTATION RESULT ====")
print("killed   %d (of which %d only by a Lua error, marked KILLED*)" % (len(killed), len(crashkills)))
print("survived %d" % len(survived))
print("bad edit %d" % len(badedit))
for mid, why in survived:
    print("--- SURVIVED %s: %s" % (mid, why))
for mid, msg in badedit:
    print("--- BAD EDIT %s: %s" % (mid, msg))
print("all files restored byte-identical (hash-checked per mutation)")
sys.exit(1 if (survived or badedit or crashkills) else 0)
