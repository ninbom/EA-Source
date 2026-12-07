// Strategy.mqh — Task 7: thin orchestration over the reviewed layers.
//
// There is no `class Strategy` in this codebase (and none is invented here): this is a
// free-function orchestration (MQL5 structs carry no member functions). Per new closed
// M5 bar it runs, in order:
//   1. H4/H1 bias gate (FindSwings + ComputeBias + BiasAgrees). On conflict/invalid/mixed
//      it logs ONE Lifecycle/Bias gate record and short-circuits (no M5 evaluation).
//   2. The M5 execution chain (M5ExecutionEngine::Evaluate) with the caller-supplied POI
//      and the persistent Setup, appending every gate record to the GateLog (the engine
//      logs timeframe "M5" + the closed-bar time).
//   3. Completeness guarantee: if the bar produced no gate record, synthesize one
//      Lifecycle/NoEntry so EVERY evaluated bar has >=1 record (the "why no trade"
//      invariant).
//   4. Classify the bar: a FRESH entry is setup.lastDecision.valid && barTime == this
//      bar (EmitEntry does not set triggerPrice — the caller/EA must). Otherwise a
//      non-empty shortCircuit = the last failing gate detail for this bar, else a default.
//
// Pure: no broker/account/terminal calls. The EA (MTFICT.mq5) supplies the closed-bar
// snapshots from CMTFData and a POI selected via POIEngine::DetectPOIs; the test drives
// it with injected series. The persistent Setup lives in StrategyEngine (the caller owns
// spent/position transitions via M5ExecutionEngine::MarkSetupSpent).

#include "StrategyTypes.mqh"
#include "SwingDetector.mqh"
#include "BiasEngine.mqh"
#include "POIEngine.mqh"
#include "M5ExecutionEngine.mqh"

struct StrategyResult
{
   bool      entry;         // a fresh entry intent was produced THIS bar
   ENUM_DIR  dir;           // entry direction (DIR_NONE when no entry)
   Decision  decision;      // the setup's lastDecision (valid only when entry)
   string    shortCircuit;  // non-empty when no entry: why not
   bool      biasBlocked;   // the H4/H1 gate blocked this bar (and reset an active Setup)
};

struct StrategyEngine
{
   Setup setup;
   bool  inited;
};

void StrategyInit(StrategyEngine &e, const Config &cfg)
{
   InitSetup(e.setup);
   e.inited = true;
}

// Run the orchestration for one new closed M5 bar. m5[] is the full closed M5 series
// (oldest->newest) with the new bar last; m15[] the closed M15 series (append-only /
// index-stable, since poi.bornBar indexes into it); h4[]/h1[] the closed H4/H1 series;
// poi the active M15 POI (caller selects via DetectPOIs). Appends gate records to `log`
// and fills `res`. Pure.
void StrategyStep(StrategyEngine &e,
                  const Bar &m5[], const Bar &m15[], const Bar &h4[], const Bar &h1[],
                  const POI &poi, const Config &cfg, const int pivotBars,
                  GateLog &log, StrategyResult &res)
{
   res.entry         = false;
   res.dir           = DIR_NONE;
   res.decision      = e.setup.lastDecision;
   res.shortCircuit  = "";
   res.biasBlocked   = false;

   const int n = ArraySize(m5);
   if (n <= 0)
      return;
   const datetime barTime = m5[n - 1].t;

   // --- 1. H4/H1 bias gate. ---
   // I1 (known limitation, documented in VALIDATION.md): this is an H4-vs-H1-only
   // gate per the reviewed T2 interface. It does NOT require the agreed direction
   // to match the active M15 POI/M5 direction, so a counter-trend M15/M5 setup can
   // pass. No POI-direction filter is added (strategy-semantics change beyond T2).
   Swing sw4[];
   Swing sw1[];
   FindSwings(h4, pivotBars, sw4);
   FindSwings(h1, pivotBars, sw1);
   Bias b4, b1;
   ComputeBias(sw4, b4);
   ComputeBias(sw1, b1);
   bool   allowed = false;
   string why     = "";
   if (!BiasAgrees(b4, b1, allowed, why))
   {
      // I2: a bias block must not leave a live Setup frozen. Otherwise a stale
      // FVG/retest (or a pre-confirm breakdown/mitigation state) could be
      // continued once the bias agrees, without a fresh pullback. Reset an ACTIVE
      // (non-Idle, non-spent) setup to Idle; the next agreeable bar starts a new
      // pullback on the same POI. Spent setups are left to the caller's spent/
      // re-target transition. (M1: noPoi/nNew removed; biasBlocked is the hook.)
      if (e.setup.state != SS_IDLE && !e.setup.spent)
         InitSetup(e.setup);

      GateLogAdd(log, "Lifecycle", "Bias", 0.0, 0.0, false, why, "M5", barTime);
      res.biasBlocked  = true;
      res.shortCircuit = why;   // non-empty: why this bar did not trade
      return;
   }

   // --- 2. M5 execution chain (persistent Setup). ---
   const int preIdx = ArraySize(log.recs);
   Evaluate(e.setup, m5, m15, poi, cfg, log);
   int postIdx = ArraySize(log.recs);

   // --- 3. Completeness: ensure this bar produced >=1 gate record. ---
   bool hasBarRec = false;
   for (int i = preIdx; i < postIdx; i++)
      if (log.recs[i].time == barTime) { hasBarRec = true; break; }
   if (!hasBarRec)
   {
      GateLogAdd(log, "Lifecycle", "NoEntry", 0.0, 0.0, false,
                 "no gate evaluated for this bar; no entry", "M5", barTime);
      postIdx = ArraySize(log.recs);
   }

   // --- 4. Classify: fresh entry this bar vs short-circuit. ---
   res.entry = e.setup.lastDecision.valid && e.setup.lastDecision.barTime == barTime;
   if (res.entry)
   {
      res.dir      = e.setup.lastDecision.dir;
      res.decision = e.setup.lastDecision;
      res.shortCircuit = "";   // entered: no short-circuit
   }
   else
   {
      // last FAILING gate record for this bar, else a default (always non-empty).
      string lastFail = "";
      for (int i = preIdx; i < postIdx; i++)
         if (log.recs[i].time == barTime && !log.recs[i].passed)
            lastFail = log.recs[i].detail;
      res.shortCircuit = (StringLen(lastFail) > 0) ? lastFail : "no entry trigger this bar";
   }
}