// M5ExecutionEngine.mqh — M5 execution state machine (Task 4).
//
// Chain (design 5.1 / 5.2), long; SELL mirrors every condition:
//   Idle --(M5 low touches the POI zone)--> Pullback
//   Pullback --(M5 low pierces the POI low, then a later close reclaims it)--> Swept
//   Swept --(closed M5 bar above the most recent post-sweep M5 swing high with
//            body/close displacement >= minDisplacementAtr * ATR14)--> Mss
//   Mss --(bullish 3-candle FVG >= minFvgPoints, above the pullback low, not mitigated)--> Fvg
//   Fvg --(price returns into the FVG; a bullish close inside the zone)--> entry intent
//
// FVG invalidation (corrected): the retest is FROM ABOVE, so a bullish FVG is
// broken by a close BELOW its bottom (near side), not by a close above its top
// (that is continuation). The short path mirrors: close ABOVE the top breaks it.
//
// Lifecycle (design 5.2):
//   * M5 close beyond the running extreme kills the M5 stage -> Expired, in every
//     active stage (Pullback, Swept, Mss, Fvg, RetestPending). The running extremes
//     are updated every bar, so the entry stop covers sweepBar..retestBar.
//   * M15 close beyond the defining swing kills the M15 stage: the engine sets
//     Setup.m15Dead and the CALLER resets the Setup to Idle. With no M15 series the
//     gate is NOT evaluated (fail-open) and that skip is logged explicitly on every
//     bar; T7 must pass the M15 series (and, ideally, the defining swing index).
//   * No entry trigger (retest + confirming close) within maxExpiryBars of the FVG
//     -> Expired. A bare touch does not stop the clock.
//   * Spent (position open or stopped out) -> Evaluate does nothing. No re-entry
//     on the same POI. The caller owns the spent flag (MarkSetupSpent).
//   * An entry is emitted at most once per Setup (entryTaken latch).
//
// Logging (design 5.1 / plan Global Constraint): every gate evaluated every bar is
// appended to the GateLog with its measured value, threshold, pass/fail, detail,
// bar time and timeframe ("M5"). Fail/no-trade paths are logged too, not only
// transitions. T7 Diagnostics owns CSV/formatting; the engine supplies the values.
//
// Pure functions over passed-in data. No broker, no account, no terminal calls.
// Only closed bars are read: m5[last] is the new closed bar, and the swing/ATR
// helpers only look backwards from it.
//
// MQL5 syntax notes (same conventions as the other Core files):
//   * array reference parameters: `const Bar &m5[]` (amp BEFORE the name).
//   * no enum class; SetupState is a plain enum.
//   * structs carry no member functions here; Evaluate and helpers are free.
//   * this file includes POIEngine.mqh because it consumes the POI type, so it can
//     be compiled/included standalone (no include-order dependency on the caller).

#include "StrategyTypes.mqh"
#include "SwingDetector.mqh"
#include "POIEngine.mqh"

// Swing confirmation window for the M5 swing highs/lows the MSS references.
// Mirrors SwingDetector's default (2 bars each side, strict fractal).
#define M5_PIVOT_BARS 2

// ---------------------------------------------------------------------------
// Gate recorder for this engine: attaches the timeframe and the current closed
// bar's open time to every record (design 5.1). All engine logs go through here.
// ---------------------------------------------------------------------------
void LG(GateLog &log, const string stage, const string gate, double value,
        double threshold, bool passed, const string detail, const Bar &b)
{
   GateLogAdd(log, stage, gate, value, threshold, passed, detail, "M5", b.t);
}

// ---------------------------------------------------------------------------
// ATR (Wilder) over bars[0..i] inclusive. Returns 0.0 when there are not enough
// bars to seed the average; the caller treats that as "displacement unconfirmed".
// ---------------------------------------------------------------------------
double TrueRange(const Bar &prev, const Bar &cur)
{
   return MathMax(MathMax(cur.h - cur.l, MathAbs(cur.h - prev.c)),
                  MathAbs(cur.l - prev.c));
}

