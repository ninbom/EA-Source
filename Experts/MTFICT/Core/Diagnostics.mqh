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

// Build the header into a fresh file. Any partial/BOM-only content is removed
// first so the header is the only thing in the file. Uses text mode (FILE_TXT):
// a text-mode create round-trips without leaving a BOM prefix (the BOM-only
// case is what previously tripped the header check on a freshly-created file).
bool DiagWriteHeader(const string fileName)
{
   FileDelete(fileName);
   int h = FileOpen(fileName, FILE_WRITE | FILE_TXT);
   if (h == INVALID_HANDLE)
   {
      Print("DiagnosticsInit: cannot create ", fileName, " err=", GetLastError());
      return false;
   }
   bool ok = (FileWriteString(h, DIAG_HEADER + "\r\n") > 0);
   FileFlush(h);
   FileClose(h);
   if (!ok)
      Print("DiagnosticsInit: cannot write header to ", fileName, " err=", GetLastError());
   return ok;
}

// True if the first text line is the CSV header, tolerating a 2-byte BOM that
// may prefix it (the header then starts at offset 2). No literal BOM needed.
bool DiagFirstLineIsHeader(const string firstLine)
{
   if (StringFind(firstLine, DIAG_HEADER) == 0)
      return true;
   // BOM-prefixed header: skip the 2-byte prefix and compare the rest.
   if (StringLen(firstLine) > StringLen(DIAG_HEADER)
       && StringSubstr(firstLine, 2, StringLen(DIAG_HEADER)) == DIAG_HEADER)
      return true;
   return false;
}

// ---------------------------------------------------------------------------
// DiagnosticsInit — set the CSV file (relative to MQL5/Files) and create/write
// the header if the file is new, empty, or holds only a BOM. Returns false if
// the file cannot be opened/written, which the EA treats as a fatal init error
// (fail-closed diagnostics). A non-empty file that does not start with the
// header is still rejected (fail closed) — that is the real "leftover
// headerless file" case.
// ---------------------------------------------------------------------------
bool DiagnosticsInit(const string fileName = DIAG_DEFAULT_FILE)
{
   g_diag_file   = fileName;
   g_diag_rows   = 0;
   g_diag_inited = true;

   // Determine existing size without creating anything (READ only, no FILE_WRITE
   // so a missing file is not created here — creating happens in DiagWriteHeader
   // with an explicit text-mode write).
   int hb = FileOpen(fileName, FILE_READ | FILE_BIN);
   ulong size = 0;
   if (hb != INVALID_HANDLE)
   {
      size = FileSize(hb);
      FileClose(hb);
   }

   // size 0 (missing/empty) or 2 (a UTF-16LE BOM-only file, which MQL5 can leave
   // on a file it created) -> rebuild with the header exactly once.
   if (size == 0 || size == 2)
      return DiagWriteHeader(fileName);

   // Non-empty: verify the first line is the header. Never silently append to a
   // headerless file (a leftover/collision temp file would otherwise produce
   // headerless rows) — fail closed so the caller/test sees the problem.
   int rh = FileOpen(fileName, FILE_READ | FILE_TXT);
   if (rh == INVALID_HANDLE)
   {
      Print("DiagnosticsInit: cannot re-open ", g_diag_file,
            " to verify header err=", GetLastError());
      g_diag_inited = false;
      return false;
   }
   string firstLine = FileReadString(rh);
   FileClose(rh);

   if (!DiagFirstLineIsHeader(firstLine))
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