// MTFICT.mq5 — Task 7 EA entry point: wires the real layers together.
//
// Layering (plan-vs-actual reconciliation, see Core/Strategy.mqh):
//   MTFData (CMTFData) -> Strategy::Evaluate thin orchestration (Core/Strategy.mqh)
//   -> H4/H1 bias gate + M15 POI selection + M5ExecutionEngine::Evaluate
//   -> Decision -> RiskManager::CalcLot -> PositionManagerBroker::SendEntry
//   with the one-position + daily caps gate (CanEnterNewPosition) before every
//   send; PositionManagerBroker::Manage every tick; OnTradeTransaction marks the
//   POI spent on a deal exit for this magic.
//
// The M5 chain runs ONLY once per new CLOSED M5 bar. The EA keeps append-only
// in-memory M5/M15 arrays (seeded from CMTFData) because M5ExecutionEngine indexes
// the Setup's sweep/mss/fvg/retest bars and the POI's bornBar by array index; a
// re-sliced/sliding window would break those indices. H4/H1 are fresh snapshots
// each bar (the bias is stateless).
//
// Risk wiring (T5): Decision.triggerPrice is populated with the confirming M5
// bar's close before CalcLot (the engine does not set it), and AcctProps.marginPerLot
// is filled via OrderCalcMargin(..., 1.0, fill, ...); an unavailable/zero margin
// refuses the entry (fail-closed) instead of passing the margin check trivially.
// The lot is sized at the current ask/bid (the expected fill) and the deviation is
// checked against the trigger by CalcLot.
//
// The broker-touching SendEntry is the accepted in-tester/demo risk boundary; the
// pure gate-log/risk paths are unit-tested by TestRunner.

#include "Core\MTFData.mqh"
#include "Core\Strategy.mqh"
#include "Core\RiskManager.mqh"
#include "Core\PositionManagerBroker.mqh"
#include "Core\Diagnostics.mqh"

// ---------------------------------------------------------------------------
// Inputs
// ---------------------------------------------------------------------------
input string InpSymbol               = "";        // Symbol (empty = chart/_Symbol; layers are _Symbol-bound)
input ulong  InpMagic                = 20261207;  // EA magic (must be non-zero)
input double InpRiskPercent          = 1.0;       // Risk % of balance (1-100)
input double InpMaxDeviationPct      = 25.0;      // Max entry deviation from trigger, % of SL distance (0-100)
input int    InpPivotBars            = 2;         // Swing pivot window (bars each side) for H4/H1 bias
input double InpDisplacementAtr      = 1.0;       // MSS displacement, x ATR
input int    InpMinFvgPoints         = 0;         // Minimum FVG size (points; 0 = no minimum)
input int    InpSweepWindow          = 20;        // Max M5 bars from pierce to reclaim
input int    InpMaxExpiryBars        = 48;        // Max M5 bars from FVG to retest trigger
input int    InpBufferPoints         = 0;         // Stop buffer below/above the pullback extreme (points)
input double InpPartialR             = 2.0;       // 3R: close half at this R
input double InpBER                  = 1.0;       // 3R: move remainder to BE at this R
input double InpTrailStartR          = 1.0;       // 3R: start trailing after this R (strict)
input double InpTrailStep            = 0.50;      // 3R: trail step, PRICE UNITS
input int    InpMaxTradesPerDay      = 5;         // Max closed positions per server day
input double InpMaxDailyLossPct      = 2.0;       // Max daily loss, % of day-start equity (>0-100)
input bool   InpUseBE                = true;      // 3R: enable breakeven at InpBER
input bool   InpUseTrail             = true;      // 3R: enable trailing after InpTrailStartR
input bool   InpUseDiscountFilter    = false;     // Optional: require BUY retest in discount / SELL in premium (default off)
input int    InpPremiumLookback      = 20;        // H4 bars for the dealing-range midpoint (filter)
input string InpLogPath              = "MTFICT_gates.csv"; // CSV file name under MQL5/Files (EA-prefixed default)
input int    InpOrderDeviationPoints = 20;        // Broker order slippage tolerance (points; separate from the risk deviation gate)

// ---------------------------------------------------------------------------
// Globals
// ---------------------------------------------------------------------------
CMTFData        g_m5src;
CMTFData        g_h4src;
CMTFData        g_h1src;
CMTFData        g_m15src;

