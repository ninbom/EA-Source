// TestRunner.mq5 — synthetic-series test harness (Tasks 1-6; Tasks 1-5 unchanged).
//
// Runs standalone in the MT5 strategy tester: compile into Experts/MTFICT/Tests/TestRunner.mq5,
// attach to a DEMO chart, press Start. Every test prints PASS/FAIL to the Experts log and to
// stdout; the script prints the summary and returns a non-zero status via the tester log.
//
// The core is tested with fully synthetic bar data: no market data, no broker calls, no network.
// Rule under test: BuildClosedSeries must return exactly the closed bars, oldest-first, and
// must never include the forming bar.
#include "..\Core\StrategyTypes.mqh"
#include "..\Core\MTFData.mqh"
#include "..\Core\SwingDetector.mqh"
#include "..\Core\BiasEngine.mqh"
#include "..\Core\POIEngine.mqh"
#include "..\Core\M5ExecutionEngine.mqh"
#include "..\Core\RiskManager.mqh"
#include "..\Core\PositionManager.mqh"   // pure Task 6 helpers only (no broker file here)
#include "..\Core\Diagnostics.mqh"       // Task 7 CSV/Experts-log gate + lifecycle records
#include "..\Core\Strategy.mqh"          // Task 7 thin orchestration over the real layers

// ---------------------------------------------------------------------------
// Test harness
// ---------------------------------------------------------------------------
struct TCase
{
   string name;
   bool  pass;
   string detail;
};

TCase g_tests[100];
int   g_n = 0;

void BeginTest(const string name)
{
   g_n++;
   g_tests[g_n - 1].name   = name;
   g_tests[g_n - 1].pass   = false;
   g_tests[g_n - 1].detail = "";
   Print("TEST ", g_n, ": ", name);
}

void Fail(const string detail)
{
   g_tests[g_n - 1].detail = detail;
   Print("  FAIL: ", detail);
}

void EndTest()
{
   g_tests[g_n - 1].pass = (StringLen(g_tests[g_n - 1].detail) == 0);
   PrintFormat("  %s", g_tests[g_n - 1].pass ? "PASS" : "FAIL");
}

bool BarNear(const Bar &b, datetime t, double o, double h, double l, double c, double tol = 0.001)
{
   return (b.t == t && MathAbs(b.o - o) < tol && MathAbs(b.h - h) < tol
           && MathAbs(b.l - l) < tol && MathAbs(b.c - c) < tol);
}

// ---------------------------------------------------------------------------
// TestClosedOnly: the forming bar must never be returned.
//
// 11 raw bars, newest-first, where the newest (index 0) is the forming bar.
// Asking for the 10 closed bars must yield raw[10..1] reversed, i.e. synthetic
// bars 0..9 with the forming bar excluded and order preserved.
// ---------------------------------------------------------------------------
void TestClosedOnly()
{
   BeginTest("TestClosedOnly");

   const datetime newest = D'2026.01.01 10:00';   // open time of the forming bar
   const int step = 3600;                          // 1 hour bars
   const int nRaw = 11;                            // 10 closed + 1 forming

   MqlRates raw[];
   ArrayResize(raw, nRaw);
   for (int i = 0; i < nRaw; i++)
   {
      raw[i].time   = newest - i * step;
      raw[i].open   = 100.0 + i * 0.5;
      raw[i].high   = 110.0 + i * 0.5;
      raw[i].low    = 90.0  + i * 0.5;
      raw[i].close  = 105.0 + i * 0.5;
      raw[i].tick_volume = 1;
      raw[i].spread = 0;
      raw[i].real_volume = 0;
   }

   // now = forming bar open time (it has not closed yet).
   Bar out[];
   if (!BuildClosedSeries(raw, 10, PERIOD_M5, newest, out))
   {
      Fail("BuildClosedSeries(10) with a forming bar present should succeed");
      EndTest();
      return;
   }

   if (ArraySize(out) != 10)
   {
      Fail("returned " + IntegerToString(ArraySize(out)) + " bars, expected 10");
      EndTest();
      return;
   }

   // out[0] is the oldest kept bar = raw[10] (time newest-10*step).
   datetime expectedOldest = newest - 10 * step;
   if (out[0].t != expectedOldest)
   {
      Fail("out[0] time is " + TimeToString(out[0].t) + ", expected " + TimeToString(expectedOldest)
           + " (oldest kept bar, or the forming bar leaked in)");
      EndTest();
      return;
   }

   // out[9] is the newest kept bar = raw[1] (one bar older than the forming bar).
   datetime expectedNewest = newest - step;
   if (out[9].t != expectedNewest)
   {
      Fail("out[9] time is " + TimeToString(out[9].t) + ", expected " + TimeToString(expectedNewest)
           + " (forming bar leaked into the series)");
      EndTest();
      return;
   }

   // Values must survive the newest-first -> oldest-first reversal.
   if (!BarNear(out[0], raw[10].time, raw[10].open, raw[10].high, raw[10].low, raw[10].close))
   {
      Fail("out[0] values do not match raw[10] (order or data lost in reversal)");
      EndTest();
      return;
   }
   if (!BarNear(out[9], raw[1].time, raw[1].open, raw[1].high, raw[1].low, raw[1].close))
   {
      Fail("out[9] values do not match raw[1] (order or data lost in reversal)");
      EndTest();
      return;
   }

   EndTest();
}

// ---------------------------------------------------------------------------
// TestNoFormingBarStillReturnsCount
//
// When there is no forming bar (all raw bars closed), asking for exactly that count
// must succeed and return them oldest-first.
// ---------------------------------------------------------------------------
void TestNoFormingBarStillReturnsCount()
{
   BeginTest("TestNoFormingBarStillReturnsCount");

   const datetime lastClosedTime = D'2026.01.02 09:00';
   const int step = 900;                          // 15 minute bars
   const int nRaw = 6;

   MqlRates raw[];
   ArrayResize(raw, nRaw);
   for (int i = 0; i < nRaw; i++)
   {
      raw[i].time   = lastClosedTime - i * step;
      raw[i].open   = 2000.0 + i;
      raw[i].high   = 2010.0 + i;
      raw[i].low    = 1990.0 + i;
      raw[i].close  = 2005.0 + i;
      raw[i].tick_volume = 1;
      raw[i].spread = 0;
      raw[i].real_volume = 0;
   }

   // now well past the last bar's close.
   datetime now = lastClosedTime + step + 60;

   Bar out[];
   if (!BuildClosedSeries(raw, 6, PERIOD_M15, now, out))
   {
      Fail("BuildClosedSeries(6) with all bars closed should succeed");
      EndTest();
      return;
   }

   if (ArraySize(out) != 6)
   {
      Fail("returned " + IntegerToString(ArraySize(out)) + " bars, expected 6");
      EndTest();
      return;
   }

   if (out[0].t != lastClosedTime - 5 * step)
   {
      Fail("oldest bar time mismatch: " + TimeToString(out[0].t));
      EndTest();
      return;
   }
   if (out[5].t != lastClosedTime)
   {
      Fail("newest bar time mismatch: " + TimeToString(out[5].t) + ", expected " + TimeToString(lastClosedTime));
      EndTest();
      return;
   }

   EndTest();
}

// ---------------------------------------------------------------------------
// TestNotEnoughBars
//
// Asking for more closed bars than exist must fail cleanly and leave out untouched.
// ---------------------------------------------------------------------------
void TestNotEnoughBars()
{
   BeginTest("TestNotEnoughBars");

   const datetime lastClosedTime = D'2026.01.03 00:00';
   const int step = 60;
   const int nRaw = 5;

   MqlRates raw[];
   ArrayResize(raw, nRaw);
   for (int i = 0; i < nRaw; i++)
   {
      raw[i].time   = lastClosedTime - i * step;
      raw[i].open   = 3000.0 + i;
      raw[i].high   = 3010.0 + i;
      raw[i].low    = 2990.0 + i;
      raw[i].close  = 3005.0 + i;
      raw[i].tick_volume = 1;
      raw[i].spread = 0;
      raw[i].real_volume = 0;
   }

   datetime now = lastClosedTime + step + 60;

   Bar out[];
   ArrayResize(out, 7);
   for (int i = 0; i < 7; i++) out[i].t = -1;   // poison the output

   if (BuildClosedSeries(raw, 6, PERIOD_M1, now, out))   // 6 requested, 5 exist
   {
      Fail("BuildClosedSeries(6) with 5 bars available should have failed");
      EndTest();
      return;
   }

   bool untouched = true;
   for (int i = 0; i < 7; i++)
      if (out[i].t != -1) { untouched = false; break; }
   if (!untouched)
   {
      Fail("failed call left the output array modified");
      EndTest();
      return;
   }

   EndTest();
}

// ---------------------------------------------------------------------------
// TestLastCloseTimeIsPure
//
// LastCloseTime logic lives in the wrapper against terminal data, which the test
// cannot synthesize. The pure equivalent is "newest kept bar time", exercised in
// TestClosedOnly out[9]; this test pins the boundary at exactly one period after.
// ---------------------------------------------------------------------------
void TestBoundaryAtExactClose()
{
   BeginTest("TestBoundaryAtExactClose");

   const int step = 300;                          // 5 minute bars
   const datetime barTime = D'2026.01.04 12:00';

   MqlRates raw[];
   ArrayResize(raw, 3);
   for (int i = 0; i < 3; i++)
   {
      raw[i].time   = barTime - i * step;
      raw[i].open   = 1.0 + i;
      raw[i].high   = 2.0 + i;
      raw[i].low    = 0.5 + i;
      raw[i].close  = 1.5 + i;
      raw[i].tick_volume = 1;
      raw[i].spread = 0;
      raw[i].real_volume = 0;
   }

   // now == barTime + step exactly: the newest bar closes exactly at `now`.
   // Rule: closed when time + period <= now, so it is closed.
   Bar out[];
   if (!BuildClosedSeries(raw, 3, PERIOD_M5, barTime + step, out))
   {
      Fail("bar closing exactly at `now` should count as closed (time + period <= now)");
      EndTest();
      return;
   }
   if (out[2].t != barTime)
   {
      Fail("out[2] should be the bar closing exactly at now, got " + TimeToString(out[2].t));
      EndTest();
      return;
   }

   // One second earlier it is still forming and must be excluded.
   Bar out2[];
   if (BuildClosedSeries(raw, 3, PERIOD_M5, barTime + step - 1, out2))
   {
      Fail("bar still forming one second before its close must be excluded, but 3 closed bars were returned");
      EndTest();
      return;
   }

   EndTest();
}

// ---------------------------------------------------------------------------
// TestSwings
//
// 12 bars, flat at 100, with a high spike at index 4 (110) and a low spike at
// index 8 (90). Fractal confirmation with pivotBars=2 means:
//   - peak@4 needs bars 2..6 on each side to exist  -> needs index >= 6
//   - trough@8 needs bars 6..10 on each side         -> needs index >= 10
// So the peak must appear in a 7-bar array (0..6) but not a 5-bar array (0..4),
// and the trough must appear only in the full 12-bar array, not in a 10-bar one.
// ---------------------------------------------------------------------------
void TestSwings()
{
   BeginTest("TestSwings");

   const int pivotBars = 2;
   int n = 12;

   // Flat series with spikes.
   double hArr[12], lArr[12];
   for (int i = 0; i < n; i++) { hArr[i] = 100.0; lArr[i] = 100.0; }
   hArr[4] = 110.0;   // high spike at 4
   lArr[8] = 90.0;    // low spike at 8

   Bar bars[];
   ArrayResize(bars, n);
   for (int i = 0; i < n; i++)
   {
      bars[i].t   = D'2026.01.01 00:00' + i * 3600;
      bars[i].o   = 100.0;
      bars[i].h   = hArr[i];
      bars[i].l   = lArr[i];
      bars[i].c   = 100.0;
   }

   Swing sw[];
   if (!FindSwings(bars, pivotBars, sw))
   {
      Fail("FindSwings should return true for 12 bars");
      EndTest();
      return;
   }

   bool peakFound = false, troughFound = false;
   for (int i = 0; i < ArraySize(sw); i++)
   {
      if (sw[i].isHigh && sw[i].index == 4 && MathAbs(sw[i].price - 110.0) < 1e-9)
         peakFound = true;
      if (!sw[i].isHigh && sw[i].index == 8 && MathAbs(sw[i].price - 90.0) < 1e-9)
         troughFound = true;
   }
   if (!peakFound)
   {
      Fail("full 12-bar series: peak@4 not detected");
      EndTest();
      return;
   }
   if (!troughFound)
   {
      Fail("full 12-bar series: trough@8 not detected");
      EndTest();
      return;
   }

   // Truncated to 5 bars (0..4): peak@4 needs index 6, so it must NOT appear.
   Bar b5[];
   ArrayResize(b5, 5);
   for (int i = 0; i < 5; i++)
   {
      b5[i].t = bars[i].t; b5[i].o = bars[i].o; b5[i].h = bars[i].h;
      b5[i].l = bars[i].l; b5[i].c = bars[i].c;
   }
   Swing sw5[];
   FindSwings(b5, pivotBars, sw5);
   for (int i = 0; i < ArraySize(sw5); i++)
   {
      if (sw5[i].index == 4)
      {
         Fail("peak@4 falsely confirmed in a 5-bar array (needs bars up to index 6)");
         EndTest();
         return;
      }
   }

   // Truncated to 7 bars (0..6): peak@4 now confirmable (needs up to 6).
   Bar b7[];
   ArrayResize(b7, 7);
   for (int i = 0; i < 7; i++)
   {
      b7[i].t = bars[i].t; b7[i].o = bars[i].o; b7[i].h = bars[i].h;
      b7[i].l = bars[i].l; b7[i].c = bars[i].c;
   }
   Swing sw7[];
   FindSwings(b7, pivotBars, sw7);
   bool peak7 = false;
   for (int i = 0; i < ArraySize(sw7); i++)
      if (sw7[i].isHigh && sw7[i].index == 4) peak7 = true;
   if (!peak7)
   {
      Fail("peak@4 should be confirmed once bars through index 6 exist");
      EndTest();
      return;
   }

   // Truncated to 10 bars (0..9): trough@8 needs index 10, so it must NOT appear.
   Bar b10[];
   ArrayResize(b10, 10);
   for (int i = 0; i < 10; i++)
   {
      b10[i].t = bars[i].t; b10[i].o = bars[i].o; b10[i].h = bars[i].h;
      b10[i].l = bars[i].l; b10[i].c = bars[i].c;
   }
   Swing sw10[];
   FindSwings(b10, pivotBars, sw10);
   for (int i = 0; i < ArraySize(sw10); i++)
   {
      if (!sw10[i].isHigh && sw10[i].index == 8)
      {
         Fail("trough@8 falsely confirmed in a 10-bar array (needs bars up to index 10)");
         EndTest();
         return;
      }
   }

   EndTest();
}

// Builds a swing list from (isHigh, price) pairs and appends them to `out`.
// Uses an out-parameter because MQL5 cannot pass a function-returned array as an
// argument to a function expecting an array reference.
void MakeSwings(const bool &isHigh[], const double &prices[], int n, Swing &out[])
{
   ArrayResize(out, n);
   for (int i = 0; i < n; i++)
   {
      out[i].isHigh = isHigh[i];
      out[i].price  = prices[i];
      out[i].index  = i;
   }
}

