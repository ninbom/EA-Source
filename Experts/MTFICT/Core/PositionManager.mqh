// PositionManager.mqh — Task 6: execution management, one-position rule, 3R plan,
// daily caps. PURE PART.
//
// This file contains NO broker, account or terminal calls: no OrderSend, no
// OrderModify, no PositionSelect*, no AccountInfo*, no HistorySelect*, no
// SymbolInfo*, no CTrade. Every helper receives its inputs as data (scripted
// positions/history/equity) so it is unit-testable with no terminal and no
// broker connection. The broker-touching thin layer that builds MqlTradeRequest
// objects and applies the actions lives in PositionManagerBroker.mqh (also part
// of this task) and is verified in-tester / by a demo order, NOT by unit tests.
// That split is the plan's accepted risk boundary.
//
// ---------------------------------------------------------------------------
// Definitions (exact; the EA/7 wiring and the broker layer must match these).
// ---------------------------------------------------------------------------
// TradesToday / TradesTodayFromSource
//   "Trades today" = DISTINCT POSITIONS CLOSED today, i.e. positions that have at
//   least one closing deal (DEAL_ENTRY_OUT, or DEAL_ENTRY_OUT_BY on a netting
//   account) whose deal time falls in the current server day [dayStart, now].
//   * Partial closes do NOT double-count: one position closed in several pieces is
//     one trade (the source may carry several TradeRecords with the same
//     positionId; the pure function counts the id once).
//   * A position opened today but still open does NOT count (it is not a closed
//     trade yet).
//   * A deal outside [dayStart, now] does not count. dayStart is inclusive; the
//     upper bound `now` is inclusive (a close exactly at the evaluation time counts).
//   The caller passes dayStart = iTime(_Symbol, PERIOD_D1, 0) (server day start)
//   and now = TimeCurrent(); the pure function takes both explicitly so tests can
//   script the boundary.
//
// DailyLossLimitHit / DailyLossLimitHitFromSource
//   dayStartEquity is the equity captured at the day change: the first evaluation
//   after the server-day rollover (the broker layer captures it lazily; the EA
//   must capture it at the day change, and a restart mid-day captures the current
//   equity as the baseline — an accepted, documented approximation).
//   currentEquity = AccountInfoDouble(ACCOUNT_EQUITY) = balance + floating P/L.
//   So CLOSED and FLOATING P/L both count: an open losing position reduces
//   equity and can trip the cap before it is closed.
//   hit = (dayStartEquity - currentEquity) >= dayStartEquity * maxDailyLossPct
//   with maxDailyLossPct as a FRACTION (0.02 == 2% of day-start equity).
//   Fail-closed: if dayStartEquity <= 0 (no baseline) the function returns true
//   (block new entries) rather than letting a missing baseline disable the cap.
//   The cap BLOCKS NEW ENTRIES ONLY. It does not close or modify open positions;
//   Manage() continues to run (exits/BE/trail are risk-reducing). The log states
//   which cap blocked the entry.
//
// 3R plan (design 5.4):
//   * Half the volume is closed at 2R (a management action; MQL5 cannot attach a
//     "half at 2R" TP to one position, so the order is sent with SL only and the
//     half-close is polled by Manage()).
//   * The remainder's SL moves to breakeven (entry) once 1R is reached, then is
//     trailed by `trailStepPrice` from the best favorable price since entry.
//   * The SL is NEVER moved against the position: a BUY SL only rises (and never
//     above the current price), a SELL SL only falls (and never below the current
//     price). The helper returns the ORIGINAL SL in effect when it has no action,
//     so the caller can log "no action" without modifying anything.
//   * The partial close happens at most once per position (partialTaken); a
//     position already scaled out keeps trailing the remainder.
//
// MQL5 syntax notes (repo conventions): plain enums (no enum class), no pointers
// to structs, structs passed by const reference, arrays passed by reference with
// `&`, free functions only (structs carry no member functions here).

// ---------------------------------------------------------------------------
// TradeRecord — one closed-trade record from an injected history source.
// positionId identifies the position (a partial close reuses it); time is the
// deal close time (server time); profit is the closed profit of that deal
// (swap/commission inclusion is the source's choice and is documented by the
// source; this module only uses the id/time, not profit).
// ---------------------------------------------------------------------------
struct TradeRecord
{
   long      positionId;
   datetime  time;
   double    profit;
};

