//+------------------------------------------------------------------+
//|                                                 StatusPanel.mqh  |
//|  On-chart visual panel using chart objects (not Comment text):   |
//|  background box, text lines, and colored progress bars for       |
//|  Daily Loss Room and Profit Target - the two numbers that matter |
//|  most at a glance during a prop-firm challenge.                  |
//+------------------------------------------------------------------+
#property strict

class CStatusPanel
{
private:
   string m_prefix;
   int    m_x, m_y;
   int    m_lineHeight;

   string ObjName(string suffix) { return m_prefix + suffix; }

   void EnsureLabel(string suffix, int x, int y, string text, color clr, int fontSize = 9)
   {
      string name = ObjName(suffix);
      if(ObjectFind(0, name) < 0)
      {
         ObjectCreate(0, name, OBJ_LABEL, 0, 0, 0);
         ObjectSetInteger(0, name, OBJPROP_CORNER, CORNER_LEFT_UPPER);
         ObjectSetInteger(0, name, OBJPROP_XDISTANCE, x);
         ObjectSetInteger(0, name, OBJPROP_YDISTANCE, y);
         ObjectSetString(0, name, OBJPROP_FONT, "Consolas");
         ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
         ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
      }
      ObjectSetString(0, name, OBJPROP_TEXT, text);
      ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
      ObjectSetInteger(0, name, OBJPROP_FONTSIZE, fontSize);
   }

   void EnsureRect(string suffix, int x, int y, int w, int h, color clr, int bgStyle = BORDER_FLAT)
   {
      string name = ObjName(suffix);
      if(ObjectFind(0, name) < 0)
      {
         ObjectCreate(0, name, OBJ_RECTANGLE_LABEL, 0, 0, 0);
         ObjectSetInteger(0, name, OBJPROP_CORNER, CORNER_LEFT_UPPER);
         ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
         ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
         ObjectSetInteger(0, name, OBJPROP_BACK, false);
      }
      ObjectSetInteger(0, name, OBJPROP_XDISTANCE, x);
      ObjectSetInteger(0, name, OBJPROP_YDISTANCE, y);
      ObjectSetInteger(0, name, OBJPROP_XSIZE, w);
      ObjectSetInteger(0, name, OBJPROP_YSIZE, h);
      ObjectSetInteger(0, name, OBJPROP_BGCOLOR, clr);
      ObjectSetInteger(0, name, OBJPROP_BORDER_TYPE, bgStyle);
   }

   //--- progress bar: gray track + colored fill, pct clamped 0..100
   void DrawBar(string suffix, int x, int y, int w, int h, double pct, color fillClr)
   {
      pct = MathMax(0.0, MathMin(100.0, pct));
      EnsureRect(suffix + "_track", x, y, w, h, clrDimGray);
      int fillW = (int)MathRound(w * (pct / 100.0));
      if(fillW < 1) fillW = 1;
      EnsureRect(suffix + "_fill", x, y, fillW, h, fillClr);
   }

public:
   void Init(string prefix, int x = 12, int y = 20, int lineHeight = 16)
   {
      m_prefix     = prefix;
      m_x          = x;
      m_y          = y;
      m_lineHeight = lineHeight;
   }

   void Clear()
   {
      ObjectsDeleteAll(0, m_prefix);
   }

   //--- one call per refresh; builds the whole panel top to bottom
   void Render(string modeName, string guardText, color guardColor,
               double equity, double balance,
               bool showDailyLoss, double dailyLossPctUsed,
               bool showTarget, double targetPctDone,
               string trendLine, string patternLine, string smcLine, string filterLine)
   {
      int y = m_y;
      int barW = 180, barH = 10;

      EnsureRect("bg", m_x - 8, m_y - 8, 260, 226, C'20,20,20');

      EnsureLabel("title", m_x, y, "DUKE DANTALION - " + modeName, clrWhite, 10); y += m_lineHeight + 2;
      EnsureLabel("guard", m_x, y, "Guard: " + guardText, guardColor, 9); y += m_lineHeight;
      EnsureLabel("acct", m_x, y, StringFormat("Equity %.2f | Bal %.2f", equity, balance), clrSilver, 9); y += m_lineHeight;

      if(showDailyLoss)
      {
         EnsureLabel("dl_lbl", m_x, y, StringFormat("Daily Loss Used: %.0f%%", dailyLossPctUsed), clrKhaki, 9);
         y += m_lineHeight;
         color dlColor = dailyLossPctUsed < 50 ? clrLimeGreen : dailyLossPctUsed < 80 ? clrOrange : clrRed;
         DrawBar("dl_bar", m_x, y, barW, barH, dailyLossPctUsed, dlColor);
         y += barH + 6;
      }

      if(showTarget)
      {
         EnsureLabel("tg_lbl", m_x, y, StringFormat("Target Progress: %.0f%%", targetPctDone), clrKhaki, 9);
         y += m_lineHeight;
         DrawBar("tg_bar", m_x, y, barW, barH, targetPctDone, clrDodgerBlue);
         y += barH + 6;
      }

      EnsureLabel("trend", m_x, y, trendLine, clrSilver, 9);     y += m_lineHeight;
      EnsureLabel("pattern", m_x, y, patternLine, clrSilver, 9); y += m_lineHeight;
      EnsureLabel("smc", m_x, y, smcLine, clrSilver, 9);         y += m_lineHeight;
      EnsureLabel("filter", m_x, y, filterLine, clrSilver, 9);   y += m_lineHeight;

      ChartRedraw(0);
   }
};
