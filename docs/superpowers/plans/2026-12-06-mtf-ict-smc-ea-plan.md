# Multi-Timeframe ICT/SMC EA — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build a modular MQL5 EA on XAUUSD that trades a full H4 → H1 → M15 → M5 ICT/SMC pullback-continuation chain (BUY and SELL) with a pure decision core, a strict no-look-ahead rule, full gate-level diagnostics, risk-based sizing, a 3R exit plan, and a validation protocol that can be honestly judged on held-out data.

**Architecture:** Four independent layers with narrow interfaces: (1) `MTF Data` serves only closed bars per timeframe; (2) `Strategy` (a pure core: inputs in, decision + reason + gate values out, no broker calls) orchestrates swings → bias → M15 POI/pullback → M5 sweep/MSS/FVG/retest gates in short-circuit order; (3) `Risk` converts a decision plus fixed SL into a validated lot size using broker properties and the actual fill price; (4) `Execution`/`Management` send the market order with SL+TP, enforce one-position-per-magic, the 3R exit plan, and daily trade/loss caps; (5) `Diagnostics` writes one gate record per M5 bar close to CSV and the Experts log. The EA glue (`MTFICT.mq5`) only wires layers and calls `OnTick`. The core is pure so it can be driven from a synthetic series (stage-1 test harness) before any market data exists.

**Tech Stack:** MQL5 (native only, no MQL4, no DLLs), MetaEditor on Windows (or Windows VM). The decision core is deliberately portable: it depends only on plain arrays/structs so the same logic can be unit-tested outside MQL5 if a host exists; within MQL5, tests run as a `CTestRunner` compiled into a separate `TestRunner.mq5` EA that feeds synthetic bars through the core and asserts expected decisions/reasons.

**Spec:** `docs/superpowers/specs/2026-12-06-mtf-ict-smc-ea-design.md`

## Global Constraints

- Native MQL5 only. No MQL4 functions, no DLLs, no external libraries.
- Compile must succeed in MetaEditor on Windows. (Not available in this environment; delivered MetaEditor-ready and must be compiled by the user there.)
- All inputs are EA inputs; nothing is hardcoded about broker constraints (min/step/max lot, stop level, freezing, filling mode, contract size, tick value).
- All strategy reads use **closed** candles only. The forming bar is never returned to the strategy.
- H4 and H1 must agree on direction; M5 never sets direction. Any conflict ⇒ no trade, logged with both biases.
- One position per symbol per EA magic number; entries suspended while any such position is open.
- Fixed SL after entry; SL only ever moves in the trade's favor.
- Decisions computed once per M5 bar from closed data; execution on the next tick.
- Every gate evaluated every bar is logged with measured value, threshold, pass/fail and short-circuit reason.
- No rule tuned on the period used to judge it; iteration only on fresh periods, each logged.

## Review Focus

Inputs the spec implies but no single task's happy-path test covers; each is pinned by the named test in its owning task.

1. **Fill price / slippage vs. fixed SL** — lot is sized from a price that can move up to the max-deviation band between decision and send; test: `RiskLayer` recomputes lot from fill price and refuses when price is at/beyond SL or beyond deviation. → Task 5.
2. **Broker constraint boundaries** — min lot below computed risk size, SL closer than stop level, insufficient margin, step rounding; test: `RiskLayer` returns the specific refusal reason for each, including "below min lot" not silently rounding up. → Task 5.
3. **One live setup vs. one open position vs. re-entry** — a stop-out must spend the setup, and entries must suspend while a position exists; test: state machine refuses a new setup/entry after stop-out while a position is open. → Tasks 4 and 6.
4. **Gate ordering / short-circuit** — a conflicting H4/H1 gate must log both values and stop before M15/M5 work; a valid setup must not re-enter from a spent POI; test: `Strategy` returns the earliest failing gate with values, and second-call with the same bars returns no new entry. → Tasks 2 and 4.
5. **Data integrity across the forming bar** — a bar must never be readable before it closes; test: data service returns the same N closed bars with and without a new forming tick/bar, and history recompute is unaffected by later bars. → Task 1.

---

## File Structure

Files under `Experts/MTFICT/` (copy into MT5 `MQL5/Experts/MTFICT/`):

