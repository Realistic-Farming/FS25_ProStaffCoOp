# TODO: FS25_ProStaffCoOp

> Ecosystem role: **Co-Op services host** · Part of the Realistic Farming connected suite
> Status: kept current.
> Convention: `[ ]` open · `[~]` in progress · `[x]` done · `[!]` blocked. Newest at the top of each section.

## 2026-08-14 (Fred): Disease Flush (C2) mechanism
- [x] Thin server-authoritative flush action (`src/ProStaffDiseaseFlush.lua`): treat via SF `applyNamedFungicide(fieldId, chemId, { charge = false })`, or the easy-preset CLEAR via the server-gated `debugSetDisease(fieldId, 0)` wrapper; per-farm concurrent guard; C5 fee booked server-side via ProStaff's own `addMoney` (MoneyType.OTHER) + TaxMod audit.
- [x] C5 pricing: `(250 + 8 * severity) * economyHatchMultiplier`, read off the Economy dial through the vendored Option-Scaling resolver; neutral 1.0 when the spine is absent.
- [x] Character from the preset; off-diagonal policy confirmed (preset and Economy dial are independent controls, never cross-checked). Clear allowed strictly below realistic; blocked on realistic/punishing and when the spine is absent (fail-safe).
- [x] Chem selection from SF's own report (`getScoutReport().recommend.best`), scouting first (the designed ProStaff reveal path); catalog fallback `PROPICONAZOLE`.
- [x] NetworkSync actions `ProStaffCoOp_diseaseFlush` (member, ownership-checked) + `ProStaffCoOp_adminClear` (admin-gated, difficulty-gated).
- [x] Console commands: `diseaseFlushQuote`, `diseaseFlush`, `diseaseClear`.
- [x] Bench test: 71 assertions in `tools/test/lua/disease_flush_test.lua`. Suite green: 121 assertions, 3 files.

## Features / enhancements
- [ ] FarmTablet Co-Op tab: the ladder surface + the paid flush prompt (the player-facing flush surface is gated here; the mechanism it calls ships).
- [ ] In-game investment GUI (console drives it today).
- [ ] L9 personnel rebate apply site (WorkerCosts; FinanceStats confirm pending).
- [ ] L20 early-warning event feed (MarketDynamics `getEligibleEvents`).

## Cross-mod integration
- [x] StateLedger bridge (`ProStaffCoOp_State`, delegate-when-present).
- [x] NetworkSync bridge (`ProStaffCoOp_Level` + the flush actions).
- [x] Time Guard accruals (agronomy fee, fleet rebate).
- [x] SettingsHub bridge (enabled, baseCost, subscriptionFeeEnabled, agronomyFee, experimentalSystems).
- [x] Vendored Option-Scaling resolver (`src/OptionScalingResolver.lua`).
- [ ] Re-vendor the resolver on a wire-contract bump (`CONTRACT_VERSION 1`).

## Docs / localization
- [ ] 26-language pass on the flush prompt strings when the FarmTablet surface ships (the mechanism itself is console-driven and carries no player strings today).
- [ ] Keep README version in step on every release.

## 2026-10-04 (Fred): the shared RF Esc door (Wizard, #30)

- [x] The four shared door files at the suite's STOCK page set, byte-same in all ten door mods; StockGuard's STOCK page chrome inert without StockGuard; the herd-advisory panel hidden. `build.sh` packs `textures/` too.
- [~] In game (owed): TESTING row 417.

## 2026-10-05 (Fred): the Esc side panel's info box (Wizard, #32)

- [x] The side info boxes start clear of the selected tab; text bodies 352 and 348 px wide, so line length and the right edge are unchanged; byte-same in all ten door mods.
- [~] In game (owed): TESTING row 449.

## 2026-12-10: a clock without Time Guard (PS-E6)

- [x] `_subscribeClock` falls back to `g_messageCenter` PERIOD_CHANGED (`_subscribeClockFallback`); hand-over to Time Guard registers the two accruals. Bar `ps_clock_fallback_test.lua`; battery `tools/test/mutate_ps_clock.py`.
- [~] In game (owed): TESTING row.
- [x] Double pay (decision 5 on #36): the last settled day and month length of the fee and of the rebate are saved (own file and StateLedger record); a settle pays only the months since, so a Time Guard installed later cannot pay months the calendar paid. A changed days per month counts one month. Rows J0 to J16, mutants M19 to M32. Known limit: a save made before this change holds no saved month, so a Time Guard installed on it after the fallback paid months is not guarded for its first settle (the fallback is new in this change, so no released save has such months).
- [ ] Not in this change: the rebate size and payback (balance), settings not saved (PS-T1), inert perks.

## 2026-12-11: admin settings and membership in the own save (D1, D2)

- [x] `_serializeSettings` / `_applySettings`; ledger module `ProStaffCoOp_Settings`; `<settings>` in the own file; `membershipActive` in the own file. Bar `ps_own_file_test.lua`; battery `tools/test/mutate_ps_own_file.py`.
- [~] In game (owed): set Level Base Cost to 500, save, reload, with and without StateLedger.
- [ ] Gap: a client does not receive the settings (the hub never calls `onChange` for a selfPersisted module there).
- [ ] Gap: the own file is skipped while StateLedger is present (the migration rule), so removing StateLedger still loses it.

## 2026-12-12: the monthly fee and fleet rebate follow the farm's level (PS-T4)

- [x] Both settle functions use `_farmLevel`, which gives 0 when the Co-Op is off or the farm left it.
- [~] Owed: in game, a farm at level 14 with the Co-Op off across a month change.
- [ ] Known gap (PS-T5): `_resolveFarm(nil)` is nil on a dedicated server and `_getFarmRecord(nil)` would write `farms[nil]`.

## 2026-12-22: the disease flush and a disease no product controls (#41)

- [x] `src/ProStaffDiseaseFlush.lua`: `_noProductControls` and `_sfScout`; `_flushLocked` scouts first on the treat path and drops the fields no product controls before the fee; quote fields carry `noControl`, the quote a `treatedCount`. `_doFarmFlush` returns a third value `{ treated, skipped, fee }`; `src/ui/ProStaffRfPdaGuest.lua` maps the `nocontrol` result and builds its note from that summary. Key `ps_rf_pda_msg_flush_nocontrol` in the 26 translation files. Bar `PS-41-flush_no_control_test.lua`; battery `tools/test/mutate_ps41_no_control.py`.
- [~] In game (owed): TESTING row.
- [ ] Not in this change: telling a dedicated server client, real translations of the new line.
