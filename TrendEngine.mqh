//+------------------------------------------------------------------+
//|                                                 TrendEngine.mqh  |
//|  Fast, low-lag trend/regime detection, fused from three          |
//|  independent signals so no single indicator can dominate:        |
//|    1) Chandelier/ATR trailing stop  -> direction + flip speed    |
//|    2) Hull Moving Average slope     -> low-lag momentum          |
//|    3) ADX/DI                        -> trend STRENGTH filter     |
//|                                                                    |
//|  Output: a single TrendState per timeframe + a 0-100 TrendScore. |
//|                                                                    |
//|  NOTE: gold's own entry/trailing logic now runs entirely on       |
//|  SMCEngine.mqh (Smart Money Concepts). This engine is kept only  |
//|  because CorrelationFilter.mqh still uses it to read the DXY's   |
//|  own trend direction for the dollar-correlation filter.          |
//+------------------------------------------------------------------+
#property strict

enum ENUM_TREND_DIR
{
   TREND_BULL   = 1,
   TREND_BEAR   = -1,
   TREND_NONE   = 0
};

struct TrendState
{
   ENUM_TREND_DIR Direction;
   int            Score;          // 0-100, confidence/strength fused score
   double         ChandelierLevel;// current trailing stop level (for SL reference too)
   double         HmaSlope;       // raw slope value, informational
   double         Adx;
   bool           IsStrong;       // ADX above threshold
};

class CTrendEngine
{
private:
   string m_symbol;
   ENUM_TIMEFRAMES m_tf;

   int m_atrPeriod;
   double m_atrMult;
   int m_hmaPeriod;
   int m_adxPeriod;
   double m_adxThreshold;

   int m_hAtr;
   int m_hAdx;

   //--- Hull MA needs manual computation: HMA = WMA(2*WMA(n/2) - WMA(n), sqrt(n))
   double WMA(const double &price[], int shift, int period)
   {
      double sum = 0.0, wsum = 0.0;
      for(int i = 0; i < period; i++)
      {
         double w = (period - i);
         sum  += price[shift + i] * w;
         wsum += w;
      }
      return (wsum > 0.0) ? sum / wsum : 0.0;
   }

   double HullMA(int shift, int period, ENUM_APPLIED_PRICE priceType = PRICE_CLOSE)
   {
      int halfPeriod = MathMax(1, period / 2);
      int sqrtPeriod = MathMax(1, (int)MathRound(MathSqrt(period)));

      int needed = shift + period + sqrtPeriod + 2;
      double price[];
      ArraySetAsSeries(price, true);
      if(CopyClose(m_symbol, m_tf, 0, needed, price) < needed) return EMPTY_VALUE;

      double wmaHalf[], wmaFull[], raw[];
      ArrayResize(wmaHalf, sqrtPeriod + 2);
      ArrayResize(wmaFull, sqrtPeriod + 2);
      ArrayResize(raw,     sqrtPeriod + 2);

      for(int s = 0; s < sqrtPeriod + 1; s++)
      {
         wmaHalf[s] = WMA(price, shift + s, halfPeriod);
         wmaFull[s] = WMA(price, shift + s, period);
         raw[s]     = 2.0 * wmaHalf[s] - wmaFull[s];
      }

      // WMA of raw[] over sqrtPeriod, series-ordered (raw[0] = most recent)
      double sum = 0.0, wsum = 0.0;
      for(int i = 0; i < sqrtPeriod; i++)
      {
         double w = (sqrtPeriod - i);
         sum  += raw[i] * w;
         wsum += w;
      }
      return (wsum > 0.0) ? sum / wsum : EMPTY_VALUE;
   }

public:
   void Init(string symbol, ENUM_TIMEFRAMES tf,
             int atrPeriod = 14, double atrMult = 3.0,
             int hmaPeriod = 20,
             int adxPeriod = 14, double adxThreshold = 22.0)
   {
      m_symbol       = symbol;
      m_tf           = tf;
      m_atrPeriod    = atrPeriod;
      m_atrMult      = atrMult;
      m_hmaPeriod    = hmaPeriod;
      m_adxPeriod    = adxPeriod;
      m_adxThreshold = adxThreshold;

      m_hAtr = iATR(m_symbol, m_tf, m_atrPeriod);
      m_hAdx = iADX(m_symbol, m_tf, m_adxPeriod);
   }

   //--- Chandelier Exit: trailing stop from highest-high/lowest-low over lookback,
   //--- offset by ATR multiple. Direction flips when price crosses the opposite level.
   //--- Returns direction and the current stop level (usable as a structural SL reference).
   void ChandelierExit(int shift, ENUM_TREND_DIR &dirOut, double &levelOut)
   {
      double atrBuf[];
      ArraySetAsSeries(atrBuf, true);
      if(CopyBuffer(m_hAtr, 0, shift, 1, atrBuf) < 1) { dirOut = TREND_NONE; levelOut = 0.0; return; }
      double atr = atrBuf[0];

      int lookback = m_atrPeriod;
      double highest = iHigh(m_symbol, m_tf, shift);
      double lowest  = iLow(m_symbol, m_tf, shift);
      for(int i = 1; i < lookback; i++)
      {
         highest = MathMax(highest, iHigh(m_symbol, m_tf, shift + i));
         lowest  = MathMin(lowest,  iLow(m_symbol, m_tf, shift + i));
      }

      double longStop  = highest - atr * m_atrMult;
      double shortStop = lowest  + atr * m_atrMult;
      double close      = iClose(m_symbol, m_tf, shift);

      if(close > shortStop && close > longStop)
      {
         dirOut   = TREND_BULL;
         levelOut = longStop;
      }
      else if(close < longStop && close < shortStop)
      {
         dirOut   = TREND_BEAR;
         levelOut = shortStop;
      }
      else
      {
         dirOut   = TREND_NONE;
         //--- ambiguous case: price is between the two stops (or beyond both, which
         //--- can't happen given the branches above). Pick whichever stop price is
         //--- currently leaning toward, instead of a condition that's always true.
         double midpoint = (longStop + shortStop) * 0.5;
         levelOut = (close >= midpoint) ? longStop : shortStop;
      }
   }

   //--- release the indicator handles this engine owns (call once, e.g. from OnDeinit)
   void Release()
   {
      if(m_hAtr != INVALID_HANDLE) { IndicatorRelease(m_hAtr); m_hAtr = INVALID_HANDLE; }
      if(m_hAdx != INVALID_HANDLE) { IndicatorRelease(m_hAdx); m_hAdx = INVALID_HANDLE; }
   }

   //--- true if the trend direction has been the SAME for the last minBars bars.
   //--- Filters out one-bar noise flips before treating a direction as tradeable.
   bool IsPersistent(int shift, int minBars)
   {
      TrendState first = Evaluate(shift);
      if(first.Direction == TREND_NONE) return false;

      for(int i = 1; i < minBars; i++)
      {
         TrendState s = Evaluate(shift + i);
         if(s.Direction != first.Direction) return false;
      }
      return true;
   }

   //--- positive = ADX is rising (trend strengthening), negative = weakening
   double AdxSlope(int shift, int lookback = 5)
   {
      double now[], prev[];
      ArraySetAsSeries(now, true);
      ArraySetAsSeries(prev, true);
      double a1 = 0.0, a2 = 0.0;
      if(CopyBuffer(m_hAdx, 0, shift, 1, now) > 0) a1 = now[0];
      if(CopyBuffer(m_hAdx, 0, shift + lookback, 1, prev) > 0) a2 = prev[0];
      return a1 - a2;
   }

   //--- Full fused evaluation for one bar (shift = 0 is current forming bar; use 1 for last closed)
   TrendState Evaluate(int shift)
   {
      TrendState st;
      st.Direction = TREND_NONE;
      st.Score = 0;
      st.ChandelierLevel = 0.0;
      st.HmaSlope = 0.0;
      st.Adx = 0.0;
      st.IsStrong = false;

      //--- 1) Chandelier direction, with a persistence check against the previous bar
      //--- (a single-bar flip is often noise; agreement across 2 bars is more reliable)
      ENUM_TREND_DIR chanDir, chanDirPrev;
      double chanLevel, chanLevelPrev;
      ChandelierExit(shift, chanDir, chanLevel);
      ChandelierExit(shift + 1, chanDirPrev, chanLevelPrev);
      bool chanPersistent = (chanDir != TREND_NONE && chanDir == chanDirPrev);
      st.ChandelierLevel = chanLevel;

      //--- current ATR, used both for the HMA slope threshold and the regime filter below
      double atrBuf[];
      ArraySetAsSeries(atrBuf, true);
      double atrNow = 0.0;
      if(CopyBuffer(m_hAtr, 0, shift, 1, atrBuf) > 0) atrNow = atrBuf[0];

      //--- 2) Hull MA slope, scaled against ATR instead of a fixed point threshold.
      //--- A fixed "2 points" threshold is meaningless once volatility changes -
      //--- on a quiet day it's noise-sensitive, on a fast day it's always triggered.
      double hmaNow  = HullMA(shift, m_hmaPeriod);
      double hmaPrev = HullMA(shift + 3, m_hmaPeriod);
      double hmaSlope = 0.0;
      if(hmaNow != EMPTY_VALUE && hmaPrev != EMPTY_VALUE)
         hmaSlope = hmaNow - hmaPrev;
      st.HmaSlope = hmaSlope;

      ENUM_TREND_DIR hmaDir = TREND_NONE;
      double slopeThreshold = atrNow * 0.15; // slope must be at least 15% of one ATR over 3 bars
      if(hmaSlope > slopeThreshold)       hmaDir = TREND_BULL;
      else if(hmaSlope < -slopeThreshold) hmaDir = TREND_BEAR;

      //--- 3) ADX strength + directional bias + rising confirmation
      double adxBuf2[], plusDi[], minusDi[];
      ArraySetAsSeries(adxBuf2, true);
      ArraySetAsSeries(plusDi, true);
      ArraySetAsSeries(minusDi, true);
      double adx = 0.0, pDi = 0.0, mDi = 0.0;
      if(CopyBuffer(m_hAdx, 0, shift, 1, adxBuf2) > 0) adx = adxBuf2[0];
      if(CopyBuffer(m_hAdx, 1, shift, 1, plusDi) > 0)  pDi = plusDi[0];
      if(CopyBuffer(m_hAdx, 2, shift, 1, minusDi) > 0) mDi = minusDi[0];
      st.Adx = adx;
      st.IsStrong = (adx >= m_adxThreshold);
      bool adxRising = AdxSlope(shift, 5) > 0.0;

      ENUM_TREND_DIR adxDir = TREND_NONE;
      if(pDi > mDi) adxDir = TREND_BULL;
      else if(mDi > pDi) adxDir = TREND_BEAR;

      //--- 4) Regime filter: if current volatility is well below its own recent
      //--- average, we're likely in a choppy/ranging patch where every indicator
      //--- above is less reliable - dampen the whole score rather than trust it fully.
      double atrHistory[];
      ArraySetAsSeries(atrHistory, true);
      double avgAtr = 0.0;
      int atrLookback = 20;
      if(CopyBuffer(m_hAtr, 0, shift, atrLookback, atrHistory) >= atrLookback)
      {
         double sum = 0.0;
         for(int i = 0; i < atrLookback; i++) sum += atrHistory[i];
         avgAtr = sum / atrLookback;
      }
      bool lowVolRegime = (avgAtr > 0.0 && atrNow < avgAtr * 0.7);

      //--- Fusion: score out of 100
      //--- Chandelier   = 30 pts base + 10 pts persistence bonus (agrees with prior bar)
      //--- HMA slope    = 30 pts (now ATR-scaled, less noise-prone)
      //--- ADX/DI       = 20 pts (only if strong) + 10 pts if strengthening (rising ADX)
      int bullScore = 0, bearScore = 0;
      if(chanDir == TREND_BULL) bullScore += 30;
      if(chanDir == TREND_BEAR) bearScore += 30;
      if(chanPersistent && chanDir == TREND_BULL) bullScore += 10;
      if(chanPersistent && chanDir == TREND_BEAR) bearScore += 10;
      if(hmaDir == TREND_BULL) bullScore += 30;
      if(hmaDir == TREND_BEAR) bearScore += 30;
      if(st.IsStrong && adxDir == TREND_BULL) bullScore += 20;
      if(st.IsStrong && adxDir == TREND_BEAR) bearScore += 20;
      if(st.IsStrong && adxRising && adxDir == TREND_BULL) bullScore += 10;
      if(st.IsStrong && adxRising && adxDir == TREND_BEAR) bearScore += 10;

      if(lowVolRegime)
      {
         bullScore = (int)MathRound(bullScore * 0.6);
         bearScore = (int)MathRound(bearScore * 0.6);
      }

      if(bullScore > bearScore && bullScore >= 40)
      {
         st.Direction = TREND_BULL;
         st.Score = bullScore;
      }
      else if(bearScore > bullScore && bearScore >= 40)
      {
         st.Direction = TREND_BEAR;
         st.Score = bearScore;
      }
      else
      {
         st.Direction = TREND_NONE;
         st.Score = MathMax(bullScore, bearScore);
      }

      return st;
   }
};