- `MTFICT.mq5` — EA entry point: inputs, init/start/deinit, tick loop wiring, no strategy logic.
- `Core/MTFData.mqh` — closed-bar series provider per timeframe (H4, H1, M15, M5).
- `Core/SwingDetector.mqh` — fractal pivots, confirmed-only, HH/HL labeling.
- `Core/StrategyTypes.mqh` — shared structs: `Bar`, `Swing`, `POI`, `Setup`, `Decision`, `GateResult`, inputs/config.
- `Core/BiasEngine.mqh` — H4/H1 bias from swings + agreement gate.
- `Core/POIEngine.mqh` — M15 bullish/bearish FVG/OB detection and POIs.
- `Core/M5ExecutionEngine.mqh` — M5 state machine: sweep → MSS+displacement → FVG → retest; invalidation/expiry/re-entry rules.
- `Core/Strategy.mqh` — orchestration: bias gate → M15 setup → M5 chain → `Decision` + full gate log.
- `Core/RiskManager.mqh` — lot sizing from risk %, fill price, broker constraints, max deviation.
- `Core/PositionManager.mqh` — one-position rule, order send/retry, 3R exit plan (half at 2R, BE then trailing at 1R), daily caps.
- `Core/Diagnostics.mqh` — CSV + Experts log of gate records, lifecycle, order events.
- `MTFICT.mq5` (root) — wiring described above.
- `Tests/TestRunner.mq5` — synthetic-series test harness; constructs fake bar data and asserts core decisions/reasons. Runs standalone via a `RunAll()` in `OnStart` and prints PASS/FAIL per test.
- `Tests/testdata/` — (none in v1; all tests synthetic or in-tester).

Test-only rule: the core files must not include `CTrade`/broker calls; `Strategy.mqh` has no access to account state. Risk is a pure function of (decision, SL, fill price, broker props, account props passed in) so it can be tested with synthetic props.

---

### Task 1: MTF Data service (closed bars only)

**Files:**
- Create: `Core/StrategyTypes.mqh`
- Create: `Core/MTFData.mqh`

**Interfaces:**
- Consumes: nothing.
- Produces: `struct Bar { datetime t; double o, h, l, c; }` (index 0 = oldest in the returned copy); class `CMTFData` with `bool Init(ENUM_TIMEFRAMES tf, int bars)`, `bool GetClosed(Bar[] &out, int count)` returning only confirmed bars, `datetime LastCloseTime()`; helper `int CopyClosed(const MqlRates& src[], Bar[] &dst, int count)`; the forming bar is excluded by construction (uses `iTime` of the last closed bar and `Bars` semantics).

**Gate rules:** the provider must never expose the bar that is still forming. Implementation approach: copy `count+1` rates via `iRates` and drop the most recent one; then verify `t_last < TimeCurrent()`-equivalent (last bar time < now) before returning. In the tester, use the tester's own series (bars are closed at decision time because decisions happen once per M5 bar close).

- [ ] **Step 1: Write the failing test** — in `TestRunner.mq5` `RunAll()`, test `TestDataClosedOnly`: build a synthetic 10-bar H5 series with a known final bar; request 10 closed bars; assert the returned array has 10 bars and the last returned time equals the 10th-from-last synthetic time (the forming bar is excluded). Also assert `GetClosed` returns false/empty when fewer than `count` closed bars exist.
- [ ] **Step 2: Run test to verify it fails** — run `TestRunner` in the tester; expect compile/run failure because `CMTFData`/`Bar` do not exist yet.
- [ ] **Step 3: Implement `StrategyTypes.mqh` and `MTFData.mqh`** per the interfaces above.
- [ ] **Step 4: Run test to verify it passes** — `TestRunner` output shows `TestDataClosedOnly PASS`.
- [ ] **Step 5: Commit**

```bash
git add Experts/MTFICT/Core/StrategyTypes.mqh Experts/MTFICT/Core/MTFData.mqh Experts/MTFICT/Tests/TestRunner.mq5
git commit -m "feat: add closed-bar MTF data service with synthetic test"
```

---

### Task 2: Swings, HH/HL, and the H4/H1 bias gate

**Files:**
- Create: `Core/SwingDetector.mqh`
- Create: `Core/BiasEngine.mqh`

