//+------------------------------------------------------------------+
//|                                                    SMCEngine.mqh  |
//|  Smart Money Concepts: swing structure (HH/HL/LH/LL), Break of   |
//|  Structure / Change of Character, Order Blocks, and Fair Value   |
//|  Gaps. All detection is based on fully CLOSED bars only (never   |
//|  the live, still-forming bar), so nothing here repaints.         |
//+------------------------------------------------------------------+
#property strict

enum ENUM_SMC_BIAS
{
   SMC_BULL,
   SMC_BEAR,
   SMC_NEUTRAL
};

//--- a price zone: an Order Block or a Fair Value Gap
struct SMCZone
{
   bool     valid;
   double   top;
   double   bottom;
   datetime time;
   bool     mitigated;   // true if price has already traded back through the zone
};

struct SMCState
{
   ENUM_SMC_BIAS structureBias;   // overall bias from the most recent swing sequence / break
   bool          bosBull;         // fresh bullish Break of Structure (continuation) on this bar
   bool          bosBear;
   bool          chochBull;       // fresh bullish Change of Character (reversal) on this bar
   bool          chochBear;
   bool          sweepLow;        // this bar wicked below the last swing low then closed back above it
   bool          sweepHigh;       // this bar wicked above the last swing high then closed back below it
   double        lastSwingHigh;
   double        lastSwingLow;
   double        sweepLowExtreme;  // the low of the sweep bar (for SL placement beyond it)
   double        sweepHighExtreme; // the high of the sweep bar
   SMCZone       bullishOB;       // order block behind a fresh bullish break, if any
   SMCZone       bearishOB;
   SMCZone       bullishFVG;      // nearest unfilled bullish FVG when bias is bullish
   SMCZone       bearishFVG;
   double        structuralStopLong;  // reference level for trailing a BUY (latest confirmed higher low)
   double        structuralStopShort; // reference level for trailing a SELL (latest confirmed lower high)
   int           score;          // 0-100 confluence contribution
};

class CSMCEngine
{
private:
   string          m_symbol;
   ENUM_TIMEFRAMES m_tf;
   int             m_swingArm;   // bars required on each side to confirm a fractal swing point
   int             m_lookback;   // how far back (in bars) to scan for structure/OB/FVG

   double H(int s) { return iHigh(m_symbol, m_tf, s); }
   double L(int s) { return iLow(m_symbol, m_tf, s); }
   double O(int s) { return iOpen(m_symbol, m_tf, s); }
   double C(int s) { return iClose(m_symbol, m_tf, s); }

   //--- fractal swing high/low, confirmed only by bars at index >= minIdx (i.e.
   //--- never by the live/still-forming bar) on the "newer" side
   bool IsSwingHigh(int s, int minIdx)
   {
      double h = H(s);
      for(int i = 1; i <= m_swingArm; i++)
      {
         if(H(s + i) > h) return false;               // older bar broke higher
         int newerIdx = s - i;
         if(newerIdx >= minIdx && H(newerIdx) > h) return false; // newer closed bar broke higher
      }
      return true;
   }

   bool IsSwingLow(int s, int minIdx)
   {
      double l = L(s);
      for(int i = 1; i <= m_swingArm; i++)
      {
         if(L(s + i) < l) return false;
         int newerIdx = s - i;
         if(newerIdx >= minIdx && L(newerIdx) < l) return false;
      }
      return true;
   }

   //--- the last opposite-colored candle at/behind breakBar, before the impulsive
   //--- move that produced the break - the classic Order Block definition.
   //--- minIdx bounds the mitigation scan so it never touches the live bar.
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

      //--- mitigated if price has already traded back into the zone on a PRIOR
      //--- closed bar (strictly before minIdx/shift - the current bar itself is
      //--- excluded on purpose, since a fresh first touch on THIS bar is exactly
      //--- the "return to origin" entry trigger, not a reason to call it stale)
      for(int j = obIdx - 1; j >= minIdx + 1; j--)
      {
         if(bullish  && L(j) <= ob.top)    { ob.mitigated = true; break; }
         if(!bullish && H(j) >= ob.bottom) { ob.mitigated = true; break; }
      }
      return ob;
   }

   //--- classic 3-candle imbalance: bar (i) and bar (i+2) leave a void between
   //--- their wicks that bar (i+1) alone displaced through.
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

         //--- see FindOrderBlock's comment: current bar excluded on purpose so a
         //--- fresh first touch this bar is the trigger, not instant staleness
         for(int j = i - 1; j >= minIdx + 1; j--)
         {
            if(bullish  && L(j) <= fvg.top)    { fvg.mitigated = true; break; }
            if(!bullish && H(j) >= fvg.bottom) { fvg.mitigated = true; break; }
         }
         return fvg; // nearest (freshest) gap only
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

   //--- shift = the last fully closed bar to evaluate from (1 = most recent close)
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

      int need = shift + m_lookback + m_swingArm + 2;
      if(iBars(m_symbol, m_tf) < need) return st;

      //--- collect the two most recent confirmed swing highs/lows behind 'shift'
      double swH[]; int swHIdx[];
      double swL[]; int swLIdx[];
      ArrayResize(swH, 0); ArrayResize(swHIdx, 0);
      ArrayResize(swL, 0); ArrayResize(swLIdx, 0);

      for(int b = shift + m_swingArm; b <= shift + m_lookback; b++)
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

      if(ArraySize(swH) == 0 || ArraySize(swL) == 0) return st; // not enough structure yet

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

      //--- Liquidity Sweep: this bar wicks BEYOND the last swing point (grabbing
      //--- the resting stops/orders sitting there) but CLOSES back on the
      //--- original side - the classic "stop hunt" signature. This is mutually
      //--- exclusive with brokeUp/brokeDown by construction (those require the
      //--- close to actually cross the level; a sweep requires it to reject back).
      st.sweepLow  = (L(shift) < st.lastSwingLow)  && (C(shift) > st.lastSwingLow);
      st.sweepHigh = (H(shift) > st.lastSwingHigh) && (C(shift) < st.lastSwingHigh);
      if(st.sweepLow)  st.sweepLowExtreme  = L(shift);
      if(st.sweepHigh) st.sweepHighExtreme = H(shift);

      //--- structural trailing reference: the latest confirmed swing point,
      //--- used by the EA to trail an open runner (a fresh higher low for a
      //--- long, a fresh lower high for a short) instead of a fixed target
      st.structuralStopLong  = swL[0];
      st.structuralStopShort = swH[0];

      if(brokeUp)
      {
         //--- breaking up while the prior sequence was a downtrend is a reversal
         //--- (Change of Character); breaking up during an up/neutral sequence is
         //--- just continuation (Break of Structure)
         if(priorDowntrend) st.chochBull = true;
         else                st.bosBull  = true;
         st.structureBias = SMC_BULL;
      }
      else if(brokeDown)
      {
         if(priorUptrend) st.chochBear = true;
         else              st.bosBear  = true;
         st.structureBias = SMC_BEAR;
      }
      else if(priorUptrend)   st.structureBias = SMC_BULL;
      else if(priorDowntrend) st.structureBias = SMC_BEAR;
      // else stays SMC_NEUTRAL (choppy / no clear sequence)

      //--- order block: the most recent opposite-colored candle within the lookback,
      //--- searched fresh from ONE BAR BEHIND the current bar backward on every
      //--- call (shift+1, not shift itself - the current/most-recent bar can't be
      //--- its own "order block", or a bearish pullback candle inside a bull
      //--- structure could trivially self-select as an OB and instantly count as
      //--- "touched", since its own range obviously overlaps itself). Previously
      //--- this only ran on the EXACT bar a break happened (bosBull/chochBull true
      //--- this bar), which combined with the FindOrderBlock mitigation-scan bug
      //--- above meant an OB was, in practice, never usable as a later "return to
      //--- origin" entry trigger - only on the break bar itself, where mitigation is
      //--- trivially always false anyway. Gating on structureBias instead (same
      //--- condition FVG already correctly uses below) lets a valid, not-yet-
      //--- mitigated OB persist and be found on bars AFTER the break that produced it.
      if(st.structureBias == SMC_BULL)
         st.bullishOB = FindOrderBlock(shift + 1, shift + m_lookback, shift, true);
      if(st.structureBias == SMC_BEAR)
         st.bearishOB = FindOrderBlock(shift + 1, shift + m_lookback, shift, false);

      //--- nearest unfilled fair value gap in the direction of the current bias
      if(st.structureBias == SMC_BULL)
         st.bullishFVG = FindFreshFVG(shift, shift + m_lookback, shift, true);
      if(st.structureBias == SMC_BEAR)
         st.bearishFVG = FindFreshFVG(shift, shift + m_lookback, shift, false);

      //--- confluence score: structure presence/strength + sweep + confirming OB/FVG.
      //--- Sweep is weighted the heaviest deliberately - a liquidity grab followed by
      //--- a character change is the highest-conviction SMC setup, more so than a
      //--- plain continuation break with no preceding stop hunt.
      int score = 0;
      if(st.structureBias != SMC_NEUTRAL)          score += 20;
      if(st.bosBull  || st.bosBear)                score += 15;
      if(st.chochBull || st.chochBear)              score += 20; // a fresh reversal is a stronger signal than continuation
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
