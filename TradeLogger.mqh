//+------------------------------------------------------------------+
//|                                                  TradeLogger.mqh |
//+------------------------------------------------------------------+
#property strict

struct TradeLogEntry {
   ulong    PositionTicket;
   datetime CloseTime;
   string   Symbol;
   string   Mode;
   string   Direction;
   string   PatternName;
   int      Confluence;
   int      TrendScore;
   double   ZoneQuality;
   double   EntryPrice;
   double   Sl;
   double   Tp1;
   double   Tp2;
   double   TpFinal;
   double   Volume;
   double   Profit;
   double   RMultiple;
   string   Result;
   bool     IsPartial;
};

class CTradeLogger {
private:
   string m_fileName;

public:
   void Init(string sym, long magic) {
      m_fileName = StringFormat("DukeDantalion_TradeLog_%s_%d.csv", sym, (int)magic);
      if(!FileIsExist(m_fileName)) {
         int h = FileOpen(m_fileName, FILE_WRITE | FILE_CSV | FILE_ANSI, ',');
         if(h != INVALID_HANDLE) {
            FileWrite(h, "PositionTicket", "CloseTime", "Symbol", "Mode", "Direction", "PatternName", 
                         "Confluence", "TrendScore", "ZoneQuality", "EntryPrice", "Sl", "Tp1", "Tp2", 
                         "TpFinal", "Volume", "Profit", "RMultiple", "Result", "IsPartial");
            FileClose(h);
         }
      }
   }
   
   void LogTrade(const TradeLogEntry &log) {
      int h = FileOpen(m_fileName, FILE_READ | FILE_WRITE | FILE_CSV | FILE_ANSI, ',');
      if(h != INVALID_HANDLE) {
         FileSeek(h, 0, SEEK_END);
         FileWrite(h, IntegerToString(log.PositionTicket), TimeToString(log.CloseTime), log.Symbol, log.Mode, 
                      log.Direction, log.PatternName, IntegerToString(log.Confluence), IntegerToString(log.TrendScore), 
                      DoubleToString(log.ZoneQuality, 2), DoubleToString(log.EntryPrice, 5), DoubleToString(log.Sl, 5), 
                      DoubleToString(log.Tp1, 5), DoubleToString(log.Tp2, 5), DoubleToString(log.TpFinal, 5), 
                      DoubleToString(log.Volume, 2), DoubleToString(log.Profit, 2), DoubleToString(log.RMultiple, 2), 
                      log.Result, log.IsPartial ? "PARTIAL" : "FINAL");
         FileClose(h);
      }
   }
};
