//+------------------------------------------------------------------+
//| Straddle_Breakout_EA.mq5                                         |
//| Buy Stop + Sell Stop straddle with trailing SL, no TP.           |
//| Distances are in PRICE units (XAUUSD: 1.00 = $1 price move).     |
//+------------------------------------------------------------------+
#property version   "2.20"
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
input double InpInitialSL    = 0.30;     // Base initial SL distance; live spread is added
input double InpBEStart      = 0.15;     // Breakeven: when profit (price move) reaches this (0 = off)
input double InpBELock       = 0.04;     // Breakeven: SL moves to entry + this (cover spread/commission)
input double InpTrailStart   = 0.00;     // Start trailing after this profit (price move)
input double InpTrailMinDist = 0.05;     // Dynamic trailing: minimum distance (price units)
input double InpTrailMaxDist = 0.25;     // Dynamic trailing: maximum distance (price units)
input double InpSpeedHorizon = 1.00;     // Seconds of recent price speed used as trailing distance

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
double   g_dynamicTrailDist = 0.05;
double   g_prevMid = 0;
long     g_prevTickMsc = 0;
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
   if(InpLot <= 0 || InpGap <= 0 || InpInitialSL <= 0
      || InpTrailMinDist <= 0 || InpTrailMaxDist < InpTrailMinDist
      || InpSpeedHorizon <= 0 || InpMoveStep < 0 || InpTrailStart < 0)
      return INIT_PARAMETERS_INCORRECT;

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

   // Dynamic distance from recent tick speed (price units per second).
   // Faster movement gives the trade more breathing room; slower movement tightens it.
   double mid = (tk.bid + tk.ask) * 0.5;
   if(g_prevMid > 0 && g_prevTickMsc > 0 && tk.time_msc > g_prevTickMsc)
   {
      double elapsed = (double)(tk.time_msc - g_prevTickMsc) / 1000.0;
      double speed = MathAbs(mid - g_prevMid) / elapsed;
      double dynamicDist = speed * InpSpeedHorizon;
      g_dynamicTrailDist = MathMax(InpTrailMinDist,
                                   MathMin(InpTrailMaxDist, dynamicDist));
   }
   else if(g_dynamicTrailDist <= 0)
      g_dynamicTrailDist = InpTrailMinDist;

   g_prevMid = mid;
   g_prevTickMsc = tk.time_msc;

   // Respect broker stop distance. SL can only move in the profitable direction.
   double trailDist = MathMax(g_dynamicTrailDist, stopDist + _Point);
   double spreadDist = MathMax(0.0, tk.ask - tk.bid); // current spread in XAUUSD price units
   double initDist  = MathMax(InpInitialSL + spreadDist, stopDist + _Point);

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
         else if(dir * (cand - sl) >= _Point / 2)
            newSL = cand;                       // evaluate and update on every tick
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
   double spreadDist = MathMax(0.0, tk.ask - tk.bid); // add live spread to the base $0.30 SL
   double sld = MathMax(InpInitialSL + spreadDist, g_minDist + _Point);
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

// ---- persistent trade history on chart: entry arrow, SL path, exit marker ----
#define HPFX "STEH_"
struct TrackRec { ulong ticket; double sl; datetime t; };
TrackRec g_trk[];
int      g_hid = 0;

string HName(string kind, ulong ticket)
{
   g_hid++;
   return HPFX + kind + IntegerToString(ticket) + "_" + IntegerToString(g_hid);
}

void TrackHistory()
{
   if(!InpShowChart) return;
   if(MQLInfoInteger(MQL_TESTER) && !MQLInfoInteger(MQL_VISUAL_MODE)) return;

   int  n = ArraySize(g_trk);
   bool seen[];
   ArrayResize(seen, n);
   ArrayInitialize(seen, false);
   datetime now = TimeCurrent();

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetString(POSITION_SYMBOL) != _Symbol
         || PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      bool     buy  = PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY;
      double   sl   = PositionGetDouble(POSITION_SL);
      int      idx  = -1;
      for(int k = 0; k < n; k++) if(g_trk[k].ticket == t) { idx = k; break; }

      if(idx < 0)   // new trade: entry arrow
      {
         double   open  = PositionGetDouble(POSITION_PRICE_OPEN);
         datetime otime = (datetime)PositionGetInteger(POSITION_TIME);
         string   nm    = HName("in", t);
         ObjectCreate(0, nm, buy ? OBJ_ARROW_BUY : OBJ_ARROW_SELL, 0, otime, open);
         ObjectSetInteger(0, nm, OBJPROP_COLOR, buy ? clrDodgerBlue : clrTomato);
         ObjectSetInteger(0, nm, OBJPROP_WIDTH, 3);
         string tn = HName("intx", t);
         ObjectCreate(0, tn, OBJ_TEXT, 0, otime, open);
         ObjectSetString(0, tn, OBJPROP_TEXT, (buy ? "  BUY " : "  SELL ") + DoubleToString(open, _Digits));
         ObjectSetInteger(0, tn, OBJPROP_COLOR, buy ? clrDodgerBlue : clrTomato);
         ObjectSetInteger(0, tn, OBJPROP_ANCHOR, buy ? ANCHOR_LEFT_UPPER : ANCHOR_LEFT_LOWER);
         ObjectSetInteger(0, tn, OBJPROP_FONTSIZE, 8);

         ArrayResize(g_trk, n + 1);
         ArrayResize(seen, n + 1);
         g_trk[n].ticket = t; g_trk[n].sl = sl; g_trk[n].t = otime;
         seen[n] = true;
         n++;
         continue;
      }
      seen[idx] = true;
      if(sl > 0 && g_trk[idx].sl > 0 && MathAbs(sl - g_trk[idx].sl) >= 0.03)
      {
         // SL moved: draw the step as a line segment + dot
         string sg = HName("slp", t);
         ObjectCreate(0, sg, OBJ_TREND, 0, g_trk[idx].t, g_trk[idx].sl, now, sl);
         ObjectSetInteger(0, sg, OBJPROP_RAY_RIGHT, false);
         ObjectSetInteger(0, sg, OBJPROP_COLOR, clrYellow);
         ObjectSetInteger(0, sg, OBJPROP_WIDTH, 2);
         string dt = HName("sld", t);
         ObjectCreate(0, dt, OBJ_ARROW, 0, now, sl);
         ObjectSetInteger(0, dt, OBJPROP_ARROWCODE, 159);
         ObjectSetInteger(0, dt, OBJPROP_COLOR, clrYellow);
         g_trk[idx].sl = sl; g_trk[idx].t = now;
      }
      else if(sl > 0 && g_trk[idx].sl == 0) { g_trk[idx].sl = sl; g_trk[idx].t = now; }
   }

   // trades that disappeared = closed -> exit marker with result
   for(int k = n - 1; k >= 0; k--)
   {
      if(seen[k]) continue;
      ulong tk = g_trk[k].ticket;
      if(HistorySelectByPosition(tk))
         for(int d = HistoryDealsTotal() - 1; d >= 0; d--)
         {
            ulong dl = HistoryDealGetTicket(d);
            if(HistoryDealGetInteger(dl, DEAL_ENTRY) != DEAL_ENTRY_OUT) continue;
            double   px  = HistoryDealGetDouble(dl, DEAL_PRICE);
            datetime tm  = (datetime)HistoryDealGetInteger(dl, DEAL_TIME);
            double   net = HistoryDealGetDouble(dl, DEAL_PROFIT) + HistoryDealGetDouble(dl, DEAL_COMMISSION)
                         + HistoryDealGetDouble(dl, DEAL_SWAP);
            color    c   = net >= 0 ? clrLime : clrRed;
            if(g_trk[k].sl > 0)
            {
               string sg = HName("slp", tk);
               ObjectCreate(0, sg, OBJ_TREND, 0, g_trk[k].t, g_trk[k].sl, tm, g_trk[k].sl);
               ObjectSetInteger(0, sg, OBJPROP_RAY_RIGHT, false);
               ObjectSetInteger(0, sg, OBJPROP_COLOR, clrYellow);
               ObjectSetInteger(0, sg, OBJPROP_WIDTH, 2);
            }
            string ex = HName("out", tk);
            ObjectCreate(0, ex, OBJ_ARROW, 0, tm, px);
            ObjectSetInteger(0, ex, OBJPROP_ARROWCODE, 251);
            ObjectSetInteger(0, ex, OBJPROP_COLOR, c);
            ObjectSetInteger(0, ex, OBJPROP_WIDTH, 3);
            string tx = HName("outx", tk);
            ObjectCreate(0, tx, OBJ_TEXT, 0, tm, px);
            ObjectSetString(0, tx, OBJPROP_TEXT, "  EXIT " + (net >= 0 ? "+" : "") + DoubleToString(net, 2));
            ObjectSetInteger(0, tx, OBJPROP_COLOR, c);
            ObjectSetInteger(0, tx, OBJPROP_ANCHOR, ANCHOR_LEFT);
            ObjectSetInteger(0, tx, OBJPROP_FONTSIZE, 8);
            break;
         }
      g_trk[k] = g_trk[ArraySize(g_trk) - 1];   // remove record
      ArrayResize(g_trk, ArraySize(g_trk) - 1);
   }
   // keep chart light: drop oldest history when too many objects
   if(ObjectsTotal(0, 0, -1) > 1500) ObjectsDeleteAll(0, HPFX);
}

void OnTimer()
{
   TrackHistory();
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
   TrackHistory();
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
