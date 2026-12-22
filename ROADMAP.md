# Roadmap: FS25_ProStaffCoOp

> Ecosystem role: **Co-Op services host** (progression backbone + recovery hatches) · Part of the Realistic Farming connected suite
> Status: v1.0.0.2 (development). Ladder shipped v1.0.0.0 (2026-07-18); the Co-Op disease flush (C2) mechanism built on development 2026-08-14.
> Forward-looking only. Shipped history lives in the releases and the tracking workspace README.

## How to use this file
- Each item should be small enough to map to a `TODO.md` entry.
- Keep it honest: near-term is committed, mid-term is intended, long-term is aspirational.

## Current baseline
- Version at baseline: 1.0.0.2 (development); the C2 disease-flush MECHANISM built on the shipped 20-level ladder.
- The player-facing flush surface (the Co-Op prompt) is GATED on the FarmTablet app tab, which is not built; console commands drive the mechanism today.
- Audit reference: ecosystem-dev-tracking `Office Tyson/mods/FS25_ProStaffCoOp/` (build briefs + README).

## Near-term (next release cycle)
- [x] Disease Flush (C2) mechanism (2026-08-14): the thin server-authoritative flush action hosted on ProStaff. Treats (hard presets / spine-absent fail-safe) ride SF's own `applyNamedFungicide` with `charge=false`; the easy-preset CLEAR rides the server-gated `debugSetDisease` wrapper (difficulty-blocked on realistic and up). The C5 fee `(250 + 8 * severity) * economyHatchMultiplier` is booked server-side via ProStaff's own money write; the Economy dial resolves through the vendored Option-Scaling resolver (neutral 1.0 when the spine is absent). A per-farm concurrent guard stops double-fires. 71 assertions in `disease_flush_test.lua`. Built on development, PR open.
- [ ] FarmTablet Co-Op app tab: the ladder surface + the paid flush prompt. Gated on FarmTablet's AppRegistry; the flush surface calls the mechanism `diseaseFlushQuote` / `requestFarmFlush`.

## Mid-term (this season)
- [ ] In-game investment GUI (the ladder is console-driven today).
- [ ] L9 personnel rebate apply site (WorkerCosts; base-game FinanceStats confirm pending).
- [ ] L20 early-warning event feed (MarketDynamics `getEligibleEvents`).

## Cross-mod / ecosystem dependencies
- [ ] FarmTablet app tab (the flush surface; Wizard lane owns the UI).
- [ ] SF side: the treat/clear surface is verified and shipped (2.5 disease layer); nothing owed. The Co-Op report reveal path is the designed-in `scoutField` consumer.
- [ ] Option-Scaling Spine: C5 hatch pricing rides the vendored resolver (`CONTRACT_VERSION 1`); neutral when absent. Re-vendor on a wire-contract bump.
- [ ] NetworkSync: flush actions (`ProStaffCoOp_diseaseFlush` member, `ProStaffCoOp_adminClear` admin).

## Deferred / parked
- Precision Farming: the soil getters stand down under PF by design; the flush reads SF's own disease state and is unaffected (SF's disease sim runs independently of the getter discounts).

## 2026-10-04 (Fred): the shared RF Esc door at the suite's STOCK page set (Wizard, #30)

