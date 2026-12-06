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