double ATR(const Bar &bars[], int i, int period)
{
   if (period < 1 || i < period)
      return 0.0;

   double sum = 0.0;
   for (int k = 1; k <= period; k++)
      sum += TrueRange(bars[k - 1], bars[k]);

   double atr = sum / period;
   for (int k = period + 1; k <= i; k++)
      atr = (atr * (period - 1) + TrueRange(bars[k - 1], bars[k])) / period;
   return atr;
}

// ---------------------------------------------------------------------------
// Swing lookups (confirmed-only, via SwingDetector so the definition is shared).
// ---------------------------------------------------------------------------
bool MostRecentSwingHighAfter(const Bar &bars[], int fromIdx, double &price, int &idx)
{
   Swing sw[];
   if (!FindSwings(bars, M5_PIVOT_BARS, sw))
      return false;

   for (int k = ArraySize(sw) - 1; k >= 0; k--)
   {
      if (sw[k].isHigh && sw[k].index > fromIdx)
      {
         price = sw[k].price;
         idx   = sw[k].index;
         return true;
      }
   }
   return false;
}

bool MostRecentSwingLowAfter(const Bar &bars[], int fromIdx, double &price, int &idx)
{
   Swing sw[];
   if (!FindSwings(bars, M5_PIVOT_BARS, sw))
      return false;

   for (int k = ArraySize(sw) - 1; k >= 0; k--)
   {
      if (!sw[k].isHigh && sw[k].index > fromIdx)
      {
         price = sw[k].price;
         idx   = sw[k].index;
         return true;
      }
   }
   return false;
}

// Most recent confirmed swing low (long) / high (short) in m15 at or before the
// POI's bornBar. Falls back to the POI edge when no confirming swing exists, so
// there is always a level the M15 stage can be invalidated against.
// (Refinement: T7 should pass the actual defining swing index; see the report.)
bool DefiningM15Level(const Bar &m15[], const POI &poi, int dir, double &level)
{
   level = 0.0;
   int n  = ArraySize(m15);
   if (n <= 0)
      return false;

   Swing sw[];
   if (!FindSwings(m15, M5_PIVOT_BARS, sw))
      return false;

   int anchor = poi.bornBar;
   if (anchor < 0 || anchor >= n)
      anchor = n - 1;

   for (int k = ArraySize(sw) - 1; k >= 0; k--)
   {
      if (sw[k].index > anchor)
         continue;
      if (dir > 0 && !sw[k].isHigh)   // long: defining swing low
      {
         level = sw[k].price;
         return true;
      }
      if (dir < 0 && sw[k].isHigh)    // short: defining swing high
      {
         level = sw[k].price;
         return true;
      }
   }

   level = (dir > 0) ? poi.bottom : poi.top;
   return true;
}

// True when the newest closed M15 bar has closed beyond the defining level.
bool M15StageDead(const Bar &m15[], const POI &poi, int dir, double &level)
{
   int n = ArraySize(m15);
   if (n <= 0)
      return false;   // no M15 data: cannot invalidate (logged explicitly by Evaluate)
   if (!DefiningM15Level(m15, poi, dir, level))
      return false;
   return (dir > 0) ? (m15[n - 1].c < level) : (m15[n - 1].c > level);
}

// ---------------------------------------------------------------------------
// MSS evaluation with the components needed for the per-bar gate log.
// Returns true when the MSS conditions hold; on failure `reason` explains which
// condition failed. ATR is measured on the PRIOR bars (0..i-1) so the signal bar
// cannot inflate the volatility it is compared against.
// ---------------------------------------------------------------------------
bool MssEvaluate(const Bar &m5[], const Setup &s, int i, const Config &cfg,
                double &atr, double &disp, double &swingPrice, int &swingIdx,
                string &reason)
{
   atr = (i >= 1) ? ATR(m5, i - 1, cfg.atrPeriod) : 0.0;
   disp = 0.0;
   swingPrice = 0.0;
   swingIdx = -1;

   if (s.dir > 0)
   {
      if (!MostRecentSwingHighAfter(m5, s.sweepBar, swingPrice, swingIdx))
      { reason = "no confirmed swing high after the sweep bar"; return false; }
      if (swingPrice <= s.sweepLevel)
      { reason = "swing high not above the swept level"; return false; }
   }
   else
   {
      if (!MostRecentSwingLowAfter(m5, s.sweepBar, swingPrice, swingIdx))
      { reason = "no confirmed swing low after the sweep bar"; return false; }
      if (swingPrice >= s.sweepLevel)
      { reason = "swing low not below the swept level"; return false; }
   }

   if (atr <= 0.0)
   { reason = "ATR unavailable (not enough prior bars)"; return false; }

   if (s.dir > 0)
   {
      disp = m5[i].c - swingPrice;
      if (!(m5[i].c > m5[i].o)) { reason = "signal bar is not bullish"; return false; }
   }
   else
   {
      disp = swingPrice - m5[i].c;
      if (!(m5[i].c < m5[i].o)) { reason = "signal bar is not bearish"; return false; }
   }

   double required = cfg.minDisplacementAtr * atr;
   if (disp < required)
   {
      reason = StringFormat("displacement %.5f < required %.5f (%.2f x ATR)",
                            disp, required, cfg.minDisplacementAtr);
      return false;
   }

   reason = "displacement confirmed";
   return true;
}