- [x] The four shared Esc door files (`xml/gui/RfPdaMenuPage.xml`, `src/ui/RfPdaMenuPage.lua`, `src/ui/RfEscModules.lua`, `xml/gui/rfEscProfiles.xml`) are at the set every door mod carries, byte-same in all ten (Wizard's STOCK page chain build, #30, merged at 46d53e71): wider sheet cells, the explanation band at up to four lines, the ids and callbacks StockGuard's STOCK page uses (inert without StockGuard), the hidden ids and profiles of DairyCore's herd-advisory panel, ProStaff in the closed-module list, and Soil Fertilizer's AUTO target card kept. The same PR has `build.sh` pack the mod's `textures/` folder as well.
- The door's in-game check is TESTING row 417. Docs by Fred's catch-up, on Tyson's word of 2026-10-04.

## 2026-10-05 (Fred): the Esc side panel's info box clear of the selected tab (Wizard, #32)

- [x] The shared Esc door file `xml/gui/RfPdaMenuPage.xml`, byte-same in all ten door mods (Wizard, #32, merged at ebf70627): the side info boxes (`rfSideInfoShell`, `wcSideInfoShell`, `mdSideInfoShell`, `csSideInfoShell`) take an explicit position and size, 16 px further right and 16 px narrower (384 to 368 px), so the dark box starts clear of the selected tab's lime edge and its right edge stays where it was. The side text bodies narrow by the same 16 px, to 352 px (the main side text, from 368) and 348 px (the Worker Costs and Market Dynamics side help, from 364), so the text starts 16 px further right and each line ends where it did.
- The change's in-game check is TESTING row 449. Docs by Fred's catch-up, on Tyson's word of 2026-10-05.

## 2026-12-10: a clock without Time Guard (Time Guard #11, PS-E6)

- [x] With no Time Guard the monthly agronomy fee and the L14 fleet rebate settle from the game's own PERIOD_CHANGED message, one settle per game month crossed. A Time Guard that arrives later takes over. `proStaffStatus` shows `clock=timeguard|calendar`.
- [x] Decided on #36 (2026-12-15): Time Guard stays a soft dependency with this fallback, no first-period skip, a changed days per month counts one month, and the last settled month is saved so a later-installed Time Guard cannot pay months twice.
- [ ] Stays with the economy baseline: the rebate amount and level prices.

## 2026-12-11: the own save keeps the admin settings and farm membership (persistence inventory D1, D2)

- [x] The five admin settings are saved: a `<settings>` element in the own file and a StateLedger module `ProStaffCoOp_Settings` (the farm payload keeps its shape). Out-of-range values load at the limit; a save with none loads the defaults. The hub shows the loaded value (`read`). A Co-Op that is switched off charges no agronomy fee and sells no level on the server.
- [x] The own file now carries `membershipActive`, as the ledger block does.
- [ ] Not in this change: a client still runs with the default settings (prices shown on a client come from the default), and the own file is still written only without StateLedger.

## 2026-12-12: the monthly fee and fleet rebate follow the farm's level (PS-T4)

- [x] `_settleAgronomyFee` and `_settleFleetRebate` read `_farmLevel(farmId)`, so a Co-Op switched off or a farm that left it pays no fee and gets no rebate. Bar `ps_settle_farm_level_test.lua`; battery `tools/test/mutate_ps_settle_level.py` (16 of 16 killed).
- [~] In game (owed): TESTING row.
- [ ] Not in this change: a console command with no farm on a dedicated server (PS-T5), level prices.

## 2026-12-22: the disease flush skips a field no product controls (#41)

- [x] On the treat path the flush scouts each diseased field first, then runs no pass and books no fee for a field whose scout report says no product controls the disease (Soil Fertilizer's `recommend.noControl`, #1261: lucerne verticillium wilt and ergot today). The fund check still covers every diseased field and still comes before the scout. The easy-preset clear path is unchanged. An older Soil Fertilizer has no flag, and an unscouted or raising report reads as "a product controls it", so the flush behaves as before.
- [x] `diseaseFlushQuote` marks a scouted field of that kind (`noControl`, no fee, no product, and a `treatedCount`). The Run button's note names the fields treated and the money actually booked (the flush hands back a summary, so a field skipped after the scout is not counted or priced), and reads "No product controls this: rotate" when nothing could be treated (single player and host).
- [ ] Not in this change: telling a dedicated server client that a field was skipped (it sees "Flush requested"; the server logs the skip), and real translations of the new line (the non-English files carry the English text with the placeholder marker).
