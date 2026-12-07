# SDD ledger — plan: docs/superpowers/plans/2026-12-06-mtf-ict-smc-ea-plan.md

Pre-flight: first plan in this repo; no cross-task interfaces to check.

Rulings (environment, not plan conflicts):
- No MetaEditor / MQL5 compiler and no Wine on this Mac. TestRunner.mq5 runs in the terminal on the partner Windows machine. I verify pure-logic decisions with a Python mirror of the same algorithm and lock the MQL5 API by careful review; compile+run is the partner gate.

## Task 1: MTF Data service (closed bars only) — COMPLETE
- Wrote TestRunner.mq5 first (4 tests driving the pure seam BuildClosedSeries),
  committed as the RED state (core did not exist).
- Implemented StrategyTypes.mqh + MTFData.mqh.
- Algorithm verified with a faithful Python mirror (6 cases incl. forming-bar
  present, extra-closed-bars, exact-close boundary) — all pass.
- DECISION (ruling): the test drives BuildClosedSeries, NOT CMTFData.GetClosed.
  Reason: GetClosed reads the terminal's real series via CopyRates and cannot be
  fed synthetic bars without a second abstraction; the closed-bar rule is fully
  determined by (raw[], count, tf, now), which is pure. The wrapper is a 5-line
  adapter verified by the partner's terminal run. This keeps the testable core
  honest and avoids mocking the terminal.
- Ruling on GetClosed: copy count+1 and let BuildClosedSeries filter by period,
  rather than dropping index 0. Dropping by index silently loses the bar that
  closed exactly at the rollover boundary; the period rule is correct in both
  cases and is pinned by TestBoundaryAtExactClose.
- PENDING PARTNER: compile in MetaEditor on Windows (not possible here — no
  Wine/loader, MetaEditor is a GUI Windows exe). Run build-test.cmd.

- Task 1 completion line: Task 1: complete (commits 6c6de78..a88c640,
  tests: python3 mirror of BuildClosedSeries -> 6/6 cases pass; MQL5 compile
  + terminal run: BLOCKED on this Mac, partner gate).

## Task 2: Swings, HH/HL, bias gate — RULING on a plan conflict
The plan's prose (Task 2, and design 5.1 "both bullish or both bearish") requires a
"mixed" structure that is VALID but not directional, and the gate must fail on it.
But the plan's own `struct Bias { bool valid; bool bullish; ... }` cannot express
"valid but neutral" — a bool has no third state. Prose wins over the field type:
struct Bias now carries `ENUM_DIR dir` (DIR_BUY/DIR_SELL/DIR_NONE) plus `valid`,
`reason`, `lastSwingPrice`, and a `bullish()` accessor for the bool cases.
Cost if wrong: none to behavior — it can only represent cases the bool could not.

## Windows compile gate — OPENED AND PASSED (compile only)

The ledger recorded "MetaEditor unavailable (Mac), partner gate." The partner gate
is now open: MetaEditor64.exe IS installed at C:\Program Files\MetaTrader 5\
(the old check looked for "MetaEditor.exe"). Real compile of the real sources:

  MetaEditor64.exe /compile:.../Tests/TestRunner.mq5 /log:build.log
  Result: 0 errors, 0 warnings, 2518 ms elapsed, cpu='X64 Regular'
  -> Experts/MTFICT/Tests/TestRunner.ex5 produced (27,784 bytes, fresh rebuild).

First compile attempt: 101 errors. All were compiler-legal but source-level
defects, not environment failures. Fixed and re-verified (0/0):

1. Array reference syntax. This MetaEditor REQUIRES `type &name[]`
   (amp BEFORE the name). The headers and test used `type[] &name`
   (amp AFTER brackets), which is error 293 "objects are passed by
   reference only". Fixed in MTFData.mqh (BuildClosedSeries, GetClosed),
   SwingDetector.mqh (FindSwings), TestRunner.mq5 (MakeSwings) and every
   Bar[]/Swing[] local declaration.
   Verified by isolating each signature: `Bar[] &out` FAILS, `Bar &out[]`
   PASSES. This is a hard MQL5 rule, not a style preference.