Bar             g_m5[];
Bar             g_m15[];
datetime        g_m5Last       = 0;
datetime        g_m15Last      = 0;
datetime        g_lastEvaluatedM5 = 0;
bool            g_m5Seeded     = false;
bool            g_m15Seeded    = false;
bool            g_wasInPosition = false;

StrategyEngine  g_engine;
POI             g_activePoi;
bool            g_hasActivePoi   = false;
POI             g_blockedPoi;
bool            g_hasBlockedPoi  = false;

Config          g_cfg;

// ---------------------------------------------------------------------------
// Append-only timeframe history (stable indices for the engine/POI).
// ---------------------------------------------------------------------------
bool SeedTF(CMTFData &src, Bar &bars[], datetime &last, int count)
{
   if (count <= 0)
      return false;
   Bar tmp[];
   if (!src.GetClosed(tmp, count))
      return false;
   ArrayResize(bars, count);
   for (int i = 0; i < count; i++)
      bars[i] = tmp[i];
   last = tmp[count - 1].t;
   return true;
}

// Append the newest closed bar if it is newer than `last`. Returns false when
// there is no new closed bar (or the series is not ready).
bool AppendTF(CMTFData &src, Bar &bars[], datetime &last)
{
   datetime t = src.LastCloseTime();
   if (t == 0)
      return false;
   if (t == last)
      return false;

   Bar one[];
   if (!src.GetClosed(one, 1))
      return false;
   if (one[0].t <= last)
      return false;

   int n = ArraySize(bars);
   ArrayResize(bars, n + 1);
   bars[n] = one[0];
   last = t;
   return true;
}

bool SeedHistory(CMTFData &src, Bar &bars[], datetime &last, int want)
{
   int c1 = want;
   int c2 = MathMax(50, want / 3);
   int c3 = MathMax(20, want / 10);
   if (SeedTF(src, bars, last, c1)) return true;
   if (SeedTF(src, bars, last, c2)) return true;
   if (SeedTF(src, bars, last, c3)) return true;
   return false;
}

// Fetch a closed-bar snapshot, falling back through smaller counts so a
// short-history chart/tester still yields a usable H4/H1 bias. GetClosed leaves
// the output untouched when it cannot fill `count`, so the fallback is safe.
bool GetSnapshot(CMTFData &src, Bar &out[], int wanted)
{
   if (src.GetClosed(out, wanted))
      return true;
   if (src.GetClosed(out, MathMax(20, wanted / 2)))
      return true;
   if (src.GetClosed(out, 20))
      return true;
   return false;
}

// ---------------------------------------------------------------------------
// Snapshots for the risk layer (pure inputs; the EA supplies live values).
// ---------------------------------------------------------------------------
void BuildSymProps(SymProps &sp)
{
   sp.symbol       = _Symbol;
   sp.point        = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   sp.tickSize     = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   sp.tickValue    = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   sp.contractSize = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_CONTRACT_SIZE);
   sp.lotMin       = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   sp.lotMax       = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   sp.lotStep      = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   sp.stopsLevel   = (int)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);
   sp.freezeLevel  = (int)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_FREEZE_LEVEL);
   sp.digits       = (long)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
}

void BuildAcctProps(AcctProps &ap)
{
   ap.balance      = AccountInfoDouble(ACCOUNT_BALANCE);
   ap.equity       = AccountInfoDouble(ACCOUNT_EQUITY);
   ap.marginFree   = AccountInfoDouble(ACCOUNT_MARGIN_FREE);
   ap.marginPerLot = 0.0;   // filled from OrderCalcMargin in AttemptEntry (fail-closed if unavailable)
}

// ---------------------------------------------------------------------------
// POI selection (the controller's StrategyStep takes the active POI; the EA owns
// re-targeting: newest unmitigated POI, skipping the last spent POI).
// ---------------------------------------------------------------------------
bool EaSamePoi(const POI &a, const POI &b)
{
   return a.bullish == b.bullish
       && a.kind == b.kind
       && a.bornBar == b.bornBar
       && MathAbs(a.top - b.top) < 1e-12
       && MathAbs(a.bottom - b.bottom) < 1e-12;
}

