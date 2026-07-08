//+------------------------------------------------------------------+
//|                                                  TrendEngine.mqh |
//+------------------------------------------------------------------+
#property strict

enum ENUM_TREND_DIR { TREND_BULL, TREND_BEAR, TREND_NONE };

struct TrendState {
   ENUM_TREND_DIR Direction;
   bool IsStrong;
};

class CTrendEngine {
private:
   string          m_symbol;
   ENUM_TIMEFRAMES m_tf;

public:
   void Init(string sym, ENUM_TIMEFRAMES tf) {
      m_symbol = sym;
      m_tf = tf;
   }
   
   void Release() {}
   
   TrendState Evaluate(int shift) { 
      TrendState ts; 
      ts.Direction = TREND_NONE;
      ts.IsStrong = false;
      
      int bars = iBars(m_symbol, m_tf);
      if(bars < shift + 20) return ts;
      
      double close0 = iClose(m_symbol, m_tf, shift);
      double close20 = iClose(m_symbol, m_tf, shift + 20);
      
      if(close0 > close20) ts.Direction = TREND_BULL;
      else if(close0 < close20) ts.Direction = TREND_BEAR;
      
      return ts; 
   }
};
