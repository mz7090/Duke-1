//+------------------------------------------------------------------+
//|                                                  StateStore.mqh  |
//+------------------------------------------------------------------+
#property strict
#include "RuleProfile.mqh"

struct AccountState
{
   double   ChallengeStartBalance;
   datetime ChallengeStartDate;
   double   DayStartBalance;
   double   DayStartEquity;          // FIX: Added for Prop Firm rules
   int      DayStartYmd;             
   int      TradingDaysCompleted;
   int      LastTradingDayYmd;
   double   HighestSingleDayProfit;
   double   TotalPhaseProfit;
   double   TotalPhaseProfitDayStart;
   int      ConsecutiveLosses;
   int      TradesToday;
   bool     DailyLossLocked;
   bool     MaxLossBreached;
   bool     TargetHit;
};

class CStateStore
{
private:
   string       m_filename;
   AccountState m_state;

   int DateYmd(datetime t)
   {
      MqlDateTime s;
      TimeToStruct(t, s);
      return s.year * 10000 + s.mon * 100 + s.day;
   }

public:
   CStateStore() { m_filename = ""; ZeroMemory(m_state); }

   void Init(string symbol, long magic, ENUM_ACCOUNT_MODE mode)
   {
      m_filename = StringFormat("DukeDantalion_State_%s_%d_%d.txt", symbol, (int)magic, (int)mode);
      if(!Load())
      {
         ZeroMemory(m_state);
         double bal = AccountInfoDouble(ACCOUNT_BALANCE);
         double eq  = AccountInfoDouble(ACCOUNT_EQUITY);
         m_state.ChallengeStartBalance = bal;
         m_state.ChallengeStartDate    = TimeCurrent();
         m_state.DayStartBalance       = bal;
         m_state.DayStartEquity        = eq;
         m_state.DayStartYmd           = DateYmd(TimeCurrent());
         m_state.LastTradingDayYmd     = 0;
         Save();
      }
   }

   AccountState Get() { return m_state; }

   void RollDayIfNeeded()
   {
      int today = DateYmd(TimeCurrent());
      if(today != m_state.DayStartYmd)
      {
         double dayPnl = AccountInfoDouble(ACCOUNT_BALANCE) - m_state.DayStartBalance;
         if(dayPnl > m_state.HighestSingleDayProfit)
            m_state.HighestSingleDayProfit = dayPnl;
         
         m_state.DayStartBalance         = AccountInfoDouble(ACCOUNT_BALANCE);
         m_state.DayStartEquity          = AccountInfoDouble(ACCOUNT_EQUITY); // FIX
         m_state.DayStartYmd             = today;
         m_state.TradesToday             = 0;
         m_state.DailyLossLocked         = false;
         m_state.TotalPhaseProfitDayStart = m_state.TotalPhaseProfit;
         Save();
      }
   }

   void RegisterTradeOpened()
   {
      m_state.TradesToday++;
      Save();
   }

   void RegisterTradeResult(double closedPnl)
   {
      m_state.TotalPhaseProfit += closedPnl;
      if(closedPnl < 0)      m_state.ConsecutiveLosses++;
      else if(closedPnl > 0) m_state.ConsecutiveLosses = 0;

      int today = DateYmd(TimeCurrent());
      if(today != m_state.LastTradingDayYmd)
      {
         m_state.TradingDaysCompleted++;
         m_state.LastTradingDayYmd = today;
      }

      double dayPnl = AccountInfoDouble(ACCOUNT_BALANCE) - m_state.DayStartBalance;
      if(dayPnl > m_state.HighestSingleDayProfit)
         m_state.HighestSingleDayProfit = dayPnl;

      Save();
   }

   void SetDailyLossLocked(bool v) { m_state.DailyLossLocked = v; Save(); }
   void SetMaxLossBreached(bool v) { m_state.MaxLossBreached = v; Save(); }
   void SetTargetHit(bool v)       { m_state.TargetHit = v;       Save(); }

   void ResetChallenge()
   {
      ZeroMemory(m_state);
      double bal = AccountInfoDouble(ACCOUNT_BALANCE);
      double eq  = AccountInfoDouble(ACCOUNT_EQUITY);
      m_state.ChallengeStartBalance = bal;
      m_state.ChallengeStartDate    = TimeCurrent();
      m_state.DayStartBalance       = bal;
      m_state.DayStartEquity        = eq;
      m_state.DayStartYmd           = DateYmd(TimeCurrent());
      Save();
   }

   bool Save()
   {
      int h = FileOpen(m_filename, FILE_WRITE | FILE_TXT | FILE_ANSI);
      if(h == INVALID_HANDLE) return false;

      FileWriteString(h, StringFormat(
         "%.2f|%d|%.2f|%d|%d|%d|%.2f|%.2f|%d|%d|%d|%d|%d|%.2f|%.2f\n",
         m_state.ChallengeStartBalance, (int)m_state.ChallengeStartDate,
         m_state.DayStartBalance,       m_state.DayStartYmd,
         m_state.TradingDaysCompleted,  m_state.LastTradingDayYmd,
         m_state.HighestSingleDayProfit, m_state.TotalPhaseProfit,
         m_state.ConsecutiveLosses,     m_state.TradesToday,
         m_state.DailyLossLocked ? 1 : 0,
         m_state.MaxLossBreached ? 1 : 0,
         m_state.TargetHit ? 1 : 0,
         m_state.TotalPhaseProfitDayStart,
         m_state.DayStartEquity));
      FileClose(h);
      return true;
   }

   bool Load()
   {
      if(!FileIsExist(m_filename)) return false;
      int h = FileOpen(m_filename, FILE_READ | FILE_TXT | FILE_ANSI);
      if(h == INVALID_HANDLE) return false;

      string line = FileReadString(h);
      FileClose(h);
      
      string parts[];
      int n = StringSplit(line, '|', parts);
      if(n < 13) return false;

      m_state.ChallengeStartBalance  = StringToDouble(parts[0]);
      m_state.ChallengeStartDate     = (datetime)StringToInteger(parts[1]);
      m_state.DayStartBalance        = StringToDouble(parts[2]);
      m_state.DayStartYmd            = (int)StringToInteger(parts[3]);
      m_state.TradingDaysCompleted   = (int)StringToInteger(parts[4]);
      m_state.LastTradingDayYmd      = (int)StringToInteger(parts[5]);
      m_state.HighestSingleDayProfit = StringToDouble(parts[6]);
      m_state.TotalPhaseProfit       = StringToDouble(parts[7]);
      m_state.ConsecutiveLosses      = (int)StringToInteger(parts[8]);
      m_state.TradesToday            = (int)StringToInteger(parts[9]);
      m_state.DailyLossLocked        = (StringToInteger(parts[10]) == 1);
      m_state.MaxLossBreached        = (StringToInteger(parts[11]) == 1);
      m_state.TargetHit              = (StringToInteger(parts[12]) == 1);
      m_state.TotalPhaseProfitDayStart = (n >= 14) ? StringToDouble(parts[13]) : m_state.TotalPhaseProfit;
      m_state.DayStartEquity         = (n >= 15) ? StringToDouble(parts[14]) : m_state.DayStartBalance; // FIX backwards logic
      
      return true;
   }
};