// ---------------------------------------------------------------------------
// TestBiasHHHL
//
// Bullish: two higher lows + two higher highs -> BUY valid.
// Bearish: two lower lows + two lower highs -> SELL valid.
// Mixed: HH but a lower low -> valid but neutral (DIR_NONE).
// Insufficient: fewer than two lows or highs -> valid=false.
// ---------------------------------------------------------------------------
void TestBiasHHHL()
{
   BeginTest("TestBiasHHHL");

   // Bullish HL+HH (oldest->newest in the array; ComputeBias walks newest-first)
   bool bh[4] = {false, true, false, true};        // low, high, low, high
   double bp[4] = {100.0, 110.0, 105.0, 115.0};    // l1=100,h1=110,l2=105,h2=115
   Bias b1;
   Swing sw_b1[]; MakeSwings(bh, bp, 4, sw_b1); ComputeBias(sw_b1, b1);
   if (!b1.valid || b1.dir != DIR_BUY)
   {
      Fail("bullish HL+HH: expected valid BUY, got valid=" + (b1.valid ? "true" : "false")
           + " dir=" + DirToString(b1.dir) + " reason=" + b1.reason);
      EndTest();
      return;
   }

   // Bearish LL+LH
   bool sh[4] = {false, true, false, true};
   double sp[4] = {100.0, 110.0, 95.0, 105.0};     // l1=100,h1=110,l2=95,h2=105
   Bias b2;
   Swing sw_b2[]; MakeSwings(sh, sp, 4, sw_b2); ComputeBias(sw_b2, b2);
   if (!b2.valid || b2.dir != DIR_SELL)
   {
      Fail("bearish LL+LH: expected valid SELL, got valid=" + (b2.valid ? "true" : "false")
           + " dir=" + DirToString(b2.dir) + " reason=" + b2.reason);
      EndTest();
      return;
   }

   // Mixed: HH but lower low -> valid but neutral.
   bool mh[4] = {false, true, false, true};
   double mp[4] = {100.0, 110.0, 95.0, 115.0};     // h2=115 > h1=110 (HH), l2=95 < l1=100 (lower low)
   Bias b3;
   Swing sw_b3[]; MakeSwings(mh, mp, 4, sw_b3); ComputeBias(sw_b3, b3);
   if (!b3.valid || b3.dir != DIR_NONE)
   {
      Fail("mixed HH+lower low: expected valid neutral, got valid=" + (b3.valid ? "true" : "false")
           + " dir=" + DirToString(b3.dir) + " reason=" + b3.reason);
      EndTest();
      return;
   }
   if (b3.bullish() || b3.bearish())
   {
      Fail("mixed bias must report neither bullish nor bearish");
      EndTest();
      return;
   }

   // Insufficient: only one low and one high.
   bool ih[2] = {false, true};
   double ip[2] = {100.0, 110.0};
   Bias b4;
   Swing sw_b4[]; MakeSwings(ih, ip, 2, sw_b4); ComputeBias(sw_b4, b4);
   if (b4.valid)
   {
      Fail("insufficient swings: expected valid=false");
      EndTest();
      return;
   }
   if (StringLen(b4.reason) == 0)
   {
      Fail("insufficient swings: expected a non-empty reason");
      EndTest();
      return;
   }

   EndTest();
}

// ---------------------------------------------------------------------------
// TestBiasAgrees
//
// H4 bull / H1 bear -> allowed=false, why mentions both directions.
// H4 bull / H1 bull -> allowed=true.
// H4 bull / H1 neutral(mixed) -> allowed=false.
// H4 bull / H1 insufficient (invalid) -> allowed=false.
// ---------------------------------------------------------------------------
void TestBiasAgrees()
{
   BeginTest("TestBiasAgrees");

   bool bh[4] = {false, true, false, true};
   double bp[4] = {100.0, 110.0, 105.0, 115.0};   // bullish
   Swing sw_h4[]; MakeSwings(bh, bp, 4, sw_h4); Bias h4; ComputeBias(sw_h4, h4);
   if (!h4.valid || h4.dir != DIR_BUY) { Fail("setup: h4 should be bullish"); EndTest(); return; }

   bool sh[4] = {false, true, false, true};
   double sp[4] = {100.0, 110.0, 95.0, 105.0};    // bearish
   Swing sw_h1[]; MakeSwings(sh, sp, 4, sw_h1); Bias h1; ComputeBias(sw_h1, h1);
   if (!h1.valid || h1.dir != DIR_SELL) { Fail("setup: h1 should be bearish"); EndTest(); return; }

   // Conflict.
   bool allowed = true; string why = "";
   BiasAgrees(h4, h1, allowed, why);
   if (allowed)
   {
      Fail("H4 BUY / H1 SELL should be rejected");
      EndTest();
      return;
   }
   if (StringFind(why, "BUY") < 0 || StringFind(why, "SELL") < 0)
   {
      Fail("conflict 'why' should contain both BUY and SELL, got: " + why);
      EndTest();
      return;
   }

   // Agreement.
   allowed = false; why = "";
   BiasAgrees(h4, h4, allowed, why);
   if (!allowed)
   {
      Fail("H4 BUY / H1 BUY should be allowed, why: " + why);
      EndTest();
      return;
   }

   // Mixed (valid but neutral) must block.
   bool mh[4] = {false, true, false, true};
   double mp[4] = {100.0, 110.0, 95.0, 115.0};
   Swing sw_h1m[]; MakeSwings(mh, mp, 4, sw_h1m); Bias h1m; ComputeBias(sw_h1m, h1m);
   if (!h1m.valid || h1m.dir != DIR_NONE) { Fail("setup: h1m should be valid neutral"); EndTest(); return; }
   allowed = true; why = "";
   BiasAgrees(h4, h1m, allowed, why);
   if (allowed)
   {
      Fail("H4 BUY / H1 mixed should be rejected");
      EndTest();
      return;
   }

   // Invalid bias must block.
   bool ih[2] = {false, true};
   double ip[2] = {100.0, 110.0};
   Swing sw_h1i[]; MakeSwings(ih, ip, 2, sw_h1i); Bias h1i; ComputeBias(sw_h1i, h1i);
   if (h1i.valid) { Fail("setup: h1i should be invalid"); EndTest(); return; }
   allowed = true; why = "";
   BiasAgrees(h4, h1i, allowed, why);
   if (allowed)
   {
      Fail("H4 BUY / H1 invalid should be rejected");
      EndTest();
      return;
   }

   EndTest();
}

// ---------------------------------------------------------------------------
// TestPOIFVG
//
// Bullish FVG: three consecutive completed candles where bar[2].low > bar[0].high
// (a gap up through bar 0's high). Zone = [bar[0].high, bar[2].low].
// Asserts exactly one bullish POI with the exact zone, and that the index is the
// middle candle (the one whose low forms the gap's far edge).
//
// Bearish mirror: bar[2].high < bar[0].low, zone = [bar[2].low, bar[0].high].
// ---------------------------------------------------------------------------
void TestPOIFVG()
{
   BeginTest("TestPOIFVG");

   // 5-bar sequence with exactly one bullish FVG, on the triple (bars[0],bars[1],bars[2]):
   // bars[2].low (199.8) > bars[0].high (199.0) -> zone = [bars[0].high, bars[2].low] = [199.0, 199.8].
   //
   // Layout matters: the engine slides a 3-wide window, i = 2..n-1, so 5 bars produce
   // three triples: (0,1,2), (1,2,3), (2,3,4). Triples (1,2,3) and (2,3,4) must NOT gap,
   // which pins the middle and tail bars: bars[3].low <= bars[1].high and bars[4].low <= bars[2].high
   // (and the mirror for down-gaps). bars[1] is deliberately a big high bar so bars[3] can
   // follow without opening a second gap.
   // All bars are well-formed (low <= min(open,close) and high >= max(open,close)).
   // bars[0] is a bearish candle, which also makes the engine emit a POI_ORDER for it;
   // the assertion below filters on kind == POI_FVG, so that is expected (and is what
   // guards against the old "counted the OB as an FVG" bug).
   Bar bars[5];
   bars[0].t = D'2026.01.05 00:00'; bars[0].o = 198.9; bars[0].h = 199.0; bars[0].l = 198.5; bars[0].c = 198.8;
   bars[1].t = D'2026.01.05 00:15'; bars[1].o = 199.0; bars[1].h = 200.1; bars[1].l = 198.7; bars[1].c = 199.9;
   bars[2].t = D'2026.01.05 00:30'; bars[2].o = 199.9; bars[2].h = 200.6; bars[2].l = 199.8; bars[2].c = 200.4;
   bars[3].t = D'2026.01.05 00:45'; bars[3].o = 200.0; bars[3].h = 201.0; bars[3].l = 199.9; bars[3].c = 200.7;
   bars[4].t = D'2026.01.05 01:00'; bars[4].o = 200.8; bars[4].h = 202.0; bars[4].l = 200.5; bars[4].c = 201.6;

   POI pois[];
   DetectPOIs(bars, pois);

   bool foundFVG = false;
   int fvgCount = 0;
   for (int i = 0; i < ArraySize(pois); i++)
   {
      if (pois[i].kind == POI_FVG && pois[i].bullish)
      {
         fvgCount++;
         foundFVG = true;
         Print("    FVG zone: bottom=", DoubleToString(pois[i].bottom, 5),
               " top=", DoubleToString(pois[i].top, 5));
         // zone must be [bar0.high, bar2.low] = [199.0, 199.8]
         if (MathAbs(pois[i].bottom - 199.0) > 0.01 || MathAbs(pois[i].top - 199.8) > 0.01)
         {
            Fail("bullish FVG zone wrong: bottom=" + DoubleToString(pois[i].bottom, 5)
                 + " top=" + DoubleToString(pois[i].top, 5) + " (expected 199.0 / 199.8)");
            EndTest();
            return;
         }
      }
   }

   if (!foundFVG)
   {
      Fail("no bullish FVG detected in the 3-candle gap sequence");
      EndTest();
      return;
   }
   if (fvgCount != 1)
   {
      Fail("expected exactly 1 bullish FVG, got " + IntegerToString(fvgCount));
      EndTest();
      return;
   }

   EndTest();
}

// ---------------------------------------------------------------------------
// TestPullbackInvalidation
//
// PullbackValid(bars, swingIdx, fromBar): true if no candle at/after fromBar has
// low < swingLow. A wick that does not trade below the swing low keeps it valid;
// any candle trading below invalidates.
// ---------------------------------------------------------------------------
void TestPullbackInvalidation()
{
   BeginTest("TestPullbackInvalidation");

   // Swing low at index 3 (price 99.0). fromBar = 4.
   Bar bars[];
   ArrayResize(bars, 7);
   int i;
   for (i = 0; i < 7; i++)
   {
      bars[i].t = D'2026.01.06 00:00' + i * 900;
      bars[i].o = 100.0; bars[i].h = 101.0; bars[i].l = 99.0; bars[i].c = 100.5;
   }

   // (a) all later lows == swingLow (99.0): a candle exactly at the low is NOT a
   //     violation (must be strictly below to invalidate) -> valid.
   if (!PullbackValid(bars, 3, 4))
   {
      Fail("valid pullback: a candle exactly at the swing low should not invalidate");
      EndTest();
      return;
   }

   // (b) one later candle dips below the swing low (98.5 < 99.0) -> invalid.
   bars[5].l = 98.5;
   if (PullbackValid(bars, 3, 4))
   {
      Fail("invalid pullback: a candle trading below the swing low should invalidate");
      EndTest();
      return;
   }

   EndTest();
}

// ---------------------------------------------------------------------------
// Task 4 — M5 execution state machine: shared test helpers.
//
// The engine is called once per new closed M5 bar; FeedPrefix therefore feeds
// an expanding prefix (oldest..newest) so the tests also prove no look-ahead:
// the engine never sees bars after the current one. The M15 series is empty in
// these tests, which isolates the M5 chain (the M15-invalidation path is not one
// of the six gated behaviours and is covered by the same core).
// ---------------------------------------------------------------------------

void SetBar(Bar &b, double o, double h, double l, double c)
{
   b.o = o; b.h = h; b.l = l; b.c = c;
}

void StampBars(Bar &bars[], int n, datetime t0, int step)
{
   for (int k = 0; k < n; k++)
      bars[k].t = t0 + k * step;
}

void FeedPrefix(Setup &s, const Bar &src[], int upto, const Bar &m15[],
                const POI &poi, const Config &cfg, GateLog &log)
{
   Bar prefix[];
   ArrayResize(prefix, upto + 1);
   for (int k = 0; k <= upto; k++)
      prefix[k] = src[k];
   Evaluate(s, prefix, m15, poi, cfg, log);
}

void RunBars(Setup &s, const Bar &src[], const Bar &m15[],
             const POI &poi, const Config &cfg, GateLog &log)
{
   for (int k = 0; k < ArraySize(src); k++)
      FeedPrefix(s, src, k, m15, poi, cfg, log);
}

Config TestCfg(int maxExpiryBars)
{
   Config c;
   c.sweepWindow = 100;
   c.minDisplacementAtr = 1.0;
   c.minFvgPoints = 0.0;
   c.maxExpiryBars = maxExpiryBars;
   c.pullbackLowBufferPoints = 0.25;
   c.atrPeriod = 5;
   return c;
}

POI TestPOI()
{
   POI p;
   p.bullish = true;
   p.kind = POI_FVG;
   p.top = 101.0;
   p.bottom = 100.0;
   p.bornBar = 0;
   p.mitigated = false;
   return p;
}

int CountGate(const GateLog &log, const string stage, const string gate)
{
   int c = 0;
   for (int i = 0; i < ArraySize(log.recs); i++)
      if (log.recs[i].stage == stage && log.recs[i].gate == gate)
         c++;
   return c;
}

string StateName(SetupState st)
{
   switch (st)
   {
      case SS_IDLE:           return "Idle";
      case SS_PULLBACK:       return "Pullback";
      case SS_SWEPT:          return "Swept";
      case SS_MSS:            return "MSS";
      case SS_FVG:            return "FVG";
      case SS_RETEST_PENDING: return "RetestPending";
      case SS_EXPIRED:        return "Expired";
      case SS_SPENT:          return "Spent";
      default:                return "Unknown";
   }
}

// The canonical long chain: touch/pierce (bar 4) -> reclaim (bar 5) ->
// MSS (bar 15, swing high 142) -> FVG [139,141] (bar 16) -> retest entry (bar 17).
// All bars are well formed (low <= min(o,c), high >= max(o,c)).
void BuildFullChain(Bar &out[])
{
   ArrayResize(out, 18);
   SetBar(out[0],  120.0, 121.0, 119.0, 120.0);
   SetBar(out[1],  120.0, 120.0, 115.0, 116.0);
   SetBar(out[2],  116.0, 117.0, 110.0, 112.0);
   SetBar(out[3],  112.0, 113.0, 104.0, 106.0);
   SetBar(out[4],  106.0, 107.0,  99.0,  99.5);   // pierce POI low (100)
   SetBar(out[5],   99.5, 101.0,  99.0, 100.5);   // reclaim -> Swept
   SetBar(out[6],  101.0, 108.0, 100.5, 107.0);
   SetBar(out[7],  107.0, 114.0, 106.0, 113.0);
   SetBar(out[8],  113.0, 120.0, 112.0, 119.0);
   SetBar(out[9],  119.0, 126.0, 118.0, 125.0);
   SetBar(out[10], 125.0, 132.0, 124.0, 131.0);
   SetBar(out[11], 131.0, 138.0, 130.0, 137.0);
   SetBar(out[12], 137.0, 142.0, 136.0, 141.0);   // swing high 142
   SetBar(out[13], 141.0, 141.0, 135.0, 138.0);
   SetBar(out[14], 138.0, 139.0, 133.0, 136.0);
   SetBar(out[15], 139.0, 154.0, 138.0, 152.0);   // MSS: close 152 > 142
   SetBar(out[16], 152.0, 158.0, 141.0, 156.0);   // FVG [139,141]
   SetBar(out[17], 138.0, 142.0, 137.0, 141.0);   // retest + bullish close in zone -> entry
   StampBars(out, 18, D'2026.01.05 00:00', 300);
}

// ---------------------------------------------------------------------------
// Task 3 / POIEngine mitigation test.
//
// DetectPOIs must mark a POI mitigated when a later BODY closes through the POI's
// NEAR side (breakdown): bullish close < bottom, bearish close > top. A close
// beyond the far/up side is continuation and must NOT mitigate. This is the
// corrected direction (the old code had it inverted).
// ---------------------------------------------------------------------------
int FindPOI(const POI &pois[], ENUM_POI_KIND kind, bool bullish, int bornBar)
{
   for (int k = 0; k < ArraySize(pois); k++)
      if (pois[k].kind == kind && pois[k].bullish == bullish && pois[k].bornBar == bornBar)
         return k;
   return -1;
}

bool FvgMitigatedCheck(const Bar &bars[], ENUM_POI_KIND kind, bool bullish, int bornBar,
                      bool expectMitigated, string &failDetail)
{
   POI pois[];
   DetectPOIs(bars, pois);
   int idx = FindPOI(pois, kind, bullish, bornBar);
   if (idx < 0)
   {
      failDetail = "target POI not found";
      return false;
   }
   if (pois[idx].mitigated != expectMitigated)
   {
      failDetail = StringFormat("mitigated=%d expected=%d",
                               pois[idx].mitigated ? 1 : 0, expectMitigated ? 1 : 0);
      return false;
   }
   return true;
}

void BuildBullishCase(Bar &out[], double o5, double h5, double l5, double c5)
{
   ArrayResize(out, 6);
   SetBar(out[0], 198.9, 199.0, 198.5, 198.8);
   SetBar(out[1], 199.0, 200.1, 198.7, 199.9);
   SetBar(out[2], 199.9, 200.6, 199.8, 200.4);
   SetBar(out[3], 200.0, 201.0, 199.9, 200.7);
   SetBar(out[4], 200.8, 202.0, 200.5, 201.6);
   SetBar(out[5], o5, h5, l5, c5);
   StampBars(out, 6, D'2026.01.05 00:00', 300);
}

