//+------------------------------------------------------------------+
//|                                                  StateStore.mqh  |
//|  Persists challenge/day tracking to a file so a terminal crash   |
//|  or EA restart never loses the reference points that all         |
//|  prop-firm math depends on (day-start balance, challenge-start   |
//|  balance, trading-day count, consecutive losses, etc.)           |
//+------------------------------------------------------------------+
#property strict
#include "RuleProfile.mqh"

struct AccountState
{
   double   ChallengeStartBalance;
   datetime ChallengeStartDate;
   double   DayStartBalance;
   int      DayStartYmd;             // YYYYMMDD (server time) this DayStartBalance belongs to
   int      TradingDaysCompleted;
   int      LastTradingDayYmd;
   double   HighestSingleDayProfit;
   double   TotalPhaseProfit;        // sum of closed PnL since challenge/reset start
   double   TotalPhaseProfitDayStart;// snapshot of TotalPhaseProfit taken at the last day roll,
                                     // i.e. profit from all PRIOR days only (excludes today's
                                     // closes) - needed so the consistency check doesn't double
                                     // count today's already-registered closed trades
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

   //--- one file per symbol + magic + mode, so switching mode never mixes state
   void Init(string symbol, long magic, ENUM_ACCOUNT_MODE mode)
   {
      m_filename = StringFormat("DukeDantalion_State_%s_%d_%d.txt",
                                 symbol, (int)magic, (int)mode);
      if(!Load())
      {
         ZeroMemory(m_state);
         double bal = AccountInfoDouble(ACCOUNT_BALANCE);
         m_state.ChallengeStartBalance = bal;
         m_state.ChallengeStartDate    = TimeCurrent();
         m_state.DayStartBalance       = bal;
         m_state.DayStartYmd           = DateYmd(TimeCurrent());
         m_state.LastTradingDayYmd     = 0;
         Save();
      }
   }

   AccountState Get() { return m_state; }

   //--- call once per tick/bar; rolls the daily reference forward on server-day change
   void RollDayIfNeeded()
   {
      int today = DateYmd(TimeCurrent());
      if(today != m_state.DayStartYmd)
      {
         double dayPnl = AccountInfoDouble(ACCOUNT_BALANCE) - m_state.DayStartBalance;
         if(dayPnl > m_state.HighestSingleDayProfit)
            m_state.HighestSingleDayProfit = dayPnl;

         m_state.DayStartBalance         = AccountInfoDouble(ACCOUNT_BALANCE);
         m_state.DayStartYmd            = today;
         m_state.TradesToday            = 0;
         m_state.DailyLossLocked        = false;
         m_state.TotalPhaseProfitDayStart = m_state.TotalPhaseProfit; // snapshot BEFORE today's closes
         Save();
      }
   }

   //--- call the moment a new position is confirmed opened, so MaxTradesPerDay
   //--- is attributed to the day the trade was actually ENTERED, not the day it
   //--- happens to close on (a trade opened before midnight and closed after it
   //--- would otherwise never count against the day it was opened)
   void RegisterTradeOpened()
   {
      m_state.TradesToday++;
      Save();
   }

   //--- call when a position with our magic/symbol closes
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

   //--- manual reset, e.g. after buying/resetting a new challenge
   void ResetChallenge()
   {
      ZeroMemory(m_state);
      double bal = AccountInfoDouble(ACCOUNT_BALANCE);
      m_state.ChallengeStartBalance = bal;
      m_state.ChallengeStartDate    = TimeCurrent();
      m_state.DayStartBalance       = bal;
      m_state.DayStartYmd           = DateYmd(TimeCurrent());
      Save();
   }

   bool Save()
   {
      int h = FileOpen(m_filename, FILE_WRITE | FILE_TXT | FILE_ANSI);
      if(h == INVALID_HANDLE) return false;

      FileWriteString(h, StringFormat(
         "%.2f|%d|%.2f|%d|%d|%d|%.2f|%.2f|%d|%d|%d|%d|%d|%.2f\n",
         m_state.ChallengeStartBalance, (int)m_state.ChallengeStartDate,
         m_state.DayStartBalance,       m_state.DayStartYmd,
         m_state.TradingDaysCompleted,  m_state.LastTradingDayYmd,
         m_state.HighestSingleDayProfit, m_state.TotalPhaseProfit,
         m_state.ConsecutiveLosses,     m_state.TradesToday,
         m_state.DailyLossLocked ? 1 : 0,
         m_state.MaxLossBreached ? 1 : 0,
         m_state.TargetHit ? 1 : 0,
         m_state.TotalPhaseProfitDayStart));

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
      //--- backward-compatible: older state files (13 columns) predate this field.
      //--- Fall back to the current TotalPhaseProfit so the very next day-roll
      //--- takes a fresh, correct snapshot instead of leaving it at 0.
      m_state.TotalPhaseProfitDayStart = (n >= 14) ? StringToDouble(parts[13]) : m_state.TotalPhaseProfit;
      return true;
   }
};
