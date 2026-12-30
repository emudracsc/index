//+------------------------------------------------------------------+
//|                                     Manual_Straddle_Manager.mq5  |
//|                        Manages SL & Trailing for Manual Entries  |
//+------------------------------------------------------------------+
#property copyright "Custom EA"
#property version   "1.01"
#property strict

#include <Trade\Trade.mqh>
CTrade trade;

//--- Input Parameters (Tumchya garje pramane change kara)
input double InpInitialSL_USD    = 1.00;   // Initial Stop Loss ($ madhe)
input double InpTakeProfit_USD   = 0.00;   // Fixed Take Profit ($ madhe, 0 = band / fakt trailing)
input double InpTrailStart_USD   = 0.50;   // Trailing suru honyasathi min profit ($ madhe)
input double InpTrailGap_USD     = 0.30;   // Price pasun SL kiti dollar mage thevaycha
input double InpTrailStep_USD    = 0.10;   // Kiti dollar ne SL pudhe sarakavaycha
input bool   InpOnlyManualTrades = true;   // True = fakt manual trades (Magic 0)

//+------------------------------------------------------------------+
//| Helper: USD profit nusar price distance kadhne                   |
//+------------------------------------------------------------------+
double USDToPriceDiff(double usdAmount, double lotSize)
{
   double tickValue = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   double tickSize  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);

   if(tickValue <= 0 || tickSize <= 0 || lotSize <= 0)
      return 0.0;

   double pointsNeeded = usdAmount / (tickValue * lotSize);
   return pointsNeeded * tickSize;
}

//+------------------------------------------------------------------+
//| Expert tick function                                             |
//+------------------------------------------------------------------+
void OnTick()
{
   int total = PositionsTotal();
   if(total == 0) return;

   int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double stopLevel = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * SymbolInfoDouble(_Symbol, SYMBOL_POINT);

   for(int i = total - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(!PositionSelectByTicket(ticket)) continue;

      // Fakt ya chart chya symbol var kam karel
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;

      // Fakt manual trades (Magic Number 0)
      if(InpOnlyManualTrades && PositionGetInteger(POSITION_MAGIC) != 0) continue;

      ENUM_POSITION_TYPE type = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
      double openPrice = PositionGetDouble(POSITION_PRICE_OPEN);
      double currentSL = PositionGetDouble(POSITION_SL);
      double currentTP = PositionGetDouble(POSITION_TP);
      double lotSize   = PositionGetDouble(POSITION_VOLUME);
      double profitUSD = PositionGetDouble(POSITION_PROFIT);

      double slDist   = USDToPriceDiff(InpInitialSL_USD, lotSize);
      double tpDist   = USDToPriceDiff(InpTakeProfit_USD, lotSize);
      double gapDist  = USDToPriceDiff(InpTrailGap_USD, lotSize);
      double stepDist = USDToPriceDiff(InpTrailStep_USD, lotSize);

      double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);

      double newSL = currentSL;
      double newTP = currentTP;
      bool modifyNeeded = false;

      //--- 1. Initial SL & TP set karne (jar set nasel tar)
      if(currentSL == 0.0 && InpInitialSL_USD > 0)
      {
         if(type == POSITION_TYPE_BUY)
            newSL = NormalizeDouble(openPrice - slDist, digits);
         else
            newSL = NormalizeDouble(openPrice + slDist, digits);
         modifyNeeded = true;
      }

      if(currentTP == 0.0 && InpTakeProfit_USD > 0)
      {
         if(type == POSITION_TYPE_BUY)
            newTP = NormalizeDouble(openPrice + tpDist, digits);
         else
            newTP = NormalizeDouble(openPrice - tpDist, digits);
         modifyNeeded = true;
      }

      //--- 2. Trailing Stop Logic
      if(profitUSD >= InpTrailStart_USD)
      {
         if(type == POSITION_TYPE_BUY)
         {
            double targetSL = NormalizeDouble(bid - gapDist, digits);
            // Broker StopLevel check & SL fakt varchya dishane sarakel
            if((bid - targetSL) > stopLevel)
            {
               if(currentSL == 0.0 || targetSL > currentSL + stepDist)
               {
                  newSL = targetSL;
                  modifyNeeded = true;
               }
            }
         }
         else if(type == POSITION_TYPE_SELL)
         {
            double targetSL = NormalizeDouble(ask + gapDist, digits);
            // Broker StopLevel check & SL fakt khalchya dishane sarakel
            if((targetSL - ask) > stopLevel)
            {
               if(currentSL == 0.0 || targetSL < currentSL - stepDist)
               {
                  newSL = targetSL;
                  modifyNeeded = true;
               }
            }
         }
      }

      //--- 3. Order Modify karne
      if(modifyNeeded && (newSL != currentSL || newTP != currentTP))
      {
         if(!trade.PositionModify(ticket, newSL, newTP))
            Print("Modify fail, ticket ", ticket, ": ", trade.ResultRetcodeDescription());
      }
   }
}
//+------------------------------------------------------------------+