void BuildBearishCase(Bar &out[], double o3, double h3, double l3, double c3)
{
   ArrayResize(out, 4);
   SetBar(out[0], 200.0, 201.0, 199.0, 200.0);
   SetBar(out[1], 199.0, 200.0, 195.0, 196.0);
   SetBar(out[2], 195.0, 196.0, 190.0, 191.0);
   SetBar(out[3], o3, h3, l3, c3);
   StampBars(out, 4, D'2026.01.05 00:00', 300);
}

void TestPOIMitigation()
{
   BeginTest("TestPOIMitigation");

   string detail;

   // Bullish FVG (bornBar 2, zone [199.0,199.8]): a close below the bottom
   // mitigates; a close above the top is continuation and does NOT.
   Bar bull1[];
   BuildBullishCase(bull1, 199.2, 199.2, 198.5, 198.6);   // close 198.6 < 199.0
   if (!FvgMitigatedCheck(bull1, POI_FVG, true, 2, true, detail))
   {
      Fail("bullish FVG with a close below the bottom should be mitigated: " + detail);
      EndTest();
      return;
   }

   Bar bull2[];
   BuildBullishCase(bull2, 201.0, 202.0, 200.5, 201.5);   // close 201.5 > 199.8
   if (!FvgMitigatedCheck(bull2, POI_FVG, true, 2, false, detail))
   {
      Fail("bullish FVG with a close above the top must NOT be mitigated: " + detail);
      EndTest();
      return;
   }

   // Bearish FVG (bornBar 2, zone [196.0,199.0]): a close above the top
   // mitigates; a close below the bottom does NOT.
   Bar bear1[];
   BuildBearishCase(bear1, 200.0, 201.0, 198.0, 200.5);   // close 200.5 > 199.0
   if (!FvgMitigatedCheck(bear1, POI_FVG, false, 2, true, detail))
   {
      Fail("bearish FVG with a close above the top should be mitigated: " + detail);
      EndTest();
      return;
   }

   Bar bear2[];
   BuildBearishCase(bear2, 196.0, 197.0, 193.0, 195.0);   // close 195.0 < 196.0
   if (!FvgMitigatedCheck(bear2, POI_FVG, false, 2, false, detail))
   {
      Fail("bearish FVG with a close below the bottom must NOT be mitigated: " + detail);
      EndTest();
      return;
   }

   EndTest();
}

// ---------------------------------------------------------------------------
// TestPOIBearishOB
//
// Regression: a bearish order block must keep the struct orientation (top = the
// candle's high / upper edge, bottom = its low / lower edge), same as the bullish
// OB. Before the fix the bearish OB swapped them (top=low, bottom=high), which
// broke the invariant and made bearish mitigation test `close > low` (flagging
// bearish OBs as mitigated almost immediately). This test fails on that inversion.
// ---------------------------------------------------------------------------
void TestPOIBearishOB()
{
   BeginTest("TestPOIBearishOB");

   // bar0 is the bullish OB candle; bars 1-2 form a bearish gap below its low.
   Bar bars[3];
   SetBar(bars[0], 100.0, 101.0, 99.5, 100.5);   // bullish OB candle: high 101, low 99.5
   SetBar(bars[1], 100.5, 100.8, 100.0, 100.3);   // context
   SetBar(bars[2],  99.0,  99.0, 98.0,  98.5);    // bearish FVG: bar2.h(99.0) < bar0.l(99.5)
   StampBars(bars, 3, D'2026.01.05 00:00', 300);

   POI pois[];
   DetectPOIs(bars, pois);

   int obIdx = -1;
   for (int i = 0; i < ArraySize(pois); i++)
      if (pois[i].kind == POI_ORDER && !pois[i].bullish)
         obIdx = i;

   if (obIdx < 0)
   {
      Fail("no bearish order block detected");
      EndTest();
      return;
   }

   // Zone must be the candle's true range: top=high(101.0), bottom=low(99.5), top>=bottom.
   if (MathAbs(pois[obIdx].top - 101.0) > 0.01 || MathAbs(pois[obIdx].bottom - 99.5) > 0.01
       || pois[obIdx].top < pois[obIdx].bottom)
   {
      Fail("bearish OB zone inverted: top=" + DoubleToString(pois[obIdx].top, 5)
           + " bottom=" + DoubleToString(pois[obIdx].bottom, 5) + " (expected 101.0 / 99.5)");
      EndTest();
      return;
   }

   EndTest();
}

// ---------------------------------------------------------------------------
// TestSweepRequiresReclaim
//
// A low pierces the POI low (100) but later bars never close back above it, so
// the setup must not reach Swept and must not emit an entry. The control appends
// a reclaim bar and must reach Swept, proving the fixture would have swept.
// ---------------------------------------------------------------------------
void TestSweepRequiresReclaim()
{
   BeginTest("TestSweepRequiresReclaim");

   const datetime t0 = D'2026.01.05 00:00';

   Bar neg[];
   ArrayResize(neg, 6);
   SetBar(neg[0], 120.0, 121.0, 119.0, 120.0);
   SetBar(neg[1], 120.0, 120.0, 115.0, 116.0);
   SetBar(neg[2], 116.0, 117.0, 104.0, 106.0);
   SetBar(neg[3], 106.0, 107.0,  99.0,  99.5);   // pierce, close stays below 100
   SetBar(neg[4],  99.5, 101.0,  99.0,  99.5);   // no reclaim
   SetBar(neg[5],  99.0, 100.5, 98.5,  99.0);    // no reclaim
   StampBars(neg, 6, t0, 300);

   Bar m15[];
   POI poi = TestPOI();
   Config cfg = TestCfg(100);
   GateLog log;
   ArrayResize(log.recs, 0);

   Setup s;
   InitSetup(s);
   RunBars(s, neg, m15, poi, cfg, log);

   if (s.state == SS_SWEPT)
   {
      Fail("pierced the POI low with no reclaim: state must not be Swept, got " + StateName(s.state));
      EndTest();
      return;
   }
   if (s.entryTaken || CountGate(log, "Retest", "Entry") > 0)
   {
      Fail("a pierce without a reclaim must not enter");
      EndTest();
      return;
   }

   // Control: same chain plus a reclaim bar -> Swept.
   Bar ctrl[];
   ArrayResize(ctrl, 7);
   for (int k = 0; k < 6; k++)
      ctrl[k] = neg[k];
   SetBar(ctrl[6], 99.0, 101.0, 99.5, 100.5);
   StampBars(ctrl, 7, t0, 300);

   Setup s2;
   InitSetup(s2);
   GateLog log2;
   ArrayResize(log2.recs, 0);
   RunBars(s2, ctrl, m15, poi, cfg, log2);

   if (s2.state != SS_SWEPT)
   {
      Fail("control: with a reclaim the setup must reach Swept, got " + StateName(s2.state));
      EndTest();
      return;
   }

   EndTest();
}

// ---------------------------------------------------------------------------
// TestMSSNeedsDisplacement
//
// A bar closes above the post-sweep swing high but the overshoot is tiny vs a
// large ATR, so it is not an MSS (state stays Swept). The control closes far
// enough that displacement >= minDisplacementAtr * ATR, producing MSS at bar 12.
// ATR is measured on the prior bars so the signal bar cannot inflate itself.
// ---------------------------------------------------------------------------
void TestMSSNeedsDisplacement()
{
   BeginTest("TestMSSNeedsDisplacement");

   const datetime t0 = D'2026.01.05 00:00';

   Bar bars[];
   ArrayResize(bars, 13);
   SetBar(bars[0],  120.0, 121.0, 119.0, 120.0);
   SetBar(bars[1],  120.0, 120.0, 115.0, 116.0);
   SetBar(bars[2],  116.0, 117.0, 110.0, 112.0);
   SetBar(bars[3],  112.0, 113.0, 104.0, 106.0);
   SetBar(bars[4],  106.0, 107.0,  99.0,  99.5);   // pierce
   SetBar(bars[5],   99.5, 101.0,  99.0, 100.5);   // reclaim -> Swept
   SetBar(bars[6],  101.0, 110.0, 100.5, 109.0);
   SetBar(bars[7],  109.0, 115.0, 108.0, 114.0);
   SetBar(bars[8],  114.0, 120.0, 113.0, 119.0);
   SetBar(bars[9],  119.0, 130.0, 118.0, 125.0);   // swing high 130
   SetBar(bars[10], 125.0, 126.0, 117.0, 120.0);
   SetBar(bars[11], 120.0, 121.0, 116.0, 118.0);
   SetBar(bars[12], 130.5, 131.2, 130.3, 131.0);   // close +1.0 vs swing high
   StampBars(bars, 13, t0, 300);

   Bar m15[];
   POI poi = TestPOI();
   Config cfg = TestCfg(100);
   GateLog log;
   ArrayResize(log.recs, 0);

   Setup s;
   InitSetup(s);
   RunBars(s, bars, m15, poi, cfg, log);

   if (s.state != SS_SWEPT)
   {
      Fail("small displacement vs ATR must not produce MSS; got " + StateName(s.state));
      EndTest();
      return;
   }
   if (s.entryTaken || CountGate(log, "Retest", "Entry") > 0)
   {
      Fail("the near-miss MSS bar must not enter");
      EndTest();
      return;
   }

   // Control: same chain, MSS bar closes 140 (displacement 10 > ATR ~7).
   bars[12].o = 130.5;
   bars[12].h = 141.0;
   bars[12].l = 130.3;
   bars[12].c = 140.0;

   Setup s2;
   InitSetup(s2);
   GateLog log2;
   ArrayResize(log2.recs, 0);
   RunBars(s2, bars, m15, poi, cfg, log2);

   if (s2.state != SS_MSS || s2.mssBar != 12)
   {
      Fail("control: strong displacement must produce MSS at bar 12, got " + StateName(s2.state)
           + " mssBar=" + IntegerToString(s2.mssBar));
      EndTest();
      return;
   }

   EndTest();
}

// ---------------------------------------------------------------------------
// TestFvgMitigated
//
// The full chain forms the FVG at bar 16 ([139,141]); a later bar closes BELOW
// the FVG bottom (136 < 139) — a bullish breakdown. The FVG must not be
// tradeable: the setup expires and no entry is emitted. (A close ABOVE the top
// is continuation and must NOT mitigate — see TestExpiry's above-price bars.)
// ---------------------------------------------------------------------------
void TestFvgMitigated()
{
   BeginTest("TestFvgMitigated");

   const datetime t0 = D'2026.01.05 00:00';

   Bar base[];
   BuildFullChain(base);

   Bar mit[];
   ArrayResize(mit, 18);
   for (int k = 0; k < 18; k++)
      mit[k] = base[k];
   SetBar(mit[17], 140.0, 141.0, 135.0, 136.0);   // close below the FVG bottom (139)
   StampBars(mit, 18, t0, 300);

   Bar m15[];
   POI poi = TestPOI();
   Config cfg = TestCfg(100);
   GateLog log;
   ArrayResize(log.recs, 0);

   Setup s;
   InitSetup(s);
   RunBars(s, mit, m15, poi, cfg, log);

   if (s.state != SS_EXPIRED)
   {
      Fail("a close below the FVG bottom must kill the setup; got " + StateName(s.state));
      EndTest();
      return;
   }
   if (s.entryTaken || CountGate(log, "Retest", "Entry") > 0)
   {
      Fail("a mitigated FVG must not emit an entry");
      EndTest();
      return;
   }
   if (CountGate(log, "FVG", "Mitigated") < 1)
   {
      Fail("expected an FVG/Mitigated gate record");
      EndTest();
      return;
   }

   EndTest();
}

// ---------------------------------------------------------------------------
// TestExpiry
//
// The FVG forms at bar 16 ([139,141]). Bars 17-20 stay ABOVE the FVG (low > 141):
// no touch, no breakdown (close > the running low), no mitigation (the corrected
// invalidation is a close BELOW fvgBottom, not above the top), and no entry. So
// the only exit is the age clock. With maxExpiryBars=3 the age passes the window
// at bar 20 (age 4) -> Expired. The control (maxExpiryBars=5) is still live at
// age 4 and must remain FVG, with no entry.
// ---------------------------------------------------------------------------
void TestExpiry()
{
   BeginTest("TestExpiry");

   const datetime t0 = D'2026.01.05 00:00';

   Bar base[];
   BuildFullChain(base);

   Bar exp[];
   ArrayResize(exp, 21);
   for (int k = 0; k < 18; k++)
      exp[k] = base[k];
   SetBar(exp[17], 156.0, 158.0, 150.0, 157.0);  // above FVG top (141): no touch/break/entry
   SetBar(exp[18], 157.0, 160.0, 152.0, 159.0);
   SetBar(exp[19], 159.0, 162.0, 154.0, 161.0);
   SetBar(exp[20], 161.0, 164.0, 156.0, 163.0);  // age 4 > maxExpiryBars=3
   StampBars(exp, 21, t0, 300);

   Bar m15[];

   POI poi3 = TestPOI();
   Config cfg3 = TestCfg(3);
   GateLog log3;
   ArrayResize(log3.recs, 0);
   Setup s3;
   InitSetup(s3);
   RunBars(s3, exp, m15, poi3, cfg3, log3);

   if (s3.state != SS_EXPIRED)
   {
      Fail("no entry within maxExpiryBars must expire; got " + StateName(s3.state));
      EndTest();
      return;
   }
   if (CountGate(log3, "FVG", "Expiry") < 1)
   {
      Fail("expected an FVG/Expiry gate record");
      EndTest();
      return;
   }
   if (s3.entryTaken || CountGate(log3, "Retest", "Entry") > 0)
   {
      Fail("an expired setup must not enter");
      EndTest();
      return;
   }

   // Control: the same series with maxExpiryBars=5 is still live at age 4 and,
   // with no touch, must remain in Fvg (not RetestPending, not Expired).
   POI poi5 = TestPOI();
   Config cfg5 = TestCfg(5);
   GateLog log5;
   ArrayResize(log5.recs, 0);
   Setup s5;
   InitSetup(s5);
   RunBars(s5, exp, m15, poi5, cfg5, log5);

   if (s5.state == SS_EXPIRED)
   {
      Fail("control: age 4 within maxExpiryBars=5 must not expire");
      EndTest();
      return;
   }
   if (s5.state != SS_FVG)
   {
      Fail("control: with no touch the setup should remain FVG at age 4; got " + StateName(s5.state));
      EndTest();
      return;
   }
   if (s5.entryTaken || CountGate(log5, "Retest", "Entry") > 0)
   {
      Fail("an above-FVG series must not enter");
      EndTest();
      return;
   }

   EndTest();
}

// ---------------------------------------------------------------------------
// TestStopoutSpendsSetup
//
// The chain enters once. After MarkSetupSpent (a stop-out / new position), the
// caller resets the lifecycle to Idle but the POI stays spent: feeding a new
// chain on the same POI must not produce a second entry. A fresh setup control
// proves the chain itself still enters.
// ---------------------------------------------------------------------------
void TestStopoutSpendsSetup()
{
   BeginTest("TestStopoutSpendsSetup");

   const datetime t0 = D'2026.01.05 00:00';

   Bar full[];
   BuildFullChain(full);

   Bar m15[];
   POI poi = TestPOI();
   Config cfg = TestCfg(100);

   // Control: a fresh POI/setup enters exactly once.
   Setup ctrl;
   InitSetup(ctrl);
   GateLog logc;
   ArrayResize(logc.recs, 0);
   RunBars(ctrl, full, m15, poi, cfg, logc);
   if (!ctrl.entryTaken || CountGate(logc, "Retest", "Entry") != 1)
   {
      Fail("control: the full chain must produce exactly one entry");
      EndTest();
      return;
   }

   // Real setup: enters once, then is stopped out (spent).
   Setup s;
   InitSetup(s);
   GateLog log;
   ArrayResize(log.recs, 0);
   RunBars(s, full, m15, poi, cfg, log);
   if (!s.entryTaken || CountGate(log, "Retest", "Entry") != 1)
   {
      Fail("setup should enter once on the full chain");
      EndTest();
      return;
   }

   MarkSetupSpent(s);
   if (!s.spent || s.state != SS_SPENT)
   {
      Fail("MarkSetupSpent should set spent/Spent");
      EndTest();
      return;
   }

   // Caller resets the lifecycle to Idle; the spent POI flag must survive.
   ResetSetup(s, 1);
   if (!s.spent)
   {
      Fail("ResetSetup must preserve spent (no re-entry on a spent POI)");
      EndTest();
      return;
   }

   // A brand-new chain on the same POI must not enter.
   RunBars(s, full, m15, poi, cfg, log);
   if (CountGate(log, "Retest", "Entry") != 1)
   {
      Fail("a spent POI produced a second entry after a stop-out");
      EndTest();
      return;
   }

   EndTest();
}

// ---------------------------------------------------------------------------
// TestEntrySequence
//
// The scripted full chain must emit exactly one entry intent at the retest bar
// (17). pullbackLow is checked independently as
// min(low[sweepBar..retestBar]) - buffer, and slPrice must equal it for a BUY.
// The swing level must be the MSS swing high (142).
// ---------------------------------------------------------------------------
void TestEntrySequence()
{
   BeginTest("TestEntrySequence");

   const datetime t0 = D'2026.01.05 00:00';

   Bar full[];
   BuildFullChain(full);

   Bar m15[];
   POI poi = TestPOI();
   Config cfg = TestCfg(100);
   GateLog log;
   ArrayResize(log.recs, 0);

   Setup s;
   InitSetup(s);
   RunBars(s, full, m15, poi, cfg, log);

   if (!s.lastDecision.valid)
   {
      Fail("full chain must emit an entry intent; lastDecision.valid=false");
      EndTest();
      return;
   }
   if (!s.entryTaken)
   {
      Fail("entryTaken should be set after the retest confirms");
      EndTest();
      return;
   }
   if (s.lastDecision.dir != DIR_BUY)
   {
      Fail("expected a BUY entry, got " + DirToString(s.lastDecision.dir));
      EndTest();
      return;
   }
   if (s.lastDecision.barIndex != 17)
   {
      Fail("entry barIndex should be 17 (the retest bar), got " + IntegerToString(s.lastDecision.barIndex));
      EndTest();
      return;
   }
   if (s.lastDecision.barTime != full[17].t)
   {
      Fail("entry barTime should be the retest bar time, got " + TimeToString(s.lastDecision.barTime)
           + " expected " + TimeToString(full[17].t));
      EndTest();
      return;
   }

   int sweepBar = s.sweepBar;
   int retestBar = s.lastDecision.barIndex;
   if (sweepBar < 0 || retestBar < sweepBar)
   {
      Fail("invalid sweep/retest indices: sweepBar=" + IntegerToString(sweepBar)
           + " retestBar=" + IntegerToString(retestBar));
      EndTest();
      return;
   }

   // Independent pullbackLow: min(low[sweepBar..retestBar]) - buffer.
   double minLow = full[sweepBar].l;
   for (int k = sweepBar + 1; k <= retestBar; k++)
      minLow = MathMin(minLow, full[k].l);
   double expected = minLow - cfg.pullbackLowBufferPoints;

   if (MathAbs(s.lastDecision.pullbackLow - expected) > 1e-9)
   {
      Fail("pullbackLow should be min(low[" + IntegerToString(sweepBar) + ".."
           + IntegerToString(retestBar) + "]) - buffer = " + DoubleToString(expected, 5)
           + ", got " + DoubleToString(s.lastDecision.pullbackLow, 5));
      EndTest();
      return;
   }
   if (MathAbs(s.lastDecision.slPrice - expected) > 1e-9)
   {
      Fail("BUY slPrice should equal pullbackLow (" + DoubleToString(expected, 5)
           + "), got " + DoubleToString(s.lastDecision.slPrice, 5));
      EndTest();
      return;
   }
   if (MathAbs(s.lastDecision.swingLevel - 142.0) > 1e-9)
   {
      Fail("swingLevel should be the MSS swing high 142, got "
           + DoubleToString(s.lastDecision.swingLevel, 5));
      EndTest();
      return;
   }
   if (CountGate(log, "Retest", "Entry") != 1)
   {
      Fail("expected exactly one Entry log record, got "
           + IntegerToString(CountGate(log, "Retest", "Entry")));
      EndTest();
      return;
   }

   EndTest();
}

// ---------------------------------------------------------------------------
// TestFvgStageRunningLow
//
// (a) The FVG/retest stage must keep updating the running extremes: a lower low
//     AFTER the FVG extends s.pullbackLow and the entry SL must use it (the stop
//     covers sweepBar..retestBar, not just the sweep low). FVG at 16; bar 17
//     wicks to 95 (below the 99 sweep low) but closes 145 (above the FVG, so no
//     mitigation/breakdown); bar 18 enters on a bullish close in the zone.
// (b) A close below the running low in the FVG/retest stage expires the M5 stage
//     (design 5.2), logged once as Lifecycle/Breakdown (the stricter test vs the
//     FVG near-side mitigation), with no entry.
// ---------------------------------------------------------------------------
void TestFvgStageRunningLow()
{
   BeginTest("TestFvgStageRunningLow");

   const datetime t0 = D'2026.01.05 00:00';

   Bar base[];
   BuildFullChain(base);

   // (a) lower-low wick after the FVG, then an entry.
   Bar a[];
   ArrayResize(a, 19);
   for (int k = 0; k < 17; k++)
      a[k] = base[k];
   SetBar(a[17], 140.0, 150.0,  95.0, 145.0);   // wick to 95, close 145 (above FVG)
   SetBar(a[18], 138.0, 141.0, 137.0, 140.0);   // bullish close in zone -> entry
   StampBars(a, 19, t0, 300);

   Bar m15[];
   POI poi = TestPOI();
   Config cfg = TestCfg(100);
   GateLog log;
   ArrayResize(log.recs, 0);
   Setup s;
   InitSetup(s);
   RunBars(s, a, m15, poi, cfg, log);

   if (!s.lastDecision.valid || s.lastDecision.barIndex != 18)
   {
      Fail("(a) expected an entry at bar 18; valid="
           + (s.lastDecision.valid ? "true" : "false")
           + " barIndex=" + IntegerToString(s.lastDecision.barIndex));
      EndTest();
      return;
   }
   if (MathAbs(s.pullbackLow - 95.0) > 1e-9)
   {
      Fail("(a) s.pullbackLow should be the post-FVG low 95, got "
           + DoubleToString(s.pullbackLow, 5));
      EndTest();
      return;
   }
   double expected = 95.0 - cfg.pullbackLowBufferPoints;
   if (MathAbs(s.lastDecision.pullbackLow - expected) > 1e-9)
   {
      Fail("(a) entry pullbackLow should use the updated low 95 - buffer = "
           + DoubleToString(expected, 5) + ", got "
           + DoubleToString(s.lastDecision.pullbackLow, 5));
      EndTest();
      return;
   }

   // (b) close below the running low expires the M5 stage.
   Bar b2[];
   ArrayResize(b2, 18);
   for (int k = 0; k < 17; k++)
      b2[k] = base[k];
   SetBar(b2[17], 100.0, 101.0, 96.0, 98.0);   // close 98 < running low 99
   StampBars(b2, 18, t0, 300);

   Setup s2;
   InitSetup(s2);
   GateLog log2;
   ArrayResize(log2.recs, 0);
   RunBars(s2, b2, m15, poi, cfg, log2);

   if (s2.state != SS_EXPIRED)
   {
      Fail("(b) a close below the running low must expire the setup; got "
           + StateName(s2.state));
      EndTest();
      return;
   }
   if (CountGate(log2, "Lifecycle", "Breakdown") < 1)
   {
      Fail("(b) expected a Lifecycle/Breakdown record (close below running low)");
      EndTest();
      return;
   }
   if (s2.entryTaken || CountGate(log2, "Retest", "Entry") > 0)
   {
      Fail("(b) a broken setup must not enter");
      EndTest();
      return;
   }

   EndTest();
}

// ---------------------------------------------------------------------------
// TestM15Invalidation
//
// Uses the CURRENT derivation: the most recent confirmed swing low at or before
// poi.bornBar. A non-empty M15 whose newest bar closes below that derived level
// must set m15Dead, block every M5 transition (no setup, no entry), and log an
// M15/SwingLow record. A control with the newest close above the level stays
// live and the full chain still enters.
// ---------------------------------------------------------------------------
void TestM15Invalidation()
{
   BeginTest("TestM15Invalidation");

   const datetime t0 = D'2026.01.05 00:00';

   // M15: confirmed swing low at bar 3 (190). Newest bar closes 185 (<190) -> dead;
   // the control closes 205 (>190) -> alive.
   Bar m15dead[];
   ArrayResize(m15dead, 10);
   for (int k = 0; k < 10; k++)
      SetBar(m15dead[k], 200.0, 200.0, 200.0, 200.0);
   SetBar(m15dead[3], 200.0, 200.0, 190.0, 200.0);   // swing low 190
   SetBar(m15dead[9], 190.0, 190.0, 185.0, 185.0);   // newest close 185 < 190 -> dead
   StampBars(m15dead, 10, t0, 900);

   Bar m15live[];
   ArrayResize(m15live, 10);
   for (int k = 0; k < 10; k++)
      SetBar(m15live[k], 200.0, 200.0, 200.0, 200.0);
   SetBar(m15live[3], 200.0, 200.0, 190.0, 200.0);
   SetBar(m15live[9], 200.0, 205.0, 200.0, 205.0);   // newest close 205 > 190 -> alive
   StampBars(m15live, 10, t0, 900);

   Bar full[];
   BuildFullChain(full);

   POI deadPoi = TestPOI();
   deadPoi.bornBar = 8;   // POI formed before the breach
   POI livePoi = TestPOI();
   livePoi.bornBar = 8;

   Config cfg = TestCfg(100);

   // Dead M15: no M5 transitions, no entry, m15Dead set, M15/SwingLow logged.
   GateLog log;
   ArrayResize(log.recs, 0);
   Setup s;
   InitSetup(s);
   RunBars(s, full, m15dead, deadPoi, cfg, log);

   if (!s.m15Dead)
   {
      Fail("dead M15 should set m15Dead");
      EndTest();
      return;
   }
   if (s.state != SS_IDLE)
   {
      Fail("dead M15 must prevent any M5 setup/transition; got state " + StateName(s.state));
      EndTest();
      return;
   }
   if (CountGate(log, "M15", "SwingLow") < 1)
   {
      Fail("expected an M15/SwingLow gate record");
      EndTest();
      return;
   }
   if (s.entryTaken || CountGate(log, "Retest", "Entry") > 0)
   {
      Fail("a dead M15 must not enter");
      EndTest();
      return;
   }

   // Live M15 control: the same chain still enters and is not dead.
   GateLog log2;
   ArrayResize(log2.recs, 0);
   Setup s2;
   InitSetup(s2);
   RunBars(s2, full, m15live, livePoi, cfg, log2);

   if (!s2.entryTaken || s2.m15Dead)
   {
      Fail("live M15 control should enter and not be dead (entryTaken="
           + (s2.entryTaken ? "true" : "false")
           + ", m15Dead=" + (s2.m15Dead ? "true" : "false") + ")");
      EndTest();
      return;
   }

   EndTest();
}

// ---------------------------------------------------------------------------
// Task 5 — Risk layer (Core/RiskManager.mqh).
//
// The core is pure: the tests build SymProps/AcctProps/Decision directly from
// literals (no AccountInfo*, no SymbolInfo*, no bars, no terminal calls) and
// assert the exact RiskResult and lot. Every refusal vector is constructed so
// exactly one check fires, and the valid controls prove CalcLot is not just
// refusing everything.
// ---------------------------------------------------------------------------

// Runs one CalcLot case and asserts a single exact outcome.
//   wantWhy == RR_OK : expect ok==true, why==RR_OK, lot==wantLot (1e-9 tol)
//   refusal          : expect ok==false, why==wantWhy, lot==0.0 (contract)
// On mismatch `detail` names the case and the actual values; the caller calls
// Fail(detail)/EndTest/return.
bool LotCase(const string label, const Decision &d, double fillPrice,
             const SymProps &sp, const AcctProps &ap,
             double riskPct, double maxDevPct,
             ENUM_RISK_RESULT wantWhy, double wantLot, string &detail)
{
   double lot = -1.0;
   ENUM_RISK_RESULT why = RR_OK;
   bool ok = CalcLot(d, fillPrice, sp, ap, riskPct, maxDevPct, lot, why);

   if (wantWhy == RR_OK)
   {
      if (!ok || why != RR_OK)
      {
         detail = label + ": expected RR_OK, got ok=" + (ok ? "true" : "false")
                + " why=" + RiskResultName(why) + " lot=" + DoubleToString(lot, 8);
         return false;
      }
      if (MathAbs(lot - wantLot) > 1e-9)
      {
         detail = label + ": expected lot " + DoubleToString(wantLot, 8)
                + " (floor to lotStep), got " + DoubleToString(lot, 8);
         return false;
      }
      return true;
   }

   if (ok || why != wantWhy)
   {
      detail = label + ": expected " + RiskResultName(wantWhy) + ", got ok="
             + (ok ? "true" : "false") + " why=" + RiskResultName(why)
             + " lot=" + DoubleToString(lot, 8);
      return false;
   }
   if (lot != 0.0)
   {
      detail = label + ": refusal must set lot=0.0, got " + DoubleToString(lot, 8);
      return false;
   }
   return true;
}

// ---------------------------------------------------------------------------
// TestLotMath — the sizing formula and floor-to-step (R3).
//
// Primary vector (synthetic snapshots, no broker/terminal data):
//   balance 10000, riskPct 0.01 -> riskMoney 100
//   tickSize 0.01, tickValue 0.01 -> valuePerPrice 1.0 (per 1.0 price per lot)
//   fill 120.00, SL 99.70 -> slDist 20.3
//   lotRaw = 100 / (20.3 * 1.0) = 4.926108...
//   lot = floor(4.926108... / 0.01) * 0.01 = 4.92
// Round-to-step would give 4.93, so this vector distinguishes FLOOR from ROUND
// and lotRaw is deliberately not an exact multiple of lotStep.
//
// BRIEF ARITHMETIC SLIP (documented; R3): the brief's expected 0.50 is wrong.
// With its own numbers (riskMoney 100, slDist 20.0, valuePerPrice 1.0, step
// 0.01) the formula yields 5.00. The formula is authoritative; the test asserts
// the formula's value on a non-boundary vector above and does not chase 0.50.
// ---------------------------------------------------------------------------
void TestLotMath()
{
   BeginTest("TestLotMath");

   SymProps sp;
   sp.symbol        = "RISK_TEST";
   sp.point         = 0.01;
   sp.tickSize      = 0.01;
   sp.tickValue     = 0.01;     // -> valuePerPrice 1.0 per 1.0 price per lot
   sp.contractSize  = 1.0;
   sp.lotMin        = 0.01;
   sp.lotMax        = 100.0;
   sp.lotStep       = 0.01;
   sp.stopsLevel    = 0;        // the SL distance is far larger; not decisive
   sp.freezeLevel   = 0;
   sp.digits        = 2;

   AcctProps ap;
   ap.balance      = 10000.0;
   ap.equity       = 10000.0;
   ap.marginFree   = 1000000.0;
   ap.marginPerLot = 0.0;       // margin is not the deciding check here

   Decision d;
   d.dir           = DIR_BUY;
   d.pullbackLow   = 99.70;
   d.swingLevel    = 120.0;
   d.slPrice       = 99.70;
   d.barIndex      = 0;
   d.barTime       = 0;
   d.triggerPrice  = 120.00;    // fill == trigger -> no deviation
   d.valid         = true;

   string detail = "";

   // Primary: 4.92, floor (not 4.93 round, and not the brief's 0.50 typo).
   if (!LotCase("TestLotMath primary floor-to-step", d, 120.00, sp, ap,
                0.01, 0.05, RR_OK, 4.92, detail))
   {
      Fail(detail);
      EndTest();
      return;
   }

   // R3 fallback: tickSize == 0 uses contractSize (valuePerPrice 1.0), giving
   // the same 4.92. This pins the fallback and shows tickSize 0 is not "bad".
   SymProps spFallback = sp;
   spFallback.tickSize     = 0.0;
   spFallback.tickValue    = 0.0;
   spFallback.contractSize = 1.0;   // valuePerPrice = 1.0
   if (!LotCase("TestLotMath tickSize-0 fallback to contractSize", d, 120.00, spFallback, ap,
                0.01, 0.05, RR_OK, 4.92, detail))
   {
      Fail(detail);
      EndTest();
      return;
   }

   // Remaining refusal codes (not the named tests) are reachable and checked:
   // above max lot, no free margin, bad symbol (empty and zero lotStep).
   SymProps spMax = sp;
   spMax.lotMax = 0.01;          // sized 4.92 > 0.01
   if (!LotCase("TestLotMath above max lot", d, 120.00, spMax, ap,
                0.01, 0.05, RR_ABOVE_MAX_LOT, 0.0, detail))
   {
      Fail(detail);
      EndTest();
      return;
   }

   AcctProps apMargin = ap;
   apMargin.marginPerLot = 1000.0;
   apMargin.marginFree   = 1000.0;   // 4.92 * 1000 = 4920 > 1000
   if (!LotCase("TestLotMath no free margin", d, 120.00, sp, apMargin,
                0.01, 0.05, RR_NO_FREE_MARGIN, 0.0, detail))
   {
      Fail(detail);
      EndTest();
      return;
   }

   SymProps spBadSymbol = sp;
   spBadSymbol.symbol = "";
   if (!LotCase("TestLotMath bad symbol (empty)", d, 120.00, spBadSymbol, ap,
                0.01, 0.05, RR_BAD_SYMBOL, 0.0, detail))
   {
      Fail(detail);
      EndTest();
      return;
   }

   SymProps spBadStep = sp;
   spBadStep.lotStep = 0.0;
   if (!LotCase("TestLotMath bad symbol (zero lotStep)", d, 120.00, spBadStep, ap,
                0.01, 0.05, RR_BAD_SYMBOL, 0.0, detail))
   {
      Fail(detail);
      EndTest();
      return;
   }

   EndTest();
}

