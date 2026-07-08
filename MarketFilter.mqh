//+------------------------------------------------------------------+
//|                                                MarketFilter.mqh  |
//|  Execution-quality gate, independent from the signal engine:     |
//|    1) Spread filter   - reject entries when spread is abnormally |
//|                         wide vs its own recent average           |
//|    2) Session filter  - restrict trading to a server-time window |
//|                         (e.g. London/NY overlap for gold)        |
//|    3) News filter     - block entries around high-impact events  |
//|                         using MT5's built-in economic calendar   |
//+------------------------------------------------------------------+
#property strict

class CMarketFilter
{
private:
   string m_symbol;
   double m_spreadHistory[];
   int    m_maxHistory;

public:
   void Init(string symbol, int maxHistory = 30)
   {
      m_symbol     = symbol;
      m_maxHistory = maxHistory;
      ArrayResize(m_spreadHistory, 0);
   }

   //--- call once per tick so the rolling average stays current
   void UpdateSpreadHistory()
   {
      double point  = SymbolInfoDouble(m_symbol, SYMBOL_POINT);
      double ask    = SymbolInfoDouble(m_symbol, SYMBOL_ASK);
      double bid    = SymbolInfoDouble(m_symbol, SYMBOL_BID);
      if(point <= 0) return;
      double spreadPts = (ask - bid) / point;

      int n = ArraySize(m_spreadHistory);
      if(n >= m_maxHistory)
      {
         for(int i = 0; i < n - 1; i++) m_spreadHistory[i] = m_spreadHistory[i + 1];
         m_spreadHistory[n - 1] = spreadPts;
      }
      else
      {
         ArrayResize(m_spreadHistory, n + 1);
         m_spreadHistory[n] = spreadPts;
      }
   }

   double CurrentSpreadPoints()
   {
      int n = ArraySize(m_spreadHistory);
      return (n > 0) ? m_spreadHistory[n - 1] : 0.0;
   }

   double AverageSpreadPoints()
   {
      int n = ArraySize(m_spreadHistory);
      if(n == 0) return 0.0;
      double sum = 0.0;
      for(int i = 0; i < n; i++) sum += m_spreadHistory[i];
      return sum / n;
   }

   //--- true = spread is acceptable, false = too wide (news spike, rollover, low liquidity)
   bool SpreadOk(double maxMultiplier)
   {
      int n = ArraySize(m_spreadHistory);
      if(n < 10) return true; // not enough history yet, don't block on day 1

      double avg = AverageSpreadPoints();
      double cur = CurrentSpreadPoints();
      if(avg <= 0) return true;
      return (cur <= avg * maxMultiplier);
   }

   //--- true = current server hour is inside the allowed trading window
   //--- handles overnight windows too (e.g. start=22, end=6)
   bool SessionOk(int startHour, int endHour)
   {
      if(startHour == endHour) return true; // 0-length window = filter disabled
      MqlDateTime t;
      TimeToStruct(TimeCurrent(), t);
      int h = t.hour;
      if(startHour < endHour)
         return (h >= startHour && h < endHour);
      else
         return (h >= startHour || h < endHour); // wraps past midnight
   }

   //--- true = a high-impact event is inside the +/- buffer window right now
   //--- checks USD by default since gold is USD-driven; extend currencies[] if needed
   bool NewsBlackoutActive(int bufferMinutes, ENUM_CALENDAR_EVENT_IMPORTANCE minImpact)
   {
      if(bufferMinutes <= 0) return false;

      datetime now  = TimeCurrent();
      datetime from = now - bufferMinutes * 60;
      datetime to   = now + bufferMinutes * 60;

      string currencies[] = {"USD"};

      for(int c = 0; c < ArraySize(currencies); c++)
      {
         MqlCalendarValue values[];
         if(!CalendarValueHistory(values, from, to, NULL, currencies[c]))
            continue;

         for(int i = 0; i < ArraySize(values); i++)
         {
            MqlCalendarEvent ev;
            if(!CalendarEventById(values[i].event_id, ev)) continue;
            if(ev.importance >= minImpact) return true;
         }
      }
      return false;
   }
};
