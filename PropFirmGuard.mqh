//+------------------------------------------------------------------+
//|                                               PropFirmGuard.mqh  |
//|  Central gatekeeper: every new entry MUST pass through           |
//|  CheckBeforeEntry() first. Behaviour changes automatically       |
//|  based on which RuleProfile is active - no other code should     |
//|  hardcode a loss/target percentage.                              |
//+------------------------------------------------------------------+
#property strict
#include "RuleProfile.mqh"
#include "StateStore.mqh"

enum ENUM_GUARD_RESULT
{
   GUARD_OK,
   GUARD_BLOCK_DAILY_LOSS,
   GUARD_BLOCK_MAX_LOSS,
   GUARD_BLOCK_TARGET_HIT,
   GUARD_BLOCK_CONSISTENCY,
   GUARD_BLOCK_MAX_TRADES,
   GUARD_BLOCK_CONSECUTIVE_LOSSES
};

class CPropFirmGuard
{
private:
   RuleProfile   m_profile;
   CStateStore  *m_store;

public:
   void Init(RuleProfile &profile, CStateStore *store)
   {
      m_profile = profile;
      m_store   = store;
   }

   RuleProfile GetProfile() { return m_profile; }
   double RiskPerTradePct() { return m_profile.RiskPerTradePct; }

   //--- call before evaluating any new entry signal
   ENUM_GUARD_RESULT CheckBeforeEntry()
   {
      m_store.RollDayIfNeeded();
      AccountState st = m_store.Get();
      double equity = AccountInfoDouble(ACCOUNT_EQUITY);

      //--- max loss: static floor from challenge-start balance, includes floating PnL
      if(m_profile.EnforceMaxLoss)
      {
         double floor = st.ChallengeStartBalance * (1.0 - m_profile.MaxTotalLossPct / 100.0);
         if(equity <= floor)
         {
            m_store.SetMaxLossBreached(true);
            return GUARD_BLOCK_MAX_LOSS;
         }
      }
      if(st.MaxLossBreached) return GUARD_BLOCK_MAX_LOSS;

      //--- daily loss: from day-start balance, includes floating PnL
      if(m_profile.EnforceDailyLoss)
      {
         double dailyFloor = st.DayStartBalance * (1.0 - m_profile.MaxDailyLossPct / 100.0);
         if(equity <= dailyFloor)
         {
            m_store.SetDailyLossLocked(true);
            return GUARD_BLOCK_DAILY_LOSS;
         }
      }
      if(st.DailyLossLocked) return GUARD_BLOCK_DAILY_LOSS;

      //--- profit target: stop opening new trades once reached (prevents overtrading past pass)
      if(m_profile.StopOnTargetHit && m_profile.ProfitTargetPct > 0.0)
      {
         double targetAmt = st.ChallengeStartBalance * (m_profile.ProfitTargetPct / 100.0);
         if(st.TotalPhaseProfit >= targetAmt)
         {
            m_store.SetTargetHit(true);
            return GUARD_BLOCK_TARGET_HIT;
         }
      }
      if(st.TargetHit) return GUARD_BLOCK_TARGET_HIT;

      //--- max trades per day
      if(m_profile.MaxTradesPerDay > 0 && st.TradesToday >= m_profile.MaxTradesPerDay)
         return GUARD_BLOCK_MAX_TRADES;

      //--- circuit breaker: consecutive losses
      if(m_profile.MaxConsecutiveLosses > 0 && st.ConsecutiveLosses >= m_profile.MaxConsecutiveLosses)
         return GUARD_BLOCK_CONSECUTIVE_LOSSES;

      //--- consistency rule (live approximation; FundedNext does the authoritative check)
      //--- IMPORTANT: st.TotalPhaseProfit already includes any trades closed EARLIER
      //--- TODAY (RegisterTradeResult adds to it on every close). dayPnl below also
      //--- reflects today's full realized+floating PnL. Adding them together would
      //--- double count today's already-closed portion, understating the true
      //--- consistency share. Use the day-start SNAPSHOT of TotalPhaseProfit (profit
      //--- from prior days only) as the "other days" baseline instead.
      if(m_profile.EnforceConsistency)
      {
         double dayPnl = equity - st.DayStartBalance; // today's full contribution, realized+floating
         double priorDaysProfit = st.TotalPhaseProfitDayStart;
         double projectedTotal = priorDaysProfit + MathMax(dayPnl, 0.0);
         if(projectedTotal > 0.0)
         {
            double share = MathMax(dayPnl, 0.0) / projectedTotal * 100.0;
            if(share > m_profile.ConsistencyCapPct)
               return GUARD_BLOCK_CONSISTENCY;
         }
      }

      return GUARD_OK;
   }

   //--- soft ramp-down of risk as the account approaches the daily loss limit
   //--- 1.0 up to 50% of daily room used, linearly down to 0.15 at 90% used
   double GetAdaptiveRiskMultiplier()
   {
      if(!m_profile.EnforceDailyLoss) return 1.0;

      AccountState st = m_store.Get();
      double equity     = AccountInfoDouble(ACCOUNT_EQUITY);
      double dailyFloor = st.DayStartBalance * (1.0 - m_profile.MaxDailyLossPct / 100.0);
      double totalRoom  = st.DayStartBalance - dailyFloor;
      if(totalRoom <= 0.0) return 1.0;

      double usedRoom = st.DayStartBalance - equity;
      double usedPct  = usedRoom / totalRoom;

      if(usedPct < 0.5)  return 1.0;
      if(usedPct >= 0.9) return 0.15;
      return 1.0 - ((usedPct - 0.5) / 0.4) * 0.85;
   }

   //--- human-readable reason, for logging / chart panel
   string ResultToText(ENUM_GUARD_RESULT r)
   {
      switch(r)
      {
         case GUARD_OK:                          return "OK";
         case GUARD_BLOCK_DAILY_LOSS:             return "BLOCKED: Daily Loss Limit reached";
         case GUARD_BLOCK_MAX_LOSS:               return "BLOCKED: Max Loss breached - account disabled";
         case GUARD_BLOCK_TARGET_HIT:             return "STOPPED: Profit target reached";
         case GUARD_BLOCK_CONSISTENCY:            return "BLOCKED: Consistency rule cap reached";
         case GUARD_BLOCK_MAX_TRADES:             return "BLOCKED: Max trades/day reached";
         case GUARD_BLOCK_CONSECUTIVE_LOSSES:     return "PAUSED: Consecutive loss circuit breaker";
      }
      return "UNKNOWN";
   }
};
