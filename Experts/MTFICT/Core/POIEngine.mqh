// POIEngine.mqh — M15 Points of Interest (FVG + order block) and pullback validity (Task 3).
//
// Design 5.1 / Task 3:
//   * Bullish FVG = three consecutive completed candles where bars[i].low > bars[i-2].high.
//     The gap is the space between the third candle's open-side context and the first candle's
//     high. Zone = [bars[i-2].high, bars[i].low].  Bearish is the mirror.
//   * Order block (OB): for a bullish FVG, the last opposite (down) candle immediately before
//     the impulse that created it; zone = that candle's [low, high].
//   * POIs are stored unmitigated; `mitigated` is set when a later candle's BODY closes
//     through the NEAR side of the zone (bullish: close < bottom; bearish: close > top).
//
// Pure functions over Bar[] (oldest->newest). No broker, no state, no terminal calls.
//
// MQL5 syntax note: array reference parameters use `type &name[]` (amp BEFORE the name).
// `type[] &name` does not compile in MetaEditor (error 293).

#include "StrategyTypes.mqh"

// One point of interest. `kind` distinguishes the two POI flavours so the strategy can
// weight/require them (Task 4/7); the plan's struct had `bullish` only, so `kind` is
// additive and defaults sensibly via the constructors below.
enum ENUM_POI_KIND
{
   POI_NONE    = 0,
   POI_FVG     = 1,   // fair-value gap (3-candle imbalance)
   POI_ORDER   = 2    // order block (opposing candle before the impulse)
};

struct POI
{
   bool          bullish;     // direction
   ENUM_POI_KIND kind;        // POI_FVG or POI_ORDER
   double        top;         // zone upper edge
   double        bottom;      // zone lower edge
   int           bornBar;     // index into the source Bar[] where the POI formed
   bool          mitigated;   // a later body closed through the NEAR side
};

// ---------------------------------------------------------------------------
// Is this candle "bearish" / "bullish" by close-vs-open?
// ---------------------------------------------------------------------------
bool IsBearish(const Bar &b) { return b.c < b.o; }
bool IsBullishBar(const Bar &b) { return b.c > b.o; }

// ---------------------------------------------------------------------------
// DetectPOIs
//
// Scans oldest->newest and emits, in source order:
//   * a POI_FVG for every valid 3-candle gap (bullish or bearish), and
//   * a POI_ORDER for the opposing candle immediately preceding each FVG impulse
//     (the "last opposite candle before the impulse").
//
// A POIs that is later mitigated is still emitted (with mitigated=true) — the caller
// decides whether to trade mitigated POIs. That keeps detection a pure function of
// the whole series and lets the strategy gate on `mitigated` if it wishes.
//
// `minFvgPoints` is accepted via the caller's cfg where provided; here detection is
// purely structural (any non-zero gap), consistent with the plan's "gap where ...".
// ---------------------------------------------------------------------------
void DetectPOIs(const Bar &bars[], POI &out[])
{
   ArrayResize(out, 0);
   int n = ArraySize(bars);
   if (n < 3)
      return;

   // Fixed capacity: one FVG plus at most one OB per qualifying triple.
   int cap = (n - 2) * 2 + 1;
   ArrayResize(out, cap);
   int count = 0;

   for (int i = 2; i < n; i++)
   {
      // MQL5 has no usable local const-reference binding to an array element
      // (error 229), so copy the three bars by value. Bar is a small plain struct.
      Bar a = bars[i - 2];   // first of the three
      Bar b = bars[i - 1];   // middle (context)
      Bar c = bars[i];       // third (completes the gap)

      bool bullishGap = c.l > a.h;
      bool bearishGap = c.h < a.l;

      if (bullishGap)
      {
         if (count < cap)
         {
            out[count].bullish = true;
            out[count].kind    = POI_FVG;
            out[count].top     = c.l;      // far edge = third candle's low
            out[count].bottom  = a.h;      // near edge = first candle's high
            out[count].bornBar = i;
            out[count].mitigated = false;
            count++;
         }
         // Order block: most recent down candle before the impulse (search back from i-2).
         int ob = -1;
         for (int k = i - 2; k >= 0; k--)
         {
            if (IsBearish(bars[k])) { ob = k; break; }
         }
         if (ob >= 0 && count < cap)
         {
            out[count].bullish = true;
            out[count].kind    = POI_ORDER;
            out[count].top     = bars[ob].h;
            out[count].bottom  = bars[ob].l;
            out[count].bornBar = ob;
            out[count].mitigated = false;
            count++;
         }
      }
      else if (bearishGap)
      {
         if (count < cap)
         {
            out[count].bullish = false;
            out[count].kind    = POI_FVG;
            out[count].top     = a.l;      // far edge = first candle's low
            out[count].bottom  = c.h;      // near edge = third candle's high
            out[count].bornBar = i;
            out[count].mitigated = false;
            count++;
         }
         int ob = -1;
         for (int k = i - 2; k >= 0; k--)
         {
            if (IsBullishBar(bars[k])) { ob = k; break; }
         }
         if (ob >= 0 && count < cap)
         {
            out[count].bullish = false;
            out[count].kind    = POI_ORDER;
            // Bearish OB zone = the bullish candle's range: top = upper (high),
            // bottom = lower (low) — same orientation as the bullish OB. (This was
            // inverted: top=low/bottom=high, which broke the struct invariant and
            // made bearish mitigation test `close > low`, flagging OBs immediately.)
            out[count].top     = bars[ob].h;
            out[count].bottom  = bars[ob].l;
            out[count].bornBar = ob;
            out[count].mitigated = false;
            count++;
         }
      }
   }

   // Mark mitigation: scan forward from each POI's bornBar; if a later candle's BODY
   // closes through the POI's near side, the POI is invalidated. A bullish POI
   // (FVG/OB) is broken by a close BELOW its bottom; a bearish POI by a close
   // ABOVE its top. A close beyond the far/up side is continuation, not
   // invalidation (that was the old inversion).
   for (int k = 0; k < count; k++)
   {
      for (int j = out[k].bornBar + 1; j < n; j++)
      {
         bool throughFar = out[k].bullish ? (bars[j].c < out[k].bottom)
                                         : (bars[j].c > out[k].top);
         if (throughFar)
         {
            out[k].mitigated = true;
            break;
         }
      }
   }

   // Shrink to the real count.
   ArrayResize(out, count);
}

// ---------------------------------------------------------------------------
// PullbackValid
//
// T3 API/test artifact: there is NO production caller in v1. The M15-side
// invalidation used by the M5 execution engine is the close-based M15StageDead
// (design 5.2: an M15 CLOSE beyond the defining swing kills the M15 stage).
// Do NOT wire PullbackValid into the engine — it is wick-based (any low below the
// swing), not close-based, and would change production behavior.
//
// True if no closed candle at index >= fromBar has low < bars[swingIdx].l
// (the swing low that defined the pullback). Strict: a candle exactly AT the
// swing low is not a violation.
//
// swingIdx must be < fromBar (the swing precedes the pullback window). If
// fromBar <= swingIdx the range is empty/backward -> treated as valid (nothing
// after the swing to violate).
// ---------------------------------------------------------------------------
bool PullbackValid(const Bar &bars[], int swingIdx, int fromBar)
{
   int n = ArraySize(bars);
   if (n <= 0)
      return false;
   if (swingIdx < 0 || swingIdx >= n)
      return false;

   double swingLow = bars[swingIdx].l;

   int start = fromBar;
   if (start < swingIdx + 1)
      start = swingIdx + 1;

   for (int i = start; i < n; i++)
   {
      if (bars[i].l < swingLow)
         return false;
   }
   return true;
}
