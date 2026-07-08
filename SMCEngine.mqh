//+------------------------------------------------------------------+
//|                                                    SMCEngine.mqh  |
//+------------------------------------------------------------------+
#property strict

enum ENUM_SMC_BIAS { SMC_BULL, SMC_BEAR, SMC_NEUTRAL };

struct SMCZone
{
   bool     valid;
   double   top;
   double   bottom;
   datetime time;
   bool     mitigated;
};

struct SMCState
{
   ENUM_SMC_BIAS structureBias;
   bool          bosBull;
   bool          bosBear;
   bool          chochBull;
   bool          chochBear;
   bool          sweepLow;
   bool          sweepHigh;
   double        lastSwingHigh;
   double        lastSwingLow;
   double        sweepLowExtreme;
   double        sweepHighExtreme;
   SMCZone       bullishOB;
   SMCZone       bearishOB;
   SMCZone       bullishFVG;
   SMCZone       bearishFVG;
   double        structuralStopLong; 
   double        structuralStopShort;
   int           score;
};

class CSMCEngine
{
private:
   string          m_symbol;
   ENUM_TIMEFRAMES m_tf;
   int             m_swingArm;
   int             m_lookback;

   double H(int s) { return iHigh(m_symbol, m_tf, s); }
   double L(int s) { return iLow(m_symbol, m_tf, s); }
   double O(int s) { return iOpen(m_symbol, m_tf, s); }
   double C(int s) { return iClose(m_symbol, m_tf, s); }

   bool IsSwingHigh(int s, int minIdx)
   {
      double h = H(s);
      for(int i = 1; i <= m_swingArm; i++)
      {
         if(H(s + i) >= h) return false; // FIX: >= to avoid double peaks triggering 
         int newerIdx = s - i;
         if(newerIdx >= minIdx && H(newerIdx) >= h) return false;
      }
      return true;
   }

   bool IsSwingLow(int s, int minIdx)
   {
      double l = L(s);
      for(int i = 1; i <= m_swingArm; i++)
      {
         if(L(s + i) <= l) return false; // FIX
         int newerIdx = s - i;
         if(newerIdx >= minIdx && L(newerIdx) <= l) return false;
      }
      return true;
   }

   SMCZone FindOrderBlock(int breakBar, int scanLimit, int minIdx, bool bullish)
   {
      SMCZone ob;
      ob.valid = false; ob.top = 0.0; ob.bottom = 0.0; ob.time = 0; ob.mitigated = false;

      int obIdx = -1;
      for(int i = breakBar; i <= scanLimit; i++)
      {
         bool isOpposite = bullish ? (C(i) < O(i)) : (C(i) > O(i));
         if(isOpposite)
         {
            ob.valid  = true;
            ob.top    = H(i);
            ob.bottom = L(i);
            ob.time   = iTime(m_symbol, m_tf, i);
            obIdx     = i;
            break;
         }
      }
      if(!ob.valid) return ob;
      
      for(int j = obIdx - 1; j >= minIdx + 1; j--)
      {
         if(bullish  && L(j) <= ob.top)    { ob.mitigated = true; break; }
         if(!bullish && H(j) >= ob.bottom) { ob.mitigated = true; break; }
      }
      return ob;
   }

   SMCZone FindFreshFVG(int shift, int scanLimit, int minIdx, bool bullish)
   {
      SMCZone fvg;
      fvg.valid = false; fvg.top = 0.0; fvg.bottom = 0.0; fvg.time = 0; fvg.mitigated = false;
      
      for(int i = shift; i <= scanLimit - 2; i++)
      {
         bool gapBull = bullish  && (L(i) > H(i + 2));
         bool gapBear = !bullish && (H(i) < L(i + 2));
         if(!gapBull && !gapBear) continue;

         fvg.valid  = true;
         fvg.top    = bullish ? L(i) : L(i + 2);
         fvg.bottom = bullish ? H(i + 2) : H(i);
         fvg.time   = iTime(m_symbol, m_tf, i + 1);
         
         for(int j = i - 1; j >= minIdx + 1; j--)
         {
            if(bullish  && L(j) <= fvg.top)    { fvg.mitigated = true; break; }
            if(!bullish && H(j) >= fvg.bottom) { fvg.mitigated = true; break; }
         }
         return fvg;
      }
      return fvg;
   }

public:
   void Init(string symbol, ENUM_TIMEFRAMES tf, int swingArm = 2, int lookback = 60)
   {
      m_symbol   = symbol;
      m_tf       = tf;
      m_swingArm = MathMax(1, swingArm);
      m_lookback = MathMax(20, lookback);
   }

   SMCState Evaluate(int shift)
   {
      SMCState st;
      st.structureBias  = SMC_NEUTRAL;
      st.bosBull = st.bosBear = st.chochBull = st.chochBear = false;
      st.sweepLow = st.sweepHigh = false;
      st.lastSwingHigh  = 0.0;
      st.lastSwingLow   = 0.0;
      st.sweepLowExtreme  = 0.0;
      st.sweepHighExtreme = 0.0;
      st.bullishOB.valid = false;
      st.bearishOB.valid = false;
      st.bullishFVG.valid = false;
      st.bearishFVG.valid = false;
      st.structuralStopLong  = 0.0;
      st.structuralStopShort = 0.0;
      st.score = 0;
      
      // FIX: Check for sufficient bars on chart safely
      int availableBars = iBars(m_symbol, m_tf);
      int effectiveLookback = MathMin(m_lookback, availableBars - shift - m_swingArm - 2);
      if(effectiveLookback <= 0) return st;

      double swH[]; int swHIdx[];
      double swL[]; int swLIdx[];
      ArrayResize(swH, 0); ArrayResize(swHIdx, 0);
      ArrayResize(swL, 0); ArrayResize(swLIdx, 0);
      
      for(int b = shift + m_swingArm; b <= shift + effectiveLookback; b++)
      {
         if(ArraySize(swH) < 2 && IsSwingHigh(b, shift))
         {
            int n = ArraySize(swH);
            ArrayResize(swH, n + 1); ArrayResize(swHIdx, n + 1);
            swH[n] = H(b); swHIdx[n] = b;
         }
         if(ArraySize(swL) < 2 && IsSwingLow(b, shift))
         {
            int n = ArraySize(swL);
            ArrayResize(swL, n + 1); ArrayResize(swLIdx, n + 1);
            swL[n] = L(b); swLIdx[n] = b;
         }
         if(ArraySize(swH) >= 2 && ArraySize(swL) >= 2) break;
      }

      if(ArraySize(swH) == 0 || ArraySize(swL) == 0) return st;

      st.lastSwingHigh = swH[0];
      st.lastSwingLow  = swL[0];
      
      bool higherHighs = (ArraySize(swH) >= 2) && (swH[0] > swH[1]);
      bool lowerHighs  = (ArraySize(swH) >= 2) && (swH[0] < swH[1]);
      bool higherLows  = (ArraySize(swL) >= 2) && (swL[0] > swL[1]);
      bool lowerLows   = (ArraySize(swL) >= 2) && (swL[0] < swL[1]);

      bool priorUptrend   = higherHighs && higherLows;
      bool priorDowntrend = lowerHighs && lowerLows;

      bool brokeUp   = C(shift) > st.lastSwingHigh;
      bool brokeDown = C(shift) < st.lastSwingLow;
      
      st.sweepLow  = (L(shift) < st.lastSwingLow)  && (C(shift) > st.lastSwingLow);
      st.sweepHigh = (H(shift) > st.lastSwingHigh) && (C(shift) < st.lastSwingHigh);
      
      if(st.sweepLow)  st.sweepLowExtreme  = L(shift);
      if(st.sweepHigh) st.sweepHighExtreme = H(shift);
      
      st.structuralStopLong  = swL[0];
      st.structuralStopShort = swH[0];

      if(brokeUp)
      {
         if(priorDowntrend) st.chochBull = true;
         else               st.bosBull  = true;
         st.structureBias = SMC_BULL;
      }
      else if(brokeDown)
      {
         if(priorUptrend) st.chochBear = true;
         else             st.bosBear  = true;
         st.structureBias = SMC_BEAR;
      }
      else if(priorUptrend)   st.structureBias = SMC_BULL;
      else if(priorDowntrend) st.structureBias = SMC_BEAR;

      if(st.structureBias == SMC_BULL)
         st.bullishOB = FindOrderBlock(shift + 1, shift + effectiveLookback, shift, true);
      if(st.structureBias == SMC_BEAR)
         st.bearishOB = FindOrderBlock(shift + 1, shift + effectiveLookback, shift, false);
         
      if(st.structureBias == SMC_BULL)
         st.bullishFVG = FindFreshFVG(shift, shift + effectiveLookback, shift, true);
      if(st.structureBias == SMC_BEAR)
         st.bearishFVG = FindFreshFVG(shift, shift + effectiveLookback, shift, false);
         
      int score = 0;
      if(st.structureBias != SMC_NEUTRAL)          score += 20;
      if(st.bosBull  || st.bosBear)                score += 15;
      if(st.chochBull || st.chochBear)             score += 20;
      if(st.structureBias == SMC_BULL && st.sweepLow)  score += 25;
      if(st.structureBias == SMC_BEAR && st.sweepHigh) score += 25;
      if(st.structureBias == SMC_BULL && st.bullishOB.valid  && !st.bullishOB.mitigated)  score += 10;
      if(st.structureBias == SMC_BEAR && st.bearishOB.valid  && !st.bearishOB.mitigated)  score += 10;
      if(st.structureBias == SMC_BULL && st.bullishFVG.valid && !st.bullishFVG.mitigated) score += 10;
      if(st.structureBias == SMC_BEAR && st.bearishFVG.valid && !st.bearishFVG.mitigated) score += 10;
      
      st.score = (int)MathMin(100, score);
      return st;
   }
};
