// SwingDetector.mqh — fractal swing highs/lows, confirmed only (Task 2).
//
// A bar is a swing high if its high is strictly greater than the high of every
// bar within `pivotBars` on each side; a swing low analogously on the low. Both
// must be strictly greater/lower — a tie is not a swing, so flat plateaus never
// register a spurious pivot.
//
// Confirmed-only: a bar at index i is only evaluated once i+pivotBars exists, so
// the newest possible swing is at index size-1-pivotBars. The forming bar is never
// part of the array (all bars passed in are closed, per the data service), and
// even if it were, it cannot confirm a swing until pivotBars bars follow it.
//
// Pure function over Bar[] (oldest->newest); no broker, no state.

#include "StrategyTypes.mqh"

struct Swing
{
   bool    isHigh;
   double  price;
   int     index;   // index into the source Bar[] (for provenance/logs)
};

// Returns every confirmed swing, oldest->newest, in source order.
// Requires at least 2*pivotBars+1 bars to find anything.
bool FindSwings(const Bar &bars[], int pivotBars, Swing &out[])
{
   ArrayResize(out, 0);
   if (pivotBars < 1)
      return false;

   int n = ArraySize(bars);
   if (n < 2 * pivotBars + 1)
      return true;   // not enough bars: no swings, but not an error

   int first = pivotBars;
   int last  = n - 1 - pivotBars;

   for (int i = first; i <= last; i++)
   {
      bool isHigh = true;
      bool isLow  = true;
      for (int k = 1; k <= pivotBars; k++)
      {
         if (!(bars[i].h > bars[i - k].h && bars[i].h > bars[i + k].h))
            isHigh = false;
         if (!(bars[i].l < bars[i - k].l && bars[i].l < bars[i + k].l))
            isLow = false;
         if (!isHigh && !isLow)
            break;   // neither can be a swing; stop early
      }

      if (isHigh && !isLow)
      {
         int sz = ArraySize(out);
         ArrayResize(out, sz + 1);
         out[sz].isHigh = true;
         out[sz].price  = bars[i].h;
         out[sz].index  = i;
      }
      else if (isLow && !isHigh)
      {
         int sz = ArraySize(out);
         ArrayResize(out, sz + 1);
         out[sz].isHigh = false;
         out[sz].price  = bars[i].l;
         out[sz].index  = i;
      }
      // A bar that is both (impossible with strict inequality unless degenerate)
      // or neither is not a swing.
   }
   return true;
}
