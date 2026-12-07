// Diagnostics.mqh — Task 7 diagnostics layer.
//
// Writes one CSV row per gate evaluation (and per lifecycle/order event) under
// MQL5/Files/ with an EA-name prefix, plus a one-line entry in the Experts log.
// The CSV header is written when the file is created/empty; subsequent runs append
// (header not duplicated). The row carries every GateRecord field plus the
// short-circuit reason (the record's human-readable `detail`; the engine/strategy
// always populate it on a failing/no-trade path, and the strategy adds an explicit
// Lifecycle/NoEntry record when a bar would otherwise have no reason).
//
// Pure file/log logic: no broker, no account, no terminal trading calls. The EA
// initialises it once in OnInit; the test initialises it with a fresh file name.
//
// MQL5 notes: structs carry no member functions in this codebase's style, so these
// are free functions. File paths are relative (MQL5/Files). FileWrite is given a
// single pre-escaped CSV string so the delimiter is never ambiguous; the explicit
// CRLF is the record separator (if a build also appends one, the extra blank line
// is harmless and the row counter/reader skip empty lines).

#include "StrategyTypes.mqh"

#define DIAG_EA_PREFIX     "MTFICT_"
#define DIAG_DEFAULT_FILE  "MTFICT_gates.csv"
// time, timeframe, stage, gate, measured, threshold, pass, short-circuit reason
#define DIAG_HEADER "time,timeframe,stage,gate,value,threshold,passed,short_circuit_reason"

string g_diag_file   = DIAG_DEFAULT_FILE;
bool   g_diag_inited = false;
int    g_diag_rows   = 0;

// ---------------------------------------------------------------------------
// CSV escaping: quote a field when it contains a comma, quote, CR or LF, and
// double any embedded quotes. The value/threshold/pass columns are numeric and
// need no escaping.
// ---------------------------------------------------------------------------
string CsvEscape(const string s)
{
   const int n = StringLen(s);
   bool need = false;
   for (int i = 0; i < n; i++)
   {
      string c = StringSubstr(s, i, 1);
      if (c == "," || c == "\"" || c == "\r" || c == "\n")
      {
         need = true;
         break;
      }
   }
   if (!need)
      return s;

   string out = "\"";
   for (int i = 0; i < n; i++)
   {
      string c = StringSubstr(s, i, 1);
      if (c == "\"")
         out += "\"\"";
      else
         out += c;
   }
   out += "\"";
   return out;
}

string DiagTime(const datetime t)
{
   return TimeToString(t, TIME_DATE | TIME_SECONDS);
}

// ---------------------------------------------------------------------------
// DiagnosticsInit — set the CSV file (relative to MQL5/Files) and create/write
// the header if the file is new or empty. Returns false if the file cannot be
// opened, which the EA treats as a fatal init error (fail-closed diagnostics).
// ---------------------------------------------------------------------------
bool DiagnosticsInit(const string fileName = DIAG_DEFAULT_FILE)
{
   g_diag_file   = fileName;
   g_diag_rows   = 0;
   g_diag_inited = true;

   int h = FileOpen(g_diag_file, FILE_READ | FILE_WRITE);
   if (h == INVALID_HANDLE)
   {
      Print("DiagnosticsInit: cannot open ", g_diag_file, " err=", GetLastError());
      g_diag_inited = false;
      return false;
   }

   ulong size = FileSize(h);
   if (size == 0)
   {
      // Fresh file: write the header exactly once. FileWriteString writes the
      // string verbatim (no auto CRLF), so the explicit "\r\n" is the single
      // record terminator.
      FileSeek(h, 0, SEEK_SET);
      bool ok = (FileWriteString(h, DIAG_HEADER + "\r\n") > 0);
      FileFlush(h);
      FileClose(h);
      if (!ok)
      {
         Print("DiagnosticsInit: cannot write header to ", g_diag_file, " err=", GetLastError());
         g_diag_inited = false;
         return false;
      }
      return true;
   }

   // Non-empty: verify the first line is the header. Never silently append to a
   // headerless file (a leftover/collision temp file would otherwise produce
   // headerless rows) — fail closed so the caller/test sees the problem.
   FileClose(h);
   int rh = FileOpen(g_diag_file, FILE_READ | FILE_TXT);
   if (rh == INVALID_HANDLE)
   {
      Print("DiagnosticsInit: cannot re-open ", g_diag_file,
            " to verify header err=", GetLastError());
      g_diag_inited = false;
      return false;
   }
   string firstLine = FileReadString(rh);
   FileClose(rh);

   if (StringFind(firstLine, DIAG_HEADER) != 0)
   {
      Print("DiagnosticsInit: ", g_diag_file,
            " is not empty and does not start with the CSV header; refusing to append "
            "(fail closed). First line: ", firstLine);
      g_diag_inited = false;
      return false;
   }
   return true;
}

string DiagnosticsHeader()
{
   return DIAG_HEADER;
}

string DiagnosticsPath()
{
   return g_diag_file;
}

int DiagnosticsRowsWritten()
{
   return g_diag_rows;
}

// Append one pre-escaped CSV row. Returns false if logging is unavailable (the
// caller logs the failure; diagnostics must never block trading silently, but a
// failed CSV write is reported to the Experts log by the caller/LogGate).
bool AppendGateRow(const GateRecord &r)
{
   if (!g_diag_inited)
   {
      if (!DiagnosticsInit(DIAG_DEFAULT_FILE))
         return false;
   }

   string row = DiagTime(r.time) + "," +
                CsvEscape(r.timeframe) + "," +
                CsvEscape(r.stage) + "," +
                CsvEscape(r.gate) + "," +
                DoubleToString(r.value, 8) + "," +
                DoubleToString(r.threshold, 8) + "," +
                (r.passed ? "1" : "0") + "," +
                CsvEscape(r.detail);

   int h = FileOpen(g_diag_file, FILE_READ | FILE_WRITE);
   if (h == INVALID_HANDLE)
   {
      Print("Diagnostics: cannot open ", g_diag_file, " for append err=", GetLastError());
      return false;
   }

   FileSeek(h, 0, SEEK_END);
   // FileWriteString writes the row verbatim; the explicit "\r\n" is the only
   // record terminator (no text-mode auto-newline, no doubled CRLF).
   bool ok = (FileWriteString(h, row + "\r\n") > 0);
   if (ok)
      FileFlush(h);
   FileClose(h);

   if (ok)
      g_diag_rows++;
   else
      Print("Diagnostics: failed to append row for ", r.stage, "/", r.gate,
            " err=", GetLastError());
   return ok;
}

// ---------------------------------------------------------------------------
// LogGate — the brief's interface: append one CSV row and write the Experts log.
// Returns nothing (void) to match the brief; the row counter/append bool are
// exposed via DiagnosticsRowsWritten()/AppendGateRow for the test.
// ---------------------------------------------------------------------------
void LogGate(const GateRecord &r)
{
   AppendGateRow(r);
   Print("[DIAG] ", DiagTime(r.time), " ", r.timeframe, " ", r.stage, "/", r.gate,
         " value=", DoubleToString(r.value, 8),
         " threshold=", DoubleToString(r.threshold, 8),
         " pass=", (r.passed ? "1" : "0"),
         " detail=", r.detail);
}

// Log a lifecycle/signal event (stage "Lifecycle"). `passed` is true for events;
// failures are represented by the caller passing false with the reason in detail.
void LogLifecycle(const string event, const string detail)
{
   GateRecord r;
   r.stage     = "Lifecycle";
   r.gate      = event;
   r.value     = 0.0;
   r.threshold = 0.0;
   r.passed    = true;
   r.detail    = detail;
   r.timeframe = "EA";
   r.time      = TimeCurrent();
   LogGate(r);
}

// Log an order/signal event (stage "Order").
void LogOrder(const string event, const string detail)
{
   GateRecord r;
   r.stage     = "Order";
   r.gate      = event;
   r.value     = 0.0;
   r.threshold = 0.0;
   r.passed    = true;
   r.detail    = detail;
   r.timeframe = "EA";
   r.time      = TimeCurrent();
   LogGate(r);
}