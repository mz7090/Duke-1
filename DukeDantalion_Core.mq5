//+------------------------------------------------------------------+
//|                                          DukeDantalion_Core.mq5  |
//|  Mode switching + persistent state + prop-firm guard, wired to a |
//|  Smart Money Concepts engine (Market Structure BOS/CHoCH, Order  |
//|  Blocks, Fair Value Gaps, Liquidity Sweeps) across three         |
//|  timeframes, plus spread/session/news/DXY execution filters and  |
//|  order retry logic.                                              |
//|  Three-stage scale-out: TP1 partial -> TP2 partial + SL lock ->  |
//|  runner trailed on the latest confirmed SMC swing point, with a  |
//|  broker-side TpFinal safety net.                                 |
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
#include "CorrelationFilter.mqh" // pulls in TrendEngine.mqh itself, for DXY-side direction only
#include "StatusPanel.mqh"

//====================================================================
//  Inputs
//====================================================================
input group "== Account Mode =="
input ENUM_ACCOUNT_MODE InpAccountMode          = MODE_PERSONAL;
input long              InpMagicNumber          = 991100;
input int               InpSlippagePoints       = 30;   // max acceptable slippage on gold's fast moves

input group "== Personal Mode Settings (ignored in Prop modes) =="
input double InpPersonalRiskPct                 = 1.0;   // risk % per trade
input double InpPersonalMaxDailyLossPct         = 5.0;   // 0 = disabled
input double InpPersonalMaxTotalLossPct         = 15.0;  // 0 = disabled

input group "== Smart Money Concepts (SMC) - full entry engine =="
input ENUM_TIMEFRAMES InpExecutionTf            = PERIOD_M1;   // trigger TF: sweep / fresh BOS-CHoCH / OB-FVG return
input ENUM_TIMEFRAMES InpConfirmTf              = PERIOD_M15;  // must not oppose the bias TF structure
input ENUM_TIMEFRAMES InpBiasTf                 = PERIOD_H1;   // sets the mandatory trade direction
input int    InpMinConfluenceScore              = 65;    // 0-100, entry threshold (fused SMC score across 3 TFs)
input double InpAtrSlBuffer                     = 0.15;  // extra ATR buffer beyond the SMC structural SL reference
input double InpTp1Rr                           = 1.2;
input double InpTp2Rr                           = 2.5;
input double InpTpFinalRr                       = 4.0;   // broker-side safety net for the runner
input double InpTp1ClosePct                     = 40.0;  // % of ORIGINAL volume closed at TP1
input double InpTp2ClosePct                     = 30.0;  // % of ORIGINAL volume closed at TP2 (remainder = runner)
input bool   InpUseTrailingAfterTp1              = true;  // trail the runner using the latest confirmed SMC swing point
input bool   InpRequireLiquiditySweep            = false; // hard-require a stop-hunt (confirm or exec TF) before entry
input int    InpSmcSwingArm                     = 2;      // bars required on each side to confirm a swing high/low
input int    InpSmcLookback                     = 60;     // bars scanned back for structure/OB/FVG, per timeframe

input group "== Execution Quality Filters =="
input bool   InpUseSpreadFilter                 = true;
input double InpMaxSpreadMultiplier             = 1.8;   // vs 30-tick rolling average
input bool   InpUseSessionFilter                = true;
input int    InpSessionStartHour                = 7;     // server time, London open area
input int    InpSessionEndHour                  = 20;    // server time, NY close area
input bool   InpUseNewsFilter                   = true;
input int    InpNewsBufferMinutes               = 15;    // block +/- N minutes around high-impact USD news
input int    InpMaxOrderRetries                 = 3;
input int    InpRetryDelayMs                    = 300;
input bool   InpUseDxyCorrelation                = true;
input bool   InpDebugLogging                     = false;  // print signal funnel to Journal for troubleshooting

input group "== Misc =="
input bool   InpAllowChallengeReset             = false; // manual override, see OnInit note

//====================================================================
//  Globals
//====================================================================
CTrade         g_trade;
CStateStore    g_store;
CPropFirmGuard g_guard;
RuleProfile    g_profile;

CSMCEngine     g_smcExec;     // execution timeframe (e.g. M1) - the trigger TF
CSMCEngine     g_smcConfirm;  // confirmation timeframe (e.g. M15)
CSMCEngine     g_smcBias;     // higher bias timeframe (e.g. H1) - sets mandatory direction
CMarketFilter  g_filter;
CTradeLogger   g_logger;
CCorrelationFilter g_correlation;
CStatusPanel   g_panel;
int            g_hAtrEntry = INVALID_HANDLE; // dedicated ATR handle for SL buffer calc, created once

datetime       g_lastBarTime = 0;
SMCState       g_lastSmcExec;
SMCState       g_lastSmcConfirm;
SMCState       g_lastSmcBias;
SMCState       g_mgmtSmcExec;      // cached once per new bar, used by ManageOpenPositions trailing
int            g_lastConfluence = 0;
string         g_lastFilterBlockReason = "";
bool           g_sessionOk = true;
bool           g_newsBlackout = false;

//====================================================================
//  Mode-switch safety: written every successful init, checked next init
//====================================================================
string ModeLockFile()
{
   return StringFormat("DukeDantalion_ModeLock_%s_%d.txt", _Symbol, (int)InpMagicNumber);
}

bool HasOpenPositionForUs()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if((long)PositionGetInteger(POSITION_MAGIC) != InpMagicNumber) continue;
      return true;
   }
   return false;
}

bool ModeSwitchIsSafe(ENUM_ACCOUNT_MODE newMode, string &reasonOut)
{
   int prevMode = -1;
   if(FileIsExist(ModeLockFile()))
   {
      int h = FileOpen(ModeLockFile(), FILE_READ | FILE_TXT | FILE_ANSI);
      if(h != INVALID_HANDLE)
      {
         prevMode = (int)StringToInteger(FileReadString(h));
         FileClose(h);
      }
   }

   if(prevMode != -1 && prevMode != (int)newMode && HasOpenPositionForUs())
   {
      reasonOut = StringFormat(
         "Refusing to switch mode from %d to %d while a position with magic %d is open on %s. "
         "Close the position first, then change Account Mode.",
         prevMode, (int)newMode, InpMagicNumber, _Symbol);
      return false;
   }

   int h = FileOpen(ModeLockFile(), FILE_WRITE | FILE_TXT | FILE_ANSI);
   if(h != INVALID_HANDLE)
   {
      FileWriteString(h, IntegerToString((int)newMode));
      FileClose(h);
   }
   return true;
}

//====================================================================
//  OnInit
//====================================================================
int OnInit()
{
   string reason;
   if(!ModeSwitchIsSafe(InpAccountMode, reason))
   {
      Print("DukeDantalion INIT FAILED: ", reason);
      Comment("DukeDantalion disabled:\n", reason);
      return(INIT_FAILED);
   }

   g_trade.SetExpertMagicNumber(InpMagicNumber);
   g_trade.SetDeviationInPoints(InpSlippagePoints);

   g_store.Init(_Symbol, InpMagicNumber, InpAccountMode);

   if(InpAllowChallengeReset)
      g_store.ResetChallenge();

   g_profile = GetRuleProfile(InpAccountMode,
                               InpPersonalRiskPct,
                               InpPersonalMaxDailyLossPct,
                               InpPersonalMaxTotalLossPct);

   g_guard.Init(g_profile, GetPointer(g_store));

   g_smcExec.Init(_Symbol, InpExecutionTf, InpSmcSwingArm, InpSmcLookback);
   g_smcConfirm.Init(_Symbol, InpConfirmTf, InpSmcSwingArm, InpSmcLookback);
   g_smcBias.Init(_Symbol, InpBiasTf, InpSmcSwingArm, InpSmcLookback);
   g_filter.Init(_Symbol);
   g_hAtrEntry = iATR(_Symbol, InpExecutionTf, 14);
   if(g_hAtrEntry == INVALID_HANDLE)
   {
      Print("DukeDantalion INIT FAILED: could not create ATR indicator handle.");
      return(INIT_FAILED);
   }
   g_logger.Init(_Symbol, InpMagicNumber);
   if(InpUseDxyCorrelation) g_correlation.Init(InpExecutionTf);
   g_panel.Init(StringFormat("DDP_%d_", InpMagicNumber));
   LoadPosMetaFromDisk();

   if(InpTp1ClosePct + InpTp2ClosePct > 100.0)
      Print(StringFormat("DukeDantalion WARNING: InpTp1ClosePct (%.1f%%) + InpTp2ClosePct (%.1f%%) exceed 100%%. ",
            InpTp1ClosePct, InpTp2ClosePct),
            "TP2 will end up closing the position fully instead of leaving a runner. Adjust the inputs if a runner is intended.");

   //--- self-check: confirm the economic calendar actually has data here.
   //--- Some brokers/servers don't provide calendar data at all, which would
   //--- make InpUseNewsFilter silently do nothing without this warning.
   if(InpUseNewsFilter)
   {
      MqlCalendarValue testValues[];
      datetime from = TimeCurrent() - 30 * 24 * 3600;
      datetime to   = TimeCurrent() + 30 * 24 * 3600;
      bool calOk = CalendarValueHistory(testValues, from, to, NULL, "USD");
      if(!calOk || ArraySize(testValues) == 0)
         Print("DukeDantalion WARNING: economic calendar returned no USD events for +/-30 days. ",
               "InpUseNewsFilter is ON but may have no data to act on - check Journal during backtest/live.");
      else
         Print(StringFormat("DukeDantalion: economic calendar OK, %d USD events found in +/-30 day window.",
               ArraySize(testValues)));
   }

   Print("DukeDantalion initialized. Mode = ", g_profile.Name);
   return(INIT_SUCCEEDED);
}

//====================================================================
//  OnDeinit
//====================================================================
void OnDeinit(const int reason)
{
   if(g_hAtrEntry != INVALID_HANDLE) IndicatorRelease(g_hAtrEntry);
   g_correlation.Release();
   g_panel.Clear();
   Comment("");
}

//====================================================================
//  OnTradeTransaction - feed closed trades back into StateStore
//====================================================================
void OnTradeTransaction(const MqlTradeTransaction &trans,
                         const MqlTradeRequest &request,
                         const MqlTradeResult &result)
{
   if(trans.type != TRADE_TRANSACTION_DEAL_ADD) return;

   if(!HistoryDealSelect(trans.deal)) return;
   if(HistoryDealGetInteger(trans.deal, DEAL_MAGIC) != InpMagicNumber) return;
   if(HistoryDealGetString(trans.deal, DEAL_SYMBOL) != _Symbol) return;

   long entry = HistoryDealGetInteger(trans.deal, DEAL_ENTRY);
   if(entry != DEAL_ENTRY_OUT && entry != DEAL_ENTRY_OUT_BY) return; // only closing deals

   double profit = HistoryDealGetDouble(trans.deal, DEAL_PROFIT)
                  + HistoryDealGetDouble(trans.deal, DEAL_SWAP)
                  + HistoryDealGetDouble(trans.deal, DEAL_COMMISSION);

   g_store.RegisterTradeResult(profit);

   //--- structured CSV log, using the entry context captured when the position was opened
   int idx = FindPosMeta(trans.position);
   if(idx >= 0)
   {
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
      log.IsPartial    = PositionSelectByTicket(trans.position); // still open after this deal = partial close

      g_logger.LogTrade(log);
   }
}

//====================================================================
//  OnTick
//====================================================================
void OnTick()
{
   //--- always keep state fresh, even when flat
   g_store.RollDayIfNeeded();
   g_filter.UpdateSpreadHistory();

   //--- run heavy signal logic once per new bar only (tied to the EXECUTION
   //--- timeframe, not the chart's PERIOD_CURRENT - these can differ if the EA
   //--- is attached to a chart whose period != InpExecutionTf)
   bool isNewBar = (iTime(_Symbol, InpExecutionTf, 0) != g_lastBarTime);
   if(isNewBar)
   {
      g_lastBarTime = iTime(_Symbol, InpExecutionTf, 0);
      g_mgmtSmcExec = g_smcExec.Evaluate(1);

      //--- session/news don't need tick-level granularity, and the calendar lookup
      //--- in particular is not cheap - checking it on every tick during a real-tick
      //--- backtest (hundreds of thousands of ticks) adds real, avoidable overhead
      g_sessionOk = !InpUseSessionFilter || g_filter.SessionOk(InpSessionStartHour, InpSessionEndHour);
      g_newsBlackout = InpUseNewsFilter && g_filter.NewsBlackoutActive(InpNewsBufferMinutes, CALENDAR_IMPORTANCE_HIGH);
   }

   ENUM_GUARD_RESULT guardResult = g_guard.CheckBeforeEntry();

   //--- position management (SL/TP/trailing) must always run, regardless of guard state
   ManageOpenPositions();

   //--- execution-quality gate: spread (per-tick, cheap) / session / news (cached per-bar)
   bool executionOk = true;
   string blockReason = "";
   if(InpUseSpreadFilter && !g_filter.SpreadOk(InpMaxSpreadMultiplier))
   { executionOk = false; blockReason = "Spread too wide"; }
   else if(!g_sessionOk)
   { executionOk = false; blockReason = "Outside trading session"; }
   else if(g_newsBlackout)
   { executionOk = false; blockReason = "High-impact news window"; }
   g_lastFilterBlockReason = blockReason;

   //--- new entries only allowed when guard is OK, filters pass, and this is a fresh bar
   if(guardResult == GUARD_OK && executionOk && isNewBar && !HasOpenPositionForUs())
   {
      EvaluateEntrySignal();
   }

   DrawStatusPanel(guardResult);
}

//====================================================================
//  EvaluateEntrySignal
//  Pure Smart Money Concepts entry model across three timeframes:
//    Bias TF   (H1)  -> sets the mandatory trade direction from the
//                       most recent swing structure sequence
//    Confirm TF(M15) -> must not have an outright opposing structure
//    Exec TF   (M1)  -> the actual trigger: either a fresh BOS/CHoCH
//                       this bar, or price currently sitting inside an
//                       unmitigated Order Block / unfilled FVG in the
//                       bias direction ("return to origin" entry)
//  SL is placed beyond whichever SMC reference triggered the entry
//  (tightest: a swept-liquidity wick extreme; then an OB/FVG zone
//  edge; falling back to the last confirmed swing point), plus a
//  small ATR buffer.
//====================================================================
string SmcDirText(ENUM_SMC_BIAS d)
{
   return d == SMC_BULL ? "BULL" : d == SMC_BEAR ? "BEAR" : "NONE";
}

void EvaluateEntrySignal()
{
   int shift = 1; // last fully closed bar on the execution timeframe

   SMCState smcBias    = g_smcBias.Evaluate(1);     // last CLOSED bar, not the still-forming one
   SMCState smcConfirm = g_smcConfirm.Evaluate(1);
   SMCState smcExec    = g_smcExec.Evaluate(shift);

   g_lastSmcBias    = smcBias;
   g_lastSmcConfirm = smcConfirm;
   g_lastSmcExec    = smcExec;

   if(InpDebugLogging)
      Print(StringFormat("[Signal] Bias=%s(%d) Confirm=%s(%d) Exec=%s(%d) sweepLow=%d sweepHigh=%d",
            SmcDirText(smcBias.structureBias), smcBias.score, SmcDirText(smcConfirm.structureBias), smcConfirm.score,
            SmcDirText(smcExec.structureBias), smcExec.score, (int)smcExec.sweepLow, (int)smcExec.sweepHigh));

   //--- 1) H1 bias structure sets the mandatory direction - no clear structure, no trade
   ENUM_SMC_BIAS dir = smcBias.structureBias;
   if(dir == SMC_NEUTRAL)
   {
      g_lastConfluence = 0;
      if(InpDebugLogging) Print("[Signal] Rejected: H1 bias structure is neutral/choppy");
      return;
   }

   //--- 2) M15 must not be outright opposing the bias (a neutral/consolidating
   //--- M15 inside an H1 trend is normal and tolerated; a confirmed opposite
   //--- M15 structure is a real conflict)
   if(smcConfirm.structureBias != SMC_NEUTRAL && smcConfirm.structureBias != dir)
   {
      g_lastConfluence = 0;
      if(InpDebugLogging) Print("[Signal] Rejected: M15 structure opposes H1 bias direction");
      return;
   }

   //--- 3) M1 must actually confirm the same direction - this is where the trigger lives
   if(smcExec.structureBias != dir)
   {
      g_lastConfluence = 0;
      if(InpDebugLogging) Print("[Signal] Rejected: M1 structure doesn't confirm bias direction yet");
      return;
   }

   //--- 4) require an actual SMC trigger on the exec TF: a fresh BOS/CHoCH this
   //--- bar, OR the current bar's range actually trading INTO an unmitigated OB /
   //--- unfilled FVG in our direction (a genuine touch this bar - not just "some
   //--- unmitigated zone exists somewhere out there")
   bool freshBreak = (dir == SMC_BULL) ? (smcExec.bosBull || smcExec.chochBull)
                                        : (smcExec.bosBear || smcExec.chochBear);

   double execHigh = iHigh(_Symbol, InpExecutionTf, shift);
   double execLow  = iLow(_Symbol, InpExecutionTf, shift);
   bool touchedBullOB  = smcExec.bullishOB.valid  && !smcExec.bullishOB.mitigated
                          && execLow <= smcExec.bullishOB.top  && execHigh >= smcExec.bullishOB.bottom;
   bool touchedBullFVG = smcExec.bullishFVG.valid && !smcExec.bullishFVG.mitigated
                          && execLow <= smcExec.bullishFVG.top && execHigh >= smcExec.bullishFVG.bottom;
   bool touchedBearOB  = smcExec.bearishOB.valid  && !smcExec.bearishOB.mitigated
                          && execHigh >= smcExec.bearishOB.bottom && execLow <= smcExec.bearishOB.top;
   bool touchedBearFVG = smcExec.bearishFVG.valid && !smcExec.bearishFVG.mitigated
                          && execHigh >= smcExec.bearishFVG.bottom && execLow <= smcExec.bearishFVG.top;
   bool zoneReturn = (dir == SMC_BULL) ? (touchedBullOB || touchedBullFVG) : (touchedBearOB || touchedBearFVG);
   if(!freshBreak && !zoneReturn)
   {
      g_lastConfluence = 0;
      if(InpDebugLogging) Print("[Signal] Rejected: no SMC trigger on exec TF (no fresh BOS/CHoCH, no unmitigated OB/FVG)");
      return;
   }

   //--- 5) optional hard requirement: a liquidity sweep (stop hunt) somewhere on
   //--- confirm or exec TF before we'll take the trade - the highest-conviction
   //--- SMC setup, off by default since it's the most selective/restrictive
   bool sweepInDir = (dir == SMC_BULL) ? (smcExec.sweepLow || smcConfirm.sweepLow)
                                        : (smcExec.sweepHigh || smcConfirm.sweepHigh);
   if(InpRequireLiquiditySweep && !sweepInDir)
   {
      g_lastConfluence = 0;
      if(InpDebugLogging) Print("[Signal] Rejected: no liquidity sweep detected (hard-required)");
      return;
   }

   //--- DXY correlation: block gold trades that would require the dollar to
   //--- move against its own current trend (e.g. gold buy while DXY is also rising)
   ENUM_TREND_DIR dirForDxy = (dir == SMC_BULL) ? TREND_BULL : TREND_BEAR;
   if(InpUseDxyCorrelation && g_correlation.IsAvailable() && !g_correlation.Confirms(dirForDxy))
   {
      g_lastConfluence = 0;
      g_lastFilterBlockReason = "DXY correlation conflict";
      return;
   }

   //--- Confluence score: fused across all three timeframes, exec weighted
   //--- heaviest since that's where the actual trigger lives
   int confluence = (int)MathRound(smcBias.score * 0.25 + smcConfirm.score * 0.30 + smcExec.score * 0.45);
   if(InpUseDxyCorrelation) confluence += g_correlation.ScoreAdjustment(dirForDxy);
   confluence = MathMax(0, MathMin(100, confluence));
   g_lastConfluence = confluence;

   if(InpDebugLogging)
      Print(StringFormat("[Signal] Direction=%s Confluence=%d (threshold=%d)",
            SmcDirText(dir), confluence, InpMinConfluenceScore));

   if(confluence < InpMinConfluenceScore)
   {
      if(InpDebugLogging) Print("[Signal] Rejected: confluence below threshold");
      return;
   }

   if(InpDebugLogging) Print("[Signal] PASSED all checks - proceeding to size and send order");

   //--- Structural SL reference, in priority order: a swept-liquidity wick
   //--- extreme (tightest/most precise - exactly beyond the stop hunt), then
   //--- an unmitigated OB/FVG zone edge, falling back to the last confirmed
   //--- swing point. Plus a small ATR buffer beyond it either way.
   double atrBuf[]; ArraySetAsSeries(atrBuf, true);
   double atrVal = 0.0;
   if(CopyBuffer(g_hAtrEntry, 0, shift, 1, atrBuf) > 0) atrVal = atrBuf[0];

   double entry, sl, tp1, tp2, tpFinal, risk;
   bool isBuy = (dir == SMC_BULL);

   double structRef;
   if(isBuy)
   {
      if(smcExec.sweepLow)                                                   structRef = smcExec.sweepLowExtreme;
      else if(smcExec.bullishOB.valid && !smcExec.bullishOB.mitigated)       structRef = smcExec.bullishOB.bottom;
      else if(smcExec.bullishFVG.valid && !smcExec.bullishFVG.mitigated)     structRef = smcExec.bullishFVG.bottom;
      else                                                                   structRef = smcExec.lastSwingLow;

      entry = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      sl    = structRef - atrVal * InpAtrSlBuffer;
      risk  = entry - sl;
      if(risk <= 0) return;
      tp1     = entry + risk * InpTp1Rr;
      tp2     = entry + risk * InpTp2Rr;
      tpFinal = entry + risk * InpTpFinalRr;
   }
   else
   {
      if(smcExec.sweepHigh)                                                  structRef = smcExec.sweepHighExtreme;
      else if(smcExec.bearishOB.valid && !smcExec.bearishOB.mitigated)       structRef = smcExec.bearishOB.top;
      else if(smcExec.bearishFVG.valid && !smcExec.bearishFVG.mitigated)     structRef = smcExec.bearishFVG.top;
      else                                                                   structRef = smcExec.lastSwingHigh;

      entry = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      sl    = structRef + atrVal * InpAtrSlBuffer;
      risk  = sl - entry;
      if(risk <= 0) return;
      tp1     = entry - risk * InpTp1Rr;
      tp2     = entry - risk * InpTp2Rr;
      tpFinal = entry - risk * InpTpFinalRr;
   }

   //--- Broker minimum-distance check: some brokers reject orders whose SL is
   //--- too close to price (SYMBOL_TRADE_STOPS_LEVEL/FREEZE_LEVEL, in points).
   //--- If our structural SL is inside that zone, push it out to the minimum
   //--- allowed distance instead of letting the broker reject the whole order.
   double point = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   long stopLevelPts   = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);
   long freezeLevelPts = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_FREEZE_LEVEL);
   double minDist = MathMax(stopLevelPts, freezeLevelPts) * point;
   if(minDist > 0)
   {
      if(isBuy && (entry - sl) < minDist)      sl = entry - minDist;
      if(!isBuy && (sl - entry) < minDist)     sl = entry + minDist;
      // recompute risk/TPs since sl may have shifted
      risk = isBuy ? (entry - sl) : (sl - entry);
      if(risk <= 0) return;
      tp1 = isBuy ? entry + risk * InpTp1Rr : entry - risk * InpTp1Rr;
      tp2 = isBuy ? entry + risk * InpTp2Rr : entry - risk * InpTp2Rr;
      tpFinal = isBuy ? entry + risk * InpTpFinalRr : entry - risk * InpTpFinalRr;
   }

   //--- Position sizing from risk %, scaled by the guard's adaptive multiplier
   double riskPct = g_guard.RiskPerTradePct() * g_guard.GetAdaptiveRiskMultiplier();
   double riskAmt = AccountInfoDouble(ACCOUNT_BALANCE) * (riskPct / 100.0);

   double tickValue = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   double tickSize  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tickValue <= 0 || tickSize <= 0) return;

   double lossPerLot = (risk / tickSize) * tickValue;
   if(lossPerLot <= 0) return;

   double volume = riskAmt / lossPerLot;
   double volMin  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double volMax  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double volStep = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   volume = MathFloor(volume / volStep) * volStep;
   volume = MathMax(volume, volMin);
   volume = MathMin(volume, volMax);

   //--- Margin check: shrink volume if the account can't actually afford it.
   //--- Prevents a "not enough money" rejection from silently killing a
   //--- signal that was otherwise valid.
   double marginRequired = 0.0;
   ENUM_ORDER_TYPE orderType = isBuy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
   if(OrderCalcMargin(orderType, _Symbol, volume, entry, marginRequired))
   {
      double freeMargin = AccountInfoDouble(ACCOUNT_MARGIN_FREE);
      if(marginRequired > freeMargin && marginRequired > 0)
      {
         double scale = freeMargin / marginRequired * 0.95; // 5% safety buffer
         volume = MathFloor((volume * scale) / volStep) * volStep;
         volume = MathMax(volume, 0.0); // may become 0 - handled below
      }
   }
   if(volume < volMin)
   {
      Print("DukeDantalion: signal valid but volume below broker minimum after margin check - skipping entry.");
      return;
   }

   //--- short label describing which SMC trigger fired, kept under ~12 chars
   //--- since most brokers truncate order comments around 31 chars total
   string smcTag = freshBreak
      ? (isBuy ? (smcExec.chochBull ? "CHoCH+" : "BOS+") : (smcExec.chochBear ? "CHoCH-" : "BOS-"))
      : "ZoneReturn";
   if(sweepInDir) smcTag += "+Sweep";
   string comment = StringFormat("DD|%s|%d", smcTag, confluence);

   //--- recompute actual $ risk from the FINAL volume (may have shrunk for margin
   //--- reasons above) so the CSV log's R-multiple reflects reality, not the
   //--- pre-adjustment target risk
   double actualRiskAmt = volume * lossPerLot;

   //--- how many ATRs wide the stop ended up (a rough OB/FVG/sweep zone-size proxy)
   double zoneQuality = (atrVal > 0.0) ? (risk / atrVal) : 0.0;

   // TpFinal is submitted directly to the broker as the real take-profit, so the
   // runner portion is protected even if the EA/terminal goes offline. TP1 and TP2
   // are both manual partial closes handled every tick in ManageOpenPositions() -
   // this fixes the V11 bug where the far target only existed as EA-side simulation
   // and could be missed entirely on a crash.
   ulong newTicket = 0;
   bool sent = SendOrderWithRetry(isBuy, volume, sl, tpFinal, comment, newTicket);

   if(sent)
   {
      RegisterNewPositionMeta(newTicket, tp1, tp2, tpFinal, smcTag, confluence, smcExec.score, zoneQuality,
                               entry, sl, isBuy, actualRiskAmt);
      g_store.RegisterTradeOpened(); // count against the day it was OPENED, not the day it closes
   }
}

//====================================================================
//  SendOrderWithRetry
//  Retries on transient broker errors (requote, timeout, off-quotes,
//  price changed) with a short delay. Does NOT retry on rejections
//  that won't change on retry (invalid volume, market closed, etc.)
//====================================================================
bool IsRetryableError(uint code)
{
   return code == TRADE_RETCODE_REQUOTE
       || code == TRADE_RETCODE_TIMEOUT
       || code == TRADE_RETCODE_PRICE_OFF
       || code == TRADE_RETCODE_PRICE_CHANGED
       || code == TRADE_RETCODE_CONNECTION
       || code == TRADE_RETCODE_TOO_MANY_REQUESTS;
}

//--- posTicketOut receives the EXACT position ticket the fill created/added to
//--- (via the deal's DEAL_POSITION_ID), so the caller never has to guess which
//--- open position was just the result of this order.
bool SendOrderWithRetry(bool isBuy, double volume, double sl, double tp, string comment, ulong &posTicketOut)
{
   posTicketOut = 0;
   for(int attempt = 1; attempt <= InpMaxOrderRetries; attempt++)
   {
      double freshEntry = isBuy ? SymbolInfoDouble(_Symbol, SYMBOL_ASK)
                                 : SymbolInfoDouble(_Symbol, SYMBOL_BID);

      bool ok = isBuy
         ? g_trade.Buy(volume, _Symbol, freshEntry, sl, tp, comment)
         : g_trade.Sell(volume, _Symbol, freshEntry, sl, tp, comment);

      if(ok)
      {
         ulong dealTicket = g_trade.ResultDeal();
         if(dealTicket != 0 && HistoryDealSelect(dealTicket))
            posTicketOut = (ulong)HistoryDealGetInteger(dealTicket, DEAL_POSITION_ID);
         return true;
      }

      uint code = g_trade.ResultRetcode();
      Print(StringFormat("DukeDantalion order attempt %d/%d failed, retcode=%d (%s)",
            attempt, InpMaxOrderRetries, code, g_trade.ResultRetcodeDescription()));

      if(!IsRetryableError(code)) return false;
      if(attempt < InpMaxOrderRetries) Sleep(InpRetryDelayMs);
   }
   return false;
}

//====================================================================
//  Position meta (TP1 target + hit-state), keyed by position ticket.
//  Needed because MT5 positions only carry ONE broker-side TP (=the far
//  safety-net TpFinal); TP1 and TP2 are both manual partial closes,
//  tracked EA-side, per ticket. Persisted to disk (see
//  SavePosMetaToDisk/LoadPosMetaFromDisk below) so a terminal crash/
//  restart doesn't silently lose the partial-close stage. The broker-
//  side SL/TpFinal always protect the account regardless; this only
//  restores the smarter multi-stage scale-out behaviour.
//====================================================================
struct PosMeta
{
   ulong  ticket;
   double tp1;
   double tp2;
   bool   tp1Hit;
   bool   tp2Hit;
   double originalVolume;   // needed so TP1%/TP2% are both computed off the SAME base
   // entry context, captured at open time, used for CSV logging on close
   string patternName;
   int    confluence;
   int    trendScore;
   double zoneQuality;     // trigger zone height in ATR units at entry time (OB/FVG/sweep size proxy)
   double entryPrice;
   double sl;
   double tpFinal;
   bool   isBuy;
   double riskAmt;
};
PosMeta g_posMeta[];

//--- ticket MUST be the exact position ticket this order just filled into
//--- (see SendOrderWithRetry's posTicketOut, resolved via DEAL_POSITION_ID).
//--- Previously this scanned for "the first position with our symbol/magic
//--- that has no meta yet", which could silently attach a brand-new trade's
//--- TP1/TP2/SL targets to an unrelated pre-existing position sharing the
//--- same symbol+magic (e.g. a manually opened trade) instead of the trade
//--- that was actually just sent.
void RegisterNewPositionMeta(ulong ticket, double tp1, double tp2, double tpFinal, string patternName, int confluence,
                              int trendScore, double zoneQuality, double entryPrice, double sl,
                              bool isBuy, double riskAmt)
{
   if(ticket == 0 || !PositionSelectByTicket(ticket))
   {
      Print("DukeDantalion WARNING: could not resolve the exact position ticket for the order just sent - meta not registered.");
      return;
   }
   if(FindPosMeta(ticket) >= 0) return; // already tracked, shouldn't normally happen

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

int FindPosMeta(ulong ticket)
{
   for(int i = 0; i < ArraySize(g_posMeta); i++)
      if(g_posMeta[i].ticket == ticket) return i;
   return -1;
}

void RemovePosMeta(ulong ticket)
{
   int idx = FindPosMeta(ticket);
   if(idx < 0) return;
   int last = ArraySize(g_posMeta) - 1;
   g_posMeta[idx] = g_posMeta[last];
   ArrayResize(g_posMeta, last);
   SavePosMetaToDisk();
}

//====================================================================
//  PosMeta persistence - so a terminal crash/restart doesn't lose the
//  TP1/TP2 partial-close stage. The broker-side SL/TpFinal always
//  protect the account regardless; this only restores the "smart"
//  multi-stage scale-out behaviour.
//====================================================================
string PosMetaFile() { return StringFormat("DukeDantalion_PosMeta_%s_%d.txt", _Symbol, (int)InpMagicNumber); }

void SavePosMetaToDisk()
{
   int h = FileOpen(PosMetaFile(), FILE_WRITE | FILE_TXT | FILE_ANSI);
   if(h == INVALID_HANDLE) return;
   for(int i = 0; i < ArraySize(g_posMeta); i++)
   {
      PosMeta m = g_posMeta[i];
      FileWriteString(h, StringFormat("%I64u|%.5f|%.5f|%d|%d|%.2f|%s|%d|%d|%.2f|%.5f|%.5f|%.5f|%d|%.2f\n",
         m.ticket, m.tp1, m.tp2, m.tp1Hit ? 1 : 0, m.tp2Hit ? 1 : 0, m.originalVolume,
         m.patternName, m.confluence, m.trendScore,
         m.zoneQuality, m.entryPrice, m.sl, m.tpFinal, m.isBuy ? 1 : 0, m.riskAmt));
   }
   FileClose(h);
}

void LoadPosMetaFromDisk()
{
   string fn = PosMetaFile();
   if(!FileIsExist(fn)) return;

   int h = FileOpen(fn, FILE_READ | FILE_TXT | FILE_ANSI);
   if(h == INVALID_HANDLE) return;

   ArrayResize(g_posMeta, 0);
   while(!FileIsEnding(h))
   {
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

   //--- drop any entry whose position closed while the EA was offline
   for(int i = ArraySize(g_posMeta) - 1; i >= 0; i--)
      if(!PositionSelectByTicket(g_posMeta[i].ticket))
         RemovePosMeta(g_posMeta[i].ticket);
}

//====================================================================
//  ManageOpenPositions - three-stage scale-out
//  STAGE 1 (TP1): partial close InpTp1ClosePct% of the ORIGINAL volume,
//                 move SL to breakeven.
//  STAGE 2 (TP2): partial close InpTp2ClosePct% of the ORIGINAL volume,
//                 move SL up to lock in the TP1 level (more than just
//                 breakeven) on whatever remains.
//  STAGE 3 (Runner): whatever volume is left after TP1+TP2 is trailed
//                 using the latest confirmed SMC swing point (a fresh
//                 higher low for a long, a fresh lower high for a
//                 short), only tightening in the trade's favor. This is
//                 what fixes a move that runs 500+ pips: instead of
//                 sitting at a fixed breakeven/TP1-lock forever, the SL
//                 keeps climbing as the move extends, so a reversal
//                 gives back much less.
//  SL + TpFinal (the broker-side safety-net TP) are always live on the
//  broker regardless of this function running (EA offline, terminal
//  closed, etc.)
//====================================================================
void ManageOpenPositions()
{
   //--- reuse the SMC exec-TF state cached once per new bar (structure only changes on bar close anyway)
   SMCState execState = g_mgmtSmcExec;
   double point = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   long stopLevelPts   = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);
   long freezeLevelPts = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_FREEZE_LEVEL);
   double minDist = MathMax(stopLevelPts, freezeLevelPts) * point;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if((long)PositionGetInteger(POSITION_MAGIC) != InpMagicNumber) continue;

      int idx = FindPosMeta(ticket);
      if(idx < 0) continue; // no TP1 tracked (e.g. manually opened) - leave alone

      long   type  = PositionGetInteger(POSITION_TYPE);
      double entry = PositionGetDouble(POSITION_PRICE_OPEN);
      double vol   = PositionGetDouble(POSITION_VOLUME);
      double curSl = PositionGetDouble(POSITION_SL);
      double curTp = PositionGetDouble(POSITION_TP);
      bool   isBuy = (type == POSITION_TYPE_BUY);
      double bid   = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      double ask   = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      double price = isBuy ? bid : ask;

      if(!g_posMeta[idx].tp1Hit)
      {
         if(InpTp1ClosePct <= 0.0)
         {
            // user disabled TP1 partial entirely - just mark it done, no volume closed,
            // no breakeven move (that's what "disabled" should mean, not "close min lot")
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

         if(closeVol < vol)
            g_trade.PositionClosePartial(ticket, closeVol);
         else
            g_trade.PositionClose(ticket); // too small to split further, close it fully at TP1

         // move SL to breakeven on whatever remains. Apply the same broker
         // minimum-distance clamp the trailing stage uses, and log on failure -
         // without this, a rejection here silently leaves the original structural
         // SL in place, which the code elsewhere assumes has already moved.
         if(PositionSelectByTicket(ticket))
         {
            double beSl = entry;
            if(minDist > 0)
            {
               if(isBuy  && (price - beSl) < minDist) beSl = price - minDist;
               if(!isBuy && (beSl - price) < minDist) beSl = price + minDist;
            }
            if(!g_trade.PositionModify(ticket, beSl, PositionGetDouble(POSITION_TP)) && InpDebugLogging)
               Print(StringFormat("[Manage] Ticket %I64u: breakeven SL modify failed, retcode=%d (%s)",
                     ticket, g_trade.ResultRetcode(), g_trade.ResultRetcodeDescription()));
         }

         g_posMeta[idx].tp1Hit = true;
         SavePosMetaToDisk();
         if(InpDebugLogging) Print(StringFormat("[Manage] Ticket %I64u: TP1 hit, %.2f%% closed, SL->breakeven", ticket, InpTp1ClosePct));
         continue; // don't also process TP2/trailing on the same tick TP1 just fired
      }

      if(!g_posMeta[idx].tp2Hit)
      {
         if(InpTp2ClosePct <= 0.0)
         {
            // user disabled TP2 partial entirely - move straight to the runner/trailing stage
            g_posMeta[idx].tp2Hit = true;
            SavePosMetaToDisk();
            continue;
         }

         double tp2 = g_posMeta[idx].tp2;
         bool tp2Reached = isBuy ? (price >= tp2) : (price <= tp2);
         if(tp2Reached)
         {
            double volMin  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
            double volStep = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
            double pct2 = MathMin(100.0, InpTp2ClosePct) / 100.0;
            double closeVol = MathFloor((g_posMeta[idx].originalVolume * pct2) / volStep) * volStep;
            closeVol = MathMax(closeVol, volMin);

            if(closeVol < vol)
               g_trade.PositionClosePartial(ticket, closeVol);
            else
               g_trade.PositionClose(ticket); // remaining runner too small to split, close fully at TP2

            // lock in more profit on the runner: move SL up to the TP1 level (not just
            // breakeven). Same min-distance clamp + failure logging as the breakeven move.
            if(PositionSelectByTicket(ticket))
            {
               double lockSl = g_posMeta[idx].tp1;
               bool lockImproves = isBuy ? (lockSl > entry) : (lockSl < entry);
               double targetSl = lockImproves ? lockSl : entry;
               if(minDist > 0)
               {
                  if(isBuy  && (price - targetSl) < minDist) targetSl = price - minDist;
                  if(!isBuy && (targetSl - price) < minDist) targetSl = price + minDist;
               }
               if(!g_trade.PositionModify(ticket, targetSl, PositionGetDouble(POSITION_TP)) && InpDebugLogging)
                  Print(StringFormat("[Manage] Ticket %I64u: TP2 SL-lock modify failed, retcode=%d (%s)",
                        ticket, g_trade.ResultRetcode(), g_trade.ResultRetcodeDescription()));
            }

            g_posMeta[idx].tp2Hit = true;
            SavePosMetaToDisk();
            if(InpDebugLogging) Print(StringFormat("[Manage] Ticket %I64u: TP2 hit, %.2f%% closed, SL locked at TP1", ticket, InpTp2ClosePct));
            continue; // don't also trail on the same tick TP2 just fired
         }
      }

      //--- runner stage: trail using the latest confirmed SMC swing point, only tightening in our favor
      //--- (both TP1 and TP2 stages are marked "hit" by now, whether skipped or actually reached)
      if(!InpUseTrailingAfterTp1) continue;

      double candidateSl = isBuy ? execState.structuralStopLong : execState.structuralStopShort;
      if(candidateSl == 0.0) continue; // engine didn't produce a usable level this bar

      bool improves = isBuy ? (candidateSl > curSl) : (candidateSl < curSl);
      if(!improves) continue;

      //--- never let the new SL land inside the broker's minimum-distance zone
      if(minDist > 0)
      {
         if(isBuy  && (price - candidateSl) < minDist) candidateSl = price - minDist;
         if(!isBuy && (candidateSl - price) < minDist) candidateSl = price + minDist;
      }

      //--- re-check improvement after the min-distance clamp, and never move SL
      //--- past the current price (would instantly close/reject the position)
      bool stillImproves = isBuy ? (candidateSl > curSl && candidateSl < price)
                                  : (candidateSl < curSl && candidateSl > price);
      if(!stillImproves) continue;

      if(g_trade.PositionModify(ticket, candidateSl, curTp))
      {
         g_posMeta[idx].sl = candidateSl;
         if(InpDebugLogging)
            Print(StringFormat("[Manage] Ticket %I64u: trailed SL to %.5f (SMC swing point)", ticket, candidateSl));
      }
   }

   //--- cleanup meta for positions that no longer exist
   for(int i = ArraySize(g_posMeta) - 1; i >= 0; i--)
   {
      if(!PositionSelectByTicket(g_posMeta[i].ticket))
         RemovePosMeta(g_posMeta[i].ticket);
   }
}

//====================================================================
//  Status panel
//====================================================================
void DrawStatusPanel(ENUM_GUARD_RESULT guardResult)
{
   AccountState st = g_store.Get();
   double equity  = AccountInfoDouble(ACCOUNT_EQUITY);
   double balance = AccountInfoDouble(ACCOUNT_BALANCE);

   color guardColor = (guardResult == GUARD_OK) ? clrLimeGreen : clrRed;

   bool showDailyLoss = g_profile.EnforceDailyLoss;
   double dailyLossPctUsed = 0.0;
   if(showDailyLoss)
   {
      double dailyFloor = st.DayStartBalance * (1.0 - g_profile.MaxDailyLossPct / 100.0);
      double totalRoom  = st.DayStartBalance - dailyFloor;
      double usedRoom   = st.DayStartBalance - equity;
      dailyLossPctUsed  = (totalRoom > 0) ? (usedRoom / totalRoom) * 100.0 : 0.0;
   }

   bool showTarget = (g_profile.ProfitTargetPct > 0.0);
   double targetPctDone = 0.0;
   if(showTarget)
   {
      double targetAmt = st.ChallengeStartBalance * (g_profile.ProfitTargetPct / 100.0);
      targetPctDone = (targetAmt > 0) ? (st.TotalPhaseProfit / targetAmt) * 100.0 : 0.0;
   }

   string biasLine    = StringFormat("H1 Bias: %s  Score:%d", SmcDirText(g_lastSmcBias.structureBias), g_lastSmcBias.score);
   string confirmLine = StringFormat("M15 Confirm: %s  Score:%d", SmcDirText(g_lastSmcConfirm.structureBias), g_lastSmcConfirm.score);

   string execEventTxt = g_lastSmcExec.chochBull ? "CHoCH+" : g_lastSmcExec.chochBear ? "CHoCH-" :
                          g_lastSmcExec.bosBull   ? "BOS+"   : g_lastSmcExec.bosBear   ? "BOS-"   :
                          g_lastSmcExec.sweepLow  ? "SweepLow" : g_lastSmcExec.sweepHigh ? "SweepHigh" : "-";
   string execLine = StringFormat("M1 Exec: %s  %s  Confluence:%d/%d",
                                   SmcDirText(g_lastSmcExec.structureBias), execEventTxt, g_lastConfluence, InpMinConfluenceScore);

   string filterLine  = StringFormat("Spread:%.1f/%.1f  %s", g_filter.CurrentSpreadPoints(),
                                      g_filter.AverageSpreadPoints(),
                                      g_lastFilterBlockReason == "" ? "OK" : g_lastFilterBlockReason);

   g_panel.Render(g_profile.Name, g_guard.ResultToText(guardResult), guardColor,
                   equity, balance,
                   showDailyLoss, dailyLossPctUsed,
                   showTarget, targetPctDone,
                   biasLine, confirmLine, execLine, filterLine);
}
