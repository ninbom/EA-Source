# Design: Multi-Timeframe ICT/SMC Trading EA (MQL5)

- Date: 2026-12-06
- Status: approved for planning
- Requires: MetaEditor on Windows (or a Windows VM) to compile and run
- Platform: MetaTrader 5 (Windows MetaEditor required to compile)
- Language: MQL5, native only
- Instrument: XAUUSD (symbol name is an input; brokers differ in suffix)
- Directions: BUY and SELL, one shared mirrored logic core

## 1. Intent and why

Build a real MQL5 expert advisor that automates a multi-timeframe ICT/SMC setup and that can be
backtested and validated honestly: if the out-of-sample results hold up, the user trades it; if not,
the strategy is changed and re-validated, never "fixed" by curve-fitting the backtest.

A second reason exists and shapes the architecture: the user's longer-term plan is a product in which
a user describes a strategy and an AI, carrying the user's judgment, produces the EA. That promise is
only credible once one EA has been built and validated with real discipline. So the code is being
built so that the *strategy rules* live in a separate, testable decision core from the *broker
mechanics* (order sending, lot sizing, daily caps). A later product plugs new strategy specs into
that same core instead of rewriting it.

The first build is the whole strategy as described, not a demo of part of it.

## 2. Goals, non-goals, anti-goals

Goals:
- Working EA implementing the full H4 → H1 → M15 → M5 chain for BUY and SELL.
- Higher-timeframe direction gates trading: H4 and H1 must both agree; M5 never sets direction.
- All signals computed from confirmed, closed candles only (no repainting, no look-ahead).
- Configurable stages: structure detection, pullback/Point-of-Interest, M5 confirmation (SSL sweep,
  MSS with displacement, bullish FVG), entry model (FVG retest initially), stop, target method.
- Risk-based lot sizing from a configurable risk percentage, validated against broker constraints.
- Trade management: optional break-even, optional trailing, SL fixed unless management rules move it.
- Daily limits: maximum trades per day, maximum daily loss; one active position per symbol.
- Full audit trail: every gate evaluated every bar, with the measured value and why a trade was or
  was not opened, written to a log file as well as the Experts log.
- Validation discipline: synthetic module tests, backtest on real ticks, out-of-sample and
  walk-forward checks, spread sensitivity, and a forward/paper period before any live capital.

Non-goals:
- The AI product / user-input platform itself. This build is the reference implementation and the
  evidence base; the product architecture keeps the same seam but is not built here.
- MQL4. No DLLs. No external trading libraries.
- Grid, martingale, averaging-down, news filters, economic-calendar integration, multi-account
  management, automated parameter optimization farms.
- Promising profitability. The deliverable is a validated process, not a profit claim.

Anti-goals (things that would make this a failure even if the numbers look fine):
- Any rule whose parameters were tuned on the same data used to judge it, without an untouched
  out-of-sample check.
- Signals that depend on unfinished candles, on the forming M5 bar, or on future data.
- Trading when H4 and H1 conflict, or letting M5 override the higher-timeframe gate.
- Orders that ignore broker minimums, stop levels, filling mode or margin.
- A log that says "signal" without the values that produced it.

## 3. Constraints

- Native MQL5. Compiles in MetaEditor on Windows. (The macOS MetaTrader 5 app has no MetaEditor, so
  compilation happens on a Windows machine or Windows VM; the editor is not available in this
  environment, so the code is delivered in MetaEditor-ready form and must be compiled there.)
- XAUUSD realities: spread varies, swap/commission apply, brokers differ in min lot, lot step, stop
  level, freeze level and contract/tick values. Nothing is hardcoded: all such values are read from
  the broker at runtime and every order is validated before sending.
- Decisions are made once per M5 bar, from closed bars. A decision taken at the close of M5 bar N is
  executed on the first available tick after that close; no intrabar signal generation in v1.
- Strategy parameters are exposed as EA inputs so the same binary can be validated and later
  reconfigured, including by a product user.

## 4. Approaches considered

1. **Single linear EA.** One program, one `OnTick`, all four timeframes and all stages inline.
   Cheapest to write and to get a first backtest. Cost: every stage is entangled with every other,
   so the staged validation the user asked for becomes hard, "why no trade" means stepping through a
   long path, and the later product would need a rewrite to reuse the rules.

2. **Modular EA with a pure decision core (chosen).** Separate layers: an MTF data service that only
   exposes closed bars; a strategy engine that turns snapshots of those bars into a decision
   (BUY / SELL / no trade) plus the reason and the gate values; a risk layer that turns decision +
   SL distance + account state into a validated lot size; an execution layer that sends the order and
   manages the position; a diagnostics layer that logs the full gate evaluation. The EA glue stays
   thin. Cost: more files and more up-front structure. Payoff: each stage is testable on its own,
   the short-circuit "first failed gate" log is meaningful, synthetic bar series can drive the core
   without a chart, and the strategy/rules boundary is exactly the seam a future product needs.

3. **Prototype the rule stack outside MQL5 first** (export data, evaluate in Python, then port).
   Honest about costing a second implementation and a second validation. Worth it only if the user
   already has that pipeline and data. Not chosen now, but its best idea is adopted: a synthetic
   series test harness that feeds the pure decision core directly.

Recommendation: 2, with the test harness from 3 built in from the start.

## 5. The system as decided

### 5.1 Layers and files

- `MTF Data` — per timeframe (H4, H1, M15, M5) a closed-bar series with timestamps. Exposes only
  confirmed bars; the forming bar is never returned to the strategy. Copies arrays at decision time.
- `Structure` — swing high/low detection (fractal: a bar extreme with N bars on each side lower/higher,
  confirmed only after the confirming bars have passed), then HH/HL labeling from successive confirmed
  swings. Dealing range and premium/discount are computed as context (range = highest high/lowest low
  of the last N completed H4 bars; premium/discount = price vs. that range's midpoint) and logged; in
  v1 they are not a gate — an optional input can require the pullback to be in discount (BUY below the
  midpoint), default off.
- `Bias` — H4 bias and H1 bias from structure; combined gate: both bullish or both bearish, otherwise
  no trade, with the conflicting levels logged.
- `M15 Setup` — Points of Interest (bullish FVGs and bullish order blocks on M15, each with a zone
  definition), the pullback (recent swing low must not be violated by a close), and POI selection
  (most recent POI that the pullback has reached and that is still valid).
- `M5 Execution` — gated, short-circuit, in this order:
  1. SSL sweep: an M5 low pierces the relevant M15 POI low (or the most recent unviolated M15 swing
     low) and a later closed M5 bar closes back above that level, within a configurable window.
  2. MSS with displacement: a closed M5 bar closes above the most recent M5 swing high formed after
     the sweep, with body/range exceeding a configurable displacement threshold relative to ATR.
  3. FVG: the sweep→MSS structure leaves a bullish 3-candle gap above the entry area, of a
     configurable minimum size, not yet mitigated.
  4. FVG retest: price returns into that FVG and a bullish confirmation candle closes in the zone;
     this is the entry trigger. (The entry point is abstracted so other entry models can be added
     later; only FVG retest is implemented in v1.)
  SELL mirrors every condition (bearish equivalents, SL above the M5 pullback high, targets below).
- `Risk` — lot = (account balance × risk %) / (SL distance in price × value per lot per price unit),
  rounded down to the broker's lot step, then checked against min/max lot, free margin via the
  broker's margin calculation, and minimum SL distance against the broker's stop level. If the
  result is below the minimum lot, or any check fails: no order, and the log says why. Sizing uses
  the price the order will actually fill at: the lot is computed from the trigger price and recomputed
  at send time from the actual price (ask for BUY, bid for SELL) against the fixed SL. If price has
  moved beyond a configurable maximum deviation (default 25% of the SL distance), the attempt is
  skipped and logged rather than sent at a different risk; an order whose price is at or beyond the
  SL is not sent. Residual risk is not eliminated: a gap that fills through the SL is left to the
  broker's stop, which may fill worse.
- `Execution` — market order on the next tick after the entry condition is confirmed, broker filling
  mode handled, small retry on transient rejection with logging; one position per symbol for this EA
  (any existing position with its magic number blocks new entries).
- `Management` — the 3R exit plan in 5.4 (half at 2R, remainder to breakeven then trailed), plus
  optional break-even/trailing with a start and step before that plan activates. SL is fixed
  otherwise. Every SL/TP move is only ever in the trade's favor. Partial closes are recorded so
  risk, expectancy and drawdown metrics reflect the scaled-out position.
- `Limits` — per server-day: maximum trades, maximum loss (measured from day-start equity vs
  floating/closed, defined explicitly in the doc's builder notes). Counters reset at day change.
  When a limit is hit, entries stop for the day and the log says which limit.
- `Diagnostics` — one evaluation record per M5 bar close: each gate with timeframe, bar time, measured
  value, threshold, pass/fail, and the short-circuit reason; plus signal lifecycle and order events.
  CSV file for post-analysis plus Experts log.

### 5.2 Setup lifecycle, invalidation, and expiry

A setup is an explicit state machine, tracked per symbol — at most one live setup at a time, its direction being whatever the H4/H1 gate permits — moving: idle → pullback/POI active → sweep seen → MSS → FVG formed → retest pending → entry, or a terminal state.

- Reaching a POI: an M5 low trades into the POI zone; touch is sufficient to start the sweep stage. A wick piercing the level never invalidates by itself — the sweep is designed to do exactly that.
- Invalidation: an M5 close below the lowest low of the sequence so far kills the M5 stage immediately; an M15 close below the M15 swing low that defined the pullback kills the M15 stage, and a new pullback must form before the chain can restart.
- Expiry: if no retest trigger occurs within a configurable maximum number of M5 bars after the FVG forms, the setup expires; that POI cannot be traded from this setup, and the chain restarts from the next M15 pullback.
- Re-entry: a stopped-out setup is dead — its POI is spent. A new entry requires a fresh complete chain (new M15 pullback, new sweep, MSS, FVG, retest). There is no re-entry on the same setup after a stop-out.
- While a position is open, entries are suspended; management rules govern. One position per symbol for this EA.

### 5.3 Look-ahead and repaint rules

- Only closed bars are read anywhere in the strategy.
- Pivots are confirmed only after their confirming bars exist; a swing is never used before then.
- FVG is defined from three completed candles and only becomes tradeable when formed.
- The decision is computed once at the close of the M5 bar and executed on the next tick; nothing
  re-decides mid-bar. (This is also what makes the tester meaningful.)
- A synthetic "no future data" test checks that recomputing history up to bar N ignores anything
  after N.

### 5.4 Entry, stop, target

- Entry: market order at the retest trigger (next tick after the M5 close that satisfies it).
- Stop: below the M5 pullback low — the lowest low of the M5 bars from the bar that initiated the
  sweep (the bar that pierced the M15 POI/swing low) through the bar whose close triggers the retest
  entry — minus a configurable buffer in points. The sweep low is part of the pullback and may set
  the stop; the MSS is not a boundary. Fixed after entry. SELL mirrored: highest high of the same M5
  sequence plus buffer.
- Target (exit plan): a configured 3R plan — close half at 2R, then trail the remainder. The
  remainder is first moved to breakeven once it reaches a configurable R (default 1R) and then
  trailed by a step; it exits when the trailing stop is touched. This is the default; partials and
  breakeven activate only when in profit, and the SL is never moved against the position. Partial
  closes are recorded so risk, expectancy and drawdown metrics reflect the scaled-out position.
  SELL mirrored.
- TP and SL are sent with the order where possible so there is no window without protection.

### 5.5 Module build order and acceptance

Follows the user's staged plan, each stage with a pass criterion before the next:

1. Data service + logging harness. Pass: closed-bar values match a known series; no-forming-bar leak;
   history recompute is unaffected by the future.
2. Swings, HH/HL, bias. Pass: synthetic series produce the intended labels; H4/H1 agreement gate
   blocks on conflict.
3. M15 POI and pullback. Pass: POIs and invalidation are detected on scripted M15 sequences.
4. M5 execution gates. Pass: each gate passes only on scripted M5 sequences that satisfy it exactly
   and fails on the near-misses (no sweep, no reclaim, no displacement, gap mitigated, no retest).
5. Entry, SL/TP, risk, order path. Pass: lot math edge cases (min lot, step rounding, SL beyond
   stop level, insufficient margin) are refused with the right reason; a small-size live/demo order
   is confirmed by the broker.
6. Management, daily limits, one-position rule. Pass: scripted position states produce the intended
   SL/TP/BE/trailing actions and the intended "no new entry" cases.
7. Full-stack integration in the strategy tester. Pass: the EA runs, logs every bar's gate result,
   and the log explains a sample of no-trade bars.
8. Validation. Pass criteria defined in the validation section.

### 5.6 Validation protocol

- Tester: "Every tick based on real ticks" where the broker data allows, otherwise a documented
  fallback; spread included; commission/swap as the account provides.
- Data: multiple years if available; at least a couple of distinct market regimes if the history
  covers them.
- Split: parameters chosen and module-tested on the development portion, then judged once on a
  held-out later portion; report results before and after the split separately. Walk-forward if
  history length allows. If the held-out result is poor, iteration on a *fresh* untouched period is
  in scope: each round of rule changes gets judged on a period not used before, and every round is
  logged with what changed and what the previous rounds showed. Iterating without ever spending a
  fresh period, or tuning after seeing the held-out result on the same data, is not allowed.
- Metrics reported per run: trade count, win rate, profit factor, expectancy per trade, max
  drawdown, longest losing streak, trades per year, average win/loss, and results broken down by
  year and by session/time-of-day if a session filter exists.
- Sensitivity: rerun with doubled spread and with the least-favorable realistic spread; note how
  many trades survive. Gold's cost per trade can erase a thin edge.
- Non-evidence to reject: few trades (< ~30 in the judged period), results that depend on one or two
  outliers, and parameters that only work at exact backtest values.
- Before live: a forward/paper period of defined length (e.g. 4 weeks) with the EA on the same
  settings, compared against expectations for trade frequency and behavior, not for profit.

**Data and account facts to record before validating:** broker and exact symbol suffix; account type (netting vs hedging — the execution path must be correct on both, and the one-position rule here is scoped to this EA's magic number, so on a netting account an opposite-direction position from another EA on the same symbol can merge with ours; this EA should be the only one trading that symbol); and the history depth and tick source actually available. If available history is shallower than the validation split needs, the validation is downgraded and labeled as such rather than presented as meeting this protocol.

## 6. What is deliberately left to the builder (v1 defaults proposed here)

Confirmed by the owner: stop is the lowest M5 low from the sweep bar through the retest bar minus
buffer (no MSS boundary); the exit plan is 3R with a half at 2R and the remainder to breakeven then
1R on a trailing stop; iteration on fresh periods is allowed while every round is logged and each
judged on data not used before; the lifecycle rules in 5.2 apply.

Still the builder's call, with defaults proposed here:
- Pivot window (default 2 bars each side), displacement multiple, minimum FVG size, sweep window,
  and the exact MSS definition (close beyond swing high vs. body beyond) — proposed defaults with
  inputs, to be confirmed against the user's own manual trading.
- POI selection and how many POIs to track; whether confluence (FVG + OB) is required.
- Default risk percentage, daily trade/loss caps, BE/trailing thresholds, session/spread filters
  (whether any exist in v1).
- Exact daily-loss measurement point (day-start equity vs. balance) and whether floating losses count.

## 7. Constraints on later product work (recorded, not built now)

The decision core must remain free of broker calls and account state so a future product can supply
strategy specifications. Parameters must map to a serialisable strategy description. Nothing in v1
hardcodes the ICT rule set outside the strategy layer.
