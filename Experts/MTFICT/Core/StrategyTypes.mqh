// StrategyTypes.mqh — shared types for the MTF ICT/SMC EA (Task 1).
//
// Pure types: no broker calls, no account state, no price feeds. Everything here is
// plain data so the decision core can be tested with synthetic values.
//
// Convention: every Bar[] in this codebase is ordered OLDEST -> NEWEST (index 0 = oldest),
// which is the reverse of CopyRates' default. The conversion lives in MTFData.mqh and
// in the test harness, and is the reason TestDataClosedOnly checks order as well as content.

// ---------------------------------------------------------------------------
// Bar — one OHLC bar.
// ---------------------------------------------------------------------------
struct Bar
{
   datetime t;   // bar open time (server time)
   double   o;
   double   h;
   double   l;
   double   c;
};

// ---------------------------------------------------------------------------
// SymProps — broker symbol constraints read at runtime, never hardcoded.
// ---------------------------------------------------------------------------
struct SymProps
{
   string  symbol;
   double  point;          // symbol point
   double  tickSize;       // tick size
   double  tickValue;      // tick value in account currency per tick per lot
   double  contractSize;   // fallback value per price unit
   double  lotMin;
   double  lotMax;
   double  lotStep;
   int     stopsLevel;     // minimum stop distance in points
   int     freezeLevel;    // freeze distance in points
   long    digits;
};

// ---------------------------------------------------------------------------
// AcctProps — the account-side inputs the risk layer needs, snapshotted at decision time.
// The strategy core never calls AccountInfo*; the EA passes a snapshot in.
// ---------------------------------------------------------------------------
struct AcctProps
{
   double balance;
   double equity;
   double marginFree;
};

// ---------------------------------------------------------------------------
// GateResult — one evaluated gate. Every gate must produce one, pass or fail,
// because "why no trade" is a first-class deliverable (design 5.1, Diagnostics).
// ---------------------------------------------------------------------------
struct GateResult
{
   string  timeframe;     // "H4", "H1", "M15", "M5"
   string  gate;          // gate name, e.g. "BiasAgrees", "SSLSweep"
   double  value;         // measured value (0.0 when the gate is boolean-only)
   double  threshold;     // threshold the value is compared against
   bool    passed;        // pass/fail
   string  detail;        // human-readable values behind the numbers, e.g. "H4 bull / H1 bear"
};

// ---------------------------------------------------------------------------
// Direction
// ---------------------------------------------------------------------------
enum ENUM_DIR
{
   DIR_NONE = 0,
   DIR_BUY  = 1,
   DIR_SELL = -1
};

string DirToString(ENUM_DIR d)
{
   switch (d)
   {
      case DIR_BUY:  return "BUY";
      case DIR_SELL: return "SELL";
      default:       return "NONE";
   }
}

ENUM_DIR OppositeDir(ENUM_DIR d)
{
   if (d == DIR_BUY)  return DIR_SELL;
   if (d == DIR_SELL) return DIR_BUY;
   return DIR_NONE;
}
