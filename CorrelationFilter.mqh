//+------------------------------------------------------------------+
//|                                            CorrelationFilter.mqh |
//|  Gold is structurally inverse to the US Dollar. This filter      |
//|  checks the DXY's own trend direction and blocks XAUUSD entries  |
//|  that would require the dollar to move the "wrong" way, or       |
//|  downgrades their score if DXY is flat/undecided.                |
//+------------------------------------------------------------------+
#property strict
#include "TrendEngine.mqh"

class CCorrelationFilter
{
private:
   string          m_dxySymbol;
   bool            m_available;
   CTrendEngine    m_dxyTrend;

public:
   //--- tries a few common DXY symbol names since brokers label it differently
   void Init(ENUM_TIMEFRAMES tf)
   {
      string candidates[] = {"DXY", "USDX", "DXY.cash", "USDIDX", "DOLLAR"};
      m_available = false;

      for(int i = 0; i < ArraySize(candidates); i++)
      {
         if(SymbolSelect(candidates[i], true))
         {
            m_dxySymbol = candidates[i];
            m_available = true;
            break;
         }
      }

      if(m_available)
         m_dxyTrend.Init(m_dxySymbol, tf);
      else
         Print("CorrelationFilter: no DXY-like symbol found on this broker - filter disabled, trades proceed without it.");
   }

   bool IsAvailable() { return m_available; }

   void Release()
   {
      if(m_available) m_dxyTrend.Release();
   }

   //--- returns true if a gold trade in `goldDir` is consistent with DXY's own trend
   //--- (gold bull requires DXY bear, and vice versa). If DXY is flat/unavailable, allow it
   //--- through but the caller can treat that as a weaker case (see ScoreAdjustment).
   bool Confirms(ENUM_TREND_DIR goldDir)
   {
      if(!m_available || goldDir == TREND_NONE) return true;

      TrendState dxy = m_dxyTrend.Evaluate(1); // last CLOSED bar, avoid look-ahead on a forming bar
      if(dxy.Direction == TREND_NONE) return true; // DXY undecided -> don't block, just don't help

      bool dxyBear = (dxy.Direction == TREND_BEAR);
      bool dxyBull = (dxy.Direction == TREND_BULL);

      if(goldDir == TREND_BULL) return dxyBear;
      if(goldDir == TREND_BEAR) return dxyBull;
      return true;
   }

   //--- score bonus/penalty to blend into the confluence score (-15..+10)
   int ScoreAdjustment(ENUM_TREND_DIR goldDir)
   {
      if(!m_available || goldDir == TREND_NONE) return 0;

      TrendState dxy = m_dxyTrend.Evaluate(1); // last CLOSED bar, avoid look-ahead on a forming bar
      if(dxy.Direction == TREND_NONE) return -5; // dollar undecided = slightly less confidence

      bool aligned = (goldDir == TREND_BULL && dxy.Direction == TREND_BEAR)
                  || (goldDir == TREND_BEAR && dxy.Direction == TREND_BULL);

      if(!aligned) return -15; // dollar is fighting the gold move
      return dxy.IsStrong ? 10 : 5;
   }
};