bool EaPoiAlive(const Bar &m15[], const POI &poi)
{
   POI pois[];
   DetectPOIs(m15, pois);
   for (int i = 0; i < ArraySize(pois); i++)
      if (EaSamePoi(pois[i], poi) && !pois[i].mitigated)
         return true;
   return false;
}

bool EaSelectPoi(const Bar &m15[], bool haveBlocked, const POI &blocked, POI &out)
{
   POI pois[];
   DetectPOIs(m15, pois);
   for (int i = ArraySize(pois) - 1; i >= 0; i--)
   {
      if (pois[i].mitigated)
         continue;
      if (haveBlocked && EaSamePoi(pois[i], blocked))
         continue;
      out = pois[i];
      return true;
   }
   return false;
}

void LogRiskGate(const string gate, double value, double threshold, bool passed,
                 const string detail, datetime time)
{
   GateRecord r;
   r.stage     = "Risk";
   r.gate      = gate;
   r.value     = value;
   r.threshold = threshold;
   r.passed    = passed;
   r.detail    = detail;
   r.timeframe = "M5";
   r.time      = time;
   LogGate(r);
}

// ---------------------------------------------------------------------------
// Entry path: populate the decision-time price, size from the actual fill price
// against the fixed SL, gate on the one-position rule + daily caps, then send.
// ---------------------------------------------------------------------------
void AttemptEntry(const Decision &dIn)
{
   Decision d = dIn;

   if (d.barIndex < 0 || d.barIndex >= ArraySize(g_m5))
   {
      LogOrder("REJECT", "entry has an invalid barIndex; not sent");
      g_engine.setup.entryTaken = false;   // allow a later retry
      return;
   }

   // Decision-time price: the confirming M5 bar's close (the engine does not set
   // triggerPrice; the deviation check is measured against this price).
   d.triggerPrice = g_m5[d.barIndex].c;

   double fill = (d.dir == DIR_BUY) ? SymbolInfoDouble(_Symbol, SYMBOL_ASK)
                                   : SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if (fill <= 0.0)
   {
      LogOrder("REJECT", "no valid fill price (ask/bid); not sent");
      g_engine.setup.entryTaken = false;
      return;
   }

   SymProps sp;
   AcctProps ap;
   BuildSymProps(sp);
   BuildAcctProps(ap);

   // R2: fill the 1.0-lot margin estimate; an unavailable value must fail closed
   // (a zero marginPerLot would make CalcLot's margin check pass trivially).
   ENUM_ORDER_TYPE ot = (d.dir == DIR_BUY) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
   double marginPerLot = 0.0;
   if (!OrderCalcMargin(ot, _Symbol, 1.0, fill, marginPerLot) || marginPerLot <= 0.0)
   {
      LogRiskGate("MarginUnavailable", 0.0, 0.0, false,
                  "OrderCalcMargin(1.0 lot) failed or returned <= 0; refusing (fail-closed)",
                  g_m5[d.barIndex].t);
      g_engine.setup.entryTaken = false;
      return;
   }
   ap.marginPerLot = marginPerLot;

   double lot = 0.0;
   ENUM_RISK_RESULT why = RR_OK;
   bool ok = CalcLot(d, fill, sp, ap, InpRiskPercent / 100.0,
                     InpMaxDeviationPct / 100.0, lot, why);

   LogRiskGate("CalcLot", lot, 0.0, ok,
               "why=" + RiskResultName(why)
             + " lot=" + DoubleToString(lot, 2)
             + " fill=" + DoubleToString(fill, 5)
             + " trigger=" + DoubleToString(d.triggerPrice, 5)
             + " sl=" + DoubleToString(d.slPrice, 5),
               g_m5[d.barIndex].t);

   if (!ok)
   {
      // A risk refusal does not consume the setup; let a later confirming bar retry.
      g_engine.setup.entryTaken = false;
      return;
   }

   // One-position rule + both daily caps (the pure broker gate). SendEntry alone
   // does not enforce these.
   string blockReason = "";
   if (!CanEnterNewPosition(blockReason))
   {
      LogLifecycle("CAP", "entry blocked: " + blockReason);
      g_engine.setup.entryTaken = false;   // retry on a later confirming bar when allowed
      return;
   }

   ENUM_RISK_RESULT sendWhy = RR_OK;
   if (SendEntry(d, lot, sendWhy))
   {
      LogOrder("ENTRY", StringFormat("SENT %s lot=%s sl=%s trigger=%s fill=%s magic=%s",
             DirToString(d.dir),
             DoubleToString(lot, 2),
             DoubleToString(d.slPrice, 5),
             DoubleToString(d.triggerPrice, 5),
             DoubleToString(fill, 5),
             IntegerToString(InpMagic)));
      // Position open: this POI is spent (no re-entry on the same POI).
      MarkSetupSpent(g_engine.setup);
   }
   else
   {
      LogOrder("ENTRY_FAILED", "SendEntry failed: why=" + RiskResultName(sendWhy)
               + " lot=" + DoubleToString(lot, 2) + " sl=" + DoubleToString(d.slPrice, 5));
      g_engine.setup.entryTaken = false;   // retry on a later confirming bar
   }
}

