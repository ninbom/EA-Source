// PositionManagerBroker.mqh — Task 6: broker-touching thin layer for PositionManager.
//
// THIS IS THE ONLY FILE IN TASK 6 THAT TOUCHES THE BROKER/ACCOUNT. It is NOT
// unit-tested (no terminal/broker in the harness): order construction, OrderSend,
// partial closes and SL modifications are verified in-tester / by a demo order
// (the plan's accepted risk boundary). Every pure decision it needs lives in
// PositionManager.mqh and IS unit-tested; this file only snapshots data, calls
// the pure helpers, and applies what they return.
//
// Brief interfaces implemented here (the brief's no-arg names):
//   bool SendEntry(const Decision &d, double lot, ENUM_RISK_RESULT &why)
//   bool HasOwnPosition()
//   void Manage()
// plus the daily-cap gate and the wiring init. `why` reuses ENUM_RISK_RESULT:
// RR_OK means the order was accepted/completed; RR_BAD_SYMBOL means the intent
// was invalid (the broker retcode is logged, not mapped into the risk enum, so
// the T5 enum is not redefined or extended).
//
// Wiring: the EA calls PositionManagerInit(...) once in OnInit with its magic,
// symbol, deviation, daily caps and 3R-plan inputs, then calls CanEnterNewPosition()
// before a new entry and Manage() on every tick.

#include "PositionManager.mqh"
#include "RiskManager.mqh"
#include "Diagnostics.mqh"   // I3: management action/failure rows in the gate CSV

// ---- configuration (set by PositionManagerInit; inputs live in the EA) ----
ulong  g_pm_magic         = 0;
string g_pm_symbol        = "";
int    g_pm_deviationPts  = 20;      // max deviation, points
int    g_pm_maxTradesDay  = 5;       // closed positions per server day
double g_pm_maxLossPct    = 0.02;    // 2% of day-start equity
double g_pm_partialR      = 2.0;     // close half at 2R
double g_pm_beR           = 1.0;     // BE at 1R
double g_pm_trailStartR   = 1.0;     // trail after BE (strict)
double g_pm_trailStep     = 0.50;    // trail step, PRICE UNITS
double g_pm_partialFrac   = 0.5;     // half of the volume
int    g_pm_digits        = 2;       // symbol digits for NormalizeDouble

// Day-start equity baseline (captured on the first evaluation after a server-day change).
datetime g_pm_dayStart       = 0;
double   g_pm_dayStartEquity = 0.0;

// ---- per-ticket state (the broker exposes the CURRENT sl, not the entry sl) ----
ulong  g_pm_tickets[];
double g_pm_high[];      // high since entry (BUY trail base)
double g_pm_low[];       // low since entry (SELL trail base)
double g_pm_initSL[];    // SL at first sight == entry SL (the R denominator)
bool   g_pm_partial[];   // 2R half-close already applied

// ---------------------------------------------------------------------------
// Wiring / configuration
// ---------------------------------------------------------------------------
void PositionManagerInit(const ulong magic, const string symbol = "",
                         const int deviationPoints = 20, const int maxTradesPerDay = 5,
                         const double maxDailyLossPct = 0.02,
                         const double partialR = 2.0, const double beR = 1.0,
                         const double trailStartR = 1.0, const double trailStepPrice = 0.50,
                         const double partialFraction = 0.5)
{
   g_pm_magic        = magic;
   g_pm_symbol       = (StringLen(symbol) > 0) ? symbol : _Symbol;
   g_pm_deviationPts = deviationPoints;
   g_pm_maxTradesDay = maxTradesPerDay;
   g_pm_maxLossPct   = maxDailyLossPct;
   g_pm_partialR     = partialR;
   g_pm_beR          = beR;
   g_pm_trailStartR  = trailStartR;
   g_pm_trailStep    = trailStepPrice;
   g_pm_partialFrac  = partialFraction;
   g_pm_digits       = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);

   // Fresh per-ticket state (a new session/params = start clean).
   ArrayResize(g_pm_tickets, 0);
   ArrayResize(g_pm_high, 0);
   ArrayResize(g_pm_low, 0);
   ArrayResize(g_pm_initSL, 0);
   ArrayResize(g_pm_partial, 0);

   Print("PositionManagerInit: magic=", g_pm_magic, " symbol=", g_pm_symbol,
         " maxTrades/day=", g_pm_maxTradesDay, " maxLossPct=", DoubleToString(g_pm_maxLossPct, 4),
         " 3R: partial=", DoubleToString(g_pm_partialR, 2), "R BE=", DoubleToString(g_pm_beR, 2),
         "R trailStart=", DoubleToString(g_pm_trailStartR, 2), "R step=",
         DoubleToString(g_pm_trailStep, 5), " frac=", DoubleToString(g_pm_partialFrac, 2));
}

// ---------------------------------------------------------------------------
// Baseline for the daily loss limit (broker-touching; pure version tested).
// Captured on the first evaluation after the server-day rollover. This is the
// accepted approximation: a restart mid-day captures the current equity as the
// baseline (it can under-count today's loss; the trade/loss caps are the guard).
// ---------------------------------------------------------------------------
double PM_DayStartEquity()
{
   datetime dayStart = iTime(_Symbol, PERIOD_D1, 0);   // server-day start (D1 bar open)
   if (dayStart != g_pm_dayStart)
   {
      g_pm_dayStart       = dayStart;
      g_pm_dayStartEquity = AccountInfoDouble(ACCOUNT_EQUITY);
      Print("PositionManager: new server day ", TimeToString(dayStart),
            "; dayStartEquity=", DoubleToString(g_pm_dayStartEquity, 2));
   }
   return g_pm_dayStartEquity;
}

// ---------------------------------------------------------------------------
// Daily caps (broker reads; the pure logic is in PositionManager.mqh and is
// unit-tested by TestDailyCounter).
// ---------------------------------------------------------------------------
// Count this EA's closed positions today. Returns false (and fails CLOSED) if
// the history cannot be read: a failed HistorySelect must not look like "zero
// trades today" and let an entry through the daily trade cap. `count` is valid
// only when true.
// TradesToday() exposes the same fact as a scalar for callers that need one:
// INT_MAX on failure, so trades >= maxTradesDay blocks. CanEnterNewPosition uses
// the bool form so it can log the real reason instead of a sentinel.
bool TradesTodayEx(int &count)
{
   datetime dayStart = iTime(_Symbol, PERIOD_D1, 0);
   datetime now      = TimeCurrent();

   if (!HistorySelect(dayStart, now))
   {
      Print("TradesTodayEx: HistorySelect failed (dayStart=", TimeToString(dayStart),
            " now=", TimeToString(now), " err=", GetLastError(),
            " - failing CLOSED (blocking new entries)");
      count = -1;
      return false;
   }

   long ids[];
   int  n = 0;
   int  total = HistoryDealsTotal();

   for (int i = 0; i < total; i++)
   {
      ulong deal = HistoryDealGetTicket(i);
      if (deal == 0)
         continue;

      long entry = HistoryDealGetInteger(deal, DEAL_ENTRY);
      if (entry != DEAL_ENTRY_OUT && entry != DEAL_ENTRY_OUT_BY)
         continue;

      if (HistoryDealGetString(deal, DEAL_SYMBOL) != _Symbol)
         continue;

      // The cap counts THIS EA's closed trades, not other EAs' on the symbol.
      if ((ulong)HistoryDealGetInteger(deal, DEAL_MAGIC) != g_pm_magic)
         continue;

      long posId = HistoryDealGetInteger(deal, DEAL_POSITION_ID);
      bool seen = false;
      for (int k = 0; k < n; k++)
      {
         if (ids[k] == posId) { seen = true; break; }
      }
      if (!seen)
      {
         ArrayResize(ids, n + 1);
         ids[n] = posId;
         n++;
      }
   }
   count = n;
   return true;
}

int TradesToday()
{
   int c = -1;
   if (!TradesTodayEx(c))
      return INT_MAX;   // fail-closed sentinel; see CanEnterNewPosition
   return c;
}

bool DailyLossLimitHit()
{
   double dayStartEq = PM_DayStartEquity();
   double currentEq  = AccountInfoDouble(ACCOUNT_EQUITY);
   return DailyLossLimitHitFromSource(dayStartEq, currentEq, g_pm_maxLossPct);
}

// The entry gate: one-position rule + both daily caps. `reason` says WHICH one
// blocked (or is empty when the entry is allowed). Management (Manage) still runs
// when a cap is hit; only new entries are blocked.
bool CanEnterNewPosition(string &reason)
{
   reason = "";

   if (HasOwnPosition())
   {
      reason = "one-position rule: this EA already holds a position on " + g_pm_symbol;
      return false;
   }

   int trades = -1;
   if (!TradesTodayEx(trades))
   {
      // History unreadable: fail CLOSED (do not let the cap look satisfied).
      reason = "daily trade cap: history unreadable (failing CLOSED)";
      return false;
   }
   if (trades >= g_pm_maxTradesDay)
   {
      reason = "daily trade cap reached: " + IntegerToString(trades) + "/" + IntegerToString(g_pm_maxTradesDay);
      return false;
   }

   if (DailyLossLimitHit())
   {
      reason = "daily loss limit hit (dayStartEquity=" + DoubleToString(PM_DayStartEquity(), 2)
             + ", currentEquity=" + DoubleToString(AccountInfoDouble(ACCOUNT_EQUITY), 2)
             + ", maxLossPct=" + DoubleToString(g_pm_maxLossPct, 4) + ")";
      return false;
   }

   return true;
}

// ---------------------------------------------------------------------------
// One-position rule (broker read; pure predicate is HasOwnPositionFromSource).
// ---------------------------------------------------------------------------
bool HasOwnPosition()
{
   for (int i = 0; i < PositionsTotal(); i++)
   {
      ulong ticket = PositionGetTicket(i);
      if (ticket == 0)
         continue;
      if (PositionGetString(POSITION_SYMBOL) != g_pm_symbol)
         continue;
      if ((ulong)PositionGetInteger(POSITION_MAGIC) != g_pm_magic)
         continue;
      return true;
   }
   return false;
}

// ---------------------------------------------------------------------------
// Entry
//
// Builds a MqlTradeRequest market deal:
//   action=TRADE_ACTION_DEAL, type=BUY/SELL, symbol, volume=lot,
//   sl=d.slPrice (protection is attached at send, so there is no unprotected
//   window), tp=0 (MQL5 cannot express "half at 2R" on one position; the half
//   close is a Manage() action — see the 3R header), magic, deviation,
//   filling mode from SYMBOL_FILLING_MODE.
// Retries ONCE on TRADE_RETCODE_REQUOTE (10004) / TRADE_RETCODE_PRICE_CHANGED
// (10020) with freshly read ask/bid, then gives up and logs the retcode.
// Never moves an SL against the position (there is no SL modify on entry).
// ---------------------------------------------------------------------------
ENUM_ORDER_TYPE_FILLING PM_PickFillingMode()
{
   uint mode = (uint)SymbolInfoInteger(_Symbol, SYMBOL_FILLING_MODE);
   if ((mode & SYMBOL_FILLING_FOK) != 0)
      return ORDER_FILLING_FOK;
   if ((mode & SYMBOL_FILLING_IOC) != 0)
      return ORDER_FILLING_IOC;
   return ORDER_FILLING_RETURN;   // last resort; documented, logged by the caller
}

bool PM_SendEntryOnce(const Decision &d, const double lot, MqlTradeRequest &req, MqlTradeResult &res)
{
   ZeroMemory(req);
   req.action       = TRADE_ACTION_DEAL;
   req.symbol       = _Symbol;
   req.volume      = lot;
   req.type        = (d.dir == DIR_BUY) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
   req.price       = (d.dir == DIR_BUY) ? SymbolInfoDouble(_Symbol, SYMBOL_ASK)
                                       : SymbolInfoDouble(_Symbol, SYMBOL_BID);
   req.sl          = d.slPrice;   // protective SL from the first fill
   req.tp          = 0.0;         // see the 3R note above
   req.deviation   = (ulong)g_pm_deviationPts;
   req.magic       = g_pm_magic;
   req.type_time   = ORDER_TIME_GTC;
   req.type_filling = PM_PickFillingMode();
   req.comment     = "MTFICT entry";

   return OrderSend(req, res);
}

bool SendEntry(const Decision &d, double lot, ENUM_RISK_RESULT &why)
{
   why = RR_OK;

   if (!d.valid || (d.dir != DIR_BUY && d.dir != DIR_SELL) || lot <= 0.0 || d.slPrice <= 0.0)
   {
      Print("SendEntry: invalid intent (valid=", (d.valid ? "true" : "false"),
            " dir=", DirToString(d.dir), " lot=", DoubleToString(lot, 2),
            " sl=", DoubleToString(d.slPrice, 5), "); not sent");
      why = RR_BAD_SYMBOL;
      return false;
   }

   MqlTradeRequest req;
   MqlTradeResult res;
   ZeroMemory(req);
   bool   sent  = PM_SendEntryOnce(d, lot, req, res);
   int    tries = 1;

   if (!sent && (res.retcode == TRADE_RETCODE_REQUOTE || res.retcode == TRADE_RETCODE_PRICE_CHANGED))
   {
      Print("SendEntry: transient retcode ", res.retcode, " (", res.comment, "); one retry with fresh price");
      sent  = PM_SendEntryOnce(d, lot, req, res);   // fresh ask/bid inside
      tries = 2;
   }

   if (!sent || (res.retcode != TRADE_RETCODE_DONE && res.retcode != TRADE_RETCODE_DONE_PARTIAL))
   {
      Print("SendEntry: FAILED after ", tries, " attempt(s): retcode=", res.retcode,
            " (", res.comment, ") lot=", DoubleToString(lot, 2),
            " sl=", DoubleToString(d.slPrice, 5), " magic=", g_pm_magic);
      why = RR_BAD_SYMBOL;
      return false;
   }

   Print("SendEntry: OK deal=", res.deal, " order=", res.order,
         " lot=", DoubleToString(lot, 2), " retcode=", res.retcode,
         " magic=", g_pm_magic, " symbol=", _Symbol);
   return true;
}

// ---------------------------------------------------------------------------
// Management — 3R plan. For each own position: refresh the favorable extreme,
// build the plan with the pure DecideManagementPlan, apply SL first (fail-safe:
// the remainder is protected even if the partial then fails), then the partial
// close. Caps do not affect management: only new entries are blocked.
// ---------------------------------------------------------------------------
int PM_FindTicket(const ulong ticket)
{
   for (int i = 0; i < ArraySize(g_pm_tickets); i++)
      if (g_pm_tickets[i] == ticket)
         return i;
   return -1;
}

void PM_RegisterTicket(const ulong ticket, const double ref)
{
   int n = ArraySize(g_pm_tickets);
   ArrayResize(g_pm_tickets, n + 1);
   ArrayResize(g_pm_high, n + 1);
   ArrayResize(g_pm_low, n + 1);
   ArrayResize(g_pm_initSL, n + 1);
   ArrayResize(g_pm_partial, n + 1);
   g_pm_tickets[n] = ticket;
   g_pm_high[n]    = ref;   // refreshed with the first tick's price
   g_pm_low[n]     = ref;
   g_pm_initSL[n]  = 0.0;   // filled from the position SL on first use
   g_pm_partial[n] = false;
}

// Modify a position's SL/TP with a TRADE_ACTION_SLTP request (MQL5 has no
// PositionModify builtin; SLTP is the documented action for open positions).
bool PM_SetSLTP(const long ticket, const double sl, const double tp)
{
   MqlTradeRequest req;
   MqlTradeResult  res;
   ZeroMemory(req);
   req.action   = TRADE_ACTION_SLTP;
   req.position = ticket;
   req.symbol   = _Symbol;
   req.sl       = sl;
   req.tp       = tp;
   return OrderSend(req, res);
}

void Manage()
{
   if (g_pm_magic == 0 || StringLen(g_pm_symbol) == 0)
      return;

   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   if (bid <= 0.0 || ask <= 0.0)
      return;

   for (int i = 0; i < PositionsTotal(); i++)
   {
      ulong ticket = PositionGetTicket(i);
      if (ticket == 0)
         continue;
      if (PositionGetString(POSITION_SYMBOL) != g_pm_symbol)
         continue;
      if ((ulong)PositionGetInteger(POSITION_MAGIC) != g_pm_magic)
         continue;

      bool   isLong = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY);
      double vol    = PositionGetDouble(POSITION_VOLUME);
      double entry  = PositionGetDouble(POSITION_PRICE_OPEN);
      double curSL  = PositionGetDouble(POSITION_SL);
      double tp     = PositionGetDouble(POSITION_TP);

      // Favorable reference: ask for a long, bid for a short.
      double ref = isLong ? ask : bid;

      int idx = PM_FindTicket(ticket);
      if (idx < 0)
      {
         PM_RegisterTicket(ticket, ref);
         idx = ArraySize(g_pm_tickets) - 1;
         if (curSL > 0.0)
            g_pm_initSL[idx] = curSL;   // first sight: the broker SL is the entry SL
      }
      else
      {
         if (isLong) { if (ref > g_pm_high[idx]) g_pm_high[idx] = ref; }
         else        { if (ref < g_pm_low[idx])  g_pm_low[idx]  = ref; }
         if (g_pm_initSL[idx] <= 0.0 && curSL > 0.0)
            g_pm_initSL[idx] = curSL;
      }

      ManagedPosition mp;
      mp.ticket          = (long)ticket;
      mp.isLong          = isLong;
      mp.volume          = vol;
      mp.entry           = entry;
      mp.initialSL       = g_pm_initSL[idx];
      mp.currentSL       = (curSL > 0.0) ? curSL : g_pm_initSL[idx];
      mp.highSinceEntry  = g_pm_high[idx];
      mp.lowSinceEntry   = g_pm_low[idx];
      mp.partialTaken    = g_pm_partial[idx];

      ManageSettings st;
      st.partialR         = g_pm_partialR;
      st.beR              = g_pm_beR;
      st.trailStartR      = g_pm_trailStartR;
      st.trailStepPrice   = g_pm_trailStep;
      st.partialFraction  = g_pm_partialFrac;
      st.lotStep         = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
      st.lotMin          = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);

      ManagePlan plan = DecideManagementPlan(mp, ref, st);
      if (plan.action == MGMT_NONE)
         continue;

      // 1) SL first: protect the remainder even if the partial close fails.
      if (plan.hasSL)
      {
         double newSL = NormalizeDouble(plan.newSL, g_pm_digits);
         bool sideOk  = isLong ? (newSL > mp.currentSL && newSL < ref)
                              : (newSL < mp.currentSL && newSL > ref);
         if (sideOk)
         {
            if (PM_SetSLTP((long)ticket, newSL, tp))
            {
               LogOrder("MANAGE_SL", StringFormat("ticket=%s SL %s -> %s (%s)",
                  IntegerToString((long)ticket),
                  DoubleToString(mp.currentSL, g_pm_digits),
                  DoubleToString(newSL, g_pm_digits), plan.reason));
            }
            else
               LogOrder("MANAGE_SL_FAILED", StringFormat("ticket=%s newSL=%s err=%d (%s)",
                  IntegerToString((long)ticket),
                  DoubleToString(newSL, g_pm_digits), GetLastError(), plan.reason));
         }
         else
            LogOrder("MANAGE_SL_SKIPPED", StringFormat(
               "ticket=%s newSL=%s currentSL=%s ref=%s (rounding/side)",
               IntegerToString((long)ticket),
               DoubleToString(newSL, g_pm_digits),
               DoubleToString(mp.currentSL, g_pm_digits),
               DoubleToString(ref, g_pm_digits)));
      }

      // 2) Partial close (close half of the volume at 2R).
      if (plan.hasPartial)
      {
         MqlTradeRequest preq;
         MqlTradeResult  pres;
         ZeroMemory(preq);
         preq.action        = TRADE_ACTION_DEAL;
         preq.symbol        = _Symbol;
         preq.volume        = plan.closeVolume;
         preq.position      = (long)ticket;
         preq.type          = isLong ? ORDER_TYPE_SELL : ORDER_TYPE_BUY;  // opposite
         preq.price         = isLong ? bid : ask;   // close at the correct side
         preq.deviation     = (ulong)g_pm_deviationPts;
         preq.magic         = g_pm_magic;
         preq.type_time     = ORDER_TIME_GTC;
         preq.type_filling  = PM_PickFillingMode();

         if (OrderSend(preq, pres) && (pres.retcode == TRADE_RETCODE_DONE || pres.retcode == TRADE_RETCODE_DONE_PARTIAL))
         {
            g_pm_partial[idx] = true;
            LogOrder("MANAGE_PARTIAL", StringFormat("ticket=%s closed partial %s (%s)",
               IntegerToString((long)ticket),
               DoubleToString(plan.closeVolume, 2), plan.reason));
         }
         else
            LogOrder("MANAGE_PARTIAL_FAILED", StringFormat("ticket=%s vol=%s retcode=%d (%s) (%s)",
               IntegerToString((long)ticket),
               DoubleToString(plan.closeVolume, 2), (int)pres.retcode,
               pres.comment, plan.reason));
      }
   }
}