// RiskManager.mqh — Task 5: pure risk layer (lot sizing + broker constraint checks).
//
// PURE CORE. This file calls no broker, account or terminal function: no
// AccountInfo*, no OrderCalcMargin, no CTrade, no SymbolInfo*, no CopyXxx*. It
// receives SymProps/AcctProps snapshots and a Decision as data, so it is fully
// testable with synthetic values. The EA (T7) takes the live snapshots and calls
// CalcLot immediately before sending.
//
// Contract (task-5 brief + contract rulings R1-R6; arithmetic/unit notes in
// task-5-report.md):
//   riskMoney     = ap.balance * riskPct
//   slDist        = MathAbs(fillPrice - d.slPrice)          // price units
//   valuePerPrice = sp.tickSize != 0 ? sp.tickValue / sp.tickSize : sp.contractSize
//   lotRaw        = riskMoney / (slDist * valuePerPrice)
//   lot           = MathFloor(lotRaw / sp.lotStep) * sp.lotStep   // FLOOR to step
// Checks, in this order (each refusal is mutually exclusive; `lot` is 0.0 on
// every refusal and is the sized lot on RR_OK):
//   1 RR_BAD_SYMBOL        invalid symbol/step/min/max/point/decision direction
//   2 RR_AT_OR_BEYOND_SL   BUY: fill <= slPrice; SELL: fill >= slPrice
//   3 RR_SL_TOO_CLOSE      (slDist / sp.point) < sp.stopsLevel
//   4 RR_BELOW_MIN_LOT / RR_ABOVE_MAX_LOT on the floored lot
//   5 RR_BEYOND_DEVIATION  |fill - d.triggerPrice| > maxDevPct * slDist
//   6 RR_NO_FREE_MARGIN    lot * ap.marginPerLot > ap.marginFree
//   7 RR_OK
//
// Two brief defects are corrected here (both flagged in the report):
//  * The brief's TestLotMath expected "0.50" is inconsistent with its own
//    formula. With riskMoney 100, slDist 20, valuePerPrice 1.0 and lotStep 0.01
//    the formula yields 5.00, not 0.50. The formula is authoritative (R3);
//    TestLotMath uses a self-consistent vector and documents the slip. It does
//    not chase 0.50.
//  * The brief's stop-level guard is written "slDist * sp.point >=
//    sp.stopLevel". sp.point is the PRICE of one point (e.g. 0.01 on a 2-decimal
//    symbol) and sp.stopsLevel is a COUNT of points, so the distance in points
//    is slDist / sp.point. The product is dimensionally wrong and would refuse
//    every trade on a normal symbol (point < 1). The division form is
//    implemented and pinned by TestSlTooClose (which would fail if the product
//    form were used).
//
// R2 note: there is no per-lot margin calculator in the pure core (MQL5 margin
// needs the trade server). AcctProps.marginPerLot is the caller-supplied
// OrderCalcMargin(..., 1.0, ...) value; the core only compares
// lot * marginPerLot > marginFree. If the EA leaves marginPerLot at 0 the check
// passes trivially, so T7 must fill it (an unknown margin must be treated as
// unsafe at the wiring layer).

#include "StrategyTypes.mqh"

// ---------------------------------------------------------------------------
// ENUM_RISK_RESULT — every refusal CalcLot can return, plus success.
// MQL5 has no `enum class` (R4/R5): this is a plain enum.
// ---------------------------------------------------------------------------
enum ENUM_RISK_RESULT
{
   RR_OK               = 0,   // sized and accepted
   RR_BELOW_MIN_LOT    = 1,   // floored lot < sp.lotMin
   RR_ABOVE_MAX_LOT    = 2,   // floored lot > sp.lotMax
   RR_SL_TOO_CLOSE     = 3,   // (slDist / point) < sp.stopsLevel
   RR_BEYOND_DEVIATION = 4,   // |fill - triggerPrice| > maxDevPct * slDist
   RR_AT_OR_BEYOND_SL  = 5,   // BUY fill <= slPrice; SELL fill >= slPrice
   RR_NO_FREE_MARGIN   = 6,   // lot * marginPerLot > marginFree
   RR_BAD_SYMBOL       = 7    // invalid symbol snapshot / decision direction
};

// Human-readable name for logs/diagnostics. A free function (MQL5 structs carry
// no member functions in this codebase's style; this is not a struct method).
string RiskResultName(ENUM_RISK_RESULT r)
{
   switch (r)
   {
      case RR_OK:               return "OK";
      case RR_BELOW_MIN_LOT:    return "BELOW_MIN_LOT";
      case RR_ABOVE_MAX_LOT:    return "ABOVE_MAX_LOT";
      case RR_SL_TOO_CLOSE:     return "SL_TOO_CLOSE";
      case RR_BEYOND_DEVIATION: return "BEYOND_DEVIATION";
      case RR_AT_OR_BEYOND_SL:  return "AT_OR_BEYOND_SL";
      case RR_NO_FREE_MARGIN:   return "NO_FREE_MARGIN";
      case RR_BAD_SYMBOL:       return "BAD_SYMBOL";
      default:                  return "UNKNOWN";
   }
}

// ---------------------------------------------------------------------------
// CalcLot — pure lot sizing + broker constraint checks.
//
// Returns true only when a usable lot was produced (why == RR_OK). On every
// refusal `lot` is set to 0.0 and `why` names the first check that fired. The
// check order is fixed so each test vector triggers exactly one refusal.
// ---------------------------------------------------------------------------
bool CalcLot(const Decision &d, double fillPrice, const SymProps &sp, const AcctProps &ap,
            double riskPct, double maxDevPct, double &lot, ENUM_RISK_RESULT &why)
{
   lot = 0.0;
   why = RR_OK;

   // 1. Bad symbol/decision snapshot. Guards the divisions and the floor; a valid
   //    broker always has point > 0, lotMin > 0, 0 < lotMin <= lotMax, step > 0.
   if (StringLen(sp.symbol) == 0)             { why = RR_BAD_SYMBOL; return false; }
   if (sp.lotStep <= 0.0)                     { why = RR_BAD_SYMBOL; return false; }
   if (sp.lotMin <= 0.0)                      { why = RR_BAD_SYMBOL; return false; }
   if (sp.lotMax < sp.lotMin)                 { why = RR_BAD_SYMBOL; return false; }
   if (sp.point <= 0.0)                       { why = RR_BAD_SYMBOL; return false; }
   if (d.dir != DIR_BUY && d.dir != DIR_SELL) { why = RR_BAD_SYMBOL; return false; }

   // R3: tickSize == 0 falls back to contractSize (some snapshots leave tickSize
   // unset but fill contractSize). A non-positive value per price is bad input.
   double valuePerPrice = (sp.tickSize != 0.0 ? sp.tickValue / sp.tickSize : sp.contractSize);
   if (valuePerPrice <= 0.0)                  { why = RR_BAD_SYMBOL; return false; }

   // 2. SL at/behind the fill would make slDist <= 0 (and is not a trade).
   if (d.dir == DIR_BUY && fillPrice <= d.slPrice)  { why = RR_AT_OR_BEYOND_SL; return false; }
   if (d.dir == DIR_SELL && fillPrice >= d.slPrice) { why = RR_AT_OR_BEYOND_SL; return false; }

   const double slDist = MathAbs(fillPrice - d.slPrice);

   // 3. Minimum stop distance. sp.stopsLevel is in POINTS; sp.point is the price
   //    of one point, so distance_in_points = slDist / sp.point (see header).
   if ((slDist / sp.point) < (double)sp.stopsLevel) { why = RR_SL_TOO_CLOSE; return false; }

   // 4. Size, floored to the broker step. Never rounded up: rounding up would
   //    exceed the intended risk.
   const double riskMoney = ap.balance * riskPct;
   const double lotRaw    = riskMoney / (slDist * valuePerPrice);
   const double sized     = MathFloor(lotRaw / sp.lotStep) * sp.lotStep;

   if (sized < sp.lotMin)                     { why = RR_BELOW_MIN_LOT; return false; }
   if (sized > sp.lotMax)                     { why = RR_ABOVE_MAX_LOT; return false; }

   // 5. Max deviation from the trigger the size was based on. Uses d.triggerPrice
   //    (R1); the EA/engine must populate it before calling.
   if (MathAbs(fillPrice - d.triggerPrice) > maxDevPct * slDist)
                                              { why = RR_BEYOND_DEVIATION; return false; }

   // 6. Free margin. ap.marginPerLot is the caller's 1.0-lot OrderCalcMargin
   //    estimate (R2); the core only compares. Equality is allowed.
   if (sized * ap.marginPerLot > ap.marginFree) { why = RR_NO_FREE_MARGIN; return false; }

   lot = sized;
   why = RR_OK;
   return true;
}