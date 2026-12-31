//+------------------------------------------------------------------+
//| StraddleScalperEA.mq5 - EMA 9 Cross Buy & Upper Wick Sell EA     |
//| v1.52: Exact Candle Pattern (Last 2 Candles) + Tight/Stall SL    |
//|        + Entry Candle HH/LL SL + Stats Table + Candle Side Timer |
//+------------------------------------------------------------------+
#property version   "1.52"
#property strict

#include <Trade/Trade.mqh>

//--- Trade & SL Settings ---
input double InpLot              = 0.01;   // Lot size
input double InpStopLoss         = 1.00;   // Initial Stop Loss (USD)
input double InpTrailStart       = 0.10;   // 0.10 profit zala ki lagech trailing suru (USD)
input double InpTrailDist        = 0.05;   // Tight trailing SL antar (USD)
input double InpTrailStep        = 0.02;   // SL kamit kami itka sarkava (USD)

//--- EMA 9 Entry Logic Inputs (Last 2 Candles) ---
input int    InpEmaPeriod        = 9;      // EMA Period (9)
input double InpMinBodySize      = 0.15;   // Candle chi kamit kami body (USD)
input double InpMinWickSize      = 0.15;   // Sell sathi upper wick kamit kami (USD)
input double InpWickBodyRatio    = 0.65;   // Sell: Upper wick >= Body * 0.65
input double InpMaxOppWickRatio  = 0.35;   // Buy chi upper wick / Sell chi lower wick <= Body * 0.35

//--- Entry Candle Close HH/LL SL ---
input bool   InpUseCandleSL      = true;   // Entry candle close zalyavar HH/LL var SL

//--- Range-Bound / Stall Tight Trailing (USD) ---
input bool   InpUseStallTrail    = true;   // Stall tight trailing chalu?
input double InpStallMoveDist    = 0.05;   // Yachya peksha kami movement (0.05 USD)
input int    InpStallSec         = 2;      // Kiti second thambla pahije (2 sec)
input double InpStallTightDist   = 0.04;   // Stall zalyavar tight SL antar (0.04 USD)

//--- Chart & Display ---
input bool   InpShowDashboard    = true;   // Chart var Profit/Trade Table dakhavaycha?
input bool   InpSetCandleColor   = true;   // Chart candles Green/Red set karayche?
input bool   InpShowCandleTimer  = true;   // Candle close timing candle chya bajula dakhavaycha?

//--- Other Settings ---
input double InpMaxSpread        = 0.30;   // Jastit jast spread (USD)
input int    InpStartHour        = 0;      // Suru taas (server time)
input int    InpEndHour          = 24;     // Band taas (server time)
input double InpDailyLoss        = 10.0;   // Divsacha max tota (account currency)
input int    InpMaxTrades        = 100;    // Divsache max trades
input bool   InpAllowReal        = false;  // Real account var chalvaycha?
input ulong  InpMagic            = 241225; // Magic number

#define TIMER_OBJ_NAME "StraddleEA_CandleTimer"
#define DASH_PREFIX    "StraddleEA_Dash_"

struct StallState
{
   ulong    ticket;
   datetime startTime;
   double   anchorPrice;
};

CTrade     trade;
int        emaHandle     = INVALID_HANDLE;
datetime   lastBarTime   = 0;
datetime   currentDay    = 0;
double     closedPL      = 0;
double     totalClosedPL = 0;
int        tradesDone    = 0;
int        totalTrades   = 0;
int        winTrades     = 0;
int        lossTrades    = 0;
bool       refresh       = true;
StallState stalls[];

//+------------------------------------------------------------------+
int OnInit()
{
   if(!MQLInfoInteger(MQL_TESTER) && !InpAllowReal &&
      AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_REAL)
   {
      Alert("Real account: aadhi demo var tapasa. Nantar InpAllowReal = true kara.");
      return INIT_FAILED;
   }

   if(InpEmaPeriod <= 0 || InpStopLoss <= 0 || InpTrailStart <= 0 || InpTrailDist <= 0 ||
      InpMinBodySize < 0 || InpMinWickSize < 0 || InpWickBodyRatio < 0 || InpMaxOppWickRatio < 0 ||
      InpStallSec < 0 || InpStallMoveDist <= 0 || InpStallTightDist <= 0 ||
      InpDailyLoss <= 0 || InpMaxTrades <= 0 ||
      InpLot < SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN) ||
      InpLot > SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX))
   {
      Print("Inputs chukiche aahet, tapasa.");
      return INIT_PARAMETERS_INCORRECT;
   }

   emaHandle = iMA(_Symbol, _Period, InpEmaPeriod, 0, MODE_EMA, PRICE_CLOSE);
   if(emaHandle == INVALID_HANDLE)
   {
      Print("EMA 9 indicator tayar zala nahi.");
      return INIT_FAILED;
   }
   ChartIndicatorAdd(0, 0, emaHandle);

   trade.SetExpertMagicNumber(InpMagic);
   trade.SetTypeFillingBySymbol(_Symbol);
   trade.SetDeviationInPoints(20);
   refresh     = true;
   lastBarTime = iTime(_Symbol, _Period, 0);

   MqlDateTime t;
   TimeToStruct(TimeCurrent(), t);
   currentDay = TimeCurrent() - (t.hour * 3600 + t.min * 60 + t.sec);
   ReadHistory();

   if(InpSetCandleColor)
   {
      ChartSetInteger(0, CHART_MODE, CHART_CANDLES);
      ChartSetInteger(0, CHART_COLOR_CHART_UP, clrLimeGreen);
      ChartSetInteger(0, CHART_COLOR_CANDLE_BULL, clrLimeGreen);
      ChartSetInteger(0, CHART_COLOR_CHART_DOWN, clrRed);
      ChartSetInteger(0, CHART_COLOR_CANDLE_BEAR, clrRed);
      ChartRedraw(0);
   }

   if(InpShowDashboard)
   {
      CreateDashboard();
      UpdateDashboard(0);
   }

   if(InpShowCandleTimer)
   {
      EventSetTimer(1);
      UpdateCandleTimer();
   }

   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   EventKillTimer();
   if(emaHandle != INVALID_HANDLE) IndicatorRelease(emaHandle);
   ObjectDelete(0, TIMER_OBJ_NAME);
   ObjectsDeleteAll(0, DASH_PREFIX);
}

//+------------------------------------------------------------------+
void OnTimer()
{
   if(InpShowCandleTimer) UpdateCandleTimer();
}

//+------------------------------------------------------------------+
void CreateRect(string name, int x, int y, int w, int h, color bg, color border)
{
   if(ObjectFind(0, name) < 0)
      ObjectCreate(0, name, OBJ_RECTANGLE_LABEL, 0, 0, 0);

   ObjectSetInteger(0, name, OBJPROP_CORNER, CORNER_LEFT_UPPER);
   ObjectSetInteger(0, name, OBJPROP_XDISTANCE, x);
   ObjectSetInteger(0, name, OBJPROP_YDISTANCE, y);
   ObjectSetInteger(0, name, OBJPROP_XSIZE, w);
   ObjectSetInteger(0, name, OBJPROP_YSIZE, h);
   ObjectSetInteger(0, name, OBJPROP_BGCOLOR, bg);
   ObjectSetInteger(0, name, OBJPROP_BORDER_TYPE, BORDER_FLAT);
   ObjectSetInteger(0, name, OBJPROP_BORDER_COLOR, border);
   ObjectSetInteger(0, name, OBJPROP_BACK, false);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
}

//+------------------------------------------------------------------+
void CreateLabel(string name, int x, int y, string text, color clr, int fontSize = 9, string font = "Consolas")
{
   if(ObjectFind(0, name) < 0)
      ObjectCreate(0, name, OBJ_LABEL, 0, 0, 0);

   ObjectSetInteger(0, name, OBJPROP_CORNER, CORNER_LEFT_UPPER);
   ObjectSetInteger(0, name, OBJPROP_XDISTANCE, x);
   ObjectSetInteger(0, name, OBJPROP_YDISTANCE, y);
   ObjectSetInteger(0, name, OBJPROP_FONTSIZE, fontSize);
   ObjectSetString(0, name, OBJPROP_FONT, font);
   ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
   ObjectSetString(0, name, OBJPROP_TEXT, text);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
}

//+------------------------------------------------------------------+
void CreateDashboard()
{
   int x = 12, y = 22, w = 230, rowH = 22;
   int totalH = 28 + (5 * rowH) + 8;

   CreateRect(DASH_PREFIX + "BG", x, y, w, totalH, C'20,24,33', C'70,80,100');
   CreateRect(DASH_PREFIX + "HDR_BG", x, y, w, 26, C'35,45,65', C'70,80,100');
   CreateLabel(DASH_PREFIX + "TITLE", x + 10, y + 6, "EMA 9 SCALPER STATS", clrGold, 9, "Arial Bold");

   string titles[5] = {"Total Trades :", "Profit Trades:", "Loss Trades  :", "Daily Profit :", "Total Profit :"};
   for(int i = 0; i < 5; i++)
   {
      int ry = y + 32 + (i * rowH);
      CreateLabel(DASH_PREFIX + "L_" + IntegerToString(i), x + 10, ry, titles[i], clrSilver, 9, "Consolas");
      CreateLabel(DASH_PREFIX + "V_" + IntegerToString(i), x + 130, ry, "0", clrWhite, 9, "Consolas");
   }
}

//+------------------------------------------------------------------+
void UpdateDashboard(double openPL)
{
   if(!InpShowDashboard) return;

   double dailyPL = closedPL + openPL;
   double totalPL = totalClosedPL + openPL;
   string curr    = AccountInfoString(ACCOUNT_CURRENCY);

   ObjectSetString(0, DASH_PREFIX + "V_0", OBJPROP_TEXT, IntegerToString(totalTrades));
   ObjectSetInteger(0, DASH_PREFIX + "V_0", OBJPROP_COLOR, clrWhite);

   ObjectSetString(0, DASH_PREFIX + "V_1", OBJPROP_TEXT, IntegerToString(winTrades));
   ObjectSetInteger(0, DASH_PREFIX + "V_1", OBJPROP_COLOR, clrLimeGreen);

   ObjectSetString(0, DASH_PREFIX + "V_2", OBJPROP_TEXT, IntegerToString(lossTrades));
   ObjectSetInteger(0, DASH_PREFIX + "V_2", OBJPROP_COLOR, clrTomato);

   ObjectSetString(0, DASH_PREFIX + "V_3", OBJPROP_TEXT, StringFormat("%.2f %s", dailyPL, curr));
   ObjectSetInteger(0, DASH_PREFIX + "V_3", OBJPROP_COLOR, (dailyPL >= 0 ? clrLimeGreen : clrTomato));

   ObjectSetString(0, DASH_PREFIX + "V_4", OBJPROP_TEXT, StringFormat("%.2f %s", totalPL, curr));
   ObjectSetInteger(0, DASH_PREFIX + "V_4", OBJPROP_COLOR, (totalPL >= 0 ? clrLimeGreen : clrTomato));
}

//+------------------------------------------------------------------+
void UpdateCandleTimer()
{
   datetime barTime = iTime(_Symbol, _Period, 0);
   if(barTime <= 0) return;

   int  secPerBar = PeriodSeconds(_Period);
   long rem       = (long)(barTime + secPerBar - TimeCurrent());
   if(rem < 0) rem = 0;

   int hrs  = (int)(rem / 3600);
   int mins = (int)((rem % 3600) / 60);
   int secs = (int)(rem % 60);

   string txt = (hrs > 0)
                ? StringFormat("  %02d:%02d:%02d", hrs, mins, secs)
                : StringFormat("  %02d:%02d", mins, secs);

   double   price   = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   datetime txtTime = barTime + secPerBar;

   if(ObjectFind(0, TIMER_OBJ_NAME) < 0)
   {
      ObjectCreate(0, TIMER_OBJ_NAME, OBJ_TEXT, 0, txtTime, price);
      ObjectSetInteger(0, TIMER_OBJ_NAME, OBJPROP_ANCHOR, ANCHOR_LEFT);
      ObjectSetInteger(0, TIMER_OBJ_NAME, OBJPROP_FONTSIZE, 10);
      ObjectSetString(0, TIMER_OBJ_NAME, OBJPROP_FONT, "Arial Bold");
      ObjectSetInteger(0, TIMER_OBJ_NAME, OBJPROP_COLOR, clrYellow);
      ObjectSetInteger(0, TIMER_OBJ_NAME, OBJPROP_SELECTABLE, false);
   }
   else
   {
      ObjectMove(0, TIMER_OBJ_NAME, 0, txtTime, price);
   }

   ObjectSetString(0, TIMER_OBJ_NAME, OBJPROP_TEXT, txt);
   ChartRedraw(0);
}

//+------------------------------------------------------------------+
void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest &request,
                        const MqlTradeResult &result)
{
   if(trans.type == TRADE_TRANSACTION_DEAL_ADD) refresh = true;
}

//+------------------------------------------------------------------+
void OnTick()
{
   MqlTick tick;
   if(!SymbolInfoTick(_Symbol, tick)) return;

   if(InpShowCandleTimer) UpdateCandleTimer();

   MqlDateTime t;
   TimeToStruct(TimeCurrent(), t);
   datetime today = TimeCurrent() - (t.hour * 3600 + t.min * 60 + t.sec);
   if(today != currentDay) { currentDay = today; refresh = true; }
   if(refresh) ReadHistory();

   // Sarv open positions cha total floating P/L (profit + swap)
   int    openCount = 0;
   double openPL    = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) == _Symbol &&
         (ulong)PositionGetInteger(POSITION_MAGIC) == InpMagic)
      {
         openCount++;
         openPL += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
      }
   }

   UpdateDashboard(openPL);

   // Divsacha loss limit
   if(closedPL + openPL <= -InpDailyLoss)
   {
      CloseAllPositions();
      Comment("Aajcha loss limit zala. EA udyaparyant thambla.");
      return;
   }

   // Open trades manage kara
   if(openCount > 0)
   {
      ManageAllPositions(tick);
      CleanupStallStates();
      return;
   }

   if(ArraySize(stalls) > 0) ArrayResize(stalls, 0);

   // Navin candle open zali ka te check kara
   datetime curBarTime = iTime(_Symbol, _Period, 0);
   if(curBarTime <= 0 || curBarTime == lastBarTime) return;
   lastBarTime = curBarTime;

   bool timeOk = (InpStartHour < InpEndHour)
                 ? (t.hour >= InpStartHour && t.hour < InpEndHour)
                 : (t.hour >= InpStartHour || t.hour < InpEndHour);
   bool spreadOk = (tick.ask - tick.bid <= InpMaxSpread);

   if(!timeOk || !spreadOk || tradesDone >= InpMaxTrades) return;

   CheckEmaEntry(tick);
}

//+------------------------------------------------------------------+
void CheckEmaEntry(const MqlTick &tick)
{
   double minGap = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point;
   if(InpStopLoss <= minGap)
   {
      Print("Broker cha stops level (", minGap, ") SL peksha motha aahe.");
      return;
   }

   // Magil 2 closed candles (Bar 1 aani Bar 2) sathi EMA 9 values ghene
   double emaBuf[2];
   ArraySetAsSeries(emaBuf, true);
   if(CopyBuffer(emaHandle, 0, 1, 2, emaBuf) < 2) return;

   bool sellSignal = false;
   bool buySignal  = false;

   for(int shift = 1; shift <= 2; shift++)
   {
      double ema   = emaBuf[shift - 1];
      double open  = iOpen(_Symbol, _Period, shift);
      double high  = iHigh(_Symbol, _Period, shift);
      double low   = iLow(_Symbol, _Period, shift);
      double close = iClose(_Symbol, _Period, shift);

      double body      = MathAbs(close - open);
      if(body < InpMinBodySize) continue;

      double upperWick = high - MathMax(open, close);
      double lowerWick = MathMin(open, close) - low;

      //--- 1. SELL: Red candle + mothi upper wick + chhoti lower wick + EMA 9 chya khali close ---
      bool isBearish       = (close < open);
      bool sellEmaReject   = (high >= ema && close < ema);
      bool strongUpperWick = (upperWick >= InpMinWickSize && upperWick >= body * InpWickBodyRatio);
      bool smallLowerWick  = (lowerWick <= body * InpMaxOppWickRatio);

      if(isBearish && sellEmaReject && strongUpperWick && smallLowerWick)
      {
         sellSignal = true;
         break;
      }

      //--- 2. BUY: Strong Green candle + EMA 9 cross var close + chhoti upper wick ---
      bool isBullish       = (close > open);
      bool buyEmaCross     = ((open <= ema || low <= ema) && close > ema);
      bool smallUpperWick  = (upperWick <= body * InpMaxOppWickRatio);

      if(isBullish && buyEmaCross && smallUpperWick)
      {
         buySignal = true;
         break;
      }
   }

   if(sellSignal)
   {
      double sl = Norm(tick.bid + InpStopLoss);
      if(!(trade.Sell(InpLot, _Symbol, 0, sl, 0) && trade.ResultRetcode() == TRADE_RETCODE_DONE))
         Print("EMA9 Wick Sell fail: ", trade.ResultRetcodeDescription());
      return;
   }

   if(buySignal)
   {
      double sl = Norm(tick.ask - InpStopLoss);
      if(!(trade.Buy(InpLot, _Symbol, 0, sl, 0) && trade.ResultRetcode() == TRADE_RETCODE_DONE))
         Print("EMA9 Cross Buy fail: ", trade.ResultRetcodeDescription());
   }
}

//+------------------------------------------------------------------+
void ManageAllPositions(const MqlTick &tick)
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol ||
         (ulong)PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;

      ApplyInitialSL(ticket);
      ApplyEntryCandleSL(ticket, tick);
      TrailStop(ticket, tick);
   }
}

//+------------------------------------------------------------------+
void ApplyInitialSL(ulong ticket)
{
   if(!PositionSelectByTicket(ticket)) return;
   if(PositionGetDouble(POSITION_SL) != 0) return;

   long   type = PositionGetInteger(POSITION_TYPE);
   double open = PositionGetDouble(POSITION_PRICE_OPEN);
   double tp   = PositionGetDouble(POSITION_TP);
   double sl   = (type == POSITION_TYPE_BUY)
                 ? Norm(open - InpStopLoss)
                 : Norm(open + InpStopLoss);

   trade.PositionModify(ticket, sl, tp);
}

//+------------------------------------------------------------------+
void ApplyEntryCandleSL(ulong ticket, const MqlTick &tick)
{
   if(!InpUseCandleSL) return;
   if(!PositionSelectByTicket(ticket)) return;

   datetime posTime = (datetime)PositionGetInteger(POSITION_TIME);
   int entryShift   = iBarShift(_Symbol, _Period, posTime, false);

   if(entryShift < 1) return;

   long   type       = PositionGetInteger(POSITION_TYPE);
   double open       = PositionGetDouble(POSITION_PRICE_OPEN);
   double sl         = PositionGetDouble(POSITION_SL);
   double tp         = PositionGetDouble(POSITION_TP);
   double curPrc     = (type == POSITION_TYPE_BUY) ? tick.bid : tick.ask;
   double profitMove = (type == POSITION_TYPE_BUY) ? (curPrc - open) : (open - curPrc);

   if(profitMove >= InpTrailStart) return;

   double minGap = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point;

   if(type == POSITION_TYPE_BUY)
   {
      double newSL = Norm(iLow(_Symbol, _Period, entryShift));
      if(newSL <= 0) return;
      if((sl == 0 || newSL > sl + _Point) && newSL < tick.bid - (minGap + _Point))
         trade.PositionModify(ticket, newSL, tp);
   }
   else
   {
      double newSL = Norm(iHigh(_Symbol, _Period, entryShift));
      if(newSL <= 0) return;
      if((sl == 0 || newSL < sl - _Point) && newSL > tick.ask + (minGap + _Point))
         trade.PositionModify(ticket, newSL, tp);
   }
}

//+------------------------------------------------------------------+
int FindOrAddStall(ulong ticket, double curPrc)
{
   int n = ArraySize(stalls);
   for(int i = 0; i < n; i++)
      if(stalls[i].ticket == ticket) return i;

   ArrayResize(stalls, n + 1);
   stalls[n].ticket      = ticket;
   stalls[n].startTime   = TimeCurrent();
   stalls[n].anchorPrice = curPrc;
   return n;
}

//+------------------------------------------------------------------+
void CleanupStallStates()
{
   for(int i = ArraySize(stalls) - 1; i >= 0; i--)
   {
      if(!PositionSelectByTicket(stalls[i].ticket))
      {
         int last = ArraySize(stalls) - 1;
         if(i < last) stalls[i] = stalls[last];
         ArrayResize(stalls, last);
      }
   }
}

//+------------------------------------------------------------------+
void TrailStop(ulong ticket, const MqlTick &tick)
{
   if(!PositionSelectByTicket(ticket)) return;

   double open       = PositionGetDouble(POSITION_PRICE_OPEN);
   double sl         = PositionGetDouble(POSITION_SL);
   double tp         = PositionGetDouble(POSITION_TP);
   long   type       = PositionGetInteger(POSITION_TYPE);
   double curPrc     = (type == POSITION_TYPE_BUY) ? tick.bid : tick.ask;
   double profitMove = (type == POSITION_TYPE_BUY) ? (curPrc - open) : (open - curPrc);

   int idx = FindOrAddStall(ticket, curPrc);

   if(profitMove < InpTrailStart)
   {
      stalls[idx].anchorPrice = curPrc;
      stalls[idx].startTime   = TimeCurrent();
      return;
   }

   bool isStalling = false;
   if(InpUseStallTrail && stalls[idx].anchorPrice > 0)
   {
      double moveDist = MathAbs(curPrc - stalls[idx].anchorPrice);

      if(moveDist >= InpStallMoveDist)
      {
         stalls[idx].anchorPrice = curPrc;
         stalls[idx].startTime   = TimeCurrent();
      }
      else if((long)(TimeCurrent() - stalls[idx].startTime) >= InpStallSec)
      {
         isStalling = true;
      }
   }

   double minGap = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point;
   double dist   = isStalling
                   ? MathMax(MathMin(InpTrailDist, InpStallTightDist), minGap + _Point)
                   : MathMax(InpTrailDist, minGap + _Point);

   if(type == POSITION_TYPE_BUY)
   {
      double newSL = Norm(curPrc - dist);
      bool canMove = isStalling ? (sl == 0 || newSL > sl + _Point) : (sl == 0 || newSL - sl >= InpTrailStep);
      if(canMove && !trade.PositionModify(ticket, newSL, tp))
         Print("Buy Trail fail: ", trade.ResultRetcodeDescription(), " | newSL=", newSL, " | minGap=", minGap);
   }
   else
   {
      double newSL = Norm(curPrc + dist);
      bool canMove = isStalling ? (sl == 0 || newSL < sl - _Point) : (sl == 0 || sl - newSL >= InpTrailStep);
      if(canMove && !trade.PositionModify(ticket, newSL, tp))
         Print("Sell Trail fail: ", trade.ResultRetcodeDescription(), " | newSL=", newSL, " | minGap=", minGap);
   }
}

//+------------------------------------------------------------------+
void CloseAllPositions()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) == _Symbol &&
         (ulong)PositionGetInteger(POSITION_MAGIC) == InpMagic)
         trade.PositionClose(ticket);
   }
}

//+------------------------------------------------------------------+
void ReadHistory()
{
   if(!HistorySelect(0, TimeCurrent() + 60)) return;

   closedPL      = 0;
   totalClosedPL = 0;
   tradesDone    = 0;
   totalTrades   = 0;
   winTrades     = 0;
   lossTrades    = 0;

   for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
   {
      ulong d = HistoryDealGetTicket(i);
      if(d == 0) continue;
      if(HistoryDealGetString(d, DEAL_SYMBOL) != _Symbol ||
         (ulong)HistoryDealGetInteger(d, DEAL_MAGIC) != InpMagic) continue;

      datetime dealTime = (datetime)HistoryDealGetInteger(d, DEAL_TIME);
      long     entry    = HistoryDealGetInteger(d, DEAL_ENTRY);
      double   pl       = HistoryDealGetDouble(d, DEAL_PROFIT)
                        + HistoryDealGetDouble(d, DEAL_COMMISSION)
                        + HistoryDealGetDouble(d, DEAL_SWAP);

      totalClosedPL += pl;

      if(dealTime >= currentDay)
      {
         closedPL += pl;
         if(entry == DEAL_ENTRY_IN) tradesDone++;
      }

      if(entry == DEAL_ENTRY_OUT || entry == DEAL_ENTRY_OUT_BY)
      {
         totalTrades++;
         if(pl >= 0) winTrades++;
         else        lossTrades++;
      }
   }
   refresh = false;
}

//+------------------------------------------------------------------+
double Norm(double price)
{
   double step = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(step > 0) price = MathRound(price / step) * step;
   return NormalizeDouble(price, _Digits);
}
//+------------------------------------------------------------------+