//+------------------------------------------------------------------+
//| Straddle_Breakout_EA.mq5                                         |
//| Buy Stop + Sell Stop straddle with trailing SL, no TP.           |
//| Distances are in PRICE units (XAUUSD: 1.00 = $1 price move).     |
//+------------------------------------------------------------------+
#property version   "2.21"
#property strict
#include <Trade\Trade.mqh>

input group "Trade"
input double InpLot          = 0.01;     // Lot size
input long   InpMagic        = 171226;   // Magic number
input int    InpDeviation    = 30;       // Deviation (points)

input group "Entry"
input double InpGap          = 1.00;     // Pending order gap from price
input double InpMoveStep     = 0.10;     // Move pending only if it lags by this much

input bool   InpResetAfterClose = true;  // After trade closes, place a fresh pair around price

input group "Stop loss / Trailing"
input double InpInitialSL    = 0.30;     // Initial SL distance
input double InpBEStart      = 0.15;     // Breakeven: when profit (price move) reaches this (0 = off)
input double InpBELock       = 0.04;     // Breakeven: SL moves to entry + this (cover spread/commission)
input double InpTrailStart   = 0.00;     // Start trailing after this profit (price move)
input double InpTrailDist    = 0.25;     // Trailing distance
input double InpTrailStep    = 0.01;     // Minimum SL improvement per modify

input group "Safety"
input double InpMaxSpread    = 0.25;     // No pending orders above this spread
input double InpMaxDailyLoss = 20.0;     // Daily loss limit, account currency (0 = off)
input int    InpStartHour    = 0;        // Start hour, server time
input int    InpEndHour      = 24;       // End hour, server time
input bool   InpAllowReal    = false;    // Allow running on a REAL account

input group "Chart display"
input bool   InpShowChart    = true;     // Show lines and info panel

CTrade   trade;
double   g_minDist  = 0;
double   g_dayPL    = 0;
datetime g_lastCalc = 0;
datetime g_retryAt  = 0;
string   g_lastErr  = "";

double Norm(double price)
{
   double ts = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(ts > 0) price = MathRound(price / ts) * ts;
   return NormalizeDouble(price, _Digits);
}

int OnInit()
{
   if(AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_REAL
      && !InpAllowReal && !MQLInfoInteger(MQL_TESTER))
   {
      Print("Real account detected. Test on demo first, or set InpAllowReal = true.");
      return INIT_FAILED;
   }
   if(AccountInfoInteger(ACCOUNT_MARGIN_MODE) != ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
   {
      Print("This EA needs a HEDGING account.");
      return INIT_FAILED;
   }
   if(InpLot <= 0 || InpGap <= 0 || InpInitialSL <= 0 || InpTrailDist <= 0
      || InpMoveStep < 0 || InpTrailStep < 0 || InpTrailStart < 0)
      return INIT_PARAMETERS_INCORRECT;

   ObjectsDeleteAll(0, "STEH_");   // remove old history objects from v2.20
   if(InpShowChart)
   {
      ChartSetInteger(0, CHART_SHOW_TRADE_LEVELS, true);
      ChartSetInteger(0, CHART_SHOW_OBJECT_DESCR, true);
   }

   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(InpDeviation);
   trade.SetTypeFillingBySymbol(_Symbol);
   EventSetTimer(1);   // keeps the status panel updated even when no ticks arrive
   return INIT_SUCCEEDED;
}

double DayPL()
{
   datetime now = TimeCurrent();
   double floating = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetString(POSITION_SYMBOL) != _Symbol
         || PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      floating += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
   }
   if(now != g_lastCalc)
   {
      g_lastCalc = now;
      g_dayPL = 0;
      datetime dayStart = now - (now % 86400);
      if(HistorySelect(dayStart, now + 60))
         for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
         {
            ulong d = HistoryDealGetTicket(i);
            if(d == 0 || HistoryDealGetString(d, DEAL_SYMBOL) != _Symbol
               || HistoryDealGetInteger(d, DEAL_MAGIC) != InpMagic) continue;
            g_dayPL += HistoryDealGetDouble(d, DEAL_PROFIT)
                     + HistoryDealGetDouble(d, DEAL_COMMISSION)
                     + HistoryDealGetDouble(d, DEAL_SWAP);
         }
   }
   return g_dayPL + floating;
}

void DeletePendings()
{
   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      ulong t = OrderGetTicket(i);
      if(t == 0 || OrderGetString(ORDER_SYMBOL) != _Symbol
         || OrderGetInteger(ORDER_MAGIC) != InpMagic) continue;
      trade.OrderDelete(t);
   }
}

void CloseAll()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetString(POSITION_SYMBOL) != _Symbol
         || PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      trade.PositionClose(t);
   }
}

void Trail(const MqlTick &tk)
{
   static datetime lastLog = 0;
   double stopDist   = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL)  * _Point;
   double freezeDist = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_FREEZE_LEVEL) * _Point;

   // never ask for an SL closer than the broker allows; widen instead of skipping
   double trailDist = MathMax(InpTrailDist, stopDist + _Point);
   double initDist  = MathMax(InpInitialSL, stopDist + _Point);

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetString(POSITION_SYMBOL) != _Symbol
         || PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;

      bool   buy  = PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY;
      double open = PositionGetDouble(POSITION_PRICE_OPEN);
      double sl   = PositionGetDouble(POSITION_SL);
      double px   = buy ? tk.bid : tk.ask;
      int    dir  = buy ? 1 : -1;

      double newSL = (sl == 0) ? open - dir * initDist : sl;
      if(dir * (px - open) >= InpTrailStart)
      {
         double cand = px - dir * trailDist;
         if(sl == 0)
            newSL = (dir > 0) ? MathMax(newSL, cand) : MathMin(newSL, cand);
         else if(dir * (cand - sl) >= MathMax(InpTrailStep, _Point))
            newSL = cand;                       // only ever moves in our favour
      }
      // early breakeven lock: small profit -> SL goes just above entry
      if(InpBEStart > 0 && dir * (px - open) >= InpBEStart)
      {
         double be = open + dir * InpBELock;
         if(dir * (be - newSL) > 0 && dir * (px - be) > stopDist)
            newSL = be;
      }
      newSL = Norm(newSL);

      if(sl == 0)
      {
         if(dir * (px - newSL) <= stopDist)
         {
            trade.PositionClose(t);             // unprotected and already past its SL
            continue;
         }
      }
      else
      {
         if(dir * (newSL - sl) < _Point / 2) continue;          // nothing to improve
         if(freezeDist > 0 && dir * (px - sl) <= freezeDist) continue;
      }

      bool sent = trade.PositionModify(t, newSL, PositionGetDouble(POSITION_TP));
      if((!sent || trade.ResultRetcode() != TRADE_RETCODE_DONE) && TimeCurrent() - lastLog >= 5)
      {
         lastLog = TimeCurrent();
         Print("Trailing failed #", t, " newSL=", newSL, " price=", px,
               " stopsLevel=", stopDist, " freeze=", freezeDist,
               " : ", trade.ResultRetcode(), " ", trade.ResultRetcodeDescription());
      }
   }
}

void ManagePendings(const MqlTick &tk)
{
   bool  hasBuyPos = false, hasSellPos = false;
   ulong buyStop = 0, sellStop = 0;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetString(POSITION_SYMBOL) != _Symbol
         || PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      if(PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) hasBuyPos = true;
      else hasSellPos = true;
   }
   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      ulong t = OrderGetTicket(i);
      if(t == 0 || OrderGetString(ORDER_SYMBOL) != _Symbol
         || OrderGetInteger(ORDER_MAGIC) != InpMagic) continue;
      long type = OrderGetInteger(ORDER_TYPE);
      if(type == ORDER_TYPE_BUY_STOP)
      {
         if(buyStop != 0 || hasBuyPos) trade.OrderDelete(t); else buyStop = t;
      }
      else if(type == ORDER_TYPE_SELL_STOP)
      {
         if(sellStop != 0 || hasSellPos) trade.OrderDelete(t); else sellStop = t;
      }
   }

   double gap = MathMax(InpGap, g_minDist + _Point);
   double sld = MathMax(InpInitialSL, g_minDist + _Point);
   bool   ok  = true;

   if(!hasBuyPos)
   {
      double p = Norm(tk.ask + gap);
      if(buyStop == 0)
         ok = trade.BuyStop(InpLot, p, _Symbol, Norm(p - sld), 0) && ok;
      else if(OrderSelect(buyStop))
      {
         double cur = OrderGetDouble(ORDER_PRICE_OPEN);
         // only moves toward price (down), never away
         if(cur - p > InpMoveStep && cur - tk.ask > g_minDist)
            trade.OrderModify(buyStop, p, Norm(p - sld), 0, ORDER_TIME_GTC, 0);
      }
   }
   if(!hasSellPos)
   {
      double p = Norm(tk.bid - gap);
      if(sellStop == 0)
         ok = trade.SellStop(InpLot, p, _Symbol, Norm(p + sld), 0) && ok;
      else if(OrderSelect(sellStop))
      {
         double cur = OrderGetDouble(ORDER_PRICE_OPEN);
         // only moves toward price (up), never away
         if(p - cur > InpMoveStep && tk.bid - cur > g_minDist)
            trade.OrderModify(sellStop, p, Norm(p + sld), 0, ORDER_TIME_GTC, 0);
      }
   }
   if(ok) g_lastErr = "";
   if(!ok)
   {
      g_lastErr = IntegerToString(trade.ResultRetcode()) + " " + trade.ResultRetcodeDescription();
      Print("Pending order failed: ", g_lastErr);
      g_retryAt = TimeCurrent() + (HasPosition() ? 1 : 5);
   }
}

bool HasPosition()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t != 0 && PositionGetString(POSITION_SYMBOL) == _Symbol
         && PositionGetInteger(POSITION_MAGIC) == InpMagic) return true;
   }
   return false;
}

void OnTick();

// Runs the moment an order is filled, so the opposite pending is placed without waiting
void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest &request,
                        const MqlTradeResult &result)
{
   if(trans.type != TRADE_TRANSACTION_DEAL_ADD || trans.symbol != _Symbol) return;
   if(!HistoryDealSelect(trans.deal)) return;
   if(HistoryDealGetInteger(trans.deal, DEAL_MAGIC) != InpMagic) return;
   if(HistoryDealGetInteger(trans.deal, DEAL_ENTRY) != DEAL_ENTRY_IN) return;
   g_retryAt  = 0;
   g_lastCalc = 0;
   OnTick();
}

#define PFX "STEA_"

void DrawLine(string id, double price, color clr, ENUM_LINE_STYLE style, string text)
{
   string name = PFX + id;
   if(ObjectFind(0, name) < 0)
   {
      ObjectCreate(0, name, OBJ_HLINE, 0, 0, price);
      ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
   }
   ObjectSetDouble(0, name, OBJPROP_PRICE, price);
   ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
   ObjectSetInteger(0, name, OBJPROP_STYLE, style);
   ObjectSetString(0, name, OBJPROP_TEXT, text);
}

void PanelRow(int &row, string text, color clr)
{
   string name = PFX + "row" + IntegerToString(row);
   if(ObjectFind(0, name) < 0)
   {
      ObjectCreate(0, name, OBJ_LABEL, 0, 0, 0);
      ObjectSetInteger(0, name, OBJPROP_CORNER, CORNER_LEFT_UPPER);
      ObjectSetInteger(0, name, OBJPROP_XDISTANCE, 10);
      ObjectSetInteger(0, name, OBJPROP_FONTSIZE, 9);
      ObjectSetString(0, name, OBJPROP_FONT, "Consolas");
      ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
   }
   ObjectSetInteger(0, name, OBJPROP_YDISTANCE, 50 + row * 17);
   ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
   ObjectSetString(0, name, OBJPROP_TEXT, text);
   row++;
}

string StatusText()
{
   if(!TerminalInfoInteger(TERMINAL_CONNECTED))  return "Not connected to broker";
   if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED)) return "Algo Trading button is OFF";
   if(!MQLInfoInteger(MQL_TRADE_ALLOWED))        return "Enable 'Allow Algo Trading' in EA properties";
   if(!AccountInfoInteger(ACCOUNT_TRADE_EXPERT))  return "Broker has disabled EA trading on this account";
   if(!AccountInfoInteger(ACCOUNT_TRADE_ALLOWED)) return "Trading not allowed (investor password?)";
   if(InpMaxDailyLoss > 0 && DayPL() <= -InpMaxDailyLoss) return "Daily loss limit hit";
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   if(dt.hour < InpStartHour || dt.hour >= InpEndHour) return "Outside trading hours";
   double spread = SymbolInfoDouble(_Symbol, SYMBOL_ASK) - SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if(spread > InpMaxSpread)
      return "Spread " + DoubleToString(spread, 2) + " > InpMaxSpread " + DoubleToString(InpMaxSpread, 2);
   if(g_lastErr != "") return "Order failed: " + g_lastErr;
   return "OK";
}

void DrawChart()
{
   if(!InpShowChart) return;
   if(MQLInfoInteger(MQL_TESTER) && !MQLInfoInteger(MQL_VISUAL_MODE)) return;

   // redraw from scratch so lines of filled/closed orders disappear
   ObjectsDeleteAll(0, PFX);
   int row = 0;
   PanelRow(row, "STRADDLE BREAKOUT EA", clrGold);
   string st = StatusText();
   PanelRow(row, "Status: " + st, st == "OK" ? clrLime : clrRed);
   PanelRow(row, "Spread: " + DoubleToString(SymbolInfoDouble(_Symbol, SYMBOL_ASK)
            - SymbolInfoDouble(_Symbol, SYMBOL_BID), 2), clrSilver);

   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      ulong t = OrderGetTicket(i);
      if(t == 0 || OrderGetString(ORDER_SYMBOL) != _Symbol
         || OrderGetInteger(ORDER_MAGIC) != InpMagic) continue;
      long type = OrderGetInteger(ORDER_TYPE);
      if(type != ORDER_TYPE_BUY_STOP && type != ORDER_TYPE_SELL_STOP) continue;
      bool   buy = type == ORDER_TYPE_BUY_STOP;
      double p   = OrderGetDouble(ORDER_PRICE_OPEN);
      string txt = (buy ? "BUY STOP " : "SELL STOP ")
                 + DoubleToString(OrderGetDouble(ORDER_VOLUME_CURRENT), 2)
                 + " @ " + DoubleToString(p, _Digits);
      color  clr = buy ? clrDodgerBlue : clrTomato;
      DrawLine("ord" + IntegerToString(t), p, clr, STYLE_DASHDOT, txt);
      PanelRow(row, txt + "  | pending", clr);
   }

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetString(POSITION_SYMBOL) != _Symbol
         || PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      bool   buy  = PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY;
      int    dir  = buy ? 1 : -1;
      double open = PositionGetDouble(POSITION_PRICE_OPEN);
      double sl   = PositionGetDouble(POSITION_SL);
      double pl   = PositionGetDouble(POSITION_PROFIT);
      color  clr  = buy ? clrDodgerBlue : clrTomato;
      string txt  = (buy ? "BUY " : "SELL ")
                  + DoubleToString(PositionGetDouble(POSITION_VOLUME), 2)
                  + " @ " + DoubleToString(open, _Digits)
                  + "  " + (pl >= 0 ? "+" : "") + DoubleToString(pl, 2);
      DrawLine("pos" + IntegerToString(t), open, clr, STYLE_DASH, txt);
      PanelRow(row, txt, pl >= 0 ? clrLime : clrRed);

      if(sl > 0)
      {
         double locked = dir * (sl - open);
         string state  = locked > _Point / 2  ? "TRAILING SL (profit locked)"
                       : locked > -_Point / 2 ? "TRAILING SL (breakeven)" : "SL";
         color  sclr   = locked > _Point / 2 ? clrLime : clrOrange;
         string stxt   = state + " " + DoubleToString(sl, _Digits)
                       + "  (" + (locked >= 0 ? "+" : "") + DoubleToString(locked, 2) + ")";
         DrawLine("sl" + IntegerToString(t), sl, sclr, STYLE_DASH, stxt);
         PanelRow(row, "   " + stxt, sclr);
      }
      else
         PanelRow(row, "   SL: not set", clrRed);
   }
   ChartRedraw();
}

void OnTimer()
{
   DrawChart();
}

void OnDeinit(const int reason)
{
   EventKillTimer();
   ObjectsDeleteAll(0, PFX);
   Comment("");
}

void OnTick()
{
   RunEA();
   DrawChart();
}

void RunEA()
{
   MqlTick tk;
   if(!SymbolInfoTick(_Symbol, tk) || tk.bid <= 0 || tk.ask <= 0) return;
   g_minDist = MathMax(SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL),
                       SymbolInfoInteger(_Symbol, SYMBOL_TRADE_FREEZE_LEVEL)) * _Point;

   Trail(tk);

   // Step 6: all trades closed -> remove the leftover pending, then start a new straddle
   static bool hadPosition = false;
   if(HasPosition())
      hadPosition = true;
   else if(hadPosition)
   {
      if(InpResetAfterClose)
      {
         DeletePendings();
         for(int i = OrdersTotal() - 1; i >= 0; i--)
         {
            ulong t = OrderGetTicket(i);
            if(t != 0 && OrderGetString(ORDER_SYMBOL) == _Symbol
               && OrderGetInteger(ORDER_MAGIC) == InpMagic) return;  // retry next tick
         }
      }
      hadPosition = false;
   }

   double pl = DayPL();
   if(InpMaxDailyLoss > 0 && pl <= -InpMaxDailyLoss)
   {
      DeletePendings();
      CloseAll();
      Comment("Daily loss limit hit. EA paused till next day.");
      return;
   }

   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   if(dt.hour < InpStartHour || dt.hour >= InpEndHour)
   {
      Comment("Outside trading hours.");
      if(!HasPosition()) { DeletePendings(); return; }
      if(TimeCurrent() >= g_retryAt) ManagePendings(tk);   // keep opposite order alive
      return;
   }
   if(tk.ask - tk.bid > InpMaxSpread)
   {
      Comment("Spread too high: ", DoubleToString(tk.ask - tk.bid, 2));
      if(!HasPosition()) { DeletePendings(); return; }
      if(TimeCurrent() >= g_retryAt) ManagePendings(tk);   // keep opposite order alive
      return;
   }

   Comment("Straddle Trail EA running | Today P/L: ", DoubleToString(pl, 2));
   if(TimeCurrent() < g_retryAt) return;
   ManagePendings(tk);
}
