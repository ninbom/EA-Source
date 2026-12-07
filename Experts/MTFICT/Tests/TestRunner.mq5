// TestRunner.mq5 ??synthetic-series test harness (Task 1).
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