// ---------------------------------------------------------------------------
// FVG formation on the 3-candle window ending at i (the current bar is the third).
// Bullish: bars[i-2].high < bars[i].low, size >= minFvgPoints, and the gap sits
// above the running pullback low. Bearish is the mirror below the running high.
// Sets bottom/top (zone edges) on success.
// ---------------------------------------------------------------------------
bool FormsFVG(const Bar &m5[], int i, const Setup &s, const Config &cfg,
              double &bottom, double &top)
{
   if (i < 2 || i < s.mssBar)
      return false;

   if (s.dir > 0)
   {
      double aHigh = m5[i - 2].h;
      double cLow  = m5[i].l;
      if (cLow <= aHigh)
         return false;
      if ((cLow - aHigh) < cfg.minFvgPoints)
         return false;
      if (aHigh <= s.pullbackLow)   // must be above the pullback/entry area
         return false;
      bottom = aHigh;
      top    = cLow;
      return true;
   }

   double aLow  = m5[i - 2].l;
   double cHigh = m5[i].h;
   if (cHigh >= aLow)
      return false;
   if ((aLow - cHigh) < cfg.minFvgPoints)
      return false;
   if (aLow >= s.runningHigh)   // must be below the pullback/entry area
      return false;
   bottom = cHigh;
   top    = aLow;
   return true;
}

// Attempted FVG size + why it did not form (for the per-bar fail log).
void FvgFailInfo(const Bar &m5[], int i, const Setup &s, const Config &cfg,
                double &size, string &why)
{
   size = 0.0;
   if (i < 2 || i < s.mssBar)
   { why = "3-candle window not available yet / before MSS"; return; }

   if (s.dir > 0)
   {
      double aHigh = m5[i - 2].h;
      double cLow  = m5[i].l;
      if (cLow <= aHigh)
      { why = "no bullish gap in the 3-candle window"; return; }
      size = cLow - aHigh;
      if (size < cfg.minFvgPoints)
      { why = "gap smaller than minFvgPoints"; return; }
      if (aHigh <= s.pullbackLow)
      { why = "gap not above the pullback low"; return; }
      why = "not formed";
      return;
   }

   double aLow  = m5[i - 2].l;
   double cHigh = m5[i].h;
   if (cHigh >= aLow)
   { why = "no bearish gap in the 3-candle window"; return; }
   size = aLow - cHigh;
   if (size < cfg.minFvgPoints)
   { why = "gap smaller than minFvgPoints"; return; }
   if (aLow >= s.runningHigh)
   { why = "gap not below the pullback high"; return; }
   why = "not formed";
}

// ---------------------------------------------------------------------------
// Update the running extremes with bar b and report whether the M5 breakdown
// invalidation fired: a close beyond the running extreme BEFORE this bar.
// Logs the fail with the current bar's time.
// ---------------------------------------------------------------------------
bool UpdateRunAndCheck(Setup &s, const Bar &b, int i, GateLog &log, const string stage)
{
   double priorLow  = s.pullbackLow;
   double priorHigh = s.runningHigh;

   if (b.l < s.pullbackLow) s.pullbackLow = b.l;
   if (b.h > s.runningHigh) s.runningHigh = b.h;

   bool broken = (i > s.sweepBar) &&
                 ((s.dir > 0 && b.c < priorLow) || (s.dir < 0 && b.c > priorHigh));
   if (broken)
      LG(log, stage, "Breakdown", b.c, (s.dir > 0 ? priorLow : priorHigh), false,
         "M5 closed beyond the running extreme; M5 stage killed", b);
   return broken;
}

// ---------------------------------------------------------------------------
// Emit the entry intent onto the Setup and log it. `pullbackLow` is the running
// low AFTER the current bar, so the stop covers sweepBar..retestBar inclusive.
// The caller consumes s.lastDecision after Evaluate returns and then owns the
// position/spent flag.
// ---------------------------------------------------------------------------
void EmitEntry(Setup &s, const Bar &b, int i, const Config &cfg, GateLog &log,
               double pullbackLow)
{
   Decision d;
   d.dir          = (s.dir > 0) ? DIR_BUY : DIR_SELL;
   d.pullbackLow  = pullbackLow - cfg.pullbackLowBufferPoints;
   d.swingLevel   = s.swingLevel;
   d.slPrice      = (s.dir > 0) ? d.pullbackLow
                               : (s.runningHigh + cfg.pullbackLowBufferPoints);
   d.barIndex     = i;
   d.barTime      = b.t;
   d.valid        = true;
   s.lastDecision = d;

   LG(log, "Retest", "Entry", b.c, 0.0, true,
      StringFormat("entry %s close=%.5f pullbackLow=%.5f sl=%.5f swing=%.5f bar=%d time=%s",
                   DirToString(d.dir), b.c, d.pullbackLow, d.slPrice, d.swingLevel,
                   i, TimeToString(b.t, TIME_DATE | TIME_MINUTES)), b);
}

// ---------------------------------------------------------------------------
// Evaluate — call once per new closed M5 bar. m5[last] must be the new closed
// bar; m15 is the M15 closed series (if empty, the M15 invalidation gate is
// skipped and that skip is logged explicitly — fail-open until T7 passes the
// series). poi is the active M15 POI. cfg is the chain config. log accumulates
// gate records, each with value/threshold/pass/detail/bar time/timeframe.
//
// On a confirmed retest, s.lastDecision.valid is true and s.entryTaken is set;
// the caller acts on the intent and owns the spent/position transition.
// ---------------------------------------------------------------------------
void Evaluate(Setup &s, const Bar &m5[], const Bar &m15[], const POI &poi,
              const Config &cfg, GateLog &log)
{
   const int n = ArraySize(m5);
   if (n <= 0)
      return;

   const int i = n - 1;              // the new closed M5 bar
   const Bar b = m5[i];

   // Spent (position open or POI stopped out): do nothing (design 5.2).
   if (s.spent || s.state == SS_SPENT)
   {
      LG(log, "Lifecycle", "Spent", 0.0, 0.0, false,
         "setup spent (position open / stopped out); no entry", b);
      return;
   }

   // A retest already confirmed: the setup is consumed. The caller owns the
   // position/spent transition; do not re-emit. Resetting to Idle re-arms it.
   if (s.entryTaken && s.state != SS_IDLE)
   {
      LG(log, "Lifecycle", "EntryTaken", 0.0, 0.0, false,
         "entry already emitted; setup consumed (caller owns spent/position)", b);
      return;
   }

   int dir = (s.state == SS_IDLE || s.dir == 0) ? (poi.bullish ? 1 : -1) : s.dir;

   // M15 stage invalidation (design 5.2): the engine marks the stage dead; the
   // CALLER resets the Setup to Idle. Until then no M5 transitions.
   if (ArraySize(m15) == 0)
   {
      // Fail-open, but explicit: no M15 series means the gate cannot run.
      LG(log, "M15", "Data", 0.0, 0.0, false,
         "no M15 series; M15 invalidation NOT evaluated (fail-open) — T7 must pass "
         "the M15 series and, ideally, the defining swing index", b);
   }
   else
   {
      double m15Level = 0.0;
      if (M15StageDead(m15, poi, dir, m15Level))
      {
         if (!s.m15Dead)
         {
            s.m15Dead = true;
            LG(log, "M15", "SwingLow", m15[ArraySize(m15) - 1].c, m15Level, false,
               "M15 closed beyond the defining level; caller must reset the setup to Idle", b);
         }
         return;
      }
      if (s.state != SS_IDLE && !s.m15Dead)
         LG(log, "M15", "SwingLow", m15[ArraySize(m15) - 1].c, m15Level, true,
            "M15 holding beyond the defining level", b);
   }

   // --- Idle: start a pullback on a touch of the POI zone. ---
   if (s.state == SS_IDLE || s.dir == 0)
   {
      if (poi.mitigated)
      {
         LG(log, "Setup", "POIMitigated", 0.0, 0.0, false,
            "active POI is mitigated; no new setup", b);
         return;
      }

      bool touch = (dir > 0) ? (b.l <= poi.top) : (b.h >= poi.bottom);
      if (!touch)
      {
         LG(log, "Setup", "NoTouch", (dir > 0 ? b.l : b.h),
            (dir > 0 ? poi.top : poi.bottom), false,
            "price has not reached the POI zone", b);
         return;
      }

      // Start a fresh pullback. `spent` is deliberately NOT cleared: it is the
      // caller-owned POI-level stop-out flag.
      s.dir         = dir;
      s.state       = SS_PULLBACK;
      s.sweepBar    = i;
      s.mssBar      = -1;
      s.fvgBar      = -1;
      s.retestBar   = -1;
      s.sweepLevel  = (dir > 0) ? poi.bottom : poi.top;
      s.pierceSeen  = false;
      s.pullbackLow = b.l;
      s.runningHigh = b.h;
      s.swingLevel  = 0.0;
      s.fvgBottom   = 0.0;
      s.fvgTop      = 0.0;
      s.barsSinceFvg = 0;
      s.entryTaken  = false;
      s.m15Dead     = false;
      s.lastDecision.valid = false;
      s.lastDecision.dir   = DIR_NONE;

      LG(log, "Setup", "Start", (dir > 0 ? b.l : b.h), s.sweepLevel, true,
         "new pullback: M5 bar touched the POI zone", b);
      dir = s.dir;
   }

   if (s.dir == 0)
      return;

   // --- Active setup. ---
   if (s.state == SS_PULLBACK)
   {
      if (!s.pierceSeen && ((dir > 0 && b.l < s.sweepLevel) || (dir < 0 && b.h > s.sweepLevel)))
      {
         // First bar beyond the POI level: this bar initiates the sweep.
         s.pierceSeen  = true;
         s.sweepBar    = i;
         s.pullbackLow = b.l;
         s.runningHigh = b.h;
         LG(log, "Sweep", "Pierce", (dir > 0 ? b.l : b.h), s.sweepLevel, true,
            (dir > 0 ? "M5 low pierced the POI low" : "M5 high pierced the POI high"), b);
      }
      else if (s.pierceSeen)
      {
         double priorLow  = s.pullbackLow;
         double priorHigh = s.runningHigh;
         if (b.l < s.pullbackLow) s.pullbackLow = b.l;
         if (b.h > s.runningHigh) s.runningHigh = b.h;

         if (i > s.sweepBar &&
             ((dir > 0 && b.c < priorLow) || (dir < 0 && b.c > priorHigh)))
         {
            LG(log, "Sweep", "Breakdown", b.c, (dir > 0 ? priorLow : priorHigh), false,
               "M5 closed below the running low (M5 stage killed)", b);
            s.state = SS_EXPIRED;
         }
      }

      if (s.state == SS_PULLBACK && s.pierceSeen)
      {
         bool reclaim = (dir > 0) ? (b.c > s.sweepLevel) : (b.c < s.sweepLevel);
         if (reclaim)
         {
            s.state = SS_SWEPT;
            LG(log, "Sweep", "Reclaim", b.c, s.sweepLevel, true,
               "M5 closed back above the pierced level", b);
         }
         else if (i - s.sweepBar > cfg.sweepWindow)
         {
            LG(log, "Sweep", "Reclaim", b.c, s.sweepLevel, false,
               "no reclaim within sweepWindow; setup expired", b);
            s.state = SS_EXPIRED;
         }
         else
         {
            // Per-bar fail/no-trade record before the window expires.
            LG(log, "Sweep", "Reclaim", b.c, s.sweepLevel, false,
               "no reclaim yet (within sweepWindow)", b);
         }
      }
      else if (s.state == SS_PULLBACK && !s.pierceSeen && i - s.sweepBar > cfg.sweepWindow)
      {
         LG(log, "Sweep", "Pierce", 0.0, s.sweepLevel, false,
            "no pierce within sweepWindow; setup expired", b);
         s.state = SS_EXPIRED;
      }
   }
   else if (s.state == SS_SWEPT)
   {
      if (UpdateRunAndCheck(s, b, i, log, "MSS"))
      {
         s.state = SS_EXPIRED;
      }
      else
      {
         double atr = 0.0, disp = 0.0, swingPrice = 0.0;
         int swingIdx = -1;
         string reason;
         bool ok = MssEvaluate(m5, s, i, cfg, atr, disp, swingPrice, swingIdx, reason);
         LG(log, "MSS", "Displacement", disp, cfg.minDisplacementAtr * atr, ok,
            StringFormat("swing=%.5f(idx %d) ATR=%.5f disp=%.5f required=%.5f: %s",
                         swingPrice, swingIdx, atr, disp, cfg.minDisplacementAtr * atr, reason), b);
         if (ok)
         {
            s.state      = SS_MSS;
            s.mssBar     = i;
            s.swingLevel = swingPrice;
         }
      }
   }
   else if (s.state == SS_MSS)
   {
      if (UpdateRunAndCheck(s, b, i, log, "FVG"))
      {
         s.state = SS_EXPIRED;
      }
      else
      {
         double fbottom = 0.0, ftop = 0.0;
         if (FormsFVG(m5, i, s, cfg, fbottom, ftop))
         {
            s.state       = SS_FVG;
            s.fvgBar      = i;
            s.fvgBottom   = fbottom;
            s.fvgTop      = ftop;
            s.barsSinceFvg = 0;
            s.retestBar   = -1;
            LG(log, "FVG", "Gap", ftop - fbottom, cfg.minFvgPoints, true,
               StringFormat("FVG zone [%.5f, %.5f] formed at bar %d",
                            fbottom, ftop, i), b);
         }
         else
         {
            double size = 0.0;
            string why;
            FvgFailInfo(m5, i, s, cfg, size, why);
            LG(log, "FVG", "Gap", size, cfg.minFvgPoints, false, why, b);
         }
      }
   }
   else if (s.state == SS_FVG || s.state == SS_RETEST_PENDING)
   {
      // Update the running extremes EVERY bar so the stop covers sweepBar..retestBar
      // and the M5 breakdown is enforceable in this stage too.
      double priorLow  = s.pullbackLow;
      double priorHigh = s.runningHigh;
      if (b.l < s.pullbackLow) s.pullbackLow = b.l;
      if (b.h > s.runningHigh) s.runningHigh = b.h;

      bool expired = false;

      // 1. M5 breakdown: a close beyond the running extreme kills the M5 stage
      //    (design 5.2). priorLow <= fvgBottom (the FVG bottom is above the pullback
      //    low and the running low only decreases), so this is the stricter test and
      //    is checked first: a breakdown is logged once, not also as a mitigation.
      if (i > s.fvgBar &&
          ((dir > 0 && b.c < priorLow) || (dir < 0 && b.c > priorHigh)))
      {
         LG(log, "Lifecycle", "Breakdown", b.c, (dir > 0 ? priorLow : priorHigh), false,
            "M5 closed beyond the running extreme; M5 stage killed", b);
         s.state = SS_EXPIRED;
         expired = true;
      }
      // 2. FVG mitigation: a close through the FVG's NEAR side invalidates the gap.
      //    Bullish: close below fvgBottom. Bearish: close above fvgTop. A close
      //    beyond the far/up side is continuation, not invalidation.
      else if (i > s.fvgBar &&
               ((dir > 0 && b.c < s.fvgBottom) || (dir < 0 && b.c > s.fvgTop)))
      {
         LG(log, "FVG", "Mitigated", b.c, (dir > 0 ? s.fvgBottom : s.fvgTop), false,
            "close through the FVG near side; setup expired", b);
         s.state = SS_EXPIRED;
         expired = true;
      }
      // 3. Expiry: no entry trigger within maxExpiryBars (unchanged semantics).
      else if ((s.state == SS_FVG || s.state == SS_RETEST_PENDING) &&
               (i - s.fvgBar) > cfg.maxExpiryBars)
      {
         LG(log, "FVG", "Expiry", i - s.fvgBar, cfg.maxExpiryBars, false,
            "no entry trigger within maxExpiryBars; setup expired", b);
         s.state = SS_EXPIRED;
         expired = true;
      }

      // 4. Retest touch + confirming close, with a per-bar gate record.
      if (!expired && (s.state == SS_FVG || s.state == SS_RETEST_PENDING))
      {
         bool touch  = (dir > 0) ? (b.l <= s.fvgTop) : (b.h >= s.fvgBottom);
         bool inZone = (b.c >= s.fvgBottom && b.c <= s.fvgTop);
         bool bull   = (dir > 0) ? (b.c > b.o) : (b.c < b.o);
         bool confirm = inZone && bull;

         if (s.retestBar < 0 && touch)
         {
            s.retestBar = i;
            s.state     = SS_RETEST_PENDING;
            LG(log, "Retest", "Touch", (dir > 0 ? b.l : b.h),
               (dir > 0 ? s.fvgTop : s.fvgBottom), true,
               "price returned into the FVG", b);
         }

         if (s.state == SS_RETEST_PENDING && confirm)
         {
            EmitEntry(s, b, i, cfg, log, s.pullbackLow);
            s.entryTaken = true;
         }
         else
         {
            // Per-bar retest/confirm gate (fail/no-trade path), with the zone.
            LG(log, "Retest", "Confirm", b.c, (dir > 0 ? s.fvgTop : s.fvgBottom), confirm,
               StringFormat("close=%.5f zone=[%.5f,%.5f] touch=%d inZone=%d bullish=%d",
                            b.c, s.fvgBottom, s.fvgTop, (int)touch, (int)inZone, (int)bull), b);
         }
      }
   }

   if (s.state == SS_FVG || s.state == SS_RETEST_PENDING)
      s.barsSinceFvg = i - s.fvgBar;
}

// ---------------------------------------------------------------------------
// Setup lifecycle helpers for the caller (Strategy / EA wiring).
// ---------------------------------------------------------------------------

// Fresh setup for a brand-new POI/chain. Clears spent too.
void InitSetup(Setup &s)
{
   s.state         = SS_IDLE;
   s.dir           = 0;
   s.sweepBar      = -1;
   s.mssBar        = -1;
   s.fvgBar        = -1;
   s.pullbackLow   = 0.0;
   s.swingLevel    = 0.0;
   s.barsSinceFvg  = 0;
   s.spent         = false;
   s.sweepLevel    = 0.0;
   s.pierceSeen    = false;
   s.runningHigh   = 0.0;
   s.fvgBottom     = 0.0;
   s.fvgTop        = 0.0;
   s.m15Dead       = false;
   s.entryTaken    = false;
   s.retestBar     = -1;
   s.lastDecision.valid     = false;
   s.lastDecision.dir       = DIR_NONE;
   s.lastDecision.pullbackLow = 0.0;
   s.lastDecision.swingLevel  = 0.0;
   s.lastDecision.slPrice     = 0.0;
   s.lastDecision.barIndex    = -1;
   s.lastDecision.barTime     = 0;
}

// Reset to Idle for a new pullback/chain on the same POI, preserving `spent`
// (a spent POI must not restart). The caller uses this after M15 invalidation
// (design 5.2) or expiry; use InitSetup for a brand-new POI.
void ResetSetup(Setup &s, int dir)
{
   bool wasSpent = s.spent;
   InitSetup(s);
   s.spent = wasSpent;   // a spent POI must not restart
   s.dir   = dir;
}

// Mark the POI spent: a position is open or the setup was stopped out. Evaluate
// then does nothing and no new entry can be emitted on this POI.
void MarkSetupSpent(Setup &s)
{
   s.spent  = true;
   s.state  = SS_SPENT;
}