// ---------------------------------------------------------------------------
// PositionInfo — one position snapshot from an injected position source.
// isLong is the position direction; magic/symbol are what the one-position rule
// matches. volume/openPrice/sl/tp are carried so the same struct can feed the
// 3R planner when the broker layer snapshots a position.
// ---------------------------------------------------------------------------
struct PositionInfo
{
   long      ticket;
   ulong     magic;
   string    symbol;
   bool      isLong;
   double    volume;
   double    openPrice;
   double    sl;
   double    tp;
};

// ---------------------------------------------------------------------------
// HasOwnPositionFromSource — true when at least one snapshot is on `symbol` with
// this EA's `magic`. Direction is irrelevant: any own position blocks a new entry.
// An empty source returns false.
//
// Netting-account caveat (documented, design 5.6): this rule is scoped to this
// EA's magic on this symbol. On a NETTING account an opposite-direction position
// from another EA on the same symbol can MERGE into one position, so the magic
// check cannot see a foreign opposite position. This EA must be the only thing
// trading the symbol (the design says the same). On a HEDGING account the rule
// is exact: any position with this magic blocks.
// ---------------------------------------------------------------------------
bool HasOwnPositionFromSource(const PositionInfo &positions[], const ulong magic, const string symbol)
{
   for (int i = 0; i < ArraySize(positions); i++)
   {
      if (positions[i].magic == magic && positions[i].symbol == symbol)
         return true;
   }
   return false;
}

// ---------------------------------------------------------------------------
// Daily caps — pure evaluators over an injected history/equity source.
// ---------------------------------------------------------------------------

// Distinct positions closed today in [dayStart, now]. See the block comment for
// the exact definition (partial closes collapse to one position id; open
// positions and out-of-day deals do not count).
int TradesTodayFromSource(const datetime dayStart, const datetime now, const TradeRecord &trades[])
{
   long   ids[];
   int    count = 0;

   for (int i = 0; i < ArraySize(trades); i++)
   {
      if (trades[i].time < dayStart || trades[i].time > now)
         continue;

      bool seen = false;
      for (int k = 0; k < count; k++)
      {
         if (ids[k] == trades[i].positionId)
         {
            seen = true;
            break;
         }
      }
      if (!seen)
      {
         ArrayResize(ids, count + 1);
         ids[count] = trades[i].positionId;
         count++;
      }
   }
   return count;
}

// True when the intraday floating+closed loss has reached the cap.
// dayStartEquity <= 0 fails CLOSED (returns true): a missing baseline must not
// silently disable the daily loss limit.
bool DailyLossLimitHitFromSource(const double dayStartEquity,
                                const double currentEquity, const double maxDailyLossPct)
{
   if (dayStartEquity <= 0.0)
      return true;   // fail-closed: no usable day-start baseline

   const double loss = dayStartEquity - currentEquity;
   if (loss <= 0.0)
      return false;  // at/above day-start equity

   return (loss >= dayStartEquity * maxDailyLossPct);
}

// The entry gate that combines the two caps: a new entry is allowed only while
// the day's closed-trade count is strictly below the cap AND the loss cap is
// not hit. At count == maxTradesPerDay the cap is hit and new entries stop
// ("blocks new entries at the daily cap"). `dailyLossHit` is the caller's
// DailyLossLimitHit() result; passing it in keeps this pure.
bool CanEnterTodayFromSource(const int tradesToday, const bool dailyLossHit,
                            const int maxTradesPerDay)
{
   if (maxTradesPerDay < 0)
      return false;  // misconfigured cap: fail closed
   if (tradesToday >= maxTradesPerDay)
      return false;
   if (dailyLossHit)
      return false;
   return true;
}

// ---------------------------------------------------------------------------
// 3R plan — types and pure planner.
// ---------------------------------------------------------------------------

