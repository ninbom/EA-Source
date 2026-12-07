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
   // R2: the EA fills this via OrderCalcMargin(_Symbol, type, symbol, 1.0, price, ...)
   // for 1.0 lot; the pure RiskManager core only compares lot*marginPerLot <= marginFree.
   // No margin calculator lives in the core (MQL5 margin needs the trade server).
   double marginPerLot;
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

// ---------------------------------------------------------------------------
// Config — Task 4 M5 execution-chain configuration.
//
// All distance fields are PRICE UNITS, not integer points: the EA converts its
// "points" inputs (points * SymbolInfoDouble(_Symbol, SYMBOL_POINT)) when it
// builds this struct, because the pure core receives no symbol/props object.
// The sweep/expiry windows and atrPeriod are counts/bars.
// ---------------------------------------------------------------------------
struct Config
{
   int    sweepWindow;            // max M5 bars from the pierce/touch to a reclaim (sweep stage)
   double minDisplacementAtr;     // MSS close displacement vs ATR multiple
   double minFvgPoints;           // minimum bullish/bearish FVG size (price units)
   int    maxExpiryBars;          // max M5 bars from the FVG to a retest
   double pullbackLowBufferPoints;// stop buffer below the pullback low / above the pullback high (price)
   int    atrPeriod;              // ATR period used by the MSS displacement (default 14)
};

// Defaults for the pure core. The EA exposes these as inputs; 14 is the ATR14 the
// interface references, the rest are conservative v1 starting points.
Config DefaultConfig()
{
   Config c;
   c.sweepWindow             = 20;
   c.minDisplacementAtr      = 1.0;
   c.minFvgPoints            = 0.0;
   c.maxExpiryBars           = 48;
   c.pullbackLowBufferPoints = 0.0;
   c.atrPeriod               = 14;
   return c;
}

// ---------------------------------------------------------------------------
// SetupState — M5 execution lifecycle (design 5.2).
//
// Plain enum (MQL5 has no enum class). SS_* member names avoid global-namespace
// collisions; the type name is SetupState as the brief requires.
// ---------------------------------------------------------------------------
enum SetupState
{
   SS_IDLE            = 0,   // no live setup
   SS_PULLBACK        = 1,   // POI touched, sweeping for a reclaim
   SS_SWEPT           = 2,   // reclaimed the level; waiting for the MSS
   SS_MSS             = 3,   // momentum shift with displacement confirmed
   SS_FVG             = 4,   // impulse FVG formed; waiting for a retest
   SS_RETEST_PENDING  = 5,   // price returned to the FVG; waiting for a confirming close
   SS_EXPIRED         = 6,   // terminal failure (breakdown / no reclaim / no retest / mitigated)
   SS_SPENT           = 7    // terminal: position open or stopped out; no re-entry on this POI
};

// ---------------------------------------------------------------------------
// Decision — the entry intent produced by a confirmed FVG retest.
//
// The engine has no out-parameter in the brief's Evaluate signature, so the last
// intent is carried on the Setup (s.lastDecision) and consumed by the Strategy
// layer after Evaluate returns. valid == false means "no new entry this call".
//
// pullbackLow is the brief's value: the lowest low from sweepBar through the
// retest bar minus the buffer (price units). For a SELL the protective stop is
// the mirrored high + buffer and is carried in slPrice (T5/T7 consume slPrice).
// ---------------------------------------------------------------------------
struct Decision
{
   ENUM_DIR dir;          // DIR_BUY / DIR_SELL
   double    pullbackLow; // lowest low [sweepBar..retestBar] - buffer (long-side reference)
   double    swingLevel;  // MSS swing high (long) / swing low (short)
   double    slPrice;     // protective stop: pullbackLow for BUY, pullbackHigh + buffer for SELL
   int       barIndex;    // retest bar index in the m5 array passed to Evaluate
   datetime  barTime;     // retest bar open time
   bool      valid;       // true only when this is a fresh entry intent
   // R1: decision-time entry price. The risk layer's deviation check uses it.
   // The EA/engine MUST populate it before CalcLot. The M5 engine's EmitEntry
   // does not set it yet (T7 wiring responsibility); if it is left 0.0 and
   // maxDevPct > 0, every size is refused as BEYOND_DEVIATION (fail-safe).
   double    triggerPrice;
};

// ---------------------------------------------------------------------------
// Setup — the live M5 setup, mutated by Evaluate once per new closed M5 bar.
//
// The first nine fields are the brief's struct. The trailing fields are additive
// execution-machine state the chain needs to run (sweep level, running extremes,
// the formed FVG zone, the M15-dead memo, the entry latch and the last Decision).
// They are required by the interface: Evaluate has no other place to keep the
// sweep→MSS→FVG→retest progress between bars.
// ---------------------------------------------------------------------------
struct Setup
{
   // --- brief's fields ---
   SetupState state;
   int        dir;           // +1 long, -1 short, 0 when Idle
   int        sweepBar;      // M5 index of the bar that pierced the POI level
   int        mssBar;        // M5 index of the MSS bar
   int        fvgBar;        // M5 index of the bar that formed the FVG
   double     pullbackLow;   // running lowest low since sweepBar (raw, pre-buffer)
   double     swingLevel;    // MSS swing high (long) / swing low (short)
   int        barsSinceFvg;  // bars since fvgBar (0 on the forming bar)
   bool       spent;         // POI spent: position open or stopped out; no re-entry

   // --- additive execution-machine state ---
   double     sweepLevel;    // the POI level pierced: long poi.bottom, short poi.top
   bool       pierceSeen;    // a bar has traded beyond the sweep level
   double     runningHigh;   // running highest high since sweepBar (short mirror)
   double     fvgBottom;     // formed FVG near edge (long: first candle high)
   double     fvgTop;        // formed FVG far edge (long: third candle low)
   bool       m15Dead;       // M15 closed beyond the defining swing; caller must reset
   bool       entryTaken;    // a retest has already confirmed; do not re-emit
   int        retestBar;     // first bar that traded back into the FVG zone, -1 if none
   Decision   lastDecision;  // entry intent from the most recent confirmation
};

// ---------------------------------------------------------------------------
// GateLog — accumulator of per-gate records. One record per evaluated gate per
// bar; "why no trade" is a first-class deliverable (design 5.1).
// GateRecord is the per-gate entry; GateLogAdd is the recorder (MQL5 structs
// carry no member functions in this codebase's style).
// ---------------------------------------------------------------------------
struct GateRecord
{
   string  stage;      // "Sweep","MSS","FVG","Retest","M15","Setup","Lifecycle"
   string  gate;       // gate name, e.g. "Reclaim","Displacement","Gap","Confirm","Entry"
   double  value;      // measured value
   double  threshold;  // threshold compared against
   bool    passed;     // pass/fail
   string  detail;     // human-readable values behind the numbers
   datetime time;      // bar open time the gate was evaluated on (design 5.1)
   string  timeframe;  // e.g. "M5" (design 5.1)
};

struct GateLog
{
   GateRecord recs[];
};

void GateLogAdd(GateLog &log, const string stage, const string gate, double value,
                double threshold, bool passed, const string detail,
                const string timeframe = "", datetime time = 0)
{
   int n = ArraySize(log.recs);
   ArrayResize(log.recs, n + 1);
   log.recs[n].stage     = stage;
   log.recs[n].gate      = gate;
   log.recs[n].value     = value;
   log.recs[n].threshold = threshold;
   log.recs[n].passed    = passed;
   log.recs[n].detail    = detail;
   log.recs[n].timeframe = timeframe;
   log.recs[n].time      = time;
}
