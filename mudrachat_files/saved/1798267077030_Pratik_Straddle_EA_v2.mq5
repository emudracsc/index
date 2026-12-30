//+------------------------------------------------------------------+
//| Pratik_Straddle_EA.mq5  - XAUUSD M1, test on DEMO first           |
//| All distances are price distance (1.00 = $1 move in gold)         |
//+------------------------------------------------------------------+
#property version "2.00"
#include <Trade/Trade.mqh>

enum ENUM_TRAIL { TRAIL_STEP, TRAIL_GAP };

input double InpLot          = 0.01;       // Lot size
input bool   InpAuto         = true;       // Auto settings by pair
input int    InpVolPeriod    = 20;         // Candles for average volume
input double InpVolFactor    = 1.5;        // High volume = average x this
input double InpLockPercent  = 30;         // Profit % locked at start
input ENUM_TRAIL InpTrail    = TRAIL_STEP; // Trailing mode
input group "Manual values (used only when Auto = false)"
input double InpDistLow      = 2.00;       // Total gap, low volume
input double InpDistHigh     = 1.00;       // Total gap, high volume
input double InpSL           = 0.30;       // Initial stop loss
input double InpTrailStart   = 0.30;       // Trailing starts at this profit
input double InpTrailStep    = 0.10;       // Step / gap
input double InpMaxSpread    = 0.25;       // Max spread allowed
input long   InpMagic        = 20261226;   // Magic number
input bool   InpAllowReal    = false;      // Allow real account

CTrade trade;
datetime lastBar = 0, lastTry = 0;
double DistLow, DistHigh, SL, TrailStart, TrailStep, MaxSpread;

void Set(double low, double high, double sl, double start, double step, double spread)
{
   DistLow=low; DistHigh=high; SL=sl;
   TrailStart=start; TrailStep=step; MaxSpread=spread;
}

// Pick values from the chart symbol. false = unknown symbol
bool LoadSettings()
{
   if(!InpAuto)
   {
      Set(InpDistLow, InpDistHigh, InpSL, InpTrailStart, InpTrailStep, InpMaxSpread);
      return true;
   }
   string sym = _Symbol;
   StringToUpper(sym);
   if(StringFind(sym,"XAUUSD")>=0 || StringFind(sym,"GOLD")>=0)
      Set(2.00, 1.00, 0.30, 0.30, 0.10, 0.25);
   else if(StringFind(sym,"BTCUSD")>=0)
      Set(200, 100, 50, 50, 15, 30);
   else
   {
      long mode = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_CALC_MODE);
      if(mode!=SYMBOL_CALC_MODE_FOREX && mode!=SYMBOL_CALC_MODE_FOREX_NO_LEVERAGE)
         return false;
      double pip = (_Digits==3 || _Digits==5) ? 10*_Point : _Point;
      Set(10*pip, 5*pip, 3*pip, 3*pip, 1*pip, 1.5*pip);
   }
   return true;
}

int OnInit()
{
   if(!InpAllowReal && AccountInfoInteger(ACCOUNT_TRADE_MODE)==ACCOUNT_TRADE_MODE_REAL)
   {
      Print("Real account blocked. Use a demo account.");
      return INIT_FAILED;
   }
   if(!LoadSettings())
   {
      Print("No auto settings for ", _Symbol, ". Set InpAuto=false and enter values.");
      return INIT_FAILED;
   }
   if(InpVolPeriod<1 || TrailStep<=0) return INIT_PARAMETERS_INCORRECT;
   Print(_Symbol, ": gap ", DistLow, "/", DistHigh, ", SL ", SL, ", max spread ", MaxSpread);
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetTypeFillingBySymbol(_Symbol);
   return INIT_SUCCEEDED;
}

double Norm(double price)
{
   double ts = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   return NormalizeDouble(MathRound(price/ts)*ts, _Digits);
}

bool GetPosition(ulong &ticket)
{
   for(int i=PositionsTotal()-1; i>=0; i--)
   {
      ticket = PositionGetTicket(i);
      if(ticket>0 && PositionGetString(POSITION_SYMBOL)==_Symbol &&
         PositionGetInteger(POSITION_MAGIC)==InpMagic)
         return true;
   }
   return false;
}

// Count own pending orders; delete them if asked
int Pendings(bool remove)
{
   int n=0;
   for(int i=OrdersTotal()-1; i>=0; i--)
   {
      ulong t = OrderGetTicket(i);
      if(t==0 || OrderGetString(ORDER_SYMBOL)!=_Symbol ||
         OrderGetInteger(ORDER_MAGIC)!=InpMagic) continue;
      n++;
      if(remove) trade.OrderDelete(t);
   }
   return n;
}

double Distance()
{
   long v[];
   int need = InpVolPeriod+1;
   if(CopyTickVolume(_Symbol, PERIOD_M1, 1, need, v)!=need) return DistLow;
   double sum=0;
   for(int i=0; i<InpVolPeriod; i++) sum += (double)v[i];
   double avg = sum/InpVolPeriod;
   return ((double)v[need-1] >= avg*InpVolFactor) ? DistHigh : DistLow;
}

void PlaceOrders()
{
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double half = Distance()/2.0;
   double minStop = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL)*_Point;
   if(SL<minStop || half<minStop)
   {
      Print("Broker minimum stop distance is ", minStop, ". Increase SL/gap.");
      return;
   }
   double mid = (ask+bid)/2.0;
   double buy = Norm(mid+half), sell = Norm(mid-half);
   if(!trade.BuyStop(InpLot, buy, _Symbol, Norm(buy-SL), 0))
      Print("BuyStop failed: ", trade.ResultRetcodeDescription());
   if(!trade.SellStop(InpLot, sell, _Symbol, Norm(sell+SL), 0))
      Print("SellStop failed: ", trade.ResultRetcodeDescription());
}

void Trail(ulong ticket)
{
   if(!PositionSelectByTicket(ticket)) return;
   bool isBuy = PositionGetInteger(POSITION_TYPE)==POSITION_TYPE_BUY;
   double open = PositionGetDouble(POSITION_PRICE_OPEN);
   double sl = PositionGetDouble(POSITION_SL);
   double tp = PositionGetDouble(POSITION_TP);
   double price = SymbolInfoDouble(_Symbol, isBuy ? SYMBOL_BID : SYMBOL_ASK);
   double profit = isBuy ? price-open : open-price;
   if(profit < TrailStart-_Point/2) return;

   double lock = TrailStart*InpLockPercent/100.0;
   if(InpTrail==TRAIL_STEP)
      lock += MathFloor((profit-TrailStart)/TrailStep+0.000001)*TrailStep;
   else
      lock = MathMax(lock, profit-TrailStep);

   double newSL = Norm(isBuy ? open+lock : open-lock);
   bool better = isBuy ? (sl==0 || newSL>sl+_Point/2) : (sl==0 || newSL<sl-_Point/2);
   double minStop = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL)*_Point;
   if(better && MathAbs(price-newSL)>=minStop)
      trade.PositionModify(ticket, newSL, tp);
}

void OnTick()
{
   ulong ticket;
   if(GetPosition(ticket))      // one trade at a time
   {
      Pendings(true);
      Trail(ticket);
      return;
   }

   double spread = SymbolInfoDouble(_Symbol, SYMBOL_ASK)-SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if(spread>MaxSpread)
   {
      Pendings(true);
      return;
   }

   datetime bar = iTime(_Symbol, PERIOD_M1, 0);
   int n = Pendings(false);
   bool newBar = (bar!=lastBar);
   if(newBar || (n!=2 && TimeCurrent()-lastTry>=5))
   {
      lastBar = bar;
      lastTry = TimeCurrent();
      Pendings(true);
      if(Pendings(false)==0) PlaceOrders();
   }
}
//+------------------------------------------------------------------+
