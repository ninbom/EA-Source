# MTFICT / XAUUSD ICT-SMC EA — Validation Protocol and Results Template

**Status: protocol + results template. No backtest, spread-sensitivity, or paper results are recorded in this file by the implementer.**
The Strategy Tester, the demo account, live tick data, and the 4-week paper are **HUMAN-ONLY** in this environment (no headless MQL5 runtime/terminal). Every numeric field below is a placeholder (`[FILL: ...]`) or `N/A` with a reason. Do not treat any number here as a result, and do not fill a field from memory or from a prior, differently-configured run.

- **EA under test:** `Experts/MTFICT/MTFICT.mq5` / `MTFICT.ex5` (T8 build record in §9).
- **Test harness:** `Experts/MTFICT/Tests/TestRunner.mq5` / `TestRunner.ex5` (29 tests; runtime is human-only).
- **Design:** `docs/superpowers/specs/2026-12-06-mtf-ict-smc-ea-design.md`, §5.6 (validation protocol).
- **Last recorded human test-suite run (not validation):** 28/29, pre-fix, `TestRunner_results.txt` at the terminal's `MQL5\Files` (2026-12-08 00:20:34), failing `TestGateLogCompleteness` on the CSV header. The fixed build is deployed but has **not** been re-run by the human; expected 29/29. See §2.1.
- **Observed pre-fix tester artifact:** a headerless, blank-line-separated `MTFICT_gates.csv` (6,831,100 bytes, 29,821 lines, 2026.01.01 00:00:00 → 2026.05.25 14:20:00) is present in the tester agent's `MQL5\Files` from an earlier run. It is **not** validation evidence. The fixed `DiagnosticsInit` refuses to append to a non-empty file that does not start with the CSV header (fail-closed), so delete/rename it or use a fresh `InpLogPath` before the first fixed-build run (see §2.4).
- **T8 source change:** `MTFICT.mq5` now rejects `InpRiskPercent <= 0` at init (the brief's step-1 requirement). `MTFICT.ex5` was rebuilt and deployed; `TestRunner.mq5` was **not** changed and its 29 tests are unchanged. See §9 and the commit/round log.

---

## 1. What this validates — and what it does not

This protocol tests whether the EA (a) runs correctly on real history and live ticks, (b) evaluates once per closed M5 bar with complete diagnostics, (c) sizes/sends/manages within the designed risk and limits, and (d) whether the strategy's edge survives costs and a period it was not tuned on.

It does **not** prove profitability or future performance. The deliverable is a validated process and an honest evidence record, not a profit claim. A negative or flat result is a valid and useful outcome.

**Non-evidence to reject (design §5.6):**
- Fewer than ~30 trades in the judged period.
- Results that depend on one or two outliers.
- Parameters that only work at exact backtest values (e.g., a spread/leverage/deposit value never observed outside the test).

**Pre-registration rule:** before the held-out run, write down what would count as acceptable (§3.3). Do not set or move the acceptance criteria after seeing the held-out result.

---

## 2. Pre-flight: build, deploy, and input validation (human steps)

### 2.1 Build, deploy, sync

1. Compile both sources in MetaEditor and require **0 errors / 0 warnings**:
   - `Experts/MTFICT/MTFICT.mq5` → log `Experts/MTFICT/_build_t8_ea_final.log`: `Result: 0 errors, 0 warnings, 4262 ms`.
   - `Experts/MTFICT/Tests/TestRunner.mq5` → log `Experts/MTFICT/Tests/_build_t8_final.log`: `Result: 0 errors, 0 warnings, 10300 ms`.
   - If you change any source, rebuild the matching `.ex5` and redeploy; do not run a stale binary.
2. Deploy `MTFICT.mq5` + `MTFICT.ex5` (and the `Core/*.mq5` / `Tests/TestRunner.*` if changed) to the terminal's `MQL5\Experts\MTFICT` tree. Verify SHA-256 repo == terminal for every deployed file. The T8 build record (this exact state) is:

   | file | SHA-256 |
   |---|---|
   | `Experts/MTFICT/MTFICT.mq5` | `F940B0EB891B69FDDB0BBA9CB5A86D9E1E02C183AAF1BC408771E54FDE728940` |
   | `Experts/MTFICT/MTFICT.ex5` | `D06ADD48B1422AF2D088E8AE08786AF602C293046D40FFC16EDE79426C003C83` |
   | `Experts/MTFICT/Tests/TestRunner.mq5` | `12450482AFA804F7B29A79772083D97A1ABCF6514AE2E5F2BDB855EFE07848E2` |
   | `Experts/MTFICT/Tests/TestRunner.ex5` | `4F9FBBB6815FA5E72FE6610865E7A043FE53D113B8DA932E352029E55CCC6EC1` |
   | `Core/*.mq5` (all 11) | unchanged from the T7 review-clean set; re-verify all hashes after any deploy |

   `MTFICT.ex5` was rebuilt after the T8 `OnInit` risk fix; `TestRunner.ex5` was restored to the deployed known-good build (its source is unchanged). Re-verify the hashes at run time; the table is the expected state.
3. **Run the deployed TestRunner and record the result.** Expected: `=== TestRunner: 29/29 passed ===`, `SUITE PASSED`, and `RESULT PASSED 29/29` in `MQL5\Files\TestRunner_results.txt`. The last recorded file was 28/29 (pre-fix CSV header failure); the fixed build has not been re-run. If any test fails, stop the validation, fix, re-run the whole suite, and log the failure/fix in §9.
4. Only after the suite is 29/29 and the hashes match, proceed to the backtest. The suite is a regression gate, not a substitute for the tester.

### 2.2 Attach, account, symbol, and inputs

- Attach to a **demo** account (paper). Record the broker, server, account number (masked), account currency, leverage, and **account type (netting vs hedging)**. The currently running demo is `Exness MT5 Trial14 — Demo Account — Hedge` (hedging); the **live** account type must be recorded separately. The EA's one-position rule is scoped to its magic number; on a netting account, an opposite-direction position from another EA on the same symbol can merge with ours — this EA should be the only EA trading that symbol.
- **Exact symbol and suffix.** All layers are `_Symbol`-bound. `InpSymbol` must be empty or exactly equal to the chart symbol. If the broker's gold symbol carries a suffix (`XAUUSD.m`, `XAUUSD@`, `XAUUSD+`, etc.), use that exact symbol on the chart and record it; do not assume the plain `XAUUSD` name. A non-empty `InpSymbol` that does not equal `_Symbol` is rejected at init.
- Chart timeframe for the tester: **M5** (the EA's decision timeframe). H4/H1/M15 are derived from the same symbol.
- Fix the tester deposit and leverage for every run (record the values). Use real commission and swap where the broker provides them. Fixed inputs are required for comparable results.
- Record the exact input set (all inputs) for every run. Defaults in the source (`MTFICT.mq5`):

  | input | default | notes |
  |---|---|---|
  | `InpSymbol` | `""` | empty = chart/_Symbol; must match if set |
  | `InpMagic` | `20261207` | non-zero |
  | `InpRiskPercent` | `1.0` | **1–100 after the T8 fix** (0 is rejected at init) |
  | `InpMaxDeviationPct` | `25.0` | 0–100 |
  | `InpPivotBars` | `2` | ≥1 (H4/H1 bias swing window) |
  | `InpDisplacementAtr` | `1.0` | MSS displacement × ATR |
  | `InpMinFvgPoints` | `0` | ≥0 (points → price in the EA) |
  | `InpSweepWindow` | `20` | ≥1 M5 bars |
  | `InpMaxExpiryBars` | `48` | ≥1 M5 bars |
  | `InpBufferPoints` | `0` | ≥0 points |
  | `InpPartialR` | `2.0` | >0 |
  | `InpBER` | `1.0` | >0 |
  | `InpTrailStartR` | `1.0` | >0 |
  | `InpTrailStep` | `0.50` | >0 price units |
  | `InpMaxTradesPerDay` | `5` | ≥0 |
  | `InpMaxDailyLossPct` | `2.0` | >0 and ≤100 |
  | `InpUseBE` | `true` | |
  | `InpUseTrail` | `true` | |
  | `InpUseDiscountFilter` | `false` | optional; default off |
  | `InpPremiumLookback` | `20` | ≥1 H4 bars |
  | `InpLogPath` | `MTFICT_gates.csv` | relative to `MQL5/Files`; use a fresh name for the validation run |
  | `InpOrderDeviationPoints` | `20` | broker slippage tolerance, points |

  Record any value you change. The EA builds `Config` with `atrPeriod = 14` (layer default) regardless of the inputs; the M5 engine's pivot window is fixed at 2 inside `M5ExecutionEngine.mqh` (`InpPivotBars` drives only the H4/H1 bias window). These are known, documented design facts — do not "fix" them mid-validation.

### 2.3 Input-validation acceptance (brief step 1)

The EA's `OnInit` validates and returns `INIT_PARAMETERS_INCORRECT` with a printed message on failure; on success it prints `MTFICT initialized: ...` and returns `INIT_SUCCEEDED`. The actual rejection under the tester/demo is **HUMAN** (this environment cannot run it). Logic-level verification of the code is complete; the human must observe the rejection, not infer it.

| case | expected `OnInit` result | expected Experts-log text (record verbatim) |
|---|---|---|
| `InpRiskPercent = 0` (the T8 fix) | `INIT_PARAMETERS_INCORRECT`, EA does **not** start | `MTFICT init failed (parameters incorrect): risk % must be > 0 and <= 100` |
| invalid symbol (non-empty and != `_Symbol`, or non-selectable) | `INIT_PARAMETERS_INCORRECT`, EA does not start | symbol message: `symbol input must match the chart symbol (_Symbol) or be empty (all layers are _Symbol-bound)` and/or `symbol not available: <symbol>` |
| risk <0 or >100 | `INIT_PARAMETERS_INCORRECT` | `risk % must be > 0 and <= 100` |
| deviation <0 or >100 | `INIT_PARAMETERS_INCORRECT` | `max deviation % must be 0..100` |
| pivot/sweep/expiry <1 | `INIT_PARAMETERS_INCORRECT` | the matching `... must be >= 1` message |
| min FVG / buffer <0 | `INIT_PARAMETERS_INCORRECT` | `min FVG points must be >= 0` / `buffer points must be >= 0` |
| partialR/BE/trailStart ≤0, trailStep ≤0 | `INIT_PARAMETERS_INCORRECT` | `R-plan levels ... must be > 0` / `trail step must be > 0 (price units)` |
| max trades/day <0 | `INIT_PARAMETERS_INCORRECT` | `max trades/day must be >= 0` |
| daily loss ≤0 or >100 | `INIT_PARAMETERS_INCORRECT` | `max daily loss % must be > 0 and <= 100` |
| premium lookback <1 | `INIT_PARAMETERS_INCORRECT` | `premium lookback must be >= 1` |
| magic == 0 | `INIT_PARAMETERS_INCORRECT` | `magic must be non-zero` |
| empty log path | `INIT_PARAMETERS_INCORRECT` | `log path must not be empty` |
| valid inputs | `INIT_SUCCEEDED`, EA runs | `MTFICT initialized: ...` |

How to observe: attach to a demo chart (or use the tester and read the Experts/Init log). The EA must **not** start silently on a rejected input; the tester/demo must show the init failure and the message. Record the exact lines for the risk=0 and invalid-symbol cases, plus one or two other invalid cases. If the tester only says "initialization failed" without the message, capture the Experts log (the EA prints the reason).

**Fail-closed diagnostics:** if the CSV cannot be opened, or is non-empty without the header, `OnInit` returns `INIT_FAILED` and prints the reason. Before the first fixed-build run, remove/rename any stale `MTFICT_gates.csv` in the **tester agent's** `MQL5\Files` (a pre-fix headerless/blank-line file is known to be there) or set a fresh `InpLogPath`; otherwise the EA will refuse to start and this is a diagnostics/file-state issue, not a strategy fault. Verify the produced CSV's first line is exactly the header.

### 2.4 Tester model and data

- Preferred model: **"Every tick based on real ticks"** if the broker provides real tick history for the symbol/period.
- Fallback, in order, and record which one was used and why: **"Every tick based on M1 OHLC"** → **"1 minute OHLC"** → **"Open prices only"**. The fallback weakens the fill/slippage fidelity; label the run accordingly (see §6 deviations/downgrades).
- Record: symbol, period (M5), exact date range, available history depth per timeframe (M5/H1/H4/M15: date range and bar count), any gaps, tick source (real ticks vs generated), and the terminal build.

---

## 3. Backtest protocol: dev period + one-shot held-out period

### 3.1 The split (decide and record before judging)

- The two runs together cover the full available history: **dev = the earliest contiguous portion**, **held-out = the latest contiguous portion**, disjoint and adjacent (or with a recorded gap). Record the exact start/end date-time of each run and the boundary.
- Fix the split **before** the held-out run and before looking at held-out results. A deterministic rule (e.g., a pre-chosen boundary date, or the first 70% / last 30% of the available bar range) is acceptable; the important thing is that it is recorded and not moved after results.
- The dev run is where input/parameter changes are allowed (and must be logged). The held-out run uses the **final dev configuration, unmodified, exactly once**.
- If the held-out result is poor, do **not** re-run the same held-out and call it fixed. Iterate on a **fresh later period** not used in any prior round; log the round (§3.5). If no fresh period exists, the validation is negative/incomplete; do not tune on the judged period.
- Minimum sensible history: prefer ≥2 years and ≥2 distinct market regimes if available. If the available history is shorter, single-regime, or cannot support the split, **downgrade** the validation and label it as such in §6/§8.9; do not present it as meeting the full protocol.
- If a full-history smoke run was already done (e.g., the observed pre-fix tester CSV covers 2026.01.01–2026.05.25), record it as context/pre-fix in §9 and do not use it as the held-out judgment. The held-out portion must be judged once with the final configuration.

### 3.2 Runs and settings

- **Run D (dev):** dev period only, final pre-held-out configuration, fixed deposit/leverage, real spread/commission/swap, chosen tester model, visual mode off, single pass (no optimization/forward), save the tester report (HTML/CSV) and the EA diagnostics CSV, and copy the Experts log.
- **Run H (held-out):** held-out period only, the **same** configuration/build/deposit/leverage/tester model, unmodified. Run it once. Record the same evidence.
- Do not change any input between D and H because of H's result. If you must change something, that is a new configuration and H must be re-run on a **fresh** later period (new round), not the same held-out.
- The EA's diagnostics CSV logs one row per gate per evaluated M5 bar (plus lifecycle/order rows). Use it to confirm the EA actually evaluated every bar and to inspect why bars did/didn't trade. The tester report supplies the equity/trade metrics.
- Capture: tester report, EA CSV (fresh path), Experts log, exact inputs, build hashes, date/time, operator, and the tester model/deposit/leverage/spread settings.

### 3.3 Metrics to record — DEV and HELD-OUT in separate tables

Record every row for **both** periods. Use the tester report where available; the EA CSV is supporting evidence.

| metric | dev | held-out |
|---|---|---|
| Period start / end (server time, timezone) | [FILL] | [FILL] |
| Years spanned (and formula used for trades/year) | [FILL] | [FILL] |
| M5 bars in period / bars actually evaluated | [FILL] | [FILL] |
| Trade count (closed positions; note partials) | [FILL] | [FILL] |
| Wins / losses / breakeven (if any) | [FILL] | [FILL] |
| Win rate | [FILL] | [FILL] |
| Gross profit / gross loss | [FILL] | [FILL] |
| Net profit (deposit currency) | [FILL] | [FILL] |
| Profit factor (gross profit / gross loss) | [FILL] | [FILL] |
| Expectancy per trade (currency) | [FILL] | [FILL] |
| Expectancy per trade (R, if computable) | [FILL] | [FILL] |
| Average win / average loss | [FILL] | [FILL] |
| Largest winner / largest loser (outlier check) | [FILL] | [FILL] |
| Max drawdown (currency) | [FILL] | [FILL] |
| Max drawdown (% of deposit / relative) | [FILL] | [FILL] |
| Longest losing streak (trades) | [FILL] | [FILL] |
| Trades per year | [FILL] | [FILL] |
| Per-calendar-year breakdown: year, trades, win rate, PF, net P/L (mark partial years) | [FILL] | [FILL] |
| Session/time-of-day breakdown | N/A — v1 has no session filter | N/A — v1 has no session filter |
| Tester supporting metrics (relative drawdown, recovery factor, expected payoff, payoff ratio) if shown | [FILL] | [FILL] |
| EA CSV rows / distinct evaluated M5 times | [FILL] | [FILL] |

- **Trades/year** = trade count ÷ (calendar years spanned by the period). State the exact dates and the denominator; do not use a rounded 365-day figure without saying so.
- **Per-year** must cover every calendar year touched by the period; a partial year is marked partial and its trades/year is not comparable to a full year.
- **Expectancy** = net profit ÷ trade count (state whether commissions/swap are included; they should be, from the tester's real-cost settings).
- **Max drawdown**: state whether it is the tester's max equity drawdown, max balance drawdown, or both, and whether it includes floating drawdown.
- The held-out table is the judgment. The dev table explains the configuration; it does not override the held-out.

### 3.4 Pre-registered acceptance criteria (fill before the held-out run)

Set these **before** Run H and record the date. The design's hard non-evidence rule is <~30 trades in the judged period; set your own explicit thresholds for the rest.

| criterion | pre-registered value | actual (held-out) | met? |
|---|---|---|---|
| Trades in the judged period | ≥ [FILL] (design: <~30 is non-evidence) | [FILL] | [FILL] |
| Expectancy per trade after costs | ≥ [FILL] | [FILL] | [FILL] |
| Profit factor | ≥ [FILL] | [FILL] | [FILL] |
| Max drawdown (currency / % deposit) | ≤ [FILL] | [FILL] | [FILL] |
| Edge survives doubled spread (§4) | [FILL: yes/no/explained] | [FILL] | [FILL] |
| Other (outlier dependence, parameter sensitivity, etc.) | [FILL] | [FILL] | [FILL] |

Rationale/date: [FILL]. These criteria are not profitability guarantees; they are the pre-committed interpretation rules.

### 3.5 Held-out iteration round log (only if the held-out is poor)

Rule: each round is judged on a **fresh later period** not used in any prior round. Never re-judge the same held-out after changing inputs, and never tune on the held-out.

| round | date | config/inputs changed (and why) | dev result | fresh period used | result | decision (accept/reject/iterate) | next fresh period |
|---|---|---|---|---|---|---|---|
| 0 (initial) | [FILL] | none (defaults / T8 build) | [FILL] | [FILL] | [FILL] | [FILL] | [FILL] |
| 1 | [FILL] | [FILL] | [FILL] | [FILL] | [FILL] | [FILL] | [FILL] |
| 2 | [FILL] | [FILL] | [FILL] | [FILL] | [FILL] | [FILL] | [FILL] |

Each row must name the exact build/inputs. A round that re-uses a previously judged period is invalid; record it as invalid and use a fresh period.

---

## 4. Spread sensitivity

**Purpose:** cost robustness. Gold's cost per trade can erase a thin edge. A positive result at the nominal spread is not enough.

- **Runs** (same EA build, inputs, period basis, deposit, leverage, tester model, and everything else as the primary run; only the spread changes):
  1. **Primary/real** — the spread used in the main backtest (real or the configured/test spread; record the exact value and source).
  2. **Doubled** — exactly 2× the primary spread (same units).
  3. **Least-favorable realistic** — the highest realistic spread for the symbol/period (e.g., the 95th–100th percentile of observed spread, or the broker's worst realistic spread). Record the basis (percentile, observed maximum, broker statement) and the value. Do not invent an absurd spread.
- **How to set the spread:** use the tester's spread control (custom spread / "use real spread" as exposed by your build). The EA has **no spread input**; the spread enters through the tester's fills/commission. If the build cannot set an arbitrary spread, use a documented fallback and record it: a custom symbol with the target fixed spread; a modified/doubled-spread tick-data build; or the observed sub-period with the widest real spread. Do not silently skip this step.
- If the primary used real ticks, the doubled/least-favorable runs will likely require the fixed-spread/custom-symbol fallback; record that the primary was real-tick and the sensitivity was simulated.
- **Record per run:** spread value (points / price / money per lot), measurement method, trades, win rate, PF, expectancy (currency and R), net P/L, max DD, and the number/share of trades surviving vs the primary. State whether the edge persists (positive expectancy after costs, PF > 1, trade count not collapsed to noise). A zero/negative result at doubled spread is a finding, not a failure to "fix" by loosening the strategy; report it.

| run | spread (value + method) | trades | win rate | PF | expectancy | net P/L | max DD | trades surviving | edge persists? |
|---|---|---|---|---|---|---|---|---|---|
| primary | [FILL] | [FILL] | [FILL] | [FILL] | [FILL] | [FILL] | [FILL] | [FILL] | [FILL] |
| doubled | [FILL] | [FILL] | [FILL] | [FILL] | [FILL] | [FILL] | [FILL] | [FILL] | [FILL] |
| least-favorable | [FILL] | [FILL] | [FILL] | [FILL] | [FILL] | [FILL] | [FILL] | [FILL] | [FILL] |

---

## 5. Four-week forward / paper observation (human)

- **Setup:** demo/paper account, live ticks, same settings as the validated configuration (inputs, exact symbol/suffix, magic, deposit/leverage as the intended live config, commission/swap). Run for **exactly 4 consecutive weeks** (state start/end server timestamps, timezone, trading days/weeks). The EA should be the only EA on the symbol (the one-position rule is scoped to this magic; on a netting account another EA's opposite position can merge).
- **Compare frequency and behavior, not profit.** Expected behavior comes from the backtest on a comparable period (e.g., trades/day, setup frequency, holding-time distribution, gate outcomes), not from a profit target.
- **Record:**
  - Trades per day/week, total trades, entries/exits, average holding time, win/loss count (frequency only), and the spread/commission/swap/slippage actually paid.
  - Management behavior observed: 2R partial close, breakeven move, trailing start/step, SL direction (never against), and any deviation from the 3R plan.
  - One-position rule: no overlapping positions with this magic; the daily trade/loss caps when triggered; `CAP`/`DEAL_EXIT`/lifecycle log lines.
  - Backtest-vs-live behavioral divergence: setup frequency, POI selection, M15/M5 gate outcomes, fill/slippage differences, data gaps, server-time/DST effects.
  - The Experts log, the EA CSV, and the demo trade history; note any deviation (demo fill quality vs live, symbol suffix, account type, etc.).
- If the EA never trades in 4 weeks, record why (no setups / data / filters) as a finding. If it trades far more or less than the backtest expectation, investigate before any live capital. Do not judge the paper by profit.

| week | trades | entries | avg holding (bars/hours) | wins/losses (count) | spread/commission/swap paid | management actions observed | deviation from backtest expectation |
|---|---|---|---|---|---|---|---|
| 1 | [FILL] | [FILL] | [FILL] | [FILL] | [FILL] | [FILL] | [FILL] |
| 2 | [FILL] | [FILL] | [FILL] | [FILL] | [FILL] | [FILL] | [FILL] |
| 3 | [FILL] | [FILL] | [FILL] | [FILL] | [FILL] | [FILL] | [FILL] |
| 4 | [FILL] | [FILL] | [FILL] | [FILL] | [FILL] | [FILL] | [FILL] |

---

## 6. Facts to record: broker / symbol / account / history / tick source / deviations

Fill this before interpreting any result. If a fact is unknown, write `UNKNOWN` and obtain it; do not guess.

| field | value |
|---|---|
| Broker / institution | [FILL] |
| Server / account number (masked) | [FILL] |
| Account currency / leverage / deposit used | [FILL] |
| **Account type (netting vs hedging)** — demo and live | [FILL] (the running demo is hedging/"Hedge"; the live account must be recorded) |
| Exact gold symbol name and suffix (e.g., `XAUUSD`, `XAUUSD.m`, `XAUUSD@`) | [FILL] |
| Contract size / tick size / tick value / point | [FILL] |
| Min/max/step lot / stops level / freeze level | [FILL] |
| Commission (per lot per side / round turn) / swap long/short | [FILL] |
| Spread: typical / average / 95th / 99th / max, measurement method and timestamp | [FILL] |
| History depth: M5 / H1 / H4 / M15 date range and bar count; any gaps | [FILL] |
| Tick source: real ticks vs M1-generated vs M1 OHLC vs open-only; tester model | [FILL] |
| Tester date range and the dev/held-out split (exact datetimes) | [FILL] |
| Terminal / MetaEditor build; EA/TestRunner SHA-256; repo commit | [FILL] |
| Tester report file(s) and EA CSV path(s) | [FILL] |
| **Deviations from this protocol** (each: what, why, effect on the result) | [FILL] |
| **Downgrade label** — was the full protocol met, or downgraded? If downgraded, what was not verified? | [FILL] |

Deviations to watch for: tester model without real ticks; history shorter/single-regime; spread method that simulates rather than uses real spreads; missing commission/swap; demo vs live fill/slippage; symbol/suffix mismatch; account-type differences (netting vs hedging); data gaps; any input changed after the held-out run; any re-run of a judged period. Each deviation must be labeled, and a run with material deviations is **downgraded**, not presented as meeting the protocol.

---

## 7. No-future-data check — decision, coverage, and the human runtime check

**Decision: the optional no-future-data unit test was NOT added to `TestRunner.mq5`.** Reason (sound, not an oversight):

- The harness (`FeedPrefix`/`RunBars` in `TestRunner.mq5`) drives `M5ExecutionEngine::Evaluate` directly with an **expanding closed-bar prefix** (bars `0..k`) on every call; only the new `TestGateLogCompleteness` drives the thin orchestration (`StrategyStep` → `Evaluate`) with the same expanding prefix. The core never receives a bar after the current one; `Evaluate` treats the last element as the new closed bar and the EA passes only the closed series ending at the new bar.
- A "full series vs truncated at N, compare bars k<N" test would, with this driver, pass **byte-identical inputs** for every bar k<N (the full run's prefix at k is the same k+1 bars as the truncated run's). The equality would be guaranteed by the driver and could not fail because of lookahead — the future bars are not in the array the core is handed. That would be a tautological test, not evidence of no-lookahead.
- A genuine orchestration-level test would require changing the reviewed core API to accept an explicit current-bar index (or adding a future-injecting call path) — a source change to reviewed layers, out of scope for a validation task, and not verifiable here without a runtime.

**What covers the property instead (all present in the 29-test suite / code):**

- `TestClosedOnly`, `TestNoFormingBarStillReturnsCount`, `TestBoundaryAtExactClose`: `BuildClosedSeries`/`CMTFData` never return the forming bar; closure is by period (`bar.time + period <= now`), not by position, including the exact-close boundary.
- `TestSwings`: confirmed-only pivots — a swing at index 4 is absent from a 5-bar array and present once bars through index 6 exist; a swing at index 8 is absent from a 10-bar array and present at 12. No future-bar labels.
- `FeedPrefix`/`RunBars`: every `StrategyStep`/`Evaluate` call sees exactly bars `0..k`; the EA (`MTFICT.mq5`) appends only the newly closed M5 bar (`AppendTF`/`GetClosed`) and passes the closed M15 series append-only. The M5 engine's swing/ATR helpers only look backward from the last bar (`MostRecentSwing*After` over the passed array, `ATR` over `0..i`).
- The CSV/log timestamps are the closed M5 bar times; the EA evaluates once per new closed M5 bar (`g_lastEvaluatedM5`).

**Human runtime no-future-data / closed-bar check (do this in the tester and record it):**

1. Run the EA on the dev period (or a short run) with a fresh log path.
2. Open the EA diagnostics CSV. Verify:
   - Line 1 is the exact header: `time,timeframe,stage,gate,value,threshold,passed,short_circuit_reason`.
   - The `time` values are closed M5 bar open times, non-decreasing, with one or more rows per evaluated M5 bar; **no row carries the forming bar's time before that bar closes**.
   - The EA requires sufficient closed M5/M15 history to seed (it fails init if it cannot seed); the first evaluated time is the first closed M5 bar after seeding (not the forming bar), and the last is the last closed bar before the run end.
   - The number of distinct evaluated M5 times equals the number of M5 bars the EA evaluated (compare with the tester's period/bar count; note the seeded-history behavior).
   - The Experts log shows one evaluation per new closed M5 bar and no evaluation of the forming bar.
3. Record: PASS/FAIL, the CSV path, the first/last evaluated times, the distinct-time count, and any anomaly. A FAIL here is a stop-and-fix condition (it would indicate a closed-bar/data-feed or logging defect), not a tuning issue.

If you want a unit test anyway, the sound narrow form is a helper-level prefix-closure test (`ATR(full,i,p) == ATR(prefix,i,p)`; swings confirmed within the prefix are identical in the full array). It is narrower than the orchestration test, duplicates part of `TestSwings`, and was not added; it is not a substitute for the runtime check above.

---

## 8. Results template — fill after the human runs

All sections below are intentionally empty. Use `N/A` with a reason where a metric does not apply; do not leave a required field silently blank.

### 8.0 Run identity and build

| field | value |
|---|---|
| Repo commit (T8 / validation commit) | [FILL] |
| `MTFICT.mq5` / `MTFICT.ex5` SHA-256 | [FILL] |
| `TestRunner.mq5` / `TestRunner.ex5` SHA-256 | [FILL] |
| TestRunner result (29/29?) and `TestRunner_results.txt` path | [FILL] |
| Terminal / MetaEditor build, date/time, operator | [FILL] |
| Tester model / deposit / leverage / symbol/suffix | [FILL] |

### 8.1 Broker / symbol / account / history / tick-source facts

Copy §6 (all fields). Add the observed history depth and the exact dev/held-out datetimes.

### 8.2 Exact input set used for the validation runs

Copy the §2.2 table with the actual values (mark deviations from the defaults). One block for dev, one for held-out; they must be identical except the intentional spread/period.

### 8.3 Dev backtest — metrics

Copy the §3.3 table, dev column. Include the tester report path and the EA CSV path. Record the pre-registered criteria from §3.4 here or cross-reference.

### 8.4 Held-out backtest — metrics (one-shot, unmodified)

Copy the §3.3 table, held-out column. Include the tester report path and the EA CSV path. State the exact inputs/build (identical to dev). This is the judgment run.

### 8.5 Pre-registered criteria vs actual (held-out)

Copy the §3.4 table with actuals and met/not-met. State whether the criteria were set before Run H (date) and not moved after.

### 8.6 Spread sensitivity

Copy the §4 table (primary / doubled / least-favorable), with the spread method and the trades-surviving analysis. State whether the edge persists and what that means for the verdict.

### 8.7 No-future-data / closed-bar runtime check

Copy the §7 runtime-check results: PASS/FAIL, CSV path, first/last evaluated times, distinct evaluated M5 times, forming-bar check, and any anomaly. (The unit test was not added; this is the runtime substitute.)

### 8.8 Four-week paper observation

Copy the §5 weekly table plus the start/end timestamps, total trades, the backtest expectation used, and the behavioral comparison. State that profit was not the judgment criterion.

### 8.9 Deviations and downgrades

Table: deviation, reason, effect, whether the run is labeled **DOWNGRADED** and what was not verified. If the protocol was met in full, say so explicitly; if not, label it.

### 8.10 Held-out iteration round log

Copy the §3.5 table. If no iteration occurred, write "none — initial held-out judged once; no changes after it."

### 8.11 Verdict

[FILL: what the evidence supports; whether the protocol was met or downgraded; the held-out outcome against the pre-registered criteria; any defects found and fixed; and an explicit statement that this is not a profit guarantee or a live-trading recommendation. Do not claim a backtest or paper run that was not executed.]

---

## 9. T8 build/evidence record and change log

### 9.1 What T8 delivered

- `VALIDATION.md` (this file): the full protocol, results template, facts/deviations recording, the no-future-data decision and coverage, and the human-run checklist.
- **No new unit test** (see §7 for the sound reason and the coverage that replaces it).
- **One input-validation fix:** `Experts/MTFICT/MTFICT.mq5` now rejects `InpRiskPercent <= 0` at init (`risk % must be > 0 and <= 100`), matching the brief's step-1 requirement that risk=0 is a clear rejection rather than a config that silently never trades. `MTFICT.ex5` was rebuilt (0/0) and deployed; `TestRunner.mq5`/`.ex5` were not changed.
- No core/strategy/risk/execution source changes.

### 9.2 Build record (expected state; re-verify at run time)

| item | value |
|---|---|
| `MTFICT.mq5` compile | 0 errors, 0 warnings, 4262 ms (`_build_t8_ea_final.log`) |
| `TestRunner.mq5` compile | 0 errors, 0 warnings, 10300 ms (`Tests/_build_t8_final.log`) |
| `MTFICT.ex5` SHA-256 | `D06ADD48B1422AF2D088E8AE08786AF602C293046D40FFC16EDE79426C003C83` |
| `MTFICT.mq5` SHA-256 | `F940B0EB891B69FDDB0BBA9CB5A86D9E1E02C183AAF1BC408771E54FDE728940` |
| `TestRunner.mq5` SHA-256 | `12450482AFA804F7B29A79772083D97A1ABCF6514AE2E5F2BDB855EFE07848E2` |
| `TestRunner.ex5` SHA-256 | `4F9FBBB6815FA5E72FE6610865E7A043FE53D113B8DA932E352029E55CCC6EC1` |
| Deploy | `MTFICT.mq5` + `MTFICT.ex5` copied to the terminal `MQL5\Experts\MTFICT`; repo==terminal hashes verified for all 15 deployed files |
| TestRunner | source unchanged; deployed `TestRunner.ex5` restored to the known-good build (4F9FBBB6...) |
| Last human suite run | 28/29, pre-fix CSV header failure (2026-12-08 00:20:34) — **not** the fixed build; re-run required for 29/29 |
| Stale tester CSV | headerless/blank-line `MTFICT_gates.csv` in the tester agent's `MQL5\Files` (pre-fix); delete/rename or use a fresh `InpLogPath` before the fixed run |

### 9.3 Round log (human)

| round | date | change | dev result | held-out/fresh period | result | decision |
|---|---|---|---|---|---|---|
| 0 (T8) | 2026-12-08 | add VALIDATION.md protocol/template; reject risk=0 at init; rebuild/deploy MTFICT.ex5 | n/a (no backtest run by implementer) | n/a | n/a | human to execute §2–§8 |

The implementer did not run the Strategy Tester, the demo account, live ticks, or the 4-week paper, and did not fabricate any metric. Those executions and all numbers are the human's; fill §8 and append any further rounds here.
---

## 10. Known limitations and accepted boundaries (final-review fix wave)

Recorded for the final whole-branch review. No reviewed layer was re-implemented;
these are documentation, accepted-risk-boundary, or test-only changes.

### 10.1 I1 窶・H4/H1-only bias gate (documented; no code change)
The bias gate remains H4-vs-H1 only, per the reviewed T2 interface. It does NOT
require the agreed H4/H1 direction to match the active M15 POI/M5 direction, so a
counter-trend M15/M5 setup can pass the gate (the I4 SELL test deliberately uses a
bullish H4/H1 bias with a bearish POI). This is a known gap vs the design's
aspirational "HTF direction gates trading". No POI-direction filter was added this
wave (a strategy-semantics change beyond T2). A code comment was added in
`Core/Strategy.mqh`.

### 10.2 I3 窶・in-position CSV rows + Manage() 3R logging (logging only)
While a position with this EA's magic is open, the M5 chain is skipped (entries
stay suspended; management still runs via `Manage` every tick), but the EA now
emits one per-bar `Lifecycle/InPosition` CSV row per evaluated new closed M5 bar,
and `PositionManagerBroker.Manage()` now emits `Order/MANAGE_SL`,
`MANAGE_SL_FAILED`, `MANAGE_SL_SKIPPED`, `MANAGE_PARTIAL`, and
`MANAGE_PARTIAL_FAILED` rows for 3R SL moves, partial closes, and their failures.
No trading behavior changed. The test-driven `TestGateLogCompleteness` CSV
assertions are unaffected (it does not run the EA's OnTick or the broker Manage).

### 10.3 M6 窶・broker HistorySelect-failure boundary (in-tester/demo)
The broker `TradesTodayEx` fail-closed branch (HistorySelect failure -> block, not
zero trades) is the in-tester/demo boundary; the pure `INT_MAX` sentinel is
unit-tested by `TestDailyCounter`. In-tester check: force a history-read failure
and confirm the EA blocks new entries (does not trade as zero-trades).

### 10.4 M7 窶・PullbackValid is a T3 API/test artifact (no production caller)
`POIEngine.PullbackValid` has no production caller in v1. The production M15
invalidation is the engine's close-based `M15StageDead` (design 5.2: an M15 CLOSE
beyond the defining swing kills the M15 stage). PullbackValid is wick-based (any
low below the swing) and must NOT be wired into the engine. Documented in the
`POIEngine.mqh` header; do not wire it.

### 10.5 M8 窶・SendEntry requote/price-changed retry (in-tester/demo)
The broker `SendEntry` retry on `TRADE_RETCODE_REQUOTE`/`PRICE_CHANGED` re-sends at
the fresh price without re-running the deviation/size check (broker-touching,
accepted risk boundary). In-tester note: in a fast market a retry should not
silently send larger-than-intended risk; re-check deviation / re-size if strict
compliance is later required.

### 10.6 Hygiene and test count
- `_build_*.log` is gitignored; build logs are kept as sync evidence, not committed.
- The pre-existing uncommitted plan edit reconciling the T7 risk input to
  ">0..100" (risk=0 rejected per T8 step 1) is included in the fix-wave commit,
  together with the M2 near-side plan edit.
- Test count is now **32** (29 prior + I2 `TestBiasBlockResetsSetup` + I4
  `TestSellEntryChain` + M5 `TestDiagnosticsFailClosedHeaderless`). The human must
  re-run the deployed TestRunner for 32/32; the 29 prior must stay green. The new
  tests are written to compile 0/0 and are runtime-human-gated (no headless
  MQL5 runtime here).

### 10.7 Build/sync evidence (final-review fix wave)
```
Build (MetaEditor64, 0 errors / 0 warnings):
  Tests/TestRunner.mq5 : 0 errors, 0 warnings, 10189 ms (Tests/_build_t9_final.log)
  MTFICT.mq5           : 0 errors, 0 warnings,  4330 ms (_build_t9_ea_final.log)

SHA-256 (repo == terminal, all verified OK):
  Core/Strategy.mqh               DD56C70F2E431CFAB701373FE395596C450B0287843D46A04C23E030BC16E82E
  Core/PositionManagerBroker.mqh  3B17536655757E8CB54AD973A6DF3B442810C8131DE1836F2DF7976B81BCFB0B
  Core/POIEngine.mqh              605CB337B71472AF939443886D8B2DBD1C42CD3189B45C5CBE12B9EBF81E1D77
  MTFICT.mq5                      CBA19AA5F473759C8CB06530455C632189B4A58F2162DD9B2756C5EB3B5245C4
  MTFICT.ex5                      53C214B8E76DD552A48FF207176492B243155CB26732EEC41DE853BDB492B22A
  Tests/TestRunner.mq5            0E37BE23D2069224619244B47BF521A1B8D10D4F18B030C221160420B9FD687D
  Tests/TestRunner.ex5            CBD4BF7E135C05F18F9076469280D4C1AA37A75A75E6225BF6153FDF803176EF
```
All seven deployed files were copied to the terminal `Experts/MTFICT` folder and
SHA-256 repo==terminal verified. The `.ex5` binaries are gitignored; the hashes and
the retained build logs are the sync evidence. The fixed build still requires the
HUMAN suite re-run (32/32 expected), the MTFICT full-stack run, and the
backtest/spread/paper execution (none of which the implementer can run here).