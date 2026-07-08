//+------------------------------------------------------------------+
//|                                                 RuleProfile.mqh  |
//|  Defines the account mode enum and the rule profile struct.      |
//|  Prop-firm numbers are hardcoded on purpose: they must never be  |
//|  editable as EA inputs, otherwise a mis-typed input could cause  |
//|  a real challenge breach. Only the Personal profile is tunable.  |
//+------------------------------------------------------------------+
#property strict

enum ENUM_ACCOUNT_MODE
{
   MODE_PERSONAL     = 0,   // Personal / discretionary risk account
   MODE_PROP_PHASE1  = 1,   // FundedNext Stellar 2-Step - Phase 1
   MODE_PROP_PHASE2  = 2,   // FundedNext Stellar 2-Step - Phase 2
   MODE_PROP_FUNDED  = 3    // FundedNext Stellar 2-Step - Funded (no profit target)
};

struct RuleProfile
{
   string Name;
   double MaxDailyLossPct;       // % of day-start balance, floating+closed
   double MaxTotalLossPct;       // % of challenge-start balance, STATIC floor
   double ProfitTargetPct;       // % of challenge-start balance, 0 = no target
   double RiskPerTradePct;       // base risk per trade before adaptive scaling
   double ConsistencyCapPct;     // max % of total phase profit from a single day
   int    MinTradingDays;        // informational; does not block trading
   bool   EnforceDailyLoss;
   bool   EnforceMaxLoss;
   bool   EnforceConsistency;
   bool   StopOnTargetHit;
   int    MaxTradesPerDay;       // 0 = unlimited
   int    MaxConsecutiveLosses;  // circuit breaker
};

//+------------------------------------------------------------------+
//| Factory: returns the correct profile for the selected mode.      |
//| Personal-mode numbers come from EA inputs (passed in);           |
//| prop-firm numbers are fixed to current FundedNext Stellar 2-Step |
//| rules and must be updated here (single source of truth) if       |
//| FundedNext changes its terms.                                    |
//+------------------------------------------------------------------+
RuleProfile GetRuleProfile(ENUM_ACCOUNT_MODE mode,
                            double personalRiskPct,
                            double personalMaxDailyLossPct,
                            double personalMaxTotalLossPct)
{
   RuleProfile p;

   switch(mode)
   {
      case MODE_PROP_PHASE1:
         p.Name                 = "FundedNext Stellar 2-Step - Phase 1";
         p.MaxDailyLossPct      = 5.0;
         p.MaxTotalLossPct      = 10.0;
         p.ProfitTargetPct      = 8.0;
         p.RiskPerTradePct      = 0.5;
         p.ConsistencyCapPct    = 40.0;
         p.MinTradingDays       = 5;
         p.EnforceDailyLoss     = true;
         p.EnforceMaxLoss       = true;
         p.EnforceConsistency   = true;
         p.StopOnTargetHit      = true;
         p.MaxTradesPerDay      = 8;
         p.MaxConsecutiveLosses = 3;
         break;

      case MODE_PROP_PHASE2:
         p.Name                 = "FundedNext Stellar 2-Step - Phase 2";
         p.MaxDailyLossPct      = 5.0;
         p.MaxTotalLossPct      = 10.0;
         p.ProfitTargetPct      = 5.0;
         p.RiskPerTradePct      = 0.5;
         p.ConsistencyCapPct    = 40.0;
         p.MinTradingDays       = 5;
         p.EnforceDailyLoss     = true;
         p.EnforceMaxLoss       = true;
         p.EnforceConsistency   = true;
         p.StopOnTargetHit      = true;
         p.MaxTradesPerDay      = 8;
         p.MaxConsecutiveLosses = 3;
         break;

      case MODE_PROP_FUNDED:
         p.Name                 = "FundedNext Stellar 2-Step - Funded";
         p.MaxDailyLossPct      = 5.0;
         p.MaxTotalLossPct      = 10.0;
         p.ProfitTargetPct      = 0.0;   // no target once funded
         p.RiskPerTradePct      = 0.5;
         p.ConsistencyCapPct    = 0.0;
         p.MinTradingDays       = 0;
         p.EnforceDailyLoss     = true;
         p.EnforceMaxLoss       = true;
         p.EnforceConsistency   = false;
         p.StopOnTargetHit      = false;
         p.MaxTradesPerDay      = 10;
         p.MaxConsecutiveLosses = 4;
         break;

      default: // MODE_PERSONAL
         p.Name                 = "Personal Account";
         p.MaxDailyLossPct      = personalMaxDailyLossPct;
         p.MaxTotalLossPct      = personalMaxTotalLossPct;
         p.ProfitTargetPct      = 0.0;
         p.RiskPerTradePct      = personalRiskPct;
         p.ConsistencyCapPct    = 0.0;
         p.MinTradingDays       = 0;
         p.EnforceDailyLoss     = (personalMaxDailyLossPct > 0.0);
         p.EnforceMaxLoss       = (personalMaxTotalLossPct > 0.0);
         p.EnforceConsistency   = false;
         p.StopOnTargetHit      = false;
         p.MaxTradesPerDay      = 0;
         p.MaxConsecutiveLosses = 5;
         break;
   }

   return p;
}