**Interfaces:**
- Consumes: `Bar[]` (closed) and config (`pivotBars`, default 2).
- Produces: `bool FindSwings(const Bar[] bars, int pivotBars, Swing[] &out)` — confirmed fractals only (a bar is a swing only after `pivotBars` bars on each side exist); `out` ordered oldest→newest with `isHigh`, `price`, `index`. `struct Bias { bool valid; bool bullish; string reason; double lastSwingPrice; }` and `bool ComputeBias(const Swing[] swings, Bias &out)` — bullish if the most recent two swing lows are higher than the prior (HL) and the most recent two swing highs are higher (HH) in the confirmed sequence; `ComputeBias` must require at least 2 lows and 2 highs and otherwise return `valid=false` with reason. `bool BiasAgrees(const Bias h4, const Bias h1, bool &allowed, string &why)` — allowed only if both valid and both same direction; `why` logs both biases on failure.

- [ ] **Step 1: Write the failing test** — `TestSwings`: feed 12 synthetic bars with a known peak at index 4 and trough at index 8; assert `FindSwings` reports the peak only after bars 5–6 exist (i.e., with a truncated array ending at 4, the peak is not reported). `TestBiasHHHL`: swings producing HL+HL and HH+HH → bullish valid; the reverse → bearish; mixed (HH but lower low) → valid but not both → gate must fail. `TestBiasAgrees`: H4 bull / H1 bear → allowed=false and `why` contains both directions.
- [ ] **Step 2: Run test to verify it fails** — expect failure (missing symbols).
- [ ] **Step 3: Implement `SwingDetector.mqh` and `BiasEngine.mqh`** per interfaces.
- [ ] **Step 4: Run test to verify it passes** — all three tests PASS.
- [ ] **Step 5: Commit**

```bash
git add Experts/MTFICT/Core/SwingDetector.mqh Experts/MTFICT/Core/BiasEngine.mqh Experts/MTFICT/Tests/TestRunner.mq5
git commit -m "feat: add swing detection, HH/HL bias, and H4/H1 agreement gate"
```

---

### Task 3: M15 Points of Interest and pullback validity

**Files:**
- Create: `Core/POIEngine.mqh`

**Interfaces:**
- Consumes: M15 `Bar[]` (closed), config (`minFvgPoints`, `obLookback`).
- Produces: `struct POI { bool bullish; double top, bottom; int bornBar; bool mitigated; }`; `void DetectPOIs(const Bar[] bars, POI[] &out)` — bullish FVG = gap where `bars[i].low > bars[i-2].high` over three consecutive completed candles; zone = [bars[i-2].high, bars[i].low]; bearish mirror. Order blocks: last opposite-direction candle before the impulse that created the FVG (simple rule: the most recent down candle before a bullish FVG), zone = that candle's range. Both stored unmitigated; `mitigated` set when a later candle's body closes through the near side. `bool PullbackValid(const Bar[] bars, int swingIdx, int fromBar)` — true if no closed M15 candle at/after `fromBar` has `low < swingLow` (the swing low that defined the pullback). The "reached" test (M5 later) belongs to Task 4; here only POI construction and M15-side invalidation.

- [ ] **Step 1: Write the failing test** — `TestPOIFVG`: three synthetic M15 bars with `low[2] > high[0]` and body gaps; assert one bullish FVG with the exact zone. `TestPullbackInvalidation`: a later candle with `low < swingLow` invalidates; a wick above the low does not.
- [ ] **Step 2: Run test to verify it fails.**
- [ ] **Step 3: Implement `POIEngine.mqh`.**
- [ ] **Step 4: Run test to verify it passes.**
- [ ] **Step 5: Commit**

```bash
git add Experts/MTFICT/Core/POIEngine.mqh Experts/MTFICT/Tests/TestRunner.mq5
git commit -m "feat: add M15 POI detection and pullback invalidation"
```

---

### Task 4: M5 execution state machine (sweep → MSS → FVG → retest) with lifecycle rules

**Files:**
- Create: `Core/M5ExecutionEngine.mqh`

**Interfaces:**
- Consumes: M5 `Bar[]` (closed), the active `POI` (Task 3), config (`sweepWindow`, `minDisplacementAtr`, `minFvgPoints`, `maxExpiryBars`, `pullbackLowBufferPoints`).
- Produces: `enum class SetupState { Idle, Pullback, Swept, Mss, Fvg, RetestPending, Expired, Spent }` and `struct Setup { SetupState state; int dir; int sweepBar; int mssBar; int fvgBar; double pullbackLow; double swingLevel; int barsSinceFvg; bool spent; }`. `void Evaluate(Setup &s, const Bar[] m5, const Bar[] m15, const POI &poi, const Config &cfg, GateLog &log)` called once per new closed M5 bar, short-circuiting: sweep only in `Pullback`/after touch; MSS requires close above the most recent M5 swing high formed after the sweep bar with body/close displacement ≥ cfg.minDisplacementAtr × ATR14 on M5; FVG requires a bullish 3-candle gap of ≥ minFvgPoints above the entry area not mitigated; retest requires price return into the FVG and a bullish close in the zone → emits entry intent (this is the `Decision` trigger, consumed by `Strategy`). Lifecycle per design 5.2: M5 close below the running lowest low kills the M5 stage (`Expired`); M15 close below the defining swing low kills the M15 stage (caller resets to `Idle`); no retest within `maxExpiryBars` after FVG → `Expired`; a stop-out or new position sets `Spent` (no re-entry on the same POI); while a position is open, `Evaluate` does nothing. Entry intent carries: direction, `pullbackLow` (lowest low from sweep bar through retest bar minus buffer), the M5 swing level, and the M5 bar index/time.

- [ ] **Step 1: Write the failing test** — `TestSweepRequiresReclaim`: low pierces POI low, no reclaim → no `Swept`. `TestMSSNeedsDisplacement`: close beyond swing high but small range vs. ATR → no MSS. `TestFvgMitigated`: FVG later pierced through by a close → `Fvg` not tradeable. `TestExpiry`: FVG forms, no retest for `maxExpiryBars` → `Expired`. `TestStopoutSpendsSetup`: after a stop-out, same POI cannot produce a new entry (`Spent`). `TestEntrySequence`: scripted full chain → entry intent with `pullbackLow` = min(low) of [sweepBar..retestBar] − buffer.
- [ ] **Step 2: Run test to verify it fails.**
- [ ] **Step 3: Implement `M5ExecutionEngine.mqh` per interfaces and design 5.2.**
- [ ] **Step 4: Run test to verify it passes** — all six tests PASS.
- [ ] **Step 5: Commit**

```bash
git add Experts/MTFICT/Core/M5ExecutionEngine.mqh Experts/MTFICT/Tests/TestRunner.mq5
git commit -m "feat: add M5 sweep/MSS/FVG/retest state machine with lifecycle rules"
```

---

### Task 5: Risk layer (lot sizing, broker constraints, fill price)

**Files:**
- Create: `Core/RiskManager.mqh`

**Interfaces:**
- Consumes: `Decision` (direction, SL price), fill price and lot inputs from the caller, and a `BrokerProps`/`AccountInfo` snapshot passed in (not called directly), so it is testable with synthetic values.
- Produces: `enum class RiskResult { Ok, BelowMinLot, AboveMaxLot, SlTooClose, BeyondDeviation, AtOrBeyondSl, NoFreeMargin, BadSymbol }` and `bool CalcLot(const Decision &d, double fillPrice, const SymProps &sp, const AcctProps &ap, double riskPct, double maxDevPct, double &lot, RiskResult &why)`. Formula: `riskMoney = ap.balance × riskPct`; `slDist = |fillPrice − d.slPrice|`; `valuePerPrice = sp.tickValue / sp.tickSize` (fallback `contractSize`); `lotRaw = riskMoney / (slDist × valuePerPrice)`; `lot = floor(lotRaw / sp.lotStep) × sp.lotStep`; then min/max check, `slDist × sp.point ≥ sp.stopLevel`, deviation check `|fillPrice − d.triggerPrice| ≤ maxDevPct × slDist`, and margin check via `ap.calculator` (see note). Note: MQL5 margin requires the trade server; the pure core uses a caller-supplied free-margin-per-lot estimate from the snapshot (computed by the EA via `OrderCalcMargin` at call time) and the core only compares. The EA passes the result of `OrderCalcMargin` for the intended lot.

- [ ] **Step 1: Write the failing test** — `TestLotMath`: balance 10000, risk 1%, SL 20.0 points on a symbol with tickValue 1.0 per 0.01, contract 1 → expected `lot = floor(100/(20×1.0)/step)×step` with step 0.01 → 0.50 exactly (assert equality after rounding to step). `TestBelowMinLot`: same but SL 1000 → below min. `TestSlTooClose`: SL distance < stop level. `TestBeyondDeviation`: fill 30% beyond trigger. `TestAtOrBeyondSl`: fill at SL → refused.
- [ ] **Step 2: Run test to verify it fails.**
- [ ] **Step 3: Implement `RiskManager.mqh` per interface and formula.**
- [ ] **Step 4: Run test to verify it passes** — all five tests PASS, including the exact 0.50 lot (rounding down to step, not to nearest).
- [ ] **Step 5: Commit**

```bash
git add Experts/MTFICT/Core/RiskManager.mqh Experts/MTFICT/Tests/TestRunner.mq5
git commit -m "feat: add risk-based lot sizing with broker constraint checks"
```

---

### Task 6: Execution, one-position rule, 3R exit plan, daily caps

**Files:**
- Create: `Core/PositionManager.mqh`

**Interfaces:**
- Consumes: `Decision` + validated `lot`; broker access (this is the only layer with broker/account writes).
- Produces: `bool SendEntry(const Decision &d, double lot, RiskResult &why)` — builds `MqlTradeRequest` with `ORDER_TYPE_BUY/SELL`, `SL`/`TP` per the 3R plan (half: TP at 2R; remainder: no TP, managed by trailing), magic number, symbol, deviation input; handles filling mode via `SYMBOL_FILLING_MODE`; retries once on transient `TRADE_RETCODE_REQUOTE/PRICE_CHANGED` with logging, then gives up with the retcode logged. `bool HasOwnPosition()` — any position with this magic on this symbol. `void OnNewBar/OnTick Manage()` — for each own position: after fill, split? (MQL5 partial close via `ORDER_TYPE_PARTIAL`/close volume) — implementation: send a partial close of half volume when price reaches 2R (limit order or market-on-touch via polling), then move the remainder SL to breakeven at 1R and trail by step thereafter, never against position. Daily caps: `int TradesToday()`, `bool DailyLossLimitHit()` — measured from day-start equity (`HistorySelect` day start balance vs current equity; document the exact definition in code comment: closed+floating P/L vs day-start equity), blocking new entries when hit; log which cap.

- [ ] **Step 1: Write the failing test** — pure logic only where possible: `TestDailyCounter` with a fake clock/history stub (inject a `HistorySource` interface; the test supplies scripted closed trades) asserting the cap counts trades and blocks at the limit. `TestOnePosition`: `HasOwnPosition` returns true when a position with the magic exists; false for a different magic. `TestSlNeverAgainst`: given a scripted price path, the trailing/BE helper never lowers a BUY SL or raises a SELL SL.
- [ ] **Step 2: Run test to verify it fails.**
- [ ] **Step 3: Implement `PositionManager.mqh`** (broker calls in the EA wiring only; the testable helpers take injected sources).
- [ ] **Step 4: Run test to verify it passes.**
- [ ] **Step 5: Commit**

```bash
git add Experts/MTFICT/Core/PositionManager.mqh Experts/MTFICT/Tests/TestRunner.mq5
git commit -m "feat: add order path, one-position rule, 3R exit plan, daily caps"
```

Note: the broker-touching part (order construction, `OrderSend`, partial closes) is verified in stage 5/7 by a demo/small live order and the tester, not by unit tests — that is an accepted, logged risk boundary of this plan.

---

### Task 7: Diagnostics, EA wiring, full-stack integration

**Files:**
- Create: `Core/Diagnostics.mqh`
- Modify: `MTFICT.mq5` (new)
- Modify: `Tests/TestRunner.mq5`

**Interfaces:**
- `Diagnostics` — `void LogGate(const GateRecord &r)` appends one CSV row (time, timeframe, gate name, measured, threshold, pass, short-circuit reason) and writes the Experts log; `void LogLifecycle/Order(...)` for signal/order events. CSV path under `MQL5/Files/` with EA name prefix, appended per run (header once).
- `MTFICT.mq5` — inputs (symbol, magic, risk %, max dev, pivot window, displacement ATR mult, min FVG points, sweep window, expiry bars, buffer points, target R plan, daily trade/loss caps, BE/trailing toggles, premium/discount optional filter default off, log path); `OnInit` validates inputs (risk >0..100 — 0 is rejected per T8 step-1 clear-rejection, not a silent no-trade; T7 line reconciled — see Ruling in progress.md; positive step/levels, symbol exists) and returns `INIT_PARAMETERS_INCORRECT` with a log on failure; `OnTick` — once per new closed M5 bar (track last evaluated M5 time), builds snapshots from `CMTFData`, runs `Strategy::Evaluate` → `Decision`, logs the full gate record, and on a BUY/SELL entry calls `RiskManager::CalcLot` then `PositionManager::SendEntry`, with `HasOwnPosition` and daily caps checked first; `OnTradeTransaction`/`OnTrade` update setup state (`Spent` on deal exit for our magic) and management via `PositionManager::Manage`. No other layer runs on ticks.

- [ ] **Step 1: Write the failing test** — `TestGateLogCompleteness`: feed a scripted sequence through the full core (with injected data/risk) and assert every bar produces a log record with at least one gate and a non-empty short-circuit reason when no trade occurs; assert the CSV file gets a header and one row per evaluation.
- [ ] **Step 2: Run test to verify it fails.**
- [ ] **Step 3: Implement `Diagnostics.mqh` and `MTFICT.mq5` wiring.**
- [ ] **Step 4: Run test to verify it passes**, then compile in MetaEditor (Windows) — if compile fails here, fix and re-run; the plan's exit condition is a clean compile.
- [ ] **Step 5: Commit**

```bash
git add Experts/MTFICT/Core/Diagnostics.mqh Experts/MTFICT/MTFICT.mq5 Experts/MTFICT/Tests/TestRunner.mq5
git commit -m "feat: add diagnostics and EA wiring; full-stack integration"
```

---

### Task 8: Strategy-tester validation and the validation protocol

**Files:**
- Modify: `Experts/MTFICT/Tests/TestRunner.mq5` (optional: add a "no-future-data" check by re-running the core on a truncated series and asserting the same decision)
- No source changes expected unless the tester exposes a defect.

**Interfaces:**
- Consumes: the compiled EA, broker demo account, XAUUSD history and tick data.

**Procedure (per design 5.6):**
1. Compile in MetaEditor; attach to demo; confirm no compile errors and input validation works (set risk=0 and an invalid symbol → clear rejection, not a silent no-trade).
2. Strategy tester, "Every tick based on real ticks" if available (else documented fallback), XAUUSD M5, full available history, fixed deposit, real spread/commission where possible. Record: trade count, win rate, profit factor, expectancy, max DD, longest streak, trades/year, per-year breakdown.
3. Held-out split: develop on the earlier portion; run the later portion once, unmodified, and record both. If poor, iterate and judge on a *fresh* later period; log each round with changes and prior results. Never tune on the judged period.
4. Spread sensitivity: rerun at doubled spread and at the least-favorable realistic spread; note trades surviving and whether the edge persists.
5. No-future-data check (unit): core decision on series truncated at N equals decision computed with the full series as long as N is before the entry bar.
6. Forward/paper: 4 weeks on demo with live ticks, same settings; compare trade frequency and behavior to backtest expectations, not profit.
7. Record broker, symbol suffix, account type (netting/hedging), history depth, tick source, and any deviation from this protocol in a `VALIDATION.md` in the repo.

- [ ] **Step 1: Run the tester backtest and capture the metrics above** into `VALIDATION.md` (dev period and held-out period separate).
- [ ] **Step 2: Run spread sensitivity and record.**
- [ ] **Step 3: Run the no-future-data unit test**; fix any defect found and re-run all tests.
- [ ] **Step 4: Run the 4-week paper observation; record frequency/behavior.**
- [ ] **Step 5: Commit `VALIDATION.md` and any fixes** with the round log.

---

## Self-Check (run before handing to the user)

- Every design section maps to a task: MTF data (T1), swings/bias (T2), M15 POI (T3), M5 chain/lifecycle (T4), risk (T5), execution/management/limits (T6), diagnostics/wiring (T7), validation (T8). No goal left unimplemented.
- No task carries more than one independent deliverable; T6 is split into a testable core (counters, one-position, SL-direction) and broker-touching code verified in-tester (accepted boundary, noted).
- Signature consistency: `Decision`, `Setup`, `GateRecord`, `SymProps`, `AcctProps` defined once in `StrategyTypes.mqh` and reused verbatim by T4–T7.
- Review Focus items each map to a named test: T1 (closed-only + recompute), T2 (gate short-circuit via `BiasAgrees`), T4 (spent setup + no re-entry), T5 (fill/slippage and each refusal reason), T6 (daily cap + SL direction + one-position).
