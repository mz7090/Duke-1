//+------------------------------------------------------------------+
//|                                                 TradeLogger.mqh  |
//|  Appends one CSV row per CLOSED trade, capturing both the entry  |
//|  context (what the signal engine saw) and the outcome, so it's   |
//|  possible to later analyze which regime/pattern/score combos are |
//|  actually profitable instead of guessing from equity curve alone.|
//+------------------------------------------------------------------+
#property strict

struct TradeLogEntry
{
   ulong    PositionTicket;
   datetime CloseTime;
   string   Symbol;
   string   Mode;
   string   Direction;      // "BUY" / "SELL"
   string   PatternName;
   int      Confluence;
   int      TrendScore;
   double   ZoneQuality;    // trigger zone height in ATR units (OB/FVG size proxy, replaces the old ADX field)
   double   EntryPrice;
   double   Sl;
   double   Tp1;
   double   Tp2;
   double   TpFinal;
   double   Volume;
   double   Profit;
   double   RMultiple;      // profit / initial risk amount
   string   Result;         // "WIN" / "LOSS" / "BE"
   bool     IsPartial;      // true = TP1 partial close row, false = final close of the position
};

class CTradeLogger
{
private:
   string m_filename;

   string HeaderLine()
   {
      return "PositionTicket,CloseTime,Symbol,Mode,Direction,PatternName,Confluence,TrendScore,ZoneQuality,"
             "EntryPrice,SL,TP1,TP2,TpFinal,Volume,Profit,RMultiple,Result,IsPartial";
   }

   string ToLine(TradeLogEntry &e)
   {
      return StringFormat("%I64u,%s,%s,%s,%s,%s,%d,%d,%.2f,%.5f,%.5f,%.5f,%.5f,%.5f,%.2f,%.2f,%.2f,%s,%s",
         e.PositionTicket,
         TimeToString(e.CloseTime, TIME_DATE | TIME_SECONDS),
         e.Symbol, e.Mode, e.Direction, e.PatternName,
         e.Confluence, e.TrendScore, e.ZoneQuality,
         e.EntryPrice, e.Sl, e.Tp1, e.Tp2, e.TpFinal,
         e.Volume, e.Profit, e.RMultiple, e.Result,
         e.IsPartial ? "PARTIAL" : "FINAL");
   }

public:
   void Init(string symbol, long magic)
   {
      m_filename = StringFormat("DukeDantalion_TradeLog_%s_%d.csv", symbol, (int)magic);
   }

   void LogTrade(TradeLogEntry &e)
   {
      int h;
      bool isNew = !FileIsExist(m_filename);

      if(isNew)
      {
         h = FileOpen(m_filename, FILE_WRITE | FILE_TXT | FILE_ANSI);
         if(h == INVALID_HANDLE) return;
         FileWriteString(h, HeaderLine() + "\n");
      }
      else
      {
         h = FileOpen(m_filename, FILE_READ | FILE_WRITE | FILE_TXT | FILE_ANSI);
         if(h == INVALID_HANDLE) return;
         FileSeek(h, 0, SEEK_END);
      }

      FileWriteString(h, ToLine(e) + "\n");
      FileClose(h);
   }
};