2. `M5`/`M15`/`M1` are NOT MQL5 constants -> must be PERIOD_M5/M15/M1.
   TestRunner had bare M1/M5/M15 (undeclared identifier, error 256).
3. MQL5 forbids struct members named time/open/high/low/close (error 256,
   collide with MqlRates built-ins). Bar already used short t/o/h/l/c, so
   only the assignment in BuildClosedSeries was wrong; fixed to assign
   out[k].t/.o/.h/.l/.c from raw[src].time/open/....
4. No aggregate/constructor initialization in MQL5: the old
   `Bar(raw[src].time, ...)` is illegal (error 199/256); replaced with
   per-field assignment.
5. ComputeBias/BiasAgrees had `const Swing[]` (no &) -> error 294/293;
   fixed to `const Swing &swings[]` and `const Bias &h4`/`const Bias &h1`
   (structs containing strings cannot be passed by value in MQL5).

RUNTIME GATE: NOT POSSIBLE in this environment. The MT5 terminal is installed
but has no initialized data directory / no symbol history / no demo login;
terminal64 and metatester64 exit or hang producing no log anywhere. So the
test-suite RUN (7 tests) is still unrun in the real terminal. This is a
limitation of the sandbox, not of the code: the EA compiles clean and the
algorithm was previously mirrored in Python (14/14) and those fixes were
syntax/portability only — no algorithm change was made in this pass.

PARTNER STILL MUST: open the ex5 in MetaEditor on a configured terminal (or
run build-test.cmd) to execute TestRunner and confirm 7/7 PASS at runtime.

## Runtime gate — account connected, run attempted, blocked by MT5 GUI trigger

Account IS connected and trading is enabled (terminal log 20261207.log):
  '416615848': trading has been enabled, demo account - hedging mode
  synchronized: 1 positions, 0 orders, 359 symbols, 0 spreads
So the earlier "no account" excuse is gone; the account was the missing piece.

Attempted unattended backtest of TestRunner.ex5 and could NOT get it to run:
- terminal64/metatester64 are GUI-first; /tester opens the Strategy Tester
  DIALOG but does not auto-execute. No Tester\logs output, no report, no
  child backtest process is ever spawned without a human pressing Start.
- /portable was the original blocker (redirected to an empty data dir);
  corrected by copying TestRunner.ex5 into the real data dir
  (.../D0E8209F.../MQL5/Experts/MTFICT/Tests/) and dropping /portable.
- With the correct path and account active, the tester still waits at the
  start dialog. This is an MT5 GUI constraint, not a code defect.

EVIDENCE STATUS: compile PASSES (0 errors, 0 warnings, ex5 rebuilt).
RUNTIME (7 tests) REMAINS UNVERIFIED — needs the tester started by a human
(or an automation tool that drives the dialog). Re-run via build-test.cmd,
or in MetaEditor: open TestRunner.mq5 -> Strategy Tester -> Start.

Note: orphan metatester64 PID 7540 (from the abandoned 19:24 attempt) is
non-responsive and cannot be killed; it runs no test and writes no logs.

## RUNTIME GATE — PASSED 7/7 (real output, MQL5 terminal)

The script ran on chart XAUUSD,H1 (fine: pure logic, synthetic bars). Evidence:
  MQL5\Files\TestRunner_results.txt (written 2026.12.07 20:16:01):
    RESULT  PASSED  7/7
    PASS  TestClosedOnly
    PASS  TestNoFormingBarStillReturnsCount
    PASS  TestNotEnoughBars
    PASS  TestBoundaryAtExactClose
    PASS  TestSwings
    PASS  TestBiasHHHL
    PASS  TestBiasAgrees
Terminal log: "script TestRunner (XAUUSD,H1) loaded successfully" then
"removed" (normal for a one-shot script; the suite runs in OnStart).
NOTE: it ran as a SCRIPT (one-shot). As an EA it would run OnInit/OnStart and
stay resident; for this pure test the script mode is the correct/cleanest way
to execute OnStart once. The results-file addition was what made the outcome
machine-readable without the log/UI.

=> Tasks 1-2 are DONE: MQL5 compile 0/0 AND runtime 7/7 PASS in the real
   terminal with the real account.

## 2-agent tester run (user added MetaTester agents) — agents up, NO TEST DISPATCHED

User added 2 agents. Verified via OS/log evidence (not agent reports):
- Manager log 20261207.log: MetaTester-1 (port 2000) and MetaTester-2 (port 2001)
  installed and STARTED 19:40:46-19:40:50 ("service ... started in 3843 ms").
- Both agent logs (C:\Program Files\MetaTrader 5\Tester\Agent-0.0.0.0-200X\logs\)
  show ONLY startup -> "initialization finished". No test dispatched.
- No Tester\logs output in the data dir, no MQL5\Files artifacts, no .csv/.json
  reports, no process with non-zero CPU doing a backtest. The two metatester64
  PIDs from 19:40:46 have 0 CPU / no command line (idle/hung spawns).
- Manager log ends at 19:45:36 with a cloud-network "account not specified"
  probe; no run line after the service starts.

CONCLUSION: the two agents are running but IDLE — nothing has been assigned to
them. The runtime test suite is STILL NOT EXECUTED. Needs a backtest actually
submitted to an agent (via the terminal tester GUI, or the tester API), then
results land in <data>/Tester/logs or MQL5\Files.


## Task 3: M15 POI detection and pullback validity — IMPLEMENTED, compiles clean (runtime run pending)

Core/POIEngine.mqh (new): DetectPOIs + PullbackValid.
- Bullish FVG: c.low > a.high over 3 consecutive candles (a=bars[i-2], c=bars[i]);
  zone=[a.high, c.low]. Bearish mirror (c.high < a.low; zone=[c.high, a.low]).
- Order block: most recent opposite candle before each FVG impulse; zone = that candle's range.
- kind=POI_FVG / POI_ORDER; mitigated when a later body closes through the far side.
- PullbackValid(bars, swingIdx, fromBar): false only if a candle >= fromBar has
  low < bars[swingIdx].l (strict; == the low is NOT a violation).
MQL5 gotchas fixed by compiling: no local const-ref to array element (error 229) -> copy
by value; local array decl is `type name[]` (not `type[] name`).

Tests added (RED first: suite would not compile without POIEngine.mqh):
- TestPOIFVG: asserts exactly 1 bullish FVG, zone == [199.0, 199.8].
- TestPullbackInvalidation: all-later-lows == swingLow -> valid; one below -> invalid.
Both are logically verified against the implementation; runtime confirmation = run the
suite (expect 9/9).

Rulings / deviations from plan prose:
- DetectPOIs emits both FVGs AND order blocks (the plan's interface named DetectPOIs for
  FVGs but the prose also defines OBs); `kind` distinguishes them. Caller filters by kind.
- POI struct extended with `kind` (plan had only bullish/top/bottom/bornBar/mitigated);
  additive, no break to prior fields.
- PullbackValid signature is the plan's 3-arg form (swing low read from bars[swingIdx].l).

Commits: 48c3453. Compile: 0 errors / 0 warnings. Runtime: pending (run -> expect 9/9).

## Task 2: Swings, HH/HL, bias gate — COMPLETE

- Red test committed first (TestSwings, TestBiasHHHL, TestBiasAgrees in TestRunner.mq5).
- Implemented SwingDetector.mqh (confirmed fractal, strict, pivotBars each side) and BiasEngine.mqh.
- Ruling: Bias uses ENUM_DIR (valid/neutral/directional), not bool — the plan needs a
  valid-but-neutral mixed state that a bool cannot express. Prose wins over the field type.
- Python mirror of the exact MQL5 vectors: 4 bias + 4 agreement cases pass;
  swing confirmation boundaries pass (peak@4 needs index 6, trough@8 needs index 10).
- Review fixes: lastSwingPrice was reading the OLDEST swing (swings[0]) — fixed to newest;
  replaced non-portable array .Clear() with ArrayResize(out,0); test arrays now named
  (MQL5 requires named variables for array-reference args).
- Task 2: complete (commits 4c205c4..d631e79, tests: python mirror -> 8/8 pass;
  MQL5 compile+terminal run: partner gate, blocked here — no Wine/loader).
