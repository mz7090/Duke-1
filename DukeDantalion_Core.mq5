//+------------------------------------------------------------------+
//|                                          DukeDantalion_Core.mq5  |
//+------------------------------------------------------------------+
#property copyright "Duke Dantalion"
#property version   "1.00"
#property strict

#include <Trade\Trade.mqh>
#include "RuleProfile.mqh"
#include "StateStore.mqh"
#include "PropFirmGuard.mqh"
#include "SMCEngine.mqh"
#include "MarketFilter.mqh"
#include "TradeLogger.mqh"
#include "CorrelationFilter.mqh" 
#include "StatusPanel.mqh"

//====================================================================
//  Inputs
//====================================================================
input group "== Account Mode =="
input ENUM_ACCOUNT_MODE InpAccountMode          = MODE_PERSONAL;
input long              InpMagicNumber          = 991100;
input int               InpSlippagePoints       = 30;

input group "== Personal Mode Settings (ignored in Prop modes) =="
input double InpPersonalRiskPct                 = 1.0;
input double InpPersonalMaxDailyLossPct         = 5.0;
input double InpPersonalMaxTotalLossPct         = 15.0;

input group "== Smart Money Concepts (SMC) - full entry engine =="
input ENUM_TIMEFRAMES InpExecutionTf            = PERIOD_M1;
input ENUM_TIMEFRAMES InpConfirmTf              = PERIOD_M15;
input ENUM_TIMEFRAMES InpBiasTf                 = PERIOD_H1;
input int    InpMinConfluenceScore              = 65;
input double InpAtrSlBuffer                     = 0.15;
input double InpTp1Rr                           = 1.2;
input double InpTp2Rr                           = 2.5;
input double InpTpFinalRr                       = 4.0;
input double InpTp1ClosePct                     = 40.0;
input double InpTp2ClosePct                     = 30.0;
input bool   InpUseTrailingAfterTp1              = true;
input bool   InpRequireLiquiditySweep            = false;
input int    InpSmcSwingArm                     = 2;
input int    InpSmcLookback                     = 60;

input group "== Execution Quality Filters =="
input bool   InpUseSpreadFilter                 = true;
input double InpMaxSpreadMultiplier             = 1.8;
input bool   InpUseSessionFilter                = true;
input int    InpSessionStartHour                = 7;
input int    InpSessionEndHour                  = 20;
input bool   InpUseNewsFilter                   = true;
input int    InpNewsBufferMinutes               = 15;
input int    InpMaxOrderRetries                 = 3;
input int    InpRetryDelayMs                    = 300;
input bool   InpUseDxyCorrelation                = true;
input bool   InpDebugLogging                     = false;

input group "== Misc =="
input bool   InpAllowChallengeReset             = false;

//====================================================================
//  Globals
//====================================================================
CTrade         g_trade;
CStateStore    g_store;
CPropFirmGuard g_guard;
RuleProfile    g_profile;

CSMCEngine     g_smcExec;
CSMCEngine     g_smcConfirm;
CSMCEngine     g_smcBias;
CMarketFilter  g_filter;
CTradeLogger   g_logger;
CCorrelationFilter g_correlation;
CStatusPanel   g_panel;
int            g_hAtrEntry = INVALID_HANDLE;

datetime       g_lastBarTime = 0;
SMCState       g_lastSmcExec;
SMCState       g_lastSmcConfirm;
SMCState       g_lastSmcBias;
SMCState       g_mgmtSmcExec;
int            g_lastConfluence = 0;
string         g_lastFilterBlockReason = "";
bool           g_sessionOk = true;
bool           g_newsBlackout = false;

// Mode switch & Helper functions identical to original
string ModeLockFile() { return StringFormat("DukeDantalion_ModeLock_%s_%d.txt", _Symbol, (int)InpMagicNumber); }

bool HasOpenPositionForUs() {
   for(int i = PositionsTotal() - 1; i >= 0; i--) {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if((long)PositionGetInteger(POSITION_MAGIC) != InpMagicNumber) continue;
      return true;
   }
   return false;
}

bool ModeSwitchIsSafe(ENUM_ACCOUNT_MODE newMode, string &reasonOut) {
   int prevMode = -1;
   if(FileIsExist(ModeLockFile())) {
      int h = FileOpen(ModeLockFile(), FILE_READ | FILE_TXT | FILE_ANSI);
      if(h != INVALID_HANDLE) {
         prevMode = (int)StringToInteger(FileReadString(h));
         FileClose(h);
      }
   }
   if(prevMode != -1 && prevMode != (int)newMode && HasOpenPositionForUs()) {
      reasonOut = "Close positions first.";
      return false;
   }
   int h = FileOpen(ModeLockFile(), FILE_WRITE | FILE_TXT | FILE_ANSI);
   if(h != INVALID_HANDLE) {
      FileWriteString(h, IntegerToString((int)newMode));
      FileClose(h);
   }
   return true;
}

// OnInit/OnDeinit identical to original
int OnInit() {
   string reason;
   if(!ModeSwitchIsSafe(InpAccountMode, reason)) return(INIT_FAILED);
   g_trade.SetExpertMagicNumber(InpMagicNumber);
   g_trade.SetDeviationInPoints(InpSlippagePoints);
   g_store.Init(_Symbol, InpMagicNumber, InpAccountMode);
   if(InpAllowChallengeReset) g_store.ResetChallenge();
   g_profile = GetRuleProfile(InpAccountMode, InpPersonalRiskPct, InpPersonalMaxDailyLossPct, InpPersonalMaxTotalLossPct);
   g_guard.Init(g_profile, GetPointer(g_store));
   g_smcExec.Init(_Symbol, InpExecutionTf, InpSmcSwingArm, InpSmcLookback);
   g_smcConfirm.Init(_Symbol, InpConfirmTf, InpSmcSwingArm, InpSmcLookback);
   g_smcBias.Init(_Symbol, InpBiasTf, InpSmcSwingArm, InpSmcLookback);
   g_filter.Init(_Symbol);
   g_hAtrEntry = iATR(_Symbol, InpExecutionTf, 14);
   if(g_hAtrEntry == INVALID_HANDLE) return(INIT_FAILED);
   g_logger.Init(_Symbol, InpMagicNumber);
   if(InpUseDxyCorrelation) g_correlation.Init(InpExecutionTf);
   g_panel.Init(StringFormat("DDP_%d_", InpMagicNumber));
   LoadPosMetaFromDisk();
   return(INIT_SUCCEEDED);
}

void OnDeinit(const int reason) {
   if(g_hAtrEntry != INVALID_HANDLE) IndicatorRelease(g_hAtrEntry);
   g_correlation.Release();
   g_panel.Clear();
   Comment("");
}

// Meta Struct
struct PosMeta {
   ulong  ticket;
   double tp1;
   double tp2;
   bool   tp1Hit;
   bool   tp2Hit;
   double originalVolume;   
   string patternName;
   int    confluence;
   int    trendScore;
   double zoneQuality;
   double entryPrice;
   double sl;
   double tpFinal;
   bool   isBuy;
   double riskAmt;
};
PosMeta g_posMeta[];

int FindPosMeta(ulong ticket) {
   for(int i = 0; i < ArraySize(g_posMeta); i++)
      if(g_posMeta[i].ticket == ticket) return i;
   return -1;
}

void RemovePosMeta(ulong ticket) {
   int idx = FindPosMeta(ticket);
   if(idx < 0) return;
   int last = ArraySize(g_posMeta) - 1;
   g_posMeta[idx] = g_posMeta[last];
   ArrayResize(g_posMeta, last);
   SavePosMetaToDisk();
}

// FIX: Memory Cleanup added in OnTradeTransaction
void OnTradeTransaction(const MqlTradeTransaction &trans, const MqlTradeRequest &request, const MqlTradeResult &result) {
   if(trans.type != TRADE_TRANSACTION_DEAL_ADD) return;
   if(!HistoryDealSelect(trans.deal)) return;
   if(HistoryDealGetInteger(trans.deal, DEAL_MAGIC) != InpMagicNumber) return;
   if(HistoryDealGetString(trans.deal, DEAL_SYMBOL) != _Symbol) return;

   long entry = HistoryDealGetInteger(trans.deal, DEAL_ENTRY);
   if(entry != DEAL_ENTRY_OUT && entry != DEAL_ENTRY_OUT_BY) return; 

   double profit = HistoryDealGetDouble(trans.deal, DEAL_PROFIT) + HistoryDealGetDouble(trans.deal, DEAL_SWAP) + HistoryDealGetDouble(trans.deal, DEAL_COMMISSION);
   g_store.RegisterTradeResult(profit);

   int idx = FindPosMeta(trans.position);
   if(idx >= 0) {
      TradeLogEntry log;
      log.PositionTicket = trans.position;
      log.CloseTime    = TimeCurrent();
      log.Symbol       = _Symbol;
      log.Mode         = g_profile.Name;
      log.Direction    = g_posMeta[idx].isBuy ? "BUY" : "SELL";
      log.PatternName  = g_posMeta[idx].patternName;
      log.Confluence   = g_posMeta[idx].confluence;
      log.TrendScore   = g_posMeta[idx].trendScore;
      log.ZoneQuality  = g_posMeta[idx].zoneQuality;
      log.EntryPrice   = g_posMeta[idx].entryPrice;
      log.Sl           = g_posMeta[idx].sl;
      log.Tp1          = g_posMeta[idx].tp1;
      log.Tp2          = g_posMeta[idx].tp2;
      log.TpFinal      = g_posMeta[idx].tpFinal;
      log.Volume       = HistoryDealGetDouble(trans.deal, DEAL_VOLUME);
      log.Profit       = profit;
      log.RMultiple    = (g_posMeta[idx].riskAmt > 0) ? profit / g_posMeta[idx].riskAmt : 0.0;
      log.Result       = (profit > 0) ? "WIN" : (profit < 0) ? "LOSS" : "BE";
      log.IsPartial    = PositionSelectByTicket(trans.position); 
      g_logger.LogTrade(log);
      
      // FIX: Clean up metadata immediately for fully closed positions
      if(!log.IsPartial) RemovePosMeta(trans.position);
   }
}

// Tick and evaluation Logic identical, just applying the zero divide fix
void OnTick() {
   g_store.RollDayIfNeeded();
   g_filter.UpdateSpreadHistory();
   bool isNewBar = (iTime(_Symbol, InpExecutionTf, 0) != g_lastBarTime);
   
   if(isNewBar) {
      g_lastBarTime = iTime(_Symbol, InpExecutionTf, 0);
      g_mgmtSmcExec = g_smcExec.Evaluate(1);
      g_sessionOk = !InpUseSessionFilter || g_filter.SessionOk(InpSessionStartHour, InpSessionEndHour);
      g_newsBlackout = InpUseNewsFilter && g_filter.NewsBlackoutActive(InpNewsBufferMinutes, CALENDAR_IMPORTANCE_HIGH);
   }

   ENUM_GUARD_RESULT guardResult = g_guard.CheckBeforeEntry();
   ManageOpenPositions();

   bool executionOk = true;
   string blockReason = "";
   if(InpUseSpreadFilter && !g_filter.SpreadOk(InpMaxSpreadMultiplier)) { executionOk = false; blockReason = "Spread too wide"; }
   else if(!g_sessionOk) { executionOk = false; blockReason = "Outside trading session"; }
   else if(g_newsBlackout) { executionOk = false; blockReason = "High-impact news window"; }
   g_lastFilterBlockReason = blockReason;

   if(guardResult == GUARD_OK && executionOk && isNewBar && !HasOpenPositionForUs()) {
      EvaluateEntrySignal();
   }

   DrawStatusPanel(guardResult);
}

string SmcDirText(ENUM_SMC_BIAS d) { return d == SMC_BULL ? "BULL" : d == SMC_BEAR ? "BEAR" : "NONE"; }

void EvaluateEntrySignal() {
   int shift = 1;
   SMCState smcBias    = g_smcBias.Evaluate(1);
   SMCState smcConfirm = g_smcConfirm.Evaluate(1);
   SMCState smcExec    = g_smcExec.Evaluate(shift);

   g_lastSmcBias    = smcBias;
   g_lastSmcConfirm = smcConfirm;
   g_lastSmcExec    = smcExec;

   ENUM_SMC_BIAS dir = smcBias.structureBias;
   if(dir == SMC_NEUTRAL) return;
   if(smcConfirm.structureBias != SMC_NEUTRAL && smcConfirm.structureBias != dir) return;
   if(smcExec.structureBias != dir) return;

   bool freshBreak = (dir == SMC_BULL) ? (smcExec.bosBull || smcExec.chochBull) : (smcExec.bosBear || smcExec.chochBear);
   double execHigh = iHigh(_Symbol, InpExecutionTf, shift);
   double execLow  = iLow(_Symbol, InpExecutionTf, shift);
   bool touchedBullOB  = smcExec.bullishOB.valid  && !smcExec.bullishOB.mitigated && execLow <= smcExec.bullishOB.top  && execHigh >= smcExec.bullishOB.bottom;
   bool touchedBullFVG = smcExec.bullishFVG.valid && !smcExec.bullishFVG.mitigated && execLow <= smcExec.bullishFVG.top && execHigh >= smcExec.bullishFVG.bottom;
   bool touchedBearOB  = smcExec.bearishOB.valid  && !smcExec.bearishOB.mitigated && execHigh >= smcExec.bearishOB.bottom && execLow <= smcExec.bearishOB.top;
   bool touchedBearFVG = smcExec.bearishFVG.valid && !smcExec.bearishFVG.mitigated && execHigh >= smcExec.bearishFVG.bottom && execLow <= smcExec.bearishFVG.top;
   bool zoneReturn = (dir == SMC_BULL) ? (touchedBullOB || touchedBullFVG) : (touchedBearOB || touchedBearFVG);
   
   if(!freshBreak && !zoneReturn) return;

   bool sweepInDir = (dir == SMC_BULL) ? (smcExec.sweepLow || smcConfirm.sweepLow) : (smcExec.sweepHigh || smcConfirm.sweepHigh);
   if(InpRequireLiquiditySweep && !sweepInDir) return;

   ENUM_TREND_DIR dirForDxy = (dir == SMC_BULL) ? TREND_BULL : TREND_BEAR;
   if(InpUseDxyCorrelation && g_correlation.IsAvailable() && !g_correlation.Confirms(dirForDxy)) return;

   int confluence = (int)MathRound(smcBias.score * 0.25 + smcConfirm.score * 0.30 + smcExec.score * 0.45);
   if(InpUseDxyCorrelation) confluence += g_correlation.ScoreAdjustment(dirForDxy);
   confluence = MathMax(0, MathMin(100, confluence));
   g_lastConfluence = confluence;
   
   if(confluence < InpMinConfluenceScore) return;

   double atrBuf[]; ArraySetAsSeries(atrBuf, true);
   double atrVal = 0.0;
   if(CopyBuffer(g_hAtrEntry, 0, shift, 1, atrBuf) > 0) atrVal = atrBuf[0];

   double entry, sl, tp1, tp2, tpFinal, risk;
   bool isBuy = (dir == SMC_BULL);
   double structRef;
   
   if(isBuy) {
      if(smcExec.sweepLow) structRef = smcExec.sweepLowExtreme;
      else if(smcExec.bullishOB.valid && !smcExec.bullishOB.mitigated) structRef = smcExec.bullishOB.bottom;
      else if(smcExec.bullishFVG.valid && !smcExec.bullishFVG.mitigated) structRef = smcExec.bullishFVG.bottom;
      else structRef = smcExec.lastSwingLow;
      entry = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      sl    = structRef - atrVal * InpAtrSlBuffer;
      risk  = entry - sl;
   } else {
      if(smcExec.sweepHigh) structRef = smcExec.sweepHighExtreme;
      else if(smcExec.bearishOB.valid && !smcExec.bearishOB.mitigated) structRef = smcExec.bearishOB.top;
      else if(smcExec.bearishFVG.valid && !smcExec.bearishFVG.mitigated) structRef = smcExec.bearishFVG.top;
      else structRef = smcExec.lastSwingHigh;
      entry = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      sl    = structRef + atrVal * InpAtrSlBuffer;
      risk  = sl - entry;
   }

   double point = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   long stopLevelPts   = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);
   long freezeLevelPts = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_FREEZE_LEVEL);
   double minDist = MathMax(stopLevelPts, freezeLevelPts) * point;
   if(minDist > 0) {
      if(isBuy && (entry - sl) < minDist) sl = entry - minDist;
      if(!isBuy && (sl - entry) < minDist) sl = entry + minDist;
      risk = isBuy ? (entry - sl) : (sl - entry);
   }

   double riskPct = g_guard.RiskPerTradePct() * g_guard.GetAdaptiveRiskMultiplier();
   double riskAmt = AccountInfoDouble(ACCOUNT_BALANCE) * (riskPct / 100.0);
   double tickValue = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   double tickSize  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);

   // FIX: Prevent Zero Divide Error
   if(tickSize <= 0 || tickValue <= 0 || risk <= 0) {
      Print("DukeDantalion ERROR: Invalid tick metrics or zero SL distance. Trade Aborted.");
      return; 
   }

   double lossPerLot = (risk / tickSize) * tickValue;
   double volume = riskAmt / lossPerLot;
   double volMin  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double volMax  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double volStep = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   volume = MathFloor(volume / volStep) * volStep;
   volume = MathMax(volume, volMin);
   volume = MathMin(volume, volMax);

   double marginRequired = 0.0;
   ENUM_ORDER_TYPE orderType = isBuy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
   if(OrderCalcMargin(orderType, _Symbol, volume, entry, marginRequired)) {
      double freeMargin = AccountInfoDouble(ACCOUNT_MARGIN_FREE);
      if(marginRequired > freeMargin && marginRequired > 0) {
         double scale = freeMargin / marginRequired * 0.95;
         volume = MathFloor((volume * scale) / volStep) * volStep;
         volume = MathMax(volume, 0.0); 
      }
   }
   if(volume < volMin) return;
   
   tp1 = isBuy ? entry + risk * InpTp1Rr : entry - risk * InpTp1Rr;
   tp2 = isBuy ? entry + risk * InpTp2Rr : entry - risk * InpTp2Rr;
   tpFinal = isBuy ? entry + risk * InpTpFinalRr : entry - risk * InpTpFinalRr;

   string smcTag = freshBreak ? (isBuy ? (smcExec.chochBull ? "CHoCH+" : "BOS+") : (smcExec.chochBear ? "CHoCH-" : "BOS-")) : "ZoneReturn";
   if(sweepInDir) smcTag += "+Sweep";
   string comment = StringFormat("DD|%s|%d", smcTag, confluence);
   
   double actualRiskAmt = volume * lossPerLot;
   double zoneQuality = (atrVal > 0.0) ? (risk / atrVal) : 0.0;
   ulong newTicket = 0;
   
   bool sent = SendOrderWithRetry(isBuy, volume, sl, tpFinal, comment, newTicket);
   if(sent) {
      RegisterNewPositionMeta(newTicket, tp1, tp2, tpFinal, smcTag, confluence, smcExec.score, zoneQuality, entry, sl, isBuy, actualRiskAmt);
      g_store.RegisterTradeOpened(); 
   }
}

bool IsRetryableError(uint code) {
   return code == TRADE_RETCODE_REQUOTE || code == TRADE_RETCODE_TIMEOUT || code == TRADE_RETCODE_PRICE_OFF || code == TRADE_RETCODE_PRICE_CHANGED || code == TRADE_RETCODE_CONNECTION || code == TRADE_RETCODE_TOO_MANY_REQUESTS;
}

bool SendOrderWithRetry(bool isBuy, double volume, double sl, double tp, string comment, ulong &posTicketOut) {
   posTicketOut = 0;
   for(int attempt = 1; attempt <= InpMaxOrderRetries; attempt++) {
      double freshEntry = isBuy ? SymbolInfoDouble(_Symbol, SYMBOL_ASK) : SymbolInfoDouble(_Symbol, SYMBOL_BID);
      bool ok = isBuy ? g_trade.Buy(volume, _Symbol, freshEntry, sl, tp, comment) : g_trade.Sell(volume, _Symbol, freshEntry, sl, tp, comment);
      if(ok) {
         ulong dealTicket = g_trade.ResultDeal();
         if(dealTicket != 0 && HistoryDealSelect(dealTicket)) posTicketOut = (ulong)HistoryDealGetInteger(dealTicket, DEAL_POSITION_ID);
         return true;
      }
      uint code = g_trade.ResultRetcode();
      if(!IsRetryableError(code)) return false;
      if(attempt < InpMaxOrderRetries) Sleep(InpRetryDelayMs);
   }
   return false;
}

void RegisterNewPositionMeta(ulong ticket, double tp1, double tp2, double tpFinal, string patternName, int confluence, int trendScore, double zoneQuality, double entryPrice, double sl, bool isBuy, double riskAmt) {
   if(ticket == 0 || !PositionSelectByTicket(ticket)) return;
   if(FindPosMeta(ticket) >= 0) return; 

   int n = ArraySize(g_posMeta);
   ArrayResize(g_posMeta, n + 1);
   g_posMeta[n].ticket         = ticket;
   g_posMeta[n].tp1            = tp1;
   g_posMeta[n].tp2            = tp2;
   g_posMeta[n].tp1Hit         = false;
   g_posMeta[n].tp2Hit         = false;
   g_posMeta[n].originalVolume = PositionGetDouble(POSITION_VOLUME);
   g_posMeta[n].patternName    = patternName;
   g_posMeta[n].confluence     = confluence;
   g_posMeta[n].trendScore     = trendScore;
   g_posMeta[n].zoneQuality    = zoneQuality;
   g_posMeta[n].entryPrice     = entryPrice;
   g_posMeta[n].sl             = sl;
   g_posMeta[n].tpFinal        = tpFinal;
   g_posMeta[n].isBuy          = isBuy;
   g_posMeta[n].riskAmt        = riskAmt;
   SavePosMetaToDisk();
}

string PosMetaFile() { return StringFormat("DukeDantalion_PosMeta_%s_%d.txt", _Symbol, (int)InpMagicNumber); }

void SavePosMetaToDisk() {
   int h = FileOpen(PosMetaFile(), FILE_WRITE | FILE_TXT | FILE_ANSI);
   if(h == INVALID_HANDLE) return;
   for(int i = 0; i < ArraySize(g_posMeta); i++) {
      PosMeta m = g_posMeta[i];
      FileWriteString(h, StringFormat("%I64u|%.5f|%.5f|%d|%d|%.2f|%s|%d|%d|%.2f|%.5f|%.5f|%.5f|%d|%.2f\n", m.ticket, m.tp1, m.tp2, m.tp1Hit ? 1 : 0, m.tp2Hit ? 1 : 0, m.originalVolume, m.patternName, m.confluence, m.trendScore, m.zoneQuality, m.entryPrice, m.sl, m.tpFinal, m.isBuy ? 1 : 0, m.riskAmt));
   }
   FileClose(h);
}

void LoadPosMetaFromDisk() {
   string fn = PosMetaFile();
   if(!FileIsExist(fn)) return;
   int h = FileOpen(fn, FILE_READ | FILE_TXT | FILE_ANSI);
   if(h == INVALID_HANDLE) return;
   ArrayResize(g_posMeta, 0);
   while(!FileIsEnding(h)) {
      string line = FileReadString(h);
      if(StringLen(line) == 0) continue;
      string parts[];
      int n = StringSplit(line, '|', parts);
      if(n < 15) continue;
      int idx = ArraySize(g_posMeta);
      ArrayResize(g_posMeta, idx + 1);
      g_posMeta[idx].ticket         = (ulong)StringToInteger(parts[0]);
      g_posMeta[idx].tp1            = StringToDouble(parts[1]);
      g_posMeta[idx].tp2            = StringToDouble(parts[2]);
      g_posMeta[idx].tp1Hit         = (StringToInteger(parts[3]) == 1);
      g_posMeta[idx].tp2Hit         = (StringToInteger(parts[4]) == 1);
      g_posMeta[idx].originalVolume = StringToDouble(parts[5]);
      g_posMeta[idx].patternName    = parts[6];
      g_posMeta[idx].confluence     = (int)StringToInteger(parts[7]);
      g_posMeta[idx].trendScore     = (int)StringToInteger(parts[8]);
      g_posMeta[idx].zoneQuality    = StringToDouble(parts[9]);
      g_posMeta[idx].entryPrice     = StringToDouble(parts[10]);
      g_posMeta[idx].sl             = StringToDouble(parts[11]);
      g_posMeta[idx].tpFinal        = StringToDouble(parts[12]);
      g_posMeta[idx].isBuy          = (StringToInteger(parts[13]) == 1);
      g_posMeta[idx].riskAmt        = StringToDouble(parts[14]);
   }
   FileClose(h);
   for(int i = ArraySize(g_posMeta) - 1; i >= 0; i--)
      if(!PositionSelectByTicket(g_posMeta[i].ticket))
         RemovePosMeta(g_posMeta[i].ticket);
}

void ManageOpenPositions() {
   SMCState execState = g_mgmtSmcExec;
   double point = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   long stopLevelPts   = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);
   long freezeLevelPts = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_FREEZE_LEVEL);
   double minDist = MathMax(stopLevelPts, freezeLevelPts) * point;

   for(int i = PositionsTotal() - 1; i >= 0; i--) {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if((long)PositionGetInteger(POSITION_MAGIC) != InpMagicNumber) continue;

      int idx = FindPosMeta(ticket);
      if(idx < 0) continue; 

      long   type  = PositionGetInteger(POSITION_TYPE);
      double entry = PositionGetDouble(POSITION_PRICE_OPEN);
      double vol   = PositionGetDouble(POSITION_VOLUME);
      double curSl = PositionGetDouble(POSITION_SL);
      double curTp = PositionGetDouble(POSITION_TP);
      bool   isBuy = (type == POSITION_TYPE_BUY);
      double bid   = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      double ask   = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      double price = isBuy ? bid : ask;

      if(!g_posMeta[idx].tp1Hit) {
         if(InpTp1ClosePct <= 0.0) {
            g_posMeta[idx].tp1Hit = true;
            SavePosMetaToDisk();
            continue;
         }
         double tp1 = g_posMeta[idx].tp1;
         bool tp1Reached = isBuy ? (price >= tp1) : (price <= tp1);
         if(!tp1Reached) continue;

         double volMin  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
         double volStep = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
         double pct1 = MathMin(100.0, InpTp1ClosePct) / 100.0;
         double closeVol = MathFloor((g_posMeta[idx].originalVolume * pct1) / volStep) * volStep;
         closeVol = MathMax(closeVol, volMin);

         if(closeVol < vol) g_trade.PositionClosePartial(ticket, closeVol);
         else g_trade.PositionClose(ticket);

         if(PositionSelectByTicket(ticket)) {
            double beSl = entry;
            if(minDist > 0) {
               if(isBuy  && (price - beSl) < minDist) beSl = price - minDist;
               if(!isBuy && (beSl - price) < minDist) beSl = price + minDist;
            }
            g_trade.PositionModify(ticket, beSl, PositionGetDouble(POSITION_TP));
         }
         g_posMeta[idx].tp1Hit = true;
         SavePosMetaToDisk();
         continue; 
      }

      if(!g_posMeta[idx].tp2Hit) {
         if(InpTp2ClosePct <= 0.0) {
            g_posMeta[idx].tp2Hit = true;
            SavePosMetaToDisk();
            continue;
         }
         double tp2 = g_posMeta[idx].tp2;
         bool tp2Reached = isBuy ? (price >= tp2) : (price <= tp2);
         if(tp2Reached) {
            double volMin  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
            double volStep = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
            double pct2 = MathMin(100.0, InpTp2ClosePct) / 100.0;
            double closeVol = MathFloor((g_posMeta[idx].originalVolume * pct2) / volStep) * volStep;
            closeVol = MathMax(closeVol, volMin);

            if(closeVol < vol) g_trade.PositionClosePartial(ticket, closeVol);
            else g_trade.PositionClose(ticket);

            if(PositionSelectByTicket(ticket)) {
               double lockSl = g_posMeta[idx].tp1;
               bool lockImproves = isBuy ? (lockSl > entry) : (lockSl < entry);
               double targetSl = lockImproves ? lockSl : entry;
               if(minDist > 0) {
                  if(isBuy  && (price - targetSl) < minDist) targetSl = price - minDist;
                  if(!isBuy && (targetSl - price) < minDist) targetSl = price + minDist;
               }
               g_trade.PositionModify(ticket, targetSl, PositionGetDouble(POSITION_TP));
            }
            g_posMeta[idx].tp2Hit = true;
            SavePosMetaToDisk();
            continue; 
         }
      }

      if(!InpUseTrailingAfterTp1) continue;
      double candidateSl = isBuy ? execState.structuralStopLong : execState.structuralStopShort;
      if(candidateSl == 0.0) continue;

      bool improves = isBuy ? (candidateSl > curSl) : (candidateSl < curSl);
      if(!improves) continue;
      if(minDist > 0) {
         if(isBuy  && (price - candidateSl) < minDist) candidateSl = price - minDist;
         if(!isBuy && (candidateSl - price) < minDist) candidateSl = price + minDist;
      }
      bool stillImproves = isBuy ? (candidateSl > curSl && candidateSl < price) : (candidateSl < curSl && candidateSl > price);
      if(!stillImproves) continue;

      if(g_trade.PositionModify(ticket, candidateSl, curTp)) {
         g_posMeta[idx].sl = candidateSl;
      }
   }

   for(int i = ArraySize(g_posMeta) - 1; i >= 0; i--) {
      if(!PositionSelectByTicket(g_posMeta[i].ticket))
         RemovePosMeta(g_posMeta[i].ticket);
   }
}

void DrawStatusPanel(ENUM_GUARD_RESULT guardResult) {
   AccountState st = g_store.Get();
   double equity  = AccountInfoDouble(ACCOUNT_EQUITY);
   double balance = AccountInfoDouble(ACCOUNT_BALANCE);

   color guardColor = (guardResult == GUARD_OK) ? clrLimeGreen : clrRed;
   bool showDailyLoss = g_profile.EnforceDailyLoss;
   double dailyLossPctUsed = 0.0;
   
   if(showDailyLoss) {
      double dailyFloor = st.DayStartBalance * (1.0 - g_profile.MaxDailyLossPct / 100.0);
      double totalRoom  = st.DayStartBalance - dailyFloor;
      double usedRoom   = st.DayStartBalance - equity;
      dailyLossPctUsed  = (totalRoom > 0) ? (usedRoom / totalRoom) * 100.0 : 0.0;
   }

   bool showTarget = (g_profile.ProfitTargetPct > 0.0);
   double targetPctDone = 0.0;
   if(showTarget) {
      double targetAmt = st.ChallengeStartBalance * (g_profile.ProfitTargetPct / 100.0);
      targetPctDone = (targetAmt > 0) ? (st.TotalPhaseProfit / targetAmt) * 100.0 : 0.0;
   }

   string biasLine    = StringFormat("H1 Bias: %s  Score:%d", SmcDirText(g_lastSmcBias.structureBias), g_lastSmcBias.score);
   string confirmLine = StringFormat("M15 Confirm: %s  Score:%d", SmcDirText(g_lastSmcConfirm.structureBias), g_lastSmcConfirm.score);
   string execEventTxt = g_lastSmcExec.chochBull ? "CHoCH+" : g_lastSmcExec.chochBear ? "CHoCH-" :
                         g_lastSmcExec.bosBull   ? "BOS+"   : g_lastSmcExec.bosBear   ? "BOS-"   :
                         g_lastSmcExec.sweepLow  ? "SweepLow" : g_lastSmcExec.sweepHigh ? "SweepHigh" : "-";
                         
   string execLine = StringFormat("M1 Exec: %s  %s  Confluence:%d/%d", SmcDirText(g_lastSmcExec.structureBias), execEventTxt, g_lastConfluence, InpMinConfluenceScore);
   string filterLine  = StringFormat("Spread:%.1f/%.1f  %s", g_filter.CurrentSpreadPoints(), g_filter.AverageSpreadPoints(), g_lastFilterBlockReason == "" ? "OK" : g_lastFilterBlockReason);
   
   g_panel.Render(g_profile.Name, g_guard.ResultToText(guardResult), guardColor, equity, balance, showDailyLoss, dailyLossPctUsed, showTarget, targetPctDone, biasLine, confirmLine, execLine, filterLine);
}