// ---------------------------------------------------------------------------
// TestBelowMinLot — huge SL -> floored lot below the minimum.
//
// fill 323.00, SL 120.00 -> slDist 203.0; tickValue 1.0 per 0.01 ->
// valuePerPrice 100; riskMoney 100 -> lotRaw = 100/(203*100) = 0.004926...
// floor(0.004926.../0.01) = 0 -> lot 0.00 < lotMin 0.01 -> RR_BELOW_MIN_LOT.
//
// The brief's "SL 1000 -> below min" is not self-consistent with the formula and
// a 0.01 minimum: 100/(1000*valuePerPrice) is >= 0.01 for any typical
// valuePerPrice, so SL 1000 would NOT cross a 0.01 minimum. This vector uses an
// equally huge SL (203.0) that does force the floored lot to zero, keeping the
// intended refusal and the exact formula.
// ---------------------------------------------------------------------------
void TestBelowMinLot()
{
   BeginTest("TestBelowMinLot");

   SymProps sp;
   sp.symbol       = "RISK_TEST";
   sp.point        = 0.01;
   sp.tickSize     = 0.01;
   sp.tickValue    = 1.0;      // -> valuePerPrice 100.0
   sp.contractSize = 1.0;
   sp.lotMin       = 0.01;
   sp.lotMax       = 100.0;
   sp.lotStep      = 0.01;
   sp.stopsLevel   = 0;
   sp.freezeLevel  = 0;
   sp.digits       = 2;

   AcctProps ap;
   ap.balance      = 10000.0;
   ap.equity       = 10000.0;
   ap.marginFree   = 1000000.0;
   ap.marginPerLot = 0.0;

   Decision d;
   d.dir           = DIR_BUY;
   d.pullbackLow   = 120.00;
   d.swingLevel    = 323.0;
   d.slPrice       = 120.00;
   d.barIndex      = 0;
   d.barTime       = 0;
   d.triggerPrice  = 323.00;    // fill == trigger -> no deviation
   d.valid         = true;

   string detail = "";
   if (!LotCase("TestBelowMinLot huge SL -> 0.00 < 0.01", d, 323.00, sp, ap,
                0.01, 0.05, RR_BELOW_MIN_LOT, 0.0, detail))
   {
      Fail(detail);
      EndTest();
      return;
   }

   EndTest();
}

// ---------------------------------------------------------------------------
// TestSlTooClose — SL distance below the broker stop level.
//
// stopsLevel 20 (points), point 0.01, so the guard is (slDist / 0.01) < 20.
//   Refusal: fill 100.10, SL 100.00 -> 10 points < 20 -> RR_SL_TOO_CLOSE.
//            The size alone would be valid (100/(0.10*100) = 10 lots), so this
//            is the only refusal.
//   Control: fill 100.27, SL 100.00 -> 27 points >= 20 -> RR_OK, lot
//            100/(0.27*100) = 3.70. This pins the POINT CONVERSION: the brief's
//            "slDist * sp.point < stopsLevel" would compute 0.27*0.01 = 0.0027 <
//            20 and wrongly refuse this valid trade, so this control fails if
//            the product form is used instead of slDist / sp.point.
// ---------------------------------------------------------------------------
void TestSlTooClose()
{
   BeginTest("TestSlTooClose");

   SymProps sp;
   sp.symbol       = "RISK_TEST";
   sp.point        = 0.01;
   sp.tickSize     = 0.01;
   sp.tickValue    = 1.0;      // -> valuePerPrice 100.0
   sp.contractSize = 1.0;
   sp.lotMin       = 0.01;
   sp.lotMax       = 100.0;
   sp.lotStep      = 0.01;
   sp.stopsLevel   = 20;       // 20 points
   sp.freezeLevel  = 0;
   sp.digits       = 2;

   AcctProps ap;
   ap.balance      = 10000.0;
   ap.equity       = 10000.0;
   ap.marginFree   = 1000000.0;
   ap.marginPerLot = 0.0;

   Decision d;
   d.dir           = DIR_BUY;
   d.pullbackLow   = 100.00;
   d.swingLevel    = 100.27;
   d.slPrice       = 100.00;
   d.barIndex      = 0;
   d.barTime       = 0;
   d.triggerPrice  = 100.10;
   d.valid         = true;

   string detail = "";
   if (!LotCase("TestSlTooClose 10 points < 20", d, 100.10, sp, ap,
                0.01, 0.05, RR_SL_TOO_CLOSE, 0.0, detail))
   {
      Fail(detail);
      EndTest();
      return;
   }

   // Conversion control: 27 points >= 20 must be accepted at 3.70 lots.
   d.triggerPrice = 100.27;
   if (!LotCase("TestSlTooClose 27 points >= 20 (division control)", d, 100.27, sp, ap,
                0.01, 0.05, RR_OK, 3.70, detail))
   {
      Fail(detail);
      EndTest();
      return;
   }

   EndTest();
}

// ---------------------------------------------------------------------------
// TestBeyondDeviation — |fill - trigger| > maxDevPct * slDist -> refusal.
//
// stopsLevel 5 (points). Refusal: SL 100.00, trigger 100.00, fill 102.50 ->
// slDist 2.50 (250 points, valid size 0.40 lots), allowed deviation
// 0.05*2.50 = 0.125, actual 2.50 > 0.125 -> RR_BEYOND_DEVIATION. The SL and
// size are otherwise valid, so this is the only refusal.
// Control: same SL/size geometry, fill == trigger -> deviation 0 -> RR_OK,
// lot 100/(0.10*100) = 10.00.
// ---------------------------------------------------------------------------
void TestBeyondDeviation()
{
   BeginTest("TestBeyondDeviation");

   SymProps sp;
   sp.symbol       = "RISK_TEST";
   sp.point        = 0.01;
   sp.tickSize     = 0.01;
   sp.tickValue    = 1.0;      // -> valuePerPrice 100.0
   sp.contractSize = 1.0;
   sp.lotMin       = 0.01;
   sp.lotMax       = 100.0;
   sp.lotStep      = 0.01;
   sp.stopsLevel   = 5;
   sp.freezeLevel  = 0;
   sp.digits       = 2;

   AcctProps ap;
   ap.balance      = 10000.0;
   ap.equity       = 10000.0;
   ap.marginFree   = 1000000.0;
   ap.marginPerLot = 0.0;

   Decision d;
   d.dir           = DIR_BUY;
   d.pullbackLow   = 100.00;
   d.swingLevel    = 102.50;
   d.slPrice       = 100.00;
   d.barIndex      = 0;
   d.barTime       = 0;
   d.triggerPrice  = 100.00;
   d.valid         = true;

   string detail = "";
   if (!LotCase("TestBeyondDeviation 2.50 vs allowed 0.125", d, 102.50, sp, ap,
                0.01, 0.05, RR_BEYOND_DEVIATION, 0.0, detail))
   {
      Fail(detail);
      EndTest();
      return;
   }

   // Control: fill == trigger -> RR_OK, 10.00 lots.
   d.triggerPrice = 100.10;
   if (!LotCase("TestBeyondDeviation fill==trigger control", d, 100.10, sp, ap,
                0.01, 0.05, RR_OK, 10.00, detail))
   {
      Fail(detail);
      EndTest();
      return;
   }

   EndTest();
}

// ---------------------------------------------------------------------------
// TestAtOrBeyondSl — an order whose price is at or behind the SL is not sent.
//
// BUY: refuse when fill <= slPrice (at SL 100.00 or below 99.50).
// SELL: refuse when fill >= slPrice (at SL 100.00 or above 100.50), because a
//       short's protective stop is above its entry.
// This check must precede the lot math: at fill == slPrice, slDist == 0 would
// divide by zero there, so the refusal reason is pinned.
// Controls: BUY 100.10 > SL 100.00 and SELL 99.90 < SL 100.00 are valid,
// 10.00 lots each (slDist 0.10 = 10 points >= stopsLevel 5; 100/(0.10*100)=10).
// ---------------------------------------------------------------------------
void TestAtOrBeyondSl()
{
   BeginTest("TestAtOrBeyondSl");

   SymProps sp;
   sp.symbol       = "RISK_TEST";
   sp.point        = 0.01;
   sp.tickSize     = 0.01;
   sp.tickValue    = 1.0;      // -> valuePerPrice 100.0
   sp.contractSize = 1.0;
   sp.lotMin       = 0.01;
   sp.lotMax       = 100.0;
   sp.lotStep      = 0.01;
   sp.stopsLevel   = 5;
   sp.freezeLevel  = 0;
   sp.digits       = 2;

   AcctProps ap;
   ap.balance      = 10000.0;
   ap.equity       = 10000.0;
   ap.marginFree   = 1000000.0;
   ap.marginPerLot = 0.0;

   Decision d;
   d.dir           = DIR_BUY;
   d.pullbackLow   = 100.00;
   d.swingLevel    = 100.00;
   d.slPrice       = 100.00;
   d.barIndex      = 0;
   d.barTime       = 0;
   d.triggerPrice  = 100.00;
   d.valid         = true;

   string detail = "";

   if (!LotCase("TestAtOrBeyondSl BUY at SL", d, 100.00, sp, ap,
                0.01, 0.05, RR_AT_OR_BEYOND_SL, 0.0, detail))
   {
      Fail(detail);
      EndTest();
      return;
   }
   if (!LotCase("TestAtOrBeyondSl BUY below SL", d, 99.50, sp, ap,
                0.01, 0.05, RR_AT_OR_BEYOND_SL, 0.0, detail))
   {
      Fail(detail);
      EndTest();
      return;
   }

   d.dir = DIR_SELL;
   if (!LotCase("TestAtOrBeyondSl SELL at SL", d, 100.00, sp, ap,
                0.01, 0.05, RR_AT_OR_BEYOND_SL, 0.0, detail))
   {
      Fail(detail);
      EndTest();
      return;
   }
   if (!LotCase("TestAtOrBeyondSl SELL above SL", d, 100.50, sp, ap,
                0.01, 0.05, RR_AT_OR_BEYOND_SL, 0.0, detail))
   {
      Fail(detail);
      EndTest();
      return;
   }

   // Positive controls.
   d.dir = DIR_BUY;
   d.triggerPrice = 100.10;
   if (!LotCase("TestAtOrBeyondSl BUY control", d, 100.10, sp, ap,
                0.01, 0.05, RR_OK, 10.00, detail))
   {
      Fail(detail);
      EndTest();
      return;
   }

   d.dir = DIR_SELL;
   d.triggerPrice = 99.90;
   if (!LotCase("TestAtOrBeyondSl SELL control", d, 99.90, sp, ap,
                0.01, 0.05, RR_OK, 10.00, detail))
   {
      Fail(detail);
      EndTest();
      return;
   }

   EndTest();
}

// ---------------------------------------------------------------------------
// Task 6 — execution management, one-position rule, 3R plan, daily caps
// (Core/PositionManager.mqh — PURE helpers only).
//
// The broker-touching layer (PositionManagerBroker.mqh: SendEntry/HasOwnPosition/
// Manage building MqlTradeRequest objects and applying partial closes/SL moves)
// is deliberately NOT included here: it is verified in-tester / by a demo order,
// which is the plan's accepted risk boundary. These tests drive the injected
// sources: a scripted TradeRecord history for the daily caps and a scripted
// PositionInfo array for the one-position rule; the 3R tests drive a scripted
// price path through ManagedPosition/ManagePlan (ApplyManagePlan advances the
// snapshot, so a whole path can be scripted with no broker).
//
// Definitions under test (documented in PositionManager.mqh):
//  * TradesToday = distinct positions CLOSED in [dayStart, now]; partial closes
//    of one position count once; open/out-of-day/future deals don't count.
//  * DailyLossLimitHit = (dayStartEquity - currentEquity) >= dayStartEquity*
//    maxDailyLossPct, with currentEquity = balance + floating P/L (so open
//    losing trades count); dayStartEquity <= 0 fails CLOSED.
//  * CanEnterToday = tradesToday < maxTradesPerDay AND !dailyLossHit (at the cap,
//    new entries stop).
//  * HasOwnPosition = any position with this magic on this symbol (direction
//    irrelevant). Netting-account caveat: a foreign opposite position can merge
//    on netting; this EA must be the only trader of the symbol.
//  * 3R: half at 2R (once), remainder BE at 1R, then trail by step from the best
//    favorable extreme; the SL never moves against the position.
// ---------------------------------------------------------------------------

// ---------------------------------------------------------------------------
// TestDailyCounter
// ---------------------------------------------------------------------------
void TestDailyCounter()
{
   BeginTest("TestDailyCounter");

   const datetime dayStart = D'2026.03.05 00:00';
   const datetime now      = D'2026.03.05 15:30';

   TradeRecord trades[];
   ArrayResize(trades, 8);
   trades[0].positionId = 100; trades[0].time = dayStart;        trades[0].profit = 3.0;   // exactly dayStart: counts (inclusive)
   trades[1].positionId = 101; trades[1].time = dayStart + 3600;  trades[1].profit = 10.0;
   trades[2].positionId = 102; trades[2].time = dayStart + 7200;  trades[2].profit = -5.0;
   trades[3].positionId = 103; trades[3].time = dayStart + 10800; trades[3].profit = 7.0;
   // One position closed in two pieces: partial closes must not double-count.
   trades[4].positionId = 105; trades[4].time = dayStart + 14400; trades[4].profit = 1.0;
   trades[5].positionId = 105; trades[5].time = dayStart + 18000; trades[5].profit = 2.0;
   // Yesterday: out of day.
   trades[6].positionId = 104; trades[6].time = dayStart - 3600;  trades[6].profit = 100.0;
   // Future relative to now: not a closed trade yet at the evaluation time.
   trades[7].positionId = 106; trades[7].time = now + 3600;       trades[7].profit = 50.0;

   int today = TradesTodayFromSource(dayStart, now, trades);
   if (today != 5)
   {
      Fail("TradesTodayFromSource expected 5 distinct positions closed today (100,101,102,103,105; 105 counted once for its two partial closes; yesterday 104 and future 106 excluded), got "
           + IntegerToString(today));
      EndTest();
      return;
   }

   // At the cap new entries stop; one below the cap they pass.
   if (CanEnterTodayFromSource(today, false, 5))
   {
      Fail("CanEnterTodayFromSource must block at tradesToday == maxTradesPerDay (5/5)");
      EndTest();
      return;
   }
   if (!CanEnterTodayFromSource(today - 1, false, 5))
   {
      Fail("CanEnterTodayFromSource must allow at 4/5");
      EndTest();
      return;
   }
   if (CanEnterTodayFromSource(0, true, 100))
   {
      Fail("CanEnterTodayFromSource must block when the daily loss limit is hit");
      EndTest();
      return;
   }

   // Fail-closed sentinel: the broker returns INT_MAX from TradesToday() when
   // HistorySelect fails, and the pure gate must block on it (a failed read must
   // not look like 0 trades). The broker-side HistorySelect I/O itself is not
   // unit-testable here; this pins the contract the sentinel feeds.
   if (CanEnterTodayFromSource(INT_MAX, false, 5))
   {
      Fail("CanEnterTodayFromSource must block on the fail-closed sentinel INT_MAX");
      EndTest();
      return;
   }

   // Daily loss: day-start equity 10000, 2% cap = 200.
   if (!DailyLossLimitHitFromSource(10000.0, 9800.0, 0.02))
   {
      Fail("daily loss 200.0 == 2% of 10000 must be a hit (equality boundary)");
      EndTest();
      return;
   }
   if (DailyLossLimitHitFromSource(10000.0, 9801.0, 0.02))
   {
      Fail("daily loss 199.0 < 200 must NOT be a hit");
      EndTest();
      return;
   }
   if (DailyLossLimitHitFromSource(10000.0, 10200.0, 0.02))
   {
      Fail("profit above day-start equity must NOT be a hit");
      EndTest();
      return;
   }
   if (!DailyLossLimitHitFromSource(0.0, 9000.0, 0.02))
   {
      Fail("missing day-start equity must fail CLOSED (return true)");
      EndTest();
      return;
   }

   EndTest();
}

// ---------------------------------------------------------------------------
// TestOnePosition
//
// HasOwnPositionFromSource is true when a snapshot has this magic on this symbol,
// false for a different magic and for the same magic on another symbol; an empty
// source is false. Direction is irrelevant.
//
// Netting-account caveat (documented, design 5.6): on a netting account an
// opposite-direction position from another EA can merge into ours, so the magic
// check cannot see it. This EA must be the only one trading the symbol; on a
// hedging account the rule is exact.
// ---------------------------------------------------------------------------
void TestOnePosition()
{
   BeginTest("TestOnePosition");

   PositionInfo own[1];
   own[0].ticket = 1; own[0].magic = 777; own[0].symbol = "XAUUSD.m"; own[0].isLong = true;
   if (!HasOwnPositionFromSource(own, 777, "XAUUSD.m"))
   {
      Fail("HasOwnPositionFromSource must find a position with this magic on this symbol");
      EndTest();
      return;
   }

   // A different magic on the same symbol must not count (query this EA's magic).
   PositionInfo foreignMagic[1];
   foreignMagic[0].ticket = 2; foreignMagic[0].magic = 888; foreignMagic[0].symbol = "XAUUSD.m"; foreignMagic[0].isLong = false;
   if (HasOwnPositionFromSource(foreignMagic, 777, "XAUUSD.m"))
   {
      Fail("HasOwnPositionFromSource must NOT match a different magic (888) when querying 777");
      EndTest();
      return;
   }

   // This EA's magic on another symbol must not count (query this EA's magic).
   PositionInfo otherSymbol[1];
   otherSymbol[0].ticket = 3; otherSymbol[0].magic = 777; otherSymbol[0].symbol = "EURUSD"; otherSymbol[0].isLong = true;
   if (HasOwnPositionFromSource(otherSymbol, 777, "XAUUSD.m"))
   {
      Fail("HasOwnPositionFromSource must NOT match this EA's magic on another symbol");
      EndTest();
      return;
   }
   if (!HasOwnPositionFromSource(otherSymbol, 777, "EURUSD"))
   {
      Fail("HasOwnPositionFromSource must match this EA's magic on its own symbol (EURUSD)");
      EndTest();
      return;
   }

   // Direction is irrelevant: a short own position still blocks.
   PositionInfo ownShort[1];
   ownShort[0].ticket = 4; ownShort[0].magic = 777; ownShort[0].symbol = "XAUUSD.m"; ownShort[0].isLong = false;
   if (!HasOwnPositionFromSource(ownShort, 777, "XAUUSD.m"))
   {
      Fail("HasOwnPositionFromSource must return true for a short own position");
      EndTest();
      return;
   }

   PositionInfo none[];
   if (HasOwnPositionFromSource(none, 777, "XAUUSD.m"))
   {
      Fail("HasOwnPositionFromSource must return false for an empty source");
      EndTest();
      return;
   }

   Print("    NOTE netting-account caveat: a foreign opposite position on the same symbol can merge on netting; this EA must be the only trader of the symbol (hedging accounts are exact).");

   EndTest();
}

// ---------------------------------------------------------------------------
// 3R planner test fixtures (pure; no broker).
// ---------------------------------------------------------------------------
void InitManageSettings(ManageSettings &st)
{
   st.partialR        = 2.0;
   st.beR             = 1.0;
   st.trailStartR     = 1.0;    // trail is strict: r > trailStartR
   st.trailStepPrice  = 0.5;
   st.partialFraction = 0.5;
   st.lotStep         = 0.01;
   st.lotMin          = 0.01;
}

void InitManagedLong(ManagedPosition &p, double entry, double initSL, double vol,
                     double high, double low, bool partialTaken)
{
   p.ticket          = 1;
   p.isLong          = true;
   p.volume          = vol;
   p.entry           = entry;
   p.initialSL       = initSL;
   p.currentSL       = initSL;
   p.highSinceEntry  = high;
   p.lowSinceEntry   = low;
   p.partialTaken    = partialTaken;
}

void InitManagedShort(ManagedPosition &p, double entry, double initSL, double vol,
                      double high, double low, bool partialTaken)
{
   p.ticket          = 2;
   p.isLong          = false;
   p.volume          = vol;
   p.entry           = entry;
   p.initialSL       = initSL;
   p.currentSL       = initSL;
   p.highSinceEntry  = high;
   p.lowSinceEntry   = low;
   p.partialTaken    = partialTaken;
}

// ---------------------------------------------------------------------------
// TestSlNeverAgainst
//
// Scripted price paths for BUY and SELL. For every tick: while R < 1R the plan
// must produce NO SL move at all (an against-first path must not tighten early),
// and whenever it does move the SL it must strictly improve (BUY strictly higher,
// SELL strictly lower) and stay on the valid side of the market. A deep retrace
// after the trail must not lower/raise the stop back toward the current price:
// the trail is measured from the favorable extreme, not the current price.
// ---------------------------------------------------------------------------
void TestSlNeverAgainst()
{
   BeginTest("TestSlNeverAgainst");
   ManageSettings st;
   InitManageSettings(st);

   // ---------------- BUY: against first, then 1R, 2R, then a retrace ----------------
   ManagedPosition pos;
   InitManagedLong(pos, 100.0, 95.0, 1.0, 100.0, 100.0, false);
   double high  = 100.0;
   double path[] = {97.0, 96.5, 98.0, 99.0, 100.5, 101.0, 103.0, 105.0, 106.0, 108.0, 110.0, 109.0, 107.0, 104.0};
   bool   beReached = false;

   for (int i = 0; i < ArraySize(path); i++)
   {
      double px = path[i];
      if (px > high) high = px;
      pos.highSinceEntry = high;
      if (px < pos.lowSinceEntry) pos.lowSinceEntry = px;

      double r = (px - pos.entry) / (pos.entry - pos.initialSL);
      if (r >= st.beR) beReached = true;

      ManagePlan plan = DecideManagementPlan(pos, px, st);

      if (!beReached && plan.hasSL)
      {
         Fail("BUY premature SL move before 1R at price " + DoubleToString(px, 2)
              + " (r=" + DoubleToString(r, 4) + "): " + plan.reason);
         EndTest();
         return;
      }
      if (plan.hasSL && !(plan.newSL > pos.currentSL))
      {
         Fail("BUY SL did not strictly improve at price " + DoubleToString(px, 2) + ": "
              + DoubleToString(plan.newSL, 5) + " <= currentSL " + DoubleToString(pos.currentSL, 5));
         EndTest();
         return;
      }
      if (plan.hasSL && !(plan.newSL < px))
      {
         Fail("BUY proposed an invalid SL at/above the current price " + DoubleToString(px, 2)
              + ": " + DoubleToString(plan.newSL, 5));
         EndTest();
         return;
      }

      pos = ApplyManagePlan(pos, plan);
   }

   if (MathAbs(pos.currentSL - 109.5) > 1e-9)
   {
      Fail("BUY final SL should be high(110.0) - step(0.5) = 109.5, got "
           + DoubleToString(pos.currentSL, 5));
      EndTest();
      return;
   }

   // ---------------- SELL mirror ----------------
   ManagedPosition spos;
   InitManagedShort(spos, 100.0, 105.0, 1.0, 100.0, 100.0, false);
   double low   = 100.0;
   double spath[] = {102.0, 103.0, 101.5, 100.5, 99.0, 98.0, 97.0, 95.0, 94.0, 92.0, 90.0, 91.0, 93.0, 96.0};
   bool   sBeReached = false;

   for (int i = 0; i < ArraySize(spath); i++)
   {
      double px = spath[i];
      if (px < low) low = px;
      spos.lowSinceEntry = low;
      if (px > spos.highSinceEntry) spos.highSinceEntry = px;

      double r = (spos.initialSL - px) / (spos.initialSL - spos.entry);
      if (r >= st.beR) sBeReached = true;

      ManagePlan plan = DecideManagementPlan(spos, px, st);

      if (!sBeReached && plan.hasSL)
      {
         Fail("SELL premature SL move before 1R at price " + DoubleToString(px, 2)
              + " (r=" + DoubleToString(r, 4) + "): " + plan.reason);
         EndTest();
         return;
      }
      if (plan.hasSL && !(plan.newSL < spos.currentSL))
      {
         Fail("SELL SL did not strictly improve at price " + DoubleToString(px, 2) + ": "
              + DoubleToString(plan.newSL, 5) + " >= currentSL " + DoubleToString(spos.currentSL, 5));
         EndTest();
         return;
      }
      if (plan.hasSL && !(plan.newSL > px))
      {
         Fail("SELL proposed an invalid SL at/below the current price " + DoubleToString(px, 2)
              + ": " + DoubleToString(plan.newSL, 5));
         EndTest();
         return;
      }

      spos = ApplyManagePlan(spos, plan);
   }

   if (MathAbs(spos.currentSL - 90.5) > 1e-9)
   {
      Fail("SELL final SL should be low(90.0) + step(0.5) = 90.5, got "
           + DoubleToString(spos.currentSL, 5));
      EndTest();
      return;
   }

   EndTest();
}

// ---------------------------------------------------------------------------
// Test3RPlan
//
// The 3R plan as four observable stages, BUY with the exact mirror:
//   1) 0.4R (102): no action.
//   2) exactly 1R (105): SL_ONLY to BE 100.0 (trail is strict at r > 1R, so the
//      1R tick is BE only, not trail).
//   3) 2R (110): SL_AND_PARTIAL, closeVolume 0.5 of 1.0, newSL = high - 0.5 = 109.5.
//   4) 110.5: no second partial (partialTaken), trail extends to 110.0.
//   5) retrace to 108: NO SL move (the naive current-price trail would lower 109.5
//      to 107.5); the SL stays at the high-water trail.
// SELL mirror: 1R (95) BE to 100, 2R (90) partial 0.5 + trail 90.5, then a
// retrace to 93 must not raise the SL.
// ---------------------------------------------------------------------------
void Test3RPlan()
{
   BeginTest("Test3RPlan");
   ManageSettings st;
   InitManageSettings(st);

   // ---------------- BUY ----------------
   ManagedPosition pos;
   InitManagedLong(pos, 100.0, 95.0, 1.0, 100.0, 100.0, false);

   ManagePlan p1 = DecideManagementPlan(pos, 102.0, st);   // 0.4R
   if (p1.action != MGMT_NONE || p1.hasSL || p1.hasPartial)
   {
      Fail("3R BUY 0.4R must be NONE, got action=" + IntegerToString((int)p1.action)
           + " newSL=" + DoubleToString(p1.newSL, 5) + " partial=" + DoubleToString(p1.closeVolume, 5)
           + " reason=" + p1.reason);
      EndTest();
      return;
   }

   pos.highSinceEntry = 105.0;
   pos.lowSinceEntry  = 97.0;
   ManagePlan p2 = DecideManagementPlan(pos, 105.0, st);    // exactly 1R
   if (p2.action != MGMT_SL_ONLY || MathAbs(p2.newSL - 100.0) > 1e-9 || p2.hasPartial)
   {
      Fail("3R BUY exactly 1R must be SL_ONLY to BE 100.0 (no trail yet), got action="
           + IntegerToString((int)p2.action) + " newSL=" + DoubleToString(p2.newSL, 5)
           + " partial=" + DoubleToString(p2.closeVolume, 5) + " reason=" + p2.reason);
      EndTest();
      return;
   }
   pos = ApplyManagePlan(pos, p2);
   if (MathAbs(pos.currentSL - 100.0) > 1e-9)
   {
      Fail("3R BUY apply: SL expected 100.0, got " + DoubleToString(pos.currentSL, 5));
      EndTest();
      return;
   }

   pos.highSinceEntry = 110.0;
   ManagePlan p3 = DecideManagementPlan(pos, 110.0, st);    // exactly 2R
   if (p3.action != MGMT_SL_AND_PARTIAL)
   {
      Fail("3R BUY exactly 2R must be SL_AND_PARTIAL, got action="
           + IntegerToString((int)p3.action) + " reason=" + p3.reason);
      EndTest();
      return;
   }
   if (MathAbs(p3.closeVolume - 0.5) > 1e-9)
   {
      Fail("3R BUY partial volume expected 0.5, got " + DoubleToString(p3.closeVolume, 5));
      EndTest();
      return;
   }
   if (MathAbs(p3.newSL - 109.5) > 1e-9)
   {
      Fail("3R BUY trail SL expected 109.5 (high 110 - step 0.5), got " + DoubleToString(p3.newSL, 5));
      EndTest();
      return;
   }
   pos = ApplyManagePlan(pos, p3);
   if (MathAbs(pos.volume - 0.5) > 1e-9 || !pos.partialTaken)
   {
      Fail("3R BUY apply: expected volume 0.5 and partialTaken=true, got volume="
           + DoubleToString(pos.volume, 5) + " partialTaken=" + (pos.partialTaken ? "true" : "false"));
      EndTest();
      return;
   }

   pos.highSinceEntry = 110.5;
   ManagePlan p4 = DecideManagementPlan(pos, 110.5, st);    // above 2R, after the partial
   if (p4.hasPartial)
   {
      Fail("3R BUY must not partial twice (partialTaken), closeVolume=" + DoubleToString(p4.closeVolume, 5));
      EndTest();
      return;
   }
   if (MathAbs(p4.newSL - 110.0) > 1e-9)
   {
      Fail("3R BUY trail after 110.5 expected 110.0, got " + DoubleToString(p4.newSL, 5));
      EndTest();
      return;
   }
   pos = ApplyManagePlan(pos, p4);

   // Retrace: the SL must stay at the high-water trail (110.0), not drop to 107.5.
   ManagePlan p5 = DecideManagementPlan(pos, 108.0, st);
   if (p5.hasSL || p5.hasPartial)
   {
      Fail("3R BUY retrace to 108 must not move the SL/partial (high-water trail 110.0), got action="
           + IntegerToString((int)p5.action) + " newSL=" + DoubleToString(p5.newSL, 5)
           + " reason=" + p5.reason);
      EndTest();
      return;
   }
   if (MathAbs(pos.currentSL - 110.0) > 1e-9)
   {
      Fail("3R BUY SL changed on a retrace: expected 110.0, got " + DoubleToString(pos.currentSL, 5));
      EndTest();
      return;
   }

   // ---------------- SELL mirror ----------------
   ManagedPosition spos;
   InitManagedShort(spos, 100.0, 105.0, 1.0, 100.0, 100.0, false);

   ManagePlan q1 = DecideManagementPlan(spos, 103.0, st);   // against: -0.4R
   if (q1.action != MGMT_NONE || q1.hasSL || q1.hasPartial)
   {
      Fail("3R SELL against price must be NONE, got action=" + IntegerToString((int)q1.action)
           + " reason=" + q1.reason);
      EndTest();
      return;
   }

   spos.lowSinceEntry  = 95.0;
   spos.highSinceEntry = 103.0;
   ManagePlan q2 = DecideManagementPlan(spos, 95.0, st);    // exactly 1R
   if (q2.action != MGMT_SL_ONLY || MathAbs(q2.newSL - 100.0) > 1e-9 || q2.hasPartial)
   {
      Fail("3R SELL exactly 1R must be SL_ONLY to BE 100.0, got action="
           + IntegerToString((int)q2.action) + " newSL=" + DoubleToString(q2.newSL, 5)
           + " reason=" + q2.reason);
      EndTest();
      return;
   }
   spos = ApplyManagePlan(spos, q2);

   spos.lowSinceEntry = 90.0;
   ManagePlan q3 = DecideManagementPlan(spos, 90.0, st);    // exactly 2R
   if (q3.action != MGMT_SL_AND_PARTIAL)
   {
      Fail("3R SELL exactly 2R must be SL_AND_PARTIAL, got action="
           + IntegerToString((int)q3.action) + " reason=" + q3.reason);
      EndTest();
      return;
   }
   if (MathAbs(q3.closeVolume - 0.5) > 1e-9)
   {
      Fail("3R SELL partial volume expected 0.5, got " + DoubleToString(q3.closeVolume, 5));
      EndTest();
      return;
   }
   if (MathAbs(q3.newSL - 90.5) > 1e-9)
   {
      Fail("3R SELL trail SL expected 90.5 (low 90 + step 0.5), got " + DoubleToString(q3.newSL, 5));
      EndTest();
      return;
   }
   spos = ApplyManagePlan(spos, q3);

   // Retrace up: must not raise the 90.5 stop.
   ManagePlan q4 = DecideManagementPlan(spos, 93.0, st);
   if (q4.hasSL || q4.hasPartial)
   {
      Fail("3R SELL retrace to 93 must not move the SL/partial (high-water trail 90.5), got action="
           + IntegerToString((int)q4.action) + " newSL=" + DoubleToString(q4.newSL, 5)
           + " reason=" + q4.reason);
      EndTest();
      return;
   }
   if (MathAbs(spos.currentSL - 90.5) > 1e-9)
   {
      Fail("3R SELL SL changed on a retrace: expected 90.5, got " + DoubleToString(spos.currentSL, 5));
      EndTest();
      return;
   }

   EndTest();
}

// ---------------------------------------------------------------------------
// Task 7 — Diagnostics / gate-log completeness.
//
// Drives the thin Strategy (bias gate -> M15 POI selection -> the REAL
// M5ExecutionEngine::Evaluate with a persistent Setup) over injected H4/H1/M15/M5
// arrays and logs every per-bar GateRecord through the real Diagnostics CSV/log
// path. No broker is involved: the entry risk path uses the pure CalcLot with
// injected SymProps/AcctProps and a stubbed send (the broker-touching SendEntry
// stays out of unit scope, per the plan's accepted risk boundary).
//
// Assertions:
//   (a) every evaluated bar has >=1 gate record stamped with that bar's time, and
//       every no-entry bar has a non-empty short-circuit reason (an explicit
//       Lifecycle/NoEntry record is synthesized when the engine emits none);
//   (b) the CSV gets a header, rows == LogGate calls, and the distinct bar times
//       == the number of bars evaluated;
//   (c) the pure CalcLot path with injected snapshots logs RR_OK at the trigger and
//       RR_BEYOND_DEVIATION when the fill is beyond the deviation (no broker).
// ---------------------------------------------------------------------------

int g_diagTestSeq = 0;

string TestCsvName(const string tag)
{
   g_diagTestSeq++;
   return "MTFICT_gate_test_" + IntegerToString(GetTickCount()) + "_"
        + IntegerToString(g_diagTestSeq) + "_" + tag + ".csv";
}

void LogDiagRow(const string stage, const string gate, double value, double threshold,
                bool passed, const string detail, const string timeframe, datetime time)
{
   GateRecord r;
   r.stage     = stage;
   r.gate      = gate;
   r.value     = value;
   r.threshold = threshold;
   r.passed    = passed;
   r.detail    = detail;
   r.timeframe = timeframe;
   r.time      = time;
   LogGate(r);
}

// Counts non-empty lines (the header + one row per appended gate record). The
// trailing CRLF may produce an empty final element depending on the build, so
// blank lines are skipped; the header is the first non-empty line.
// Exact CSV structure probe. Returns the total line count (including blank
// lines), the first non-empty line, the blank-line count, and the line indices
// of those blanks (via the caller's array). Used to prove the file is exactly
// header + one row per LogGate call with no blank lines: a doubled CRLF yields
// blanks between records (rejected); a single trailing empty element is
// tolerated as the CRLF terminator artifact.
int CountCsvExact(const string path, string &firstLine, int &totalLines,
                  int &blankLines, int &blankIdx[], const int maxBlank)
{
   firstLine  = "";
   totalLines = 0;
   blankLines = 0;

   int h = FileOpen(path, FILE_READ | FILE_TXT);
   if (h == INVALID_HANDLE)
      return -1;

   while (!FileIsEnding(h))
   {
      string line = FileReadString(h);
      const int ln = StringLen(line);
      // Tolerate a trailing CR so a CRLF artifact is not counted as content
      // (and a blank CRLF line is counted as blank).
      if (ln > 0 && StringSubstr(line, ln - 1, 1) == "\r")
         line = StringSubstr(line, 0, ln - 1);

      totalLines++;
      if (StringLen(line) == 0)
      {
         if (blankLines < maxBlank)
            blankIdx[blankLines] = totalLines;
         blankLines++;
      }
      else if (StringLen(firstLine) == 0)
      {
         firstLine = line;
      }
   }
   FileClose(h);
   return totalLines;
}

// Assert the exact structure: first line == DiagnosticsHeader(), non-empty
// lines == 1 header + expectedRows, and any blank line is the final one (CRLF
// terminator artifact only). Returns false with `detail` on failure.
bool AssertCsvStructure(const string path, const int expectedRows, string &detail)
{
   string   first     = "";
   int      total     = 0;
   int      blanks    = 0;
   int      blankIdx[512];
   const int maxBlank = 512;

   CountCsvExact(path, first, total, blanks, blankIdx, maxBlank);
   if (total < 0)
   {
      detail = "cannot read CSV " + path;
      return false;
   }

   const int nonEmpty = total - blanks;
   if (first != DiagnosticsHeader())
   {
      detail = "first line is not the CSV header (got: " + first + ")";
      return false;
   }
   if (nonEmpty != 1 + expectedRows)
   {
      detail = "expected " + IntegerToString(1 + expectedRows)
             + " non-empty lines (header + " + IntegerToString(expectedRows)
             + " rows), got " + IntegerToString(nonEmpty)
             + " (total " + IntegerToString(total) + ", blanks " + IntegerToString(blanks) + ")";
      return false;
   }
   for (int i = 0; i < blanks; i++)
   {
      if (blankIdx[i] != total)
      {
         detail = "blank CSV line at index " + IntegerToString(blankIdx[i])
                + " (total " + IntegerToString(total) + ") — doubled CRLF or missing terminator";
         return false;
      }
   }

   detail = "";
   return true;
}

bool TimeIn(const datetime &arr[], int n, datetime t)
{
   for (int i = 0; i < n; i++)
      if (arr[i] == t)
         return true;
   return false;
}

// 12-bar H4/H1 series with a bullish HL+HH bias at pivotBars=2:
//   swing lows 95@2, 97@6; swing highs 110@4, 115@8  -> latest low 97 > 95 (HL),
//   latest high 115 > 110 (HH) => BUY.
void BuildBullBiasBars(Bar &out[])
{
   ArrayResize(out, 12);
   SetBar(out[0],  100, 100, 100, 100);
   SetBar(out[1],  100, 100, 100, 100);
   SetBar(out[2],   97,  99,  95,  97);   // low 95
   SetBar(out[3],  100, 100, 100, 100);
   SetBar(out[4],  105, 110, 101, 105);   // high 110
   SetBar(out[5],  100, 100, 100, 100);
   SetBar(out[6],   98,  99,  97,  98);   // low 97
   SetBar(out[7],  100, 100, 100, 100);
   SetBar(out[8],  110, 115, 101, 110);   // high 115
   SetBar(out[9],  100, 100, 100, 100);
   SetBar(out[10], 100, 100, 100, 100);
   SetBar(out[11],100, 100, 100, 100);
   StampBars(out, 12, D'2026.01.01 00:00', 3600);
}

// Mirror image: lower highs 120@2, 115@6; lower lows 105@4, 100@8 -> SELL.
// NOTE: bar4's high must be STRICTLY below bar6's high (114 < 115), otherwise
// FindSwings' strict ">" drops bar6 as a swing high and the fixture yields only
// one high -> ComputeBias returns invalid instead of a bearish bias, so the
// H4/H1 conflict this fixture is meant to produce never happens.
void BuildBearBiasBars(Bar &out[])
{
   ArrayResize(out, 12);
   SetBar(out[0],  100, 100, 100, 100);
   SetBar(out[1],  110, 112, 108, 110);
   SetBar(out[2],  110, 120, 112, 118);   // high 120
   SetBar(out[3],  115, 116, 113, 114);
   SetBar(out[4],  112, 114, 105, 106);   // low 105 (high 114 < bar6's 115)
   SetBar(out[5],  110, 112, 108, 110);
   SetBar(out[6],  110, 115, 112, 114);   // high 115
   SetBar(out[7],  113, 114, 112, 113);
   SetBar(out[8],  104, 105, 100, 101);   // low 100
   SetBar(out[9],  105, 107, 103, 105);
   SetBar(out[10],105, 107, 103, 105);
   SetBar(out[11],105, 107, 103, 105);
   StampBars(out, 12, D'2026.01.01 00:00', 3600);
}

// Three M15 bars with exactly one bullish FVG, zone [100,101], bornBar 2.
// Bar 0 is bullish (c>o) so DetectPOIs emits the FVG but no OB for it.
void BuildTestM15(Bar &out[])
{
   ArrayResize(out, 3);
   SetBar(out[0], 99.0, 100.0, 98.0, 99.5);
   SetBar(out[1], 100.0, 102.0, 99.0, 101.0);
   SetBar(out[2], 101.0, 103.0, 101.0, 102.0);   // 101 > bar0.high 100 -> [100,101]
   StampBars(out, 3, D'2026.01.05 00:00', 900);
}

bool SelectTestPoi(const Bar &m15[], POI &out)
{
   POI pois[];
   DetectPOIs(m15, pois);
   for (int i = ArraySize(pois) - 1; i >= 0; i--)
      if (!pois[i].mitigated)
      {
         out = pois[i];
         return true;
      }
   return false;
}

void TestGateLogCompleteness()
{
   BeginTest("TestGateLogCompleteness");

   Config cfg = TestCfg(100);           // sweepWindow 100, buffer 0.25, atrPeriod 5
   StrategyEngine eng;
   StrategyInit(eng, cfg);

   Bar full[];    BuildFullChain(full);      // 18 bars; entry at bar 17
   Bar h4bull[];  BuildBullBiasBars(h4bull);
   Bar h1bull[];  BuildBullBiasBars(h1bull);
   Bar h1bear[];  BuildBearBiasBars(h1bear);
   Bar m15[];     BuildTestM15(m15);

   POI poi;
   if (!SelectTestPoi(m15, poi))
   {
      Fail("fixture: no M15 POI to trade");
      EndTest();
      return;
   }

   if (ArraySize(full) != 18)
   {
      Fail("fixture: expected the 18-bar full chain, got " + IntegerToString(ArraySize(full)));
      EndTest();
      return;
   }

   // -------------------------------------------------------------------------
   // Sub-case A: bullish bias, full chain, exactly one entry at bar 17.
   // -------------------------------------------------------------------------
   string fileA = TestCsvName("A");
   FileDelete(fileA);   // guarantee a fresh file (no leftover headerless/rows)
   if (!DiagnosticsInit(fileA))
   {
      Fail("cannot initialize diagnostics CSV " + fileA);
      EndTest();
      return;
   }

   int expectedA = 0;
   int distinctTimes = 0;
   int entryGatesA = 0;
   datetime seenTimes[64];
   int entryBar = -1;
   Decision last;
   last.dir           = DIR_NONE;
   last.valid         = false;
   last.pullbackLow   = 0.0;
   last.swingLevel    = 0.0;
   last.slPrice       = 0.0;
   last.barIndex      = -1;
   last.barTime       = 0;
   last.triggerPrice  = 0.0;

   GateLog   barLog;
   StrategyResult sr;

   for (int k = 0; k < ArraySize(full); k++)
   {
      Bar prefix[];
      ArrayResize(prefix, k + 1);
      for (int j = 0; j <= k; j++)
         prefix[j] = full[j];

      ArrayResize(barLog.recs, 0);
      StrategyStep(eng, prefix, m15, h4bull, h1bull, poi, cfg, 2, barLog, sr);

      if (ArraySize(barLog.recs) == 0)
      {
         Fail("bar " + IntegerToString(k) + ": no gate records produced");
         EndTest();
         return;
      }

      // Every record for this evaluation carries this bar's time (so the CSV's
      // distinct times equal the bars evaluated).
      for (int i = 0; i < ArraySize(barLog.recs); i++)
      {
         if (barLog.recs[i].time != full[k].t)
         {
            Fail("bar " + IntegerToString(k) + ": record " + barLog.recs[i].gate
                 + " is stamped with " + TimeToString(barLog.recs[i].time)
                 + ", expected the M5 bar time " + TimeToString(full[k].t));
            EndTest();
            return;
         }
      }

      // No-entry bars must carry a non-empty short-circuit reason.
      if (!sr.entry && StringLen(sr.shortCircuit) == 0)
      {
         Fail("bar " + IntegerToString(k) + ": no entry and no non-empty short-circuit reason");
         EndTest();
         return;
      }

      for (int i = 0; i < ArraySize(barLog.recs); i++)
      {
         if (barLog.recs[i].stage == "Retest" && barLog.recs[i].gate == "Entry")
            entryGatesA++;
         LogGate(barLog.recs[i]);
         expectedA++;
      }

      if (!TimeIn(seenTimes, distinctTimes, full[k].t))
      {
         if (distinctTimes >= 64)
         {
            Fail("too many distinct bar times to track");
            EndTest();
            return;
         }
         seenTimes[distinctTimes] = full[k].t;
         distinctTimes++;
      }

      if (sr.entry)
      {
         entryBar = k;
         last = sr.decision;
      }
   }

   if (distinctTimes != ArraySize(full))
   {
      Fail("distinct bar times " + IntegerToString(distinctTimes)
           + " != bars evaluated " + IntegerToString(ArraySize(full)));
      EndTest();
      return;
   }

   if (entryBar != 17)
   {
      Fail("expected the full chain to enter at bar 17, entered at bar "
           + IntegerToString(entryBar));
      EndTest();
      return;
   }
   if (last.dir != DIR_BUY || MathAbs(last.pullbackLow - 98.75) > 1e-9
       || MathAbs(last.slPrice - 98.75) > 1e-9)
   {
      Fail("entry decision mismatch: dir=" + DirToString(last.dir)
           + " pullbackLow=" + DoubleToString(last.pullbackLow, 5)
           + " slPrice=" + DoubleToString(last.slPrice, 5)
           + " (expected BUY 98.75/98.75)");
      EndTest();
      return;
   }
   if (entryGatesA != 1)
   {
      Fail("expected exactly one Retest/Entry gate across the full chain, got "
           + IntegerToString(entryGatesA));
      EndTest();
      return;
   }

   // -------------------------------------------------------------------------
   // (c) Pure risk path with injected snapshots (no broker).
   // -------------------------------------------------------------------------
   Decision d = last;
   d.triggerPrice = full[17].c;   // decision-time price = confirming M5 close

   SymProps sp;
   sp.symbol       = "DIAG_TEST";
   sp.point        = 0.01;
   sp.tickSize     = 0.01;
   sp.tickValue    = 1.0;      // -> valuePerPrice 100
   sp.contractSize = 1.0;
   sp.lotMin       = 0.01;
   sp.lotMax       = 100.0;
   sp.lotStep      = 0.01;
   sp.stopsLevel   = 5;
   sp.freezeLevel  = 0;
   sp.digits       = 2;

   AcctProps ap;
   ap.balance      = 10000.0;
   ap.equity       = 10000.0;
   ap.marginFree   = 1000000.0;
   // Non-zero so CalcLot's margin check (lot*marginPerLot <= marginFree) is
   // actually exercised; far below the free margin so it is not the deciding
   // check in this vector.
   ap.marginPerLot = 100.0;

   double lot = 0.0;
   ENUM_RISK_RESULT why = RR_OK;
   bool ok = CalcLot(d, d.triggerPrice, sp, ap, 0.01, 0.05, lot, why);
   if (!ok || why != RR_OK || lot <= 0.0)
   {
      Fail("CalcLot at the trigger should succeed, got why=" + RiskResultName(why)
           + " lot=" + DoubleToString(lot, 8));
      EndTest();
      return;
   }
   LogDiagRow("Risk", "CalcLOT_OK", lot, 0.0, true,
              "trigger fill ok: lot=" + DoubleToString(lot, 4)
              + " trigger=" + DoubleToString(d.triggerPrice, 5),
              "M5", full[17].t);
   expectedA++;

   double lot2 = 0.0;
   ENUM_RISK_RESULT why2 = RR_OK;
   bool ok2 = CalcLot(d, d.triggerPrice + 3.0, sp, ap, 0.01, 0.05, lot2, why2);
   if (ok2 || why2 != RR_BEYOND_DEVIATION || lot2 != 0.0)
   {
      Fail("CalcLot beyond deviation should refuse with RR_BEYOND_DEVIATION, got ok="
           + (ok2 ? "true" : "false") + " why=" + RiskResultName(why2)
           + " lot=" + DoubleToString(lot2, 8));
      EndTest();
      return;
   }
   LogDiagRow("Risk", "CalcLOT_DEV", 0.0, 0.0, false,
              "beyond deviation refused: why=" + RiskResultName(why2),
              "M5", full[17].t);
   expectedA++;

   if (DiagnosticsRowsWritten() != expectedA)
   {
      Fail("CSV A row counter: expected " + IntegerToString(expectedA)
           + " appended rows, counter says " + IntegerToString(DiagnosticsRowsWritten()));
      EndTest();
      return;
   }

   string failA = "";
   if (!AssertCsvStructure(DiagnosticsPath(), expectedA, failA))
   {
      Fail("CSV A: " + failA);
      EndTest();
      return;
   }

   // -------------------------------------------------------------------------
   // Sub-case B: H4 bullish / H1 bearish -> the bias gate short-circuits every
   // bar; no entry, but a non-empty reason and a full log on every bar.
   // -------------------------------------------------------------------------
   string fileB = TestCsvName("B");
   FileDelete(fileB);   // guarantee a fresh file (no leftover headerless/rows)
   if (!DiagnosticsInit(fileB))
   {
      Fail("cannot initialize diagnostics CSV " + fileB);
      EndTest();
      return;
   }

   int expectedB = 0;
   int barsB = 0;
   StrategyEngine eng2;
   StrategyInit(eng2, cfg);
   GateLog   barLogB;
   StrategyResult srB;

   for (int k = 0; k < ArraySize(full); k++)
   {
      Bar prefix[];
      ArrayResize(prefix, k + 1);
      for (int j = 0; j <= k; j++)
         prefix[j] = full[j];

      ArrayResize(barLogB.recs, 0);
      StrategyStep(eng2, prefix, m15, h4bull, h1bear, poi, cfg, 2, barLogB, srB);

      if (ArraySize(barLogB.recs) == 0)
      {
         Fail("conflict bar " + IntegerToString(k) + ": no gate records produced");
         EndTest();
         return;
      }
      if (srB.entry)
      {
         Fail("conflict bar " + IntegerToString(k) + ": bias gate must not allow an entry");
         EndTest();
         return;
      }
      // The short-circuit must actually NAME the H4/H1 conflict, not merely be non-empty.
      bool namesConflict = (StringFind(srB.shortCircuit, "conflict") >= 0)
                        || ((StringFind(srB.shortCircuit, "BUY") >= 0)
                            && (StringFind(srB.shortCircuit, "SELL") >= 0));
      if (!namesConflict)
      {
         Fail("conflict bar " + IntegerToString(k)
              + ": shortCircuit does not name the H4/H1 conflict: '"
              + srB.shortCircuit + "'");
         EndTest();
         return;
      }

      for (int i = 0; i < ArraySize(barLogB.recs); i++)
      {
         LogGate(barLogB.recs[i]);
         expectedB++;
      }
      barsB++;
   }

   if (barsB != ArraySize(full))
   {
      Fail("conflict sub-case evaluated " + IntegerToString(barsB)
           + " bars, expected " + IntegerToString(ArraySize(full)));
      EndTest();
      return;
   }

   string failB = "";
   if (!AssertCsvStructure(DiagnosticsPath(), expectedB, failB))
   {
      Fail("CSV B: " + failB);
      EndTest();
      return;
   }

   // Best-effort cleanup of the temporary CSVs (the assertions above are the
   // evidence; leaving them would accumulate one pair per test run).
   FileDelete(fileA);
   FileDelete(fileB);

   EndTest();
}

// ---------------------------------------------------------------------------
// Final-review fix-wave tests.
//
// I2 (pure): a bias block must reset an ACTIVE Setup to Idle so a new pullback
// must form after the bias agrees; a stale FVG/retest must not be continued.
// I4 (pure): mirrored SELL M5 chain -> exactly one DIR_SELL entry at bar 17 with
//           slPrice = runningHigh(111) + buffer(0.25) = 111.25.
// M5 (pure): DiagnosticsInit fails CLOSED on a non-empty headerless CSV and
//           does not modify it.
// ---------------------------------------------------------------------------

// Vertical mirror of a BUY chain into a SELL chain: x -> C - x. The OHLC stays
// well formed (h' = C - l >= l' = C - h). The M15 POI must be mirrored too
// (the test builds the bearish FVG directly).
void MirrorBearish(const Bar &src[], Bar &out[], double c)
{
   int n = ArraySize(src);
   ArrayResize(out, n);
   for (int i = 0; i < n; i++)
   {
      out[i].t = src[i].t;
      out[i].o = c - src[i].o;
      out[i].h = c - src[i].l;
      out[i].l = c - src[i].h;
      out[i].c = c - src[i].c;
   }
}

// Bearish M15 FVG zone [109,110]: bar0.low = 110 (top edge), bar2.high = 109
// (bottom edge). Bar0 is bearish so no order block is emitted for the impulse.
void BuildTestM15Sell(Bar &out[])
{
   ArrayResize(out, 3);
   SetBar(out[0], 111.0, 112.0, 110.0, 110.0);   // bearish impulse; low 110
   SetBar(out[1], 109.0, 110.0, 108.0, 109.0);    // context
   SetBar(out[2], 109.0, 109.0, 107.0, 108.0);    // high 109 < bar0.low 110 -> [109,110]
   StampBars(out, 3, D'2026.01.05 00:00', 900);
}

// I2: active Setup + conflicting bias -> Setup reset to Idle, no entry; the
// resume bar (inside the OLD FVG zone but above the M15 POI) must NOT enter from
// the pre-confirm FVG/retest, proving a fresh pullback is required.
void TestBiasBlockResetsSetup()
{
   BeginTest("TestBiasBlockResetsSetup");

   Config cfg = TestCfg(100);
   StrategyEngine eng;
   StrategyInit(eng, cfg);

   Bar base[];
   BuildFullChain(base);                       // 18 bars; the normal entry is at 17

   Bar full19[19];
   for (int k = 0; k < 18; k++)
      full19[k] = base[k];
   full19[18] = base[17];                      // same retest-like bar, later time
   full19[18].t = base[17].t + 300;

   Bar h4[];     BuildBullBiasBars(h4);
   Bar h1bull[]; BuildBullBiasBars(h1bull);
   Bar h1bear[]; BuildBearBiasBars(h1bear);
   Bar m15[];    BuildTestM15(m15);
   POI poi;
   if (!SelectTestPoi(m15, poi))
   {
      Fail("fixture: no M15 POI for the I2 test");
      EndTest();
      return;
   }

   GateLog   log;
   StrategyResult sr;

   // Bars 0..16: agreeing bias -> the chain reaches FVG at bar 16 (active).
   for (int k = 0; k <= 16; k++)
   {
      Bar prefix[];
      ArrayResize(prefix, k + 1);
      for (int j = 0; j <= k; j++)
         prefix[j] = full19[j];
      ArrayResize(log.recs, 0);
      StrategyStep(eng, prefix, m15, h4, h1bull, poi, cfg, 2, log, sr);
      if (sr.entry)
      {
         Fail("unexpected entry before the bias block at bar " + IntegerToString(k));
         EndTest();
         return;
      }
   }
   if (eng.setup.state != SS_FVG)
   {
      Fail("fixture: expected an active FVG setup at bar 16, got "
           + StateName(eng.setup.state));
      EndTest();
      return;
   }

   // Bar 17: conflicting bias -> no entry, biasBlocked, and the active setup
   // must be reset to Idle (I2).
   {
      Bar prefix[];
      ArrayResize(prefix, 18);
      for (int j = 0; j < 18; j++)
         prefix[j] = full19[j];
      ArrayResize(log.recs, 0);
      StrategyStep(eng, prefix, m15, h4, h1bear, poi, cfg, 2, log, sr);

      if (sr.entry)
      {
         Fail("bias-conflict bar must not enter");
         EndTest();
         return;
      }
      if (!sr.biasBlocked)
      {
         Fail("expected biasBlocked=true on the conflict bar");
         EndTest();
         return;
      }
      if (eng.setup.state != SS_IDLE)
      {
         Fail("bias block must reset an active setup to Idle; got "
              + StateName(eng.setup.state));
         EndTest();
         return;
      }
   }

   // Bar 18: resume with an agreeing bias on a bar inside the OLD FVG zone but
   // far above the M15 POI. Without the I2 reset the frozen FVG setup would
   // confirm/enter here; with it, the setup is Idle and bar 18 does not touch
   // the POI -> no entry.
   {
      Bar prefix[];
      ArrayResize(prefix, 19);
      for (int j = 0; j < 19; j++)
         prefix[j] = full19[j];
      ArrayResize(log.recs, 0);
      StrategyStep(eng, prefix, m15, h4, h1bull, poi, cfg, 2, log, sr);

      if (sr.entry)
      {
         Fail("resume bar must not enter from a pre-confirm FVG/retest after the bias reset");
         EndTest();
         return;
      }
   }

   EndTest();
}

// I4: mirrored SELL M5 chain -> exactly one entry at bar 17, DIR_SELL, and
// slPrice = runningHigh(111) + buffer(0.25) = 111.25. The H4/H1 bias is bullish
// while the POI/M5 is bearish (the documented I1 counter-trend limitation: the
// H4/H1-only gate intentionally does not filter POI direction).
void TestSellEntryChain()
{
   BeginTest("TestSellEntryChain");

   Config cfg = TestCfg(100);
   StrategyEngine eng;
   StrategyInit(eng, cfg);

   Bar bull[];
   BuildFullChain(bull);                       // 18-bar BUY chain
   Bar sell[];
   MirrorBearish(bull, sell, 210.0);           // vertical mirror -> SELL chain

   Bar m15[];
   BuildTestM15Sell(m15);
   POI poi;
   if (!SelectTestPoi(m15, poi) || poi.bullish || poi.kind != POI_FVG)
   {
      Fail("fixture: expected one unmitigated bearish M15 FVG");
      EndTest();
      return;
   }

   Bar h4[];
   BuildBullBiasBars(h4);
   Bar h1[];
   BuildBullBiasBars(h1);

   int      entryBar   = -1;
   int      entryCount = 0;
   Decision last;
   last.dir = DIR_NONE;

   for (int k = 0; k < ArraySize(sell); k++)
   {
      Bar prefix[];
      ArrayResize(prefix, k + 1);
      for (int j = 0; j <= k; j++)
         prefix[j] = sell[j];

      GateLog   log;
      StrategyResult sr;
      ArrayResize(log.recs, 0);
      StrategyStep(eng, prefix, m15, h4, h1, poi, cfg, 2, log, sr);

      if (sr.entry)
      {
         entryBar   = k;
         entryCount++;
         last       = sr.decision;
      }
   }

   if (entryCount != 1)
   {
      Fail("expected exactly one SELL entry, got " + IntegerToString(entryCount)
           + " (bar " + IntegerToString(entryBar) + ")");
      EndTest();
      return;
   }
   if (entryBar != 17)
   {
      Fail("expected the SELL entry at bar 17, got bar " + IntegerToString(entryBar));
      EndTest();
      return;
   }
   if (last.dir != DIR_SELL)
   {
      Fail("expected DIR_SELL, got " + DirToString(last.dir));
      EndTest();
      return;
   }
   // The mirrored sweep high is 111 (bar 4/5 high = 210 - 99); the entry stop is
   // the running high + the 0.25 buffer.
   if (MathAbs(last.slPrice - 111.25) > 1e-9)
   {
      Fail("expected SELL slPrice = runningHigh(111) + buffer(0.25) = 111.25, got "
           + DoubleToString(last.slPrice, 5));
      EndTest();
      return;
   }

   EndTest();
}

// M5: a non-empty but headerless CSV must make DiagnosticsInit fail CLOSED and
// must not be modified (no header prepended, no rows appended).
void TestDiagnosticsFailClosedHeaderless()
{
   BeginTest("TestDiagnosticsFailClosedHeaderless");

   int seq = g_diagTestSeq++;
   string path = "MTFICT_diag_headerless_" + IntegerToString(GetTickCount()) + "_"
               + IntegerToString(seq) + ".csv";
   FileDelete(path);

   int h = FileOpen(path, FILE_WRITE | FILE_TXT);
   if (h == INVALID_HANDLE)
   {
      Fail("cannot create the headerless temp CSV");
      EndTest();
      return;
   }
   FileWrite(h, "not,a,header,row\r\n");
   FileClose(h);

   if (DiagnosticsInit(path))
   {
      Fail("DiagnosticsInit must return false for a non-empty headerless CSV (fail closed)");
      EndTest();
      return;
   }

   // The file must be unchanged: still starts with the data line, no header.
   string first = "";
   int rh = FileOpen(path, FILE_READ | FILE_TXT);
   if (rh == INVALID_HANDLE)
   {
      Fail("cannot re-read the headerless temp CSV");
      EndTest();
      return;
   }
   first = FileReadString(rh);
   FileClose(rh);

   if (StringFind(first, "not,a,header,row") != 0)
   {
      Fail("DiagnosticsInit modified a headerless file; first line is: " + first);
      EndTest();
      return;
   }

   FileDelete(path);
   EndTest();
}

// ---------------------------------------------------------------------------
// Summary.
// ---------------------------------------------------------------------------
bool RunAll()
{
   Print("=== TestRunner: starting suite ===");

   TestClosedOnly();
   TestNoFormingBarStillReturnsCount();
   TestNotEnoughBars();
   TestBoundaryAtExactClose();

   TestSwings();
   TestBiasHHHL();
   TestBiasAgrees();

   TestPOIFVG();
   TestPullbackInvalidation();
   TestPOIMitigation();
   TestPOIBearishOB();

   TestSweepRequiresReclaim();
   TestMSSNeedsDisplacement();
   TestFvgMitigated();
   TestExpiry();
   TestStopoutSpendsSetup();
   TestEntrySequence();
   TestFvgStageRunningLow();
   TestM15Invalidation();

   TestLotMath();
   TestBelowMinLot();
   TestSlTooClose();
   TestBeyondDeviation();
   TestAtOrBeyondSl();

   TestDailyCounter();
   TestOnePosition();
   TestSlNeverAgainst();
   Test3RPlan();

   TestGateLogCompleteness();

   // Final-review fix-wave additions (I2 reset, I4 SELL chain, M5 headerless fail-closed).
   TestBiasBlockResetsSetup();
   TestSellEntryChain();
   TestDiagnosticsFailClosedHeaderless();

   int passed = 0;
   for (int i = 0; i < g_n; i++)
      if (g_tests[i].pass) passed++;

   PrintFormat("=== TestRunner: %d/%d passed ===", passed, g_n);
   if (passed != g_n)
      Print("FAILURES:");

   for (int i = 0; i < g_n; i++)
      if (!g_tests[i].pass)
         PrintFormat("  FAILED: %s - %s", g_tests[i].name, g_tests[i].detail);

   return (passed == g_n);
}

// ---------------------------------------------------------------------------
// WriteResultsFile: emit a plain-text report to MQL5\Files so the result can be
// read back without the log/UI. One row per test, tab-separated:
//     RESULT  <PASSED|FAILED>  <passed>/<total>
//     <PASS|FAIL>  <test name>[  <detail>]
// Best effort: if the handle cannot be opened the suite result still stands in
// the Experts log.
// ---------------------------------------------------------------------------
void WriteResultsFile(bool allPassed, int passed, int total)
{
   string name = "TestRunner_results.txt";
   int h = FileOpen(name, FILE_WRITE | FILE_TXT | FILE_ANSI);
   if (h == INVALID_HANDLE)
   {
      Print("WriteResultsFile: cannot open ", name, " err=", GetLastError());
      return;
   }

   FileWrite(h, "RESULT\t" + (allPassed ? "PASSED" : "FAILED") + "\t" + IntegerToString(passed) + "/" + IntegerToString(total));
   for (int i = 0; i < g_n; i++)
   {
      string line = (g_tests[i].pass ? "PASS" : "FAIL") + "\t" + g_tests[i].name;
      if (StringLen(g_tests[i].detail) > 0)
         line += "\t" + g_tests[i].detail;
      FileWrite(h, line + "\r\n");
   }
   FileClose(h);
   PrintFormat("WriteResultsFile: wrote %s (%d/%d %s)", name, passed, total,
               allPassed ? "PASSED" : "FAILED");
}

void OnStart()
{
   bool ok = RunAll();

   int passed = 0;
   for (int i = 0; i < g_n; i++)
      if (g_tests[i].pass) passed++;

   WriteResultsFile(ok, passed, g_n);
   Print(ok ? "SUITE PASSED" : "SUITE FAILED");
}