// ---------------------------------------------------------------------------
// Lifecycle / event handlers
// ---------------------------------------------------------------------------
int OnInit()
{
   string err = "";

   if (InpRiskPercent <= 0.0 || InpRiskPercent > 100.0)
      err = "risk % must be > 0 and <= 100";
   else if (InpMaxDeviationPct < 0.0 || InpMaxDeviationPct > 100.0)
      err = "max deviation % must be 0..100";
   else if (InpPivotBars < 1)
      err = "pivot window must be >= 1";
   else if (InpSweepWindow < 1)
      err = "sweep window must be >= 1";
   else if (InpMaxExpiryBars < 1)
      err = "expiry bars must be >= 1";
   else if (InpMinFvgPoints < 0)
      err = "min FVG points must be >= 0";
   else if (InpBufferPoints < 0)
      err = "buffer points must be >= 0";
   else if (InpPartialR <= 0.0 || InpBER <= 0.0 || InpTrailStartR <= 0.0)
      err = "R-plan levels (partialR/BE/trailStart) must be > 0";
   else if (InpTrailStep <= 0.0)
      err = "trail step must be > 0 (price units)";
   else if (InpMaxTradesPerDay < 0)
      err = "max trades/day must be >= 0";
   else if (InpMaxDailyLossPct <= 0.0 || InpMaxDailyLossPct > 100.0)
      err = "max daily loss % must be > 0 and <= 100";
   else if (InpPremiumLookback < 1)
      err = "premium lookback must be >= 1";
   else if (InpMagic == 0)
      err = "magic must be non-zero";
   else if (StringLen(InpLogPath) == 0)
      err = "log path must not be empty";
   else if (StringLen(InpSymbol) > 0 && InpSymbol != _Symbol)
      err = "symbol input must match the chart symbol (_Symbol) or be empty (all layers are _Symbol-bound)";

   if (StringLen(err) == 0 && !SymbolSelect(_Symbol, true))
      err = "symbol not available: " + _Symbol;

   if (StringLen(err) > 0)
   {
      Print("MTFICT init failed (parameters incorrect): ", err);
      return INIT_PARAMETERS_INCORRECT;
   }

   if (!DiagnosticsInit(InpLogPath))
   {
      Print("MTFICT init failed: cannot open diagnostics CSV ", InpLogPath);
      return INIT_FAILED;
   }

   if (!g_m5src.Init(PERIOD_M5) || !g_h4src.Init(PERIOD_H4)
       || !g_h1src.Init(PERIOD_H1) || !g_m15src.Init(PERIOD_M15))
   {
      Print("MTFICT init failed: cannot initialize timeframe data providers");
      return INIT_FAILED;
   }

   if (!SeedHistory(g_m5src, g_m5, g_m5Last, 300)
       || !SeedHistory(g_m15src, g_m15, g_m15Last, 200))
   {
      Print("MTFICT init failed: insufficient closed M5/M15 history to seed the append-only series");
      return INIT_FAILED;
   }
   g_m5Seeded  = true;
   g_m15Seeded = true;
   // Do not evaluate the seeded last bar; wait for the next NEW closed M5 bar.
   g_lastEvaluatedM5 = g_m5Last;

   g_cfg = DefaultConfig();
   double point = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   g_cfg.sweepWindow                = InpSweepWindow;
   g_cfg.minDisplacementAtr         = InpDisplacementAtr;
   g_cfg.minFvgPoints               = InpMinFvgPoints * point;          // points -> price units
   g_cfg.maxExpiryBars              = InpMaxExpiryBars;
   g_cfg.pullbackLowBufferPoints    = InpBufferPoints * point;           // points -> price units
   g_cfg.atrPeriod                  = 14;                                // DefaultConfig layer default

   StrategyInit(g_engine, g_cfg);

   // BE/trailing toggles: disable a leg by pushing its R threshold far beyond
   // any reachable R; the 2R partial is always part of the plan.
   double beR        = InpUseBE     ? InpBER               : 999999.0;
   double trailStart = InpUseTrail  ? InpTrailStartR        : 999999.0;

   PositionManagerInit(InpMagic, _Symbol, InpOrderDeviationPoints, InpMaxTradesPerDay,
                       InpMaxDailyLossPct / 100.0,          // percent -> fraction
                       InpPartialR, beR, trailStart, InpTrailStep, 0.5);

   Print("MTFICT initialized: symbol=", _Symbol, " magic=", InpMagic,
         " risk=", InpRiskPercent, "% dev=", InpMaxDeviationPct,
         "% pivot=", InpPivotBars, " sweep=", InpSweepWindow,
         " expiry=", InpMaxExpiryBars, " buffer=", InpBufferPoints,
         " partialR=", InpPartialR, " BE=", InpUseBE, " trail=", InpUseTrail,
         " discountFilter=", InpUseDiscountFilter,
         " maxTrades/day=", InpMaxTradesPerDay,
         " maxLoss=", InpMaxDailyLossPct, "%",
         " log=", InpLogPath);
   LogLifecycle("INIT", "MTFICT initialized; append-only M5/M15 seeded; waiting for the next new closed M5 bar");

   return INIT_SUCCEEDED;
}

void OnTick()
{
   // Management runs on every tick (caps do not affect management).
   Manage();

   // Keep the M15 append-only series current (stable indices for poi.bornBar).
   while (g_m15Seeded && AppendTF(g_m15src, g_m15, g_m15Last))
      {}

   // The M5 chain runs once per NEW closed M5 bar only. A bar is "pending" until
   // the H4/H1 snapshots are available; g_lastEvaluatedM5 is advanced only on
   // success, so a short-history tick retries the SAME bar instead of dropping it.
   if (!g_m5Seeded)
      return;

   bool appended = AppendTF(g_m5src, g_m5, g_m5Last);
   if (!appended && g_m5Last == g_lastEvaluatedM5)
      return;   // no new bar and the last one was already processed

   Bar h4[];
   Bar h1[];
   if (!GetSnapshot(g_h4src, h4, 100) || !GetSnapshot(g_h1src, h1, 100))
   {
      if (appended)
         LogLifecycle("DATA", "waiting for enough closed H4/H1 bars; will retry this M5 bar "
                      + TimeToString(g_m5Last, TIME_DATE | TIME_MINUTES));
      return;   // do NOT consume g_lastEvaluatedM5; retry next tick
   }
   g_lastEvaluatedM5 = g_m5Last;

   bool inPosition = HasOwnPosition();
   if (inPosition)
      // I3: one CSV row per evaluated M5 bar while a position is open, so the
      // diagnostics are complete even though the M5 chain is skipped (management
      // still runs via Manage). The open/close transition rows remain below.
      LogLifecycle("InPosition", "position with this magic open; M5 chain skipped this bar (management continues)");
   if (inPosition != g_wasInPosition)
   {
      LogLifecycle(inPosition ? "POSITION_OPEN" : "POSITION_CLOSE",
                   inPosition ? "a position with this magic is open; M5 chain skipped (management only)"
                              : "no position with this magic; M5 chain resumes");
      g_wasInPosition = inPosition;
   }
   if (inPosition)
      return;

   // A spent POI is dead: block it and re-target a different unmitigated POI.
   if (g_engine.setup.spent)
   {
      if (g_hasActivePoi)
      {
         g_hasBlockedPoi = true;
         g_blockedPoi    = g_activePoi;
      }
      g_hasActivePoi = false;
      InitSetup(g_engine.setup);
   }

   POI poi;
   if (!g_hasActivePoi || !EaPoiAlive(g_m15, g_activePoi))
   {
      if (!EaSelectPoi(g_m15, g_hasBlockedPoi, g_blockedPoi, poi))
      {
         LogLifecycle("NO_POI", "no unmitigated M15 POI available; skipping this bar");
         return;
      }
      g_activePoi    = poi;
      g_hasActivePoi = true;
      InitSetup(g_engine.setup);
   }
   poi = g_activePoi;

   GateLog  barLog;
   StrategyResult sr;
   StrategyStep(g_engine, g_m5, g_m15, h4, h1, poi, g_cfg, InpPivotBars, barLog, sr);

   // Log the full per-bar gate record set (bias short-circuit and/or M5 chain).
   for (int i = 0; i < ArraySize(barLog.recs); i++)
      LogGate(barLog.recs[i]);

   // Expired/m15Dead are terminal until the caller resets (design 5.2). Do it
   // after logging so the current bar's gate records stay intact.
   if ((g_engine.setup.state == SS_EXPIRED || g_engine.setup.m15Dead) && !g_engine.setup.spent)
      ResetSetup(g_engine.setup, poi.bullish ? 1 : -1);

   if (sr.entry)
   {
      // Optional premium/discount pre-entry filter (default off). The engine's
      // entry latch is cleared so a later confirming bar on the required side
      // can re-emit; the setup itself is not spent.
      bool blockFilter = false;
      if (InpUseDiscountFilter)
      {
         int n = (int)MathMin((double)InpPremiumLookback, (double)ArraySize(h4));
         double hi = 0.0, lo = 0.0;
         if (n > 0)
         {
            hi = h4[n - 1].h;
            lo = h4[n - 1].l;
            for (int i = n - 2; i >= 0; i--)
            {
               hi = MathMax(hi, h4[i].h);
               lo = MathMin(lo, h4[i].l);
            }
         }
         double mid     = (hi + lo) / 2.0;
         double close   = g_m5[ArraySize(g_m5) - 1].c;
         bool inDiscount = (sr.decision.dir == DIR_BUY) ? (close < mid) : (close > mid);
         if (!inDiscount)
         {
            blockFilter = true;
            LogLifecycle("PremiumDiscount", StringFormat(
               "entry %s close=%.5f not in discount (H4 midpoint=%.5f, lookback=%d)",
               DirToString(sr.decision.dir), close, mid, InpPremiumLookback));
         }
      }

      if (blockFilter)
      {
         g_engine.setup.entryTaken = false;
      }
      else
      {
         LogOrder("SIGNAL", StringFormat(
            "entry %s bar=%s pullbackLow=%.5f sl=%.5f swing=%.5f",
            DirToString(sr.decision.dir),
            TimeToString(sr.decision.barTime, TIME_DATE | TIME_MINUTES),
            sr.decision.pullbackLow, sr.decision.slPrice, sr.decision.swingLevel));
         AttemptEntry(sr.decision);
      }
   }
}

void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest &request,
                        const MqlTradeResult &result)
{
   if (trans.type != TRADE_TRANSACTION_DEAL_ADD)
      return;

   long deal = (long)trans.deal;
   if (deal == 0)
      return;

   // Only this EA's deals on this symbol.
   if (HistoryDealGetString(deal, DEAL_SYMBOL) != _Symbol)
      return;
   if ((ulong)HistoryDealGetInteger(deal, DEAL_MAGIC) != InpMagic)
      return;

   long entry = HistoryDealGetInteger(deal, DEAL_ENTRY);
   if (entry == DEAL_ENTRY_OUT || entry == DEAL_ENTRY_OUT_BY)
   {
      // A deal exit for our magic: the POI/setup is spent (no re-entry on it).
      MarkSetupSpent(g_engine.setup);
      LogLifecycle("DEAL_EXIT", StringFormat(
         "deal=%s position=%s profit=%s",
         IntegerToString(deal),
         IntegerToString(HistoryDealGetInteger(deal, DEAL_POSITION_ID)),
         DoubleToString(HistoryDealGetDouble(deal, DEAL_PROFIT), 2)));
   }
}