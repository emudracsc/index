//+------------------------------------------------------------------+
//| StraddleScalperEA.mq5 - Satat re-entry straddle (XAUUSD)         |
//| Sarv open orders sathi tight SL + stall trailing (v1.20)         |
//+------------------------------------------------------------------+
#property version   "1.20"
#property strict

#include <Trade/Trade.mqh>

input double InpLot            = 0.01;   // Lot size
input double InpDistance       = 0.63;   // Price pasun order antar (USD)
input double InpStopLoss       = 1.00;   // Initial Stop Loss (trigger zalyavar lagto)
input double InpTrailStart     = 0.15;   // Tight trailing suru honya sathi profit (USD)
input double InpTrailDist      = 0.15;   // Tight trailing SL antar (USD)
input double InpTrailStep      = 0.03;   // SL kamit kami itka sarkava (USD)

//--- Range-Bound / Stall Trailing Inputs ---
input bool   InpUseStallTrail  = true;   // Stall/range-bound tight trailing chalu?
input double InpStallMinProfit = 0.10;   // Kiti profit nantar stall check suru (USD)
input double InpStallRange     = 0.10;   // Range-bound size (USD)
input int    InpStallSec       = 2;      // Range madhe thambnyacha vel (seconds)
input double InpStallTrailDist = 0.45;   // Stall zalyavar SL cha gap (USD)

//--- Other Settings ---
input bool   InpHidePendingSL  = true;   // Pending order la SL=0 thevun chart clean thevane
input double InpMaxSpread      = 0.30;   // Jastit jast spread (USD)
input int    InpRepriceSec     = 0;      // Trigger na zalyas reprice (0 = band)
input int    InpStartHour      = 0;      // Suru taas (server time)
input int    InpEndHour        = 24;     // Band taas (server time)
input double InpDailyLoss      = 10.0;   // Divsacha max tota (account currency)
input int    InpMaxTrades      = 100;    // Divsache max trades
input bool   InpAllowReal      = false;  // Real account var chalvaycha?
input ulong  InpMagic          = 241225; // Magic number

struct StallState
{
   ulong    ticket;
   datetime startTime;
   double   anchorPrice;
};

CTrade     trade;
datetime   nextTry    = 0;
datetime   currentDay = 0;
double     closedPL   = 0;
int        tradesDone = 0;
bool       refresh    = true;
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

   if(InpDistance <= 0 || InpStopLoss <= 0 || InpTrailDist <= 0 ||
      InpStallSec < 0 || InpStallTrailDist <= 0 || InpDailyLoss <= 0 ||
      InpMaxTrades <= 0 || InpRepriceSec < 0 ||
      InpLot < SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN) ||
      InpLot > SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX))
   {
      Print("Inputs chukiche aahet, tapasa.");
      return INIT_PARAMETERS_INCORRECT;
   }

   trade.SetExpertMagicNumber(InpMagic);
   trade.SetTypeFillingBySymbol(_Symbol);
   trade.SetDeviationInPoints(20);
   refresh = true;
   return INIT_SUCCEEDED;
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

   // Divsacha loss limit (closed + sarv open trades)
   if(closedPL + openPL <= -InpDailyLoss)
   {
      DeletePending();
      CloseAllPositions();
      Comment("Aajcha loss limit zala. EA udyaparyant thambla.");
      return;
   }

   // Sarv open orders/positions var Initial SL + Tight/Stall Trailing lavne
   if(openCount > 0)
   {
      DeletePending();              // OCO: ek trigger zalyavar baki pending delete
      ManageAllPositions(tick);     // Sarv orders sathi tight SL trailing
      CleanupStallStates();         // Band zalelya trades cha data kadhne
      return;
   }

   if(ArraySize(stalls) > 0) ArrayResize(stalls, 0);

   bool timeOk = (InpStartHour < InpEndHour)
                 ? (t.hour >= InpStartHour && t.hour < InpEndHour)
                 : (t.hour >= InpStartHour || t.hour < InpEndHour);
   bool spreadOk = (tick.ask - tick.bid <= InpMaxSpread);

   if(!timeOk || !spreadOk || tradesDone >= InpMaxTrades)
   {
      DeletePending();
      return;
   }

   int pending = CountPending();
   if(pending == 2)
   {
      if(InpRepriceSec > 0 && PendingAge() >= InpRepriceSec) DeletePending();
      return;
   }
   if(pending != 0) { DeletePending(); return; }

   if(TimeCurrent() >= nextTry) PlacePair(tick);
}

//+------------------------------------------------------------------+
void PlacePair(const MqlTick &tick)
{
   nextTry = TimeCurrent() + 1;

   double minGap = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point;
   if(InpDistance <= minGap || InpStopLoss <= minGap)
   {
      Print("Broker cha stops level (", minGap, ") antar/SL peksha motha aahe.");
      nextTry = TimeCurrent() + 60;
      return;
   }

   double buy    = Norm(tick.ask + InpDistance);
   double sell   = Norm(tick.bid - InpDistance);
   double buySL  = InpHidePendingSL ? 0 : Norm(buy - InpStopLoss);
   double sellSL = InpHidePendingSL ? 0 : Norm(sell + InpStopLoss);

   bool buyOk = trade.BuyStop(InpLot, buy, _Symbol, buySL, 0);
   uint buyRc = trade.ResultRetcode();
   if(!(buyOk && (buyRc == TRADE_RETCODE_DONE || buyRc == TRADE_RETCODE_PLACED)))
   {
      Print("Buy Stop fail: ", trade.ResultRetcodeDescription());
      nextTry = TimeCurrent() + 5;
      return;
   }

   bool sellOk = trade.SellStop(InpLot, sell, _Symbol, sellSL, 0);
   uint sellRc = trade.ResultRetcode();
   if(!(sellOk && (sellRc == TRADE_RETCODE_DONE || sellRc == TRADE_RETCODE_PLACED)))
   {
      Print("Sell Stop fail: ", trade.ResultRetcodeDescription(), " -> Buy Stop cancel karto.");
      DeletePending();
      nextTry = TimeCurrent() + 5;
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

   // Range-bound / Stall check
   bool isStalling = false;
   if(InpUseStallTrail && profitMove >= InpStallMinProfit)
   {
      if(MathAbs(curPrc - stalls[idx].anchorPrice) > InpStallRange)
      {
         stalls[idx].anchorPrice = curPrc;
         stalls[idx].startTime   = TimeCurrent();
      }
      else if((long)(TimeCurrent() - stalls[idx].startTime) >= InpStallSec)
      {
         isStalling = true;
      }
   }
   else
   {
      stalls[idx].anchorPrice = curPrc;
      stalls[idx].startTime   = TimeCurrent();
   }

   double minGap = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point;
   double dist   = 0;

   if(profitMove >= InpTrailStart && isStalling)
      dist = MathMax(MathMin(InpTrailDist, InpStallTrailDist), minGap + _Point);
   else if(profitMove >= InpTrailStart)
      dist = MathMax(InpTrailDist, minGap + _Point);
   else if(isStalling)
      dist = MathMax(InpStallTrailDist, minGap + _Point);
   else
      return;

   if(type == POSITION_TYPE_BUY)
   {
      double newSL = Norm(curPrc - dist);
      if(sl == 0 || newSL - sl >= InpTrailStep)
         trade.PositionModify(ticket, newSL, tp);
   }
   else
   {
      double newSL = Norm(curPrc + dist);
      if(sl == 0 || sl - newSL >= InpTrailStep)
         trade.PositionModify(ticket, newSL, tp);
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
   if(!HistorySelect(currentDay, TimeCurrent() + 60)) return;

   closedPL = 0;
   tradesDone = 0;
   for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
   {
      ulong d = HistoryDealGetTicket(i);
      if(d == 0) continue;
      if(HistoryDealGetString(d, DEAL_SYMBOL) != _Symbol ||
         (ulong)HistoryDealGetInteger(d, DEAL_MAGIC) != InpMagic) continue;

      closedPL += HistoryDealGetDouble(d, DEAL_PROFIT)
                + HistoryDealGetDouble(d, DEAL_COMMISSION)
                + HistoryDealGetDouble(d, DEAL_SWAP);
      if(HistoryDealGetInteger(d, DEAL_ENTRY) == DEAL_ENTRY_IN) tradesDone++;
   }
   refresh = false;
}

//+------------------------------------------------------------------+
bool IsMyOrder()
{
   return OrderGetString(ORDER_SYMBOL) == _Symbol &&
          (ulong)OrderGetInteger(ORDER_MAGIC) == InpMagic;
}

//+------------------------------------------------------------------+
int CountPending()
{
   int count = 0;
   for(int i = OrdersTotal() - 1; i >= 0; i--)
      if(OrderGetTicket(i) != 0 && IsMyOrder()) count++;
   return count;
}

//+------------------------------------------------------------------+
long PendingAge()
{
   long age = 0;
   for(int i = OrdersTotal() - 1; i >= 0; i--)
      if(OrderGetTicket(i) != 0 && IsMyOrder())
         age = MathMax(age, (long)(TimeCurrent() - (datetime)OrderGetInteger(ORDER_TIME_SETUP)));
   return age;
}

//+------------------------------------------------------------------+
void DeletePending()
{
   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      ulong ticket = OrderGetTicket(i);
      if(ticket != 0 && IsMyOrder()) trade.OrderDelete(ticket);
   }
}

//+------------------------------------------------------------------+
double Norm(double price)
{
   double step = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(step > 0) price = MathRound(price / step) * step;
   return NormalizeDouble(price, _Digits);
}
//+------------------------------------------------------------------+