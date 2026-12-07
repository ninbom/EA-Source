// MTFData.mqh — closed-bar series provider (Task 1, design 5.1/5.3).
//
// Guarantees:
//   * Only bars whose period has fully elapsed are ever returned. The forming bar is
//     never exposed to the strategy.
//   * Output is ordered OLDEST -> NEWEST (index 0 = oldest), the convention used by
//     every other module in this codebase. CopyRates returns NEWEST -> OLDEST; the
//     reversal happens in BuildClosedSeries, in one place.
//
// The pure function BuildClosedSeries is the seam the tests drive. The wrapper
// CMTFData supplies the real feed via CopyRates.

#include "StrategyTypes.mqh"

// ---------------------------------------------------------------------------
// BuildClosedSeries
//
// raw: CopyRates output, NEWEST -> OLDEST. raw[0] is the most recent element, which
//      is the forming bar whenever one exists.
// closedCount: how many closed bars the caller wants.
// tf: timeframe the bars belong to, used to decide "closed".
// now: reference time; a bar is closed when bar.time + PeriodSeconds(tf) <= now.
// out: filled OLDEST -> NEWEST, exactly closedCount bars on success.
//
// Returns false (leaving out untouched) when fewer than closedCount closed bars exist.
//
// The "bar is closed by period, not by position" rule is what makes this correct at
// the boundary: right after a period rolls over the newest raw element may already be
// the first closed bar of the new period, and dropping by index would silently drop it.
// ---------------------------------------------------------------------------
bool BuildClosedSeries(const MqlRates &raw[], int closedCount, ENUM_TIMEFRAMES tf,
                      datetime now, Bar &out[])
{
   if (closedCount <= 0)
      return false;

   int period = PeriodSeconds(tf);
   if (period <= 0)
      return false;

   int n = ArraySize(raw);
   if (n <= 0)
      return false;

   // Count every fully closed bar. Because raw is newest-first and chronological
   // (CopyRates order), the closed bars form a SUFFIX of the array: as the index
   // grows, time shrinks, so once a bar is closed all older ones are too. The
   // newest bar (raw[0]) is frequently the forming bar and is NOT closed, so the
   // closed set starts somewhere below index 0 — it is a suffix, not a prefix.
   // A break at the first non-closed bar would therefore wrongly report zero
   // whenever a forming bar is present, which is the normal case. Count all.
   int closed = 0;
   for (int i = 0; i < n; i++)
   {
      if (raw[i].time + period <= now)
         closed++;
   }

   if (closed < closedCount)
      return false;

   // The newest `closedCount` closed bars are raw[start .. start+closedCount-1]
   // where start is the first closed index. Reverse into `out` (oldest-first).
   int start = n - closed;                       // index of the first closed bar
   ArrayResize(out, closedCount);
   for (int k = 0; k < closedCount; k++)
   {
      // k = 0 is the oldest kept bar; it sits at the far end of the kept window.
      int src = start + (closedCount - 1 - k);
      out[k].t    = raw[src].time;
      out[k].o    = raw[src].open;
      out[k].h    = raw[src].high;
      out[k].l    = raw[src].low;
      out[k].c    = raw[src].close;
   }
   return true;
}

// ---------------------------------------------------------------------------
// CMTFData — thin wrapper over the terminal's series.
// ---------------------------------------------------------------------------
class CMTFData
{
private:
   ENUM_TIMEFRAMES m_tf;
   bool            m_inited;

public:
   bool Init(ENUM_TIMEFRAMES tf)
   {
      if (!SymbolSelect(_Symbol, true))
         return false;
      m_tf     = tf;
      m_inited = true;
      return true;
   }

   bool IsInited() const { return m_inited; }
   ENUM_TIMEFRAMES Timeframe() const { return m_tf; }

   // Fills `out` with the newest `count` closed bars, oldest-first.
   // Returns false when fewer than `count` closed bars exist.
   bool GetClosed(Bar &out[], int count)
   {
      if (!m_inited)
         return false;
      if (count <= 0)
         return false;

      // Copy one extra so the forming bar, when present, is available to be
      // classified rather than accidentally counted as closed. BuildClosedSeries
      // decides closure by period, so an extra closed bar is harmless and the
      // forming bar is filtered by it.
      int need = count + 1;
      MqlRates raw[];
      int copied = CopyRates(_Symbol, m_tf, 0, need, raw);
      if (copied < count)
         return false;   // series is shorter than the request even before the forming bar

      datetime now = TimeCurrent();
      return BuildClosedSeries(raw, count, m_tf, now, out);
   }

   datetime LastCloseTime()
   {
      Bar tmp[];
      if (!GetClosed(tmp, 1))
         return 0;
      return tmp[ArraySize(tmp) - 1].t;
   }
};
