// BiasEngine.mqh — H4/H1 market structure bias and the agreement gate (Task 2).
//
// A bias is VALID when we have enough confirmed swings to read structure. It is
// DIRECTIONAL (DIR_BUY / DIR_SELL) only when the structure shows both HH/HL
// (bullish) or both LH/LL (bearish). A valid but mixed structure (e.g. HH but a
// lower low) is valid=true with dir=DIR_NONE: we know there is structure, but it
// does not commit to a direction, so the agreement gate must BLOCK. That third
// state is why Bias carries a direction enum and not a bool (see ledger ruling).

#include "SwingDetector.mqh"

struct Bias
{
   bool    valid;            // enough swings to read structure
   ENUM_DIR dir;             // DIR_BUY / DIR_SELL / DIR_NONE (valid but mixed)
   string  reason;           // why, for the audit log
   double  lastSwingPrice;   // most recent swing price, regardless of type

   bool bullish() const { return dir == DIR_BUY;  }
   bool bearish() const { return dir == DIR_SELL; }
   bool neutral() const { return dir == DIR_NONE; }
};

// Reads structure from confirmed swings, newest-first, looking for the most recent
// two swing lows and the most recent two swing highs.
bool ComputeBias(const Swing &swings[], Bias &out)
{
   out.valid = false;
   out.dir   = DIR_NONE;
   out.reason= "";
   out.lastSwingPrice = 0.0;

   int n = ArraySize(swings);
   if (n < 2)
      return false;

   double l1 = 0, l2 = 0, h1 = 0, h2 = 0;
   int nl = 0, nh = 0;

   for (int i = n - 1; i >= 0; i--)        // newest -> oldest
   {
      if (i == n - 1)
         out.lastSwingPrice = swings[i].price;   // newest swing by array order
      if (swings[i].isHigh)
      {
         if (nh == 0)      h1 = swings[i].price;
         else if (nh == 1) { h2 = swings[i].price; }
         nh++;
      }
      else
      {
         if (nl == 0)      l1 = swings[i].price;
         else if (nl == 1) { l2 = swings[i].price; }
         nl++;
      }
      if (nl >= 2 && nh >= 2)
         break;
   }

   if (nl < 2 || nh < 2)
   {
      out.valid = false;
      out.reason = StringFormat("not enough swings: need >=2 lows and >=2 highs (got %d lows, %d highs)",
                               nl, nh);
      return false;
   }

   bool hl = (l1 > l2);   // latest low above the prior low = higher low
   bool hh = (h1 > h2);   // latest high above the prior high = higher high
   bool ll = (l1 < l2);
   bool lh = (h1 < h2);

   if (hl && hh)
   {
      out.valid = true;
      out.dir   = DIR_BUY;
      out.reason = "HL+HH";
   }
   else if (ll && lh)
   {
      out.valid = true;
      out.dir   = DIR_SELL;
      out.reason = "LL+LH";
   }
   else
   {
      out.valid = true;
      out.dir   = DIR_NONE;
      out.reason = "mixed structure";
   }
   return true;
}

// The H4/H1 agreement gate. Allowed only when BOTH biases are valid and directional
// and they agree. On any failure, `why` carries both biases so the log shows what
// the two timeframes actually said.
bool BiasAgrees(const Bias &h4, const Bias &h1, bool &allowed, string &why)
{
   allowed = false;

   if (!h4.valid || !h1.valid)
   {
      why = StringFormat("invalid bias: H4 valid=%d (%s); H1 valid=%d (%s)",
                         h4.valid ? 1 : 0, h4.reason,
                         h1.valid ? 1 : 0, h1.reason);
      return false;
   }

   if (h4.neutral() || h1.neutral())
   {
      why = StringFormat("mixed structure: H4=%s(%s); H1=%s(%s)",
                         DirToString(h4.dir), h4.reason,
                         DirToString(h1.dir), h1.reason);
      return false;
   }

   if (h4.dir == h1.dir)
   {
      allowed = true;
      why = StringFormat("both %s", DirToString(h4.dir));
      return true;
   }

   why = StringFormat("conflict: H4 %s / H1 %s", DirToString(h4.dir), DirToString(h1.dir));
   return false;
}