// Management action, for logging/tests. The plan itself carries the exact
// volumes/prices; the action is a summary.
enum ENUM_MGMT_ACTION
{
   MGMT_NONE             = 0,   // no change
   MGMT_SL_ONLY          = 1,   // move the SL only (BE and/or trail)
   MGMT_PARTIAL_ONLY     = 2,   // close the partial volume only
   MGMT_SL_AND_PARTIAL   = 3    // move the SL and close the partial (both in favor)
};

// ManagedPosition — one position as the planner sees it.
//   initialSL  the SL at entry (the original stop; the R denominator and the
//              "never worse than the initial stop" floor)
//   currentSL  the SL in effect right now (may already be BE/trailed)
//   highSinceEntry / lowSinceEntry the best favorable extreme since entry
//              (high for a BUY, low for a SELL). The trail is measured from
//              these, NOT from the current price, which is what makes a retrace
//              unable to lower a BUY SL / raise a SELL SL.
//   partialTaken  the 2R half-close has already been applied
struct ManagedPosition
{
   long      ticket;
   bool      isLong;
   double    volume;
   double    entry;
   double    initialSL;
   double    currentSL;
   double    highSinceEntry;
   double    lowSinceEntry;
   bool      partialTaken;
};

// ManageSettings — the 3R plan thresholds. Prices are in PRICE UNITS (the EA
// converts its points inputs with SYMBOL_POINT before building this struct).
struct ManageSettings
{
   double partialR;         // close half when R >= this (default 2.0)
   double beR;              // move the remainder SL to entry when R >= this (default 1.0)
   double trailStartR;      // start trailing when R > this (default == beR; strict)
   double trailStepPrice;   // trail step in price units (default 0.50)
   double partialFraction;  // fraction of volume closed at partialR (default 0.5)
   double lotStep;          // broker lot step (for a valid partial volume)
   double lotMin;           // broker min lot (a partial below this is not sent)
};

// ManagePlan — what Manage() should do this tick. hasSL/newSL describe an SL
// move; hasPartial/closeVolume describe a partial close of that many lots.
// When hasSL is false, newSL is 0.0 and the caller must leave the SL alone.
struct ManagePlan
{
   ENUM_MGMT_ACTION action;
   bool   hasSL;
   double newSL;
   bool   hasPartial;
   double closeVolume;
   string reason;
};

// Build the 3R plan for one position at currentPrice. Pure; no broker.
// Guarantees:
//   * r < beR  -> no SL action (in particular, an against-first path never
//                 sets BE early).
//   * when it does act, the BUY SL is strictly higher than currentSL and strictly
//     below currentPrice; the SELL SL is strictly lower than currentSL and
//     strictly above currentPrice. It is never moved against the position.
//   * the partial close happens at most once (pos.partialTaken) and only when the
//     computed volume is a valid lot (>= lotMin, < volume, step-aligned).
//   * a trailing candidate that is no better than currentSL produces no action,
//     so a retrace cannot tighten the stop in the wrong direction.
ManagePlan DecideManagementPlan(const ManagedPosition &pos, const double currentPrice,
                               const ManageSettings &st)
{
   ManagePlan plan;
   plan.action      = MGMT_NONE;
   plan.hasSL       = false;
   plan.newSL       = 0.0;
   plan.hasPartial  = false;
   plan.closeVolume = 0.0;
   plan.reason      = "";

   if (pos.volume <= 0.0 || currentPrice <= 0.0 || pos.entry <= 0.0)
   {
      plan.reason = "invalid position/price/entry";
      return plan;
   }

   double risk = 0.0;
   if (pos.isLong)
   {
      if (pos.initialSL >= pos.entry)
      {
         plan.reason = "long initialSL not below entry";
         return plan;
      }
      risk = pos.entry - pos.initialSL;
   }
   else
   {
      if (pos.initialSL <= pos.entry)
      {
         plan.reason = "short initialSL not above entry";
         return plan;
      }
      risk = pos.initialSL - pos.entry;
   }
   if (risk <= 0.0)
   {
      plan.reason = "invalid risk";
      return plan;
   }

   // Treat an unset current SL as the entry SL (should not happen from the broker).
   double curSL = pos.currentSL;
   if (curSL <= 0.0)
      curSL = pos.initialSL;

   const double r = (pos.isLong) ? (currentPrice - pos.entry) / risk
                              : (pos.entry - currentPrice) / risk;

   // ---- 2R half-close (at most once) ----
   if (!pos.partialTaken && r >= st.partialR && st.partialFraction > 0.0 && st.partialFraction < 1.0)
   {
      const double vol = MathFloor((pos.volume * st.partialFraction) / st.lotStep) * st.lotStep;
      if (vol >= st.lotMin && vol < pos.volume)
      {
         plan.hasPartial  = true;
         plan.closeVolume = vol;
      }
   }

   // ---- BE at beR, then trail from the favorable extreme ----
   bool   haveCandidate = false;
   double best = 0.0;

   if (r >= st.beR)
   {
      best  = pos.entry;      // breakeven
      haveCandidate = true;
   }
   if (r > st.trailStartR)
   {
      const double trail = pos.isLong ? (pos.highSinceEntry - st.trailStepPrice)
                                     : (pos.lowSinceEntry  + st.trailStepPrice);
      if (!haveCandidate)
      {
         best = trail;
         haveCandidate = true;
      }
      else if (pos.isLong)
      {
         if (trail > best) best = trail;
      }
      else
      {
         if (trail < best) best = trail;
      }
   }

   if (haveCandidate)
   {
      double newSL = 0.0;
      if (pos.isLong)
      {
         // Never lower: max(currentSL, initialSL floor, candidate). Must also
         // stay strictly below the current price to be a valid buy stop.
         newSL = MathMax(curSL, MathMax(pos.initialSL, best));
         if (newSL > curSL && newSL < currentPrice)
         {
            plan.hasSL = true;
            plan.newSL = newSL;
         }
      }
      else
      {
         // Never raise: min(currentSL, initialSL ceiling, candidate). Must also
         // stay strictly above the current price to be a valid sell stop.
         newSL = MathMin(curSL, MathMin(pos.initialSL, best));
         if (newSL < curSL && newSL > currentPrice)
         {
            plan.hasSL = true;
            plan.newSL = newSL;
         }
      }
   }

   if (plan.hasPartial && plan.hasSL)      plan.action = MGMT_SL_AND_PARTIAL;
   else if (plan.hasPartial)              plan.action = MGMT_PARTIAL_ONLY;
   else if (plan.hasSL)                   plan.action = MGMT_SL_ONLY;
   else                                   plan.action = MGMT_NONE;

   // Reason (for the Experts log / test detail).
   string rStr = DoubleToString(r, 4);
   if (plan.action == MGMT_NONE)
   {
      if (!haveCandidate)
         plan.reason = "NONE r=" + rStr + " < beR " + DoubleToString(st.beR, 4);
      else if (pos.isLong)
         plan.reason = "NONE r=" + rStr + " no SL improvement (currentSL="
                       + DoubleToString(curSL, 5) + " candidate=" + DoubleToString(best, 5)
                       + " price=" + DoubleToString(currentPrice, 5) + ")";
      else
         plan.reason = "NONE r=" + rStr + " no SL improvement (currentSL="
                       + DoubleToString(curSL, 5) + " candidate=" + DoubleToString(best, 5)
                       + " price=" + DoubleToString(currentPrice, 5) + ")";
   }
   else
   {
      plan.reason = (plan.hasPartial ? "PARTIAL " : "")
                  + DoubleToString(plan.closeVolume, 5)
                  + (plan.hasSL ? " SL->" + DoubleToString(plan.newSL, 5) : "")
                  + " r=" + rStr;
   }

   return plan;
}

// Apply a plan to a position snapshot, returning the new snapshot (pure, so a
// test can script a whole price path without a broker). The caller must still
// send the actions; this only advances the local state. A partial sets
// partialTaken so the same position is not scaled out twice.
ManagedPosition ApplyManagePlan(const ManagedPosition &pos, const ManagePlan &plan)
{
   ManagedPosition out = pos;

   if (plan.hasSL)
      out.currentSL = plan.newSL;

   if (plan.hasPartial)
   {
      out.volume       = pos.volume - plan.closeVolume;
      out.partialTaken = true;
   }
   return out;
}