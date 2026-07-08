//+------------------------------------------------------------------+
//|                                                MarketFilter.mqh  |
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

   bool SpreadOk(double maxMultiplier)
   {
      int n = ArraySize(m_spreadHistory);
      if(n < 10) return true; 

      double avg = AverageSpreadPoints();
      double cur = CurrentSpreadPoints();
      if(avg <= 0) return true;
      return (cur <= avg * maxMultiplier);
   }

   bool SessionOk(int startHour, int endHour)
   {
      if(startHour == endHour) return true;
      MqlDateTime t;
      TimeToStruct(TimeCurrent(), t);
      int h = t.hour;
      
      if(startHour < endHour) return (h >= startHour && h < endHour);
      else return (h >= startHour || h < endHour);
   }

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
            // FIX: Ensure CalendarEventById actually succeeds
            if(!CalendarEventById(values[i].event_id, ev)) continue; 
            if(ev.importance >= minImpact) return true;
         }
      }
      return false;
   }
};
