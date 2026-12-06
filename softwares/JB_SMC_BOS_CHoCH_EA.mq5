//+------------------------------------------------------------------+
//|                                       JB_SMC_BOS_CHoCH_EA.mq5    |
//|         Based on Justin Bennett (FE1bgD9N6DM) SMC Market         |
//|      Structure Logic: External BoS vs CHoCH + Premium/Discount   |
//+------------------------------------------------------------------+
#property copyright "eMudraCSC / MQL5 SMC Structure EA"
#property link      "https://youtu.be/FE1bgD9N6DM"
#property version   "1.00"
#property description "External Market Structure EA: BoS (Continuation) & CHoCH (Reversal)"
#property description "Strict Candle-Close Rule (Wicks = Liquidity Sweeps), Premium/Discount Filter, LTF/Rejection Entry"

#include <Trade\Trade.mqh>
#include <Trade\SymbolInfo.mqh>
#include <Trade\PositionInfo.mqh>
#include <Trade\AccountInfo.mqh>

//--- Enums
enum ENUM_LOT_MODE
{
   LOT_RISK_PERCENT = 0, // Dynamic Risk % of Balance
   LOT_FIXED        = 1  // Fixed Lot Size
};

enum ENUM_SETUP_FILTER
{
   SETUP_BOTH_BOS_CHOCH = 0, // Trade Both BoS & Confirmed CHoCH
   SETUP_BOS_ONLY       = 1, // BoS Continuations Only (Conservative)
   SETUP_CHOCH_ONLY     = 2  // Confirmed CHoCH Reversals Only
};

enum ENUM_LOCATION_FILTER
{
   LOC_DISCOUNT_PREMIUM = 0, // 50% Equilibrium (Buy Discount / Sell Premium)
   LOC_FVG_OR_OB_ZONE   = 1, // Must Tap FVG or Order Block Inside Discount/Premium
   LOC_NONE_ANYWHERE    = 2  // No Premium/Discount Filter
};

enum ENUM_ENTRY_MODEL
{
   ENTRY_LTF_CHOCH       = 0, // LTF Internal CHoCH Confirmation (Recommended)
   ENTRY_CANDLE_REJECT   = 1, // Structure TF Confirmation Candle Close
   ENTRY_IMMEDIATE_BREAK = 2  // Immediate Entry on BoS/CHoCH Close
};

enum ENUM_TP_MODE
{
   TP_EXT_LIQUIDITY_RR = 0, // External High/Low Target (Min RR Protected)
   TP_FIXED_RR         = 1  // Fixed Risk:Reward Ratio Only
};

//--- Input Parameters
input group "=== 1. Market Structure ('Pick a Lane' - FE1bgD9N6DM) ==="
input ENUM_TIMEFRAMES   InpStructureTF       = PERIOD_H1;   // Primary External Structure Timeframe
input int               InpSwingLeft         = 5;           // External Swing Left Bars (Noise Filter)
input int               InpSwingRight        = 5;           // External Swing Right Bars (Non-Repainting)
input double            InpMinSwingATR       = 0.8;         // Min Swing Leg Size (x ATR14) to Ignore Chop
input bool              InpRequireBodyClose  = true;        // Strict Candle Close (Wicks Do Not Count as BoS/CHoCH)
input int               InpHistoryBars       = 350;         // Structure History Bars to Analyze
input bool              InpUseHTFFilter      = false;       // Optional Higher Timeframe Alignment Filter
input ENUM_TIMEFRAMES   InpHTFTrendTF        = PERIOD_H4;   // Higher Timeframe (when filter enabled)

input group "=== 2. Entry Model & Premium / Discount ==="
input ENUM_SETUP_FILTER    InpSetupFilter    = SETUP_BOTH_BOS_CHOCH; // Allowed Structure Signals
input ENUM_LOCATION_FILTER InpLocationFilter = LOC_DISCOUNT_PREMIUM; // Institutional Pricing Filter
input double               InpEquilibriumPct = 50.0;                 // Equilibrium % (50 = Strictly Discount/Premium)
input double               InpMaxRetracePct  = 92.0;                 // Max Pullback % Before Setup Expires
input ENUM_ENTRY_MODEL     InpEntryModel     = ENTRY_LTF_CHOCH;      // Entry Confirmation Model
input ENUM_TIMEFRAMES      InpEntryTF        = PERIOD_M15;           // Lower Timeframe (LTF) for Entry CHoCH
input int                  InpLTFSwingLeft   = 2;                    // LTF Internal Swing Left Bars
input int                  InpLTFSwingRight  = 2;                    // LTF Internal Swing Right Bars
input int                  InpSetupMaxBars   = 36;                   // Max Structure Bars Before Setup Expires

input group "=== 3. Risk, Stop Loss & Take Profit ==="
input ENUM_LOT_MODE InpLotMode           = LOT_RISK_PERCENT; // Position Sizing Mode
input double        InpRiskPercent       = 1.0;              // Risk % Per Trade (when Dynamic)
input double        InpFixedLots         = 0.01;             // Fixed Lots (when Fixed Mode)
input double        InpSLBufferATR       = 0.25;             // Stop Loss Buffer Beyond Protected H/L (x ATR)
input int           InpATRPeriod         = 14;               // ATR Period (Structure TF)
input ENUM_TP_MODE  InpTPMode            = TP_EXT_LIQUIDITY_RR; // Take Profit Mode
input double        InpMinRR             = 1.8;              // Minimum Risk:Reward Ratio Allowed
input double        InpFixedRR           = 2.0;              // Target/Fallback Risk:Reward Ratio (R)

input group "=== 4. Trade Management & Protection ==="
input bool   InpUseBreakEven      = true;   // Move SL to Break-Even Automatically
input double InpBETriggerRR       = 1.0;    // Break-Even Trigger (R)
input double InpBELockPips        = 2.0;    // Extra Profit Lock on Break-Even (Pips)
input bool   InpUseTrailingStop   = false;  // Enable Structure/ATR Trailing Stop
input double InpTrailStartRR      = 1.5;    // Start Trailing After (R)
input double InpTrailATRMult      = 1.5;    // Trailing Distance (x Structure ATR)
input bool   InpCloseOnOppCHoCH   = true;   // Close Open Trade Early on Opposite CHoCH
input int    InpMaxOpenTrades     = 1;      // Max Concurrent Open Trades (EA Magic)
input int    InpMaxSpreadPoints   = 35;     // Max Spread Filter (Points, 0 = Off)
input double InpMaxDailyLossPct   = 3.0;    // Daily Max Loss Stop % (0 = Off)

input group "=== 5. Session Filter & Chart Display ==="
input bool   InpUseSessionFilter  = false;  // Restrict Trading Hours (Server Time)
input int    InpSessionStartHour  = 7;      // Session Start Hour (0-23)
input int    InpSessionEndHour    = 20;     // Session End Hour (0-23)
input bool   InpShowVisuals       = true;   // Draw BoS/CHoCH Lines, Swings, Zone & HUD
input ulong  InpMagicNumber       = 20261206; // EA Magic Number
input int    InpSlippagePoints    = 20;     // Max Deviation (Points)

//--- Constants
#define OBJ_PREFIX "JBSMC_"

//--- Structs
struct SSMStructureState
{
   bool     valid;
   int      bias;             // +1 Bullish, -1 Bearish, 0 Neutral
   double   extHigh;          // Current/latest external swing or impulse high to beat (Bull BoS level)
   datetime extHighTime;
   double   extLow;           // Current/latest external swing or impulse low to beat (Bear BoS level)
   datetime extLowTime;
   double   protectedLow;     // External HL (in Uptrend: break & close below = Bearish CHoCH)
   datetime protectedLowTime;
   double   protectedHigh;    // External LH (in Downtrend: break & close above = Bullish CHoCH)
   datetime protectedHighTime;

   // Latest Setup Info
   bool     setupArmed;
   int      setupDir;         // +1 Buy, -1 Sell
   string   setupType;        // "BoS" or "CHoCH"
   datetime setupTime;
   int      setupBarOffset;   // Bars elapsed since break on StructureTF
   double   rangeLow;         // Dealing range bottom
   double   rangeHigh;        // Dealing range top
   double   poiLow;           // FVG/OB bottom inside Discount/Premium (0 if none)
   double   poiHigh;          // FVG/OB top inside Discount/Premium (0 if none)
   bool     hasPOI;
   bool     zoneTagged;       // True once pullback enters Discount/Premium (or POI)

   // Latest Sweep
   string   lastSweepText;
   datetime lastSweepTime;
};

struct SBreakEvent
{
   datetime t1;
   datetime t2;
   double   price;
   string   label;   // "BoS" or "CHoCH" or "SWEEP"
   int      dir;     // +1 or -1
};

//--- Globals
CTrade        g_trade;
CSymbolInfo   g_symbol;
CPositionInfo g_pos;
CAccountInfo  g_acct;

int      g_atrHandle    = INVALID_HANDLE;
int      g_htfAtrHandle = INVALID_HANDLE;

datetime g_lastStructBarTime = 0;
datetime g_lastEntryBarTime  = 0;
datetime g_lastTradedBreak   = 0;
datetime g_setupTaggedAt     = 0;
datetime g_taggedForBreak    = 0;
double   g_dayStartBalance   = 0.0;
int      g_lastResetDay      = -1;

SSMStructureState g_state;

//+------------------------------------------------------------------+
//| Helper: Check if new bar formed on given timeframe               |
//+------------------------------------------------------------------+
bool IsNewBar(const ENUM_TIMEFRAMES tf, datetime &lastTime)
{
   datetime t = iTime(_Symbol, tf, 0);
   if(t == 0) return false;
   if(t != lastTime)
   {
      lastTime = t;
      return true;
   }
   return false;
}

//+------------------------------------------------------------------+
//| Helper: Get server day-of-year integer                          |
//+------------------------------------------------------------------+
int CurrentDayKey()
{
   MqlDateTime dt;
   TimeCurrent(dt);
   return dt.year * 1000 + dt.day_of_year;
}

//+------------------------------------------------------------------+
//| Helper: Pip multiplier in points                                 |
//+------------------------------------------------------------------+
double PipSize()
{
   int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double pt  = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   return (digits == 3 || digits == 5) ? (pt * 10.0) : pt;
}

//+------------------------------------------------------------------+
//| Delete all chart objects created by this EA                      |
//+------------------------------------------------------------------+
void ClearChartVisuals()
{
   int total = ObjectsTotal(0, 0, -1);
   for(int i = total - 1; i >= 0; i--)
   {
      string name = ObjectName(0, i, 0, -1);
      if(StringFind(name, OBJ_PREFIX) == 0)
         ObjectDelete(0, name);
   }
}

//+------------------------------------------------------------------+
//| Draw horizontal structural break line (BoS / CHoCH / SWEEP)     |
//+------------------------------------------------------------------+
void DrawBreakLine(const string uid, datetime t1, datetime t2, double price, const string text, color clr, ENUM_LINE_STYLE style)
{
   string lineName = OBJ_PREFIX + "LN_" + uid;
   datetime endT = (t2 > t1) ? t2 : (t1 + PeriodSeconds(InpStructureTF) * 3);
   if(ObjectFind(0, lineName) < 0)
      ObjectCreate(0, lineName, OBJ_TREND, 0, t1, price, endT, price);
   else
   {
      ObjectMove(0, lineName, 0, t1, price);
      ObjectMove(0, lineName, 1, endT, price);
   }
   ObjectSetInteger(0, lineName, OBJPROP_COLOR, clr);
   ObjectSetInteger(0, lineName, OBJPROP_STYLE, style);
   ObjectSetInteger(0, lineName, OBJPROP_WIDTH, (text == "CHoCH") ? 2 : 1);
   ObjectSetInteger(0, lineName, OBJPROP_RAY_RIGHT, false);
   ObjectSetInteger(0, lineName, OBJPROP_SELECTABLE, false);
   ObjectSetInteger(0, lineName, OBJPROP_BACK, true);

   string lblName = OBJ_PREFIX + "LB_" + uid;
   datetime midT = t1 + (datetime)((long)(endT - t1) / 2);
   if(ObjectFind(0, lblName) < 0)
      ObjectCreate(0, lblName, OBJ_TEXT, 0, midT, price);
   else
      ObjectMove(0, lblName, 0, midT, price);
   ObjectSetString(0, lblName, OBJPROP_TEXT, text);
   ObjectSetString(0, lblName, OBJPROP_FONT, "Segoe UI Semibold");
   ObjectSetInteger(0, lblName, OBJPROP_FONTSIZE, 8);
   ObjectSetInteger(0, lblName, OBJPROP_COLOR, clr);
   ObjectSetInteger(0, lblName, OBJPROP_ANCHOR, ANCHOR_LOWER);
   ObjectSetInteger(0, lblName, OBJPROP_SELECTABLE, false);
}

//+------------------------------------------------------------------+
//| Draw Swing High/Low Marker                                       |
//+------------------------------------------------------------------+
void DrawSwingMarker(const string uid, datetime t, double price, const string tag, bool isHigh, color clr)
{
   string name = OBJ_PREFIX + "SW_" + uid;
   if(ObjectFind(0, name) < 0)
      ObjectCreate(0, name, OBJ_TEXT, 0, t, price);
   else
      ObjectMove(0, name, 0, t, price);
   ObjectSetString(0, name, OBJPROP_TEXT, tag);
   ObjectSetString(0, name, OBJPROP_FONT, "Arial Bold");
   ObjectSetInteger(0, name, OBJPROP_FONTSIZE, 8);
   ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
   ObjectSetInteger(0, name, OBJPROP_ANCHOR, isHigh ? ANCHOR_LOWER : ANCHOR_UPPER);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
}

//+------------------------------------------------------------------+
//| Draw Dealing Range, Equilibrium 50%, & FVG/OB POI Box            |
//+------------------------------------------------------------------+
void DrawActiveRangeVisuals(const SSMStructureState &st, datetime nowT)
{
   string eqName = OBJ_PREFIX + "EQ50";
   string poiName = OBJ_PREFIX + "POI";
   string rngName = OBJ_PREFIX + "RNG";

   if(!st.valid || !st.setupArmed || st.rangeHigh <= st.rangeLow)
   {
      ObjectDelete(0, eqName);
      ObjectDelete(0, poiName);
      ObjectDelete(0, rngName);
      return;
   }

   double eq = st.rangeLow + (st.rangeHigh - st.rangeLow) * (InpEquilibriumPct / 100.0);
   datetime tStart = st.setupTime;
   datetime tEnd   = nowT + PeriodSeconds(InpStructureTF) * 6;

   // Discount or Premium shaded zone
   double zoneTop = (st.setupDir > 0) ? eq : st.rangeHigh;
   double zoneBot = (st.setupDir > 0) ? st.rangeLow : eq;
   color  zoneClr = (st.setupDir > 0) ? C'18,52,38' : C'62,24,28';

   if(ObjectFind(0, rngName) < 0)
      ObjectCreate(0, rngName, OBJ_RECTANGLE, 0, tStart, zoneTop, tEnd, zoneBot);
   else
   {
      ObjectMove(0, rngName, 0, tStart, zoneTop);
      ObjectMove(0, rngName, 1, tEnd, zoneBot);
   }
   ObjectSetInteger(0, rngName, OBJPROP_COLOR, zoneClr);
   ObjectSetInteger(0, rngName, OBJPROP_FILL, true);
   ObjectSetInteger(0, rngName, OBJPROP_BACK, true);
   ObjectSetInteger(0, rngName, OBJPROP_SELECTABLE, false);

   // 50% Equilibrium line
   if(ObjectFind(0, eqName) < 0)
      ObjectCreate(0, eqName, OBJ_TREND, 0, tStart, eq, tEnd, eq);
   else
   {
      ObjectMove(0, eqName, 0, tStart, eq);
      ObjectMove(0, eqName, 1, tEnd, eq);
   }
   ObjectSetInteger(0, eqName, OBJPROP_COLOR, clrSilver);
   ObjectSetInteger(0, eqName, OBJPROP_STYLE, STYLE_DOT);
   ObjectSetInteger(0, eqName, OBJPROP_RAY_RIGHT, false);
   ObjectSetInteger(0, eqName, OBJPROP_BACK, true);
   ObjectSetInteger(0, eqName, OBJPROP_SELECTABLE, false);

   // FVG/OB Point of Interest
   if(st.hasPOI && st.poiHigh > st.poiLow)
   {
      color pClr = (st.setupDir > 0) ? clrTeal : clrMaroon;
      if(ObjectFind(0, poiName) < 0)
         ObjectCreate(0, poiName, OBJ_RECTANGLE, 0, tStart, st.poiHigh, tEnd, st.poiLow);
      else
      {
         ObjectMove(0, poiName, 0, tStart, st.poiHigh);
         ObjectMove(0, poiName, 1, tEnd, st.poiLow);
      }
      ObjectSetInteger(0, poiName, OBJPROP_COLOR, pClr);
      ObjectSetInteger(0, poiName, OBJPROP_FILL, true);
      ObjectSetInteger(0, poiName, OBJPROP_BACK, true);
      ObjectSetInteger(0, poiName, OBJPROP_SELECTABLE, false);
   }
   else
   {
      ObjectDelete(0, poiName);
   }
}

//+------------------------------------------------------------------+
//| Update On-Chart HUD Status Panel                                 |
//+------------------------------------------------------------------+
void UpdateHUD(const SSMStructureState &st, int htfBias, const string statusMsg)
{
   if(!InpShowVisuals) return;

   string biasStr = (st.bias > 0) ? "BULLISH (Uptrend)" : ((st.bias < 0) ? "BEARISH (Downtrend)" : "NEUTRAL / RANGE");
   string eqState = "WAIT";
   if(st.valid && st.rangeHigh > st.rangeLow)
   {
      double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      double eq  = st.rangeLow + (st.rangeHigh - st.rangeLow) * (InpEquilibriumPct / 100.0);
      eqState = (bid <= eq) ? "DISCOUNT (<50%)" : "PREMIUM (>50%)";
   }

   int openCnt = CountOpenPositions();
   string txt = StringFormat(
      "=== JB SMC BoS vs CHoCH EA ===\n"
      "Lane TF: %s | Entry TF: %s\n"
      "Ext Bias: %s\n"
      "HTF Filter (%s): %s\n"
      "Protected HL: %.5f | Ext High: %.5f\n"
      "Protected LH: %.5f | Ext Low : %.5f\n"
      "Setup: %s (%s) | Zone: %s | Tagged: %s\n"
      "Zone Price: %s\n"
      "Open Pos: %d / %d | Spread: %d pts\n"
      "Status: %s",
      EnumToString(InpStructureTF), EnumToString(InpEntryTF),
      biasStr,
      InpUseHTFFilter ? EnumToString(InpHTFTrendTF) : "OFF",
      htfBias > 0 ? "BULL" : (htfBias < 0 ? "BEAR" : "N/A"),
      st.protectedLow, st.extHigh,
      st.protectedHigh, st.extLow,
      st.setupArmed ? st.setupType : "NONE",
      st.setupDir > 0 ? "BUY" : (st.setupDir < 0 ? "SELL" : "-"),
      st.zoneTagged ? "YES" : "NO",
      (st.setupTime == g_lastTradedBreak && st.setupTime > 0) ? "TRADED" : "READY",
      eqState,
      openCnt, InpMaxOpenTrades, (int)SymbolInfoInteger(_Symbol, SYMBOL_SPREAD),
      statusMsg
   );
   Comment(txt);
}

//+------------------------------------------------------------------+
//| Check Pivot High / Pivot Low on MqlRates[] (oldest=0 .. newest)  |
//+------------------------------------------------------------------+
bool IsPivotHighChrono(const MqlRates &r[], int p, int total, int leftBars, int rightBars)
{
   if(p - leftBars < 0 || p + rightBars >= total) return false;
   double val = r[p].high;
   for(int i = p - leftBars; i <= p + rightBars; i++)
   {
      if(i == p) continue;
      if(r[i].high > val) return false;
      if(i < p && r[i].high == val) return false; // Break ties cleanly on newest pivot
   }
   return true;
}

bool IsPivotLowChrono(const MqlRates &r[], int p, int total, int leftBars, int rightBars)
{
   if(p - leftBars < 0 || p + rightBars >= total) return false;
   double val = r[p].low;
   for(int i = p - leftBars; i <= p + rightBars; i++)
   {
      if(i == p) continue;
      if(r[i].low < val) return false;
      if(i < p && r[i].low == val) return false;
   }
   return true;
}

//+------------------------------------------------------------------+
//| Scan Recent Impulse Leg for Unmitigated FVG or Order Block       |
//+------------------------------------------------------------------+
void FindImpulsePOI(const MqlRates &r[], int total, int legStartIdx, int breakIdx, int dir, double eqLevel, SSMStructureState &st)
{
   st.hasPOI = false;
   st.poiLow = 0.0;
   st.poiHigh = 0.0;

   int from = MathMax(2, legStartIdx);
   int to   = MathMin(total - 1, breakIdx);
   if(to <= from) return;

   // 1. Prefer Unmitigated Fair Value Gap inside Discount (Buy) / Premium (Sell)
   for(int i = to; i >= from + 2; i--)
   {
      if(dir > 0)
      {
         // Bullish FVG: candle[i-2].high < candle[i].low
         if(r[i].low > r[i - 2].high && r[i].low <= eqLevel)
         {
            // Check not completely mitigated after breakIdx
            double gapLow = r[i - 2].high;
            double gapHigh = r[i].low;
            bool mitigated = false;
            for(int k = i + 1; k < total; k++)
            {
               if(r[k].low <= gapLow) { mitigated = true; break; }
            }
            if(!mitigated)
            {
               st.hasPOI = true;
               st.poiLow = gapLow;
               st.poiHigh = gapHigh;
               return;
            }
         }
      }
      else
      {
         // Bearish FVG: candle[i-2].low > candle[i].high
         if(r[i].high < r[i - 2].low && r[i].high >= eqLevel)
         {
            double gapHigh = r[i - 2].low;
            double gapLow = r[i].high;
            bool mitigated = false;
            for(int k = i + 1; k < total; k++)
            {
               if(r[k].high >= gapHigh) { mitigated = true; break; }
            }
            if(!mitigated)
            {
               st.hasPOI = true;
               st.poiLow = gapLow;
               st.poiHigh = gapHigh;
               return;
            }
         }
      }
   }

   // 2. Fallback to Order Block (last opposite-color candle near swing origin inside Discount/Premium)
   int searchEnd = MathMin(to, from + 8);
   for(int i = from; i <= searchEnd; i++)
   {
      if(dir > 0 && r[i].close < r[i].open && r[i].high <= eqLevel)
      {
         st.hasPOI = true;
         st.poiLow = r[i].low;
         st.poiHigh = r[i].high;
         return;
      }
      if(dir < 0 && r[i].close > r[i].open && r[i].low >= eqLevel)
      {
         st.hasPOI = true;
         st.poiLow = r[i].low;
         st.poiHigh = r[i].high;
         return;
      }
   }
}

//+------------------------------------------------------------------+
//| Core Causal Market Structure Engine (BoS vs CHoCH + Sweeps)      |
//+------------------------------------------------------------------+
bool EvaluateMarketStructure(const ENUM_TIMEFRAMES tf, const int atrHandle, const bool drawOnChart, SSMStructureState &st)
{
   ZeroMemory(st);

   MqlRates rates[];
   ArraySetAsSeries(rates, false); // Index 0 = oldest closed bar, N-1 = bar 1 (most recent closed bar!)
   int needBars = MathMax(60, InpHistoryBars);
   int copied = CopyRates(_Symbol, tf, 1, needBars, rates); // Shift=1 -> STRICTLY closed bars only!
   if(copied < InpSwingLeft + InpSwingRight + 20)
      return false;

   double atrBuf[];
   ArraySetAsSeries(atrBuf, false);
   if(atrHandle == INVALID_HANDLE || CopyBuffer(atrHandle, 0, 1, copied, atrBuf) < copied)
      return false;

   // Find initial anchor swings
   int startBar = InpSwingLeft + InpSwingRight + 1;
   double initHigh = -DBL_MAX, initLow = DBL_MAX;
   datetime initHighT = 0, initLowT = 0;
   int initStart = MathMin(copied - 2, startBar + 20);
   for(int i = 0; i <= initStart; i++)
   {
      if(rates[i].high > initHigh) { initHigh = rates[i].high; initHighT = rates[i].time; }
      if(rates[i].low  < initLow)  { initLow  = rates[i].low;  initLowT  = rates[i].time; }
   }

   st.extHigh = initHigh;
   st.extHighTime = initHighT;
   st.protectedHigh = initHigh;
   st.protectedHighTime = initHighT;
   st.extLow = initLow;
   st.extLowTime = initLowT;
   st.protectedLow = initLow;
   st.protectedLowTime = initLowT;
   st.bias = 0;

   // Running tracking variables between breaks (ignoring internal noise!)
   double trackPullbackLow      = initLow;
   datetime trackPullbackLowT   = initLowT;
   int    trackPullbackLowIdx   = 0;

   double trackPullbackHigh     = initHigh;
   datetime trackPullbackHighT  = initHighT;
   int    trackPullbackHighIdx  = 0;

   int lastBreakIdx = 0;
   SBreakEvent drawEvents[];
   int drawEvtCount = 0;
   int swDrawCounter = 0;

   if(drawOnChart)
      ClearChartVisuals();

   // Walk strictly chronologically from oldest closed bar -> newest closed bar (index copied-1)
   for(int b = startBar; b < copied; b++)
   {
      double atr = MathMax(_Point * 10.0, atrBuf[b]);
      double minLeg = atr * InpMinSwingATR;

      // 1. Check newly confirmed swing pivot at p = b - InpSwingRight (causal! right bars b-R+1..b are all closed)
      int p = b - InpSwingRight;
      if(IsPivotHighChrono(rates, p, b + 1, InpSwingLeft, InpSwingRight))
      {
         double sh = rates[p].high;
         datetime shT = rates[p].time;

         if(st.bias >= 0)
         {
            // During uptrend / after bullish break, only update ExtHigh if meaningfully above ProtectedLow
            if(sh >= st.extHigh || (sh - st.protectedLow) >= minLeg)
            {
               if(sh > trackPullbackHigh || p > lastBreakIdx)
               {
                  trackPullbackHigh = sh;
                  trackPullbackHighT = shT;
                  trackPullbackHighIdx = p;
               }
               // If an external push formed a new swing high after breaking prior high, mark it as current ExtHigh
               if(sh > st.extHigh)
               {
                  st.extHigh = sh;
                  st.extHighTime = shT;
               }
            }
         }
         else
         {
            // Downtrend: track highest Lower High since last bearish break (candidate ProtectedHigh)
            if((sh - st.extLow) >= minLeg && (p > lastBreakIdx || sh > trackPullbackHigh))
            {
               if(p > lastBreakIdx && (trackPullbackHighIdx <= lastBreakIdx || sh > trackPullbackHigh))
               {
                  trackPullbackHigh = sh;
                  trackPullbackHighT = shT;
                  trackPullbackHighIdx = p;
               }
            }
         }
      }

      if(IsPivotLowChrono(rates, p, b + 1, InpSwingLeft, InpSwingRight))
      {
         double sl = rates[p].low;
         datetime slT = rates[p].time;

         if(st.bias <= 0)
         {
            if(sl < st.extLow)
            {
               st.extLow = sl;
               st.extLowTime = slT;
            }
            if(sl < trackPullbackLow || p > lastBreakIdx)
            {
               trackPullbackLow = sl;
               trackPullbackLowT = slT;
               trackPullbackLowIdx = p;
            }
         }
         else
         {
            // Uptrend: track lowest Higher Low pullback since last bullish break (candidate ProtectedLow)
            if((st.extHigh - sl) >= minLeg && (p > lastBreakIdx || sl < trackPullbackLow))
            {
               if(p > lastBreakIdx && (trackPullbackLowIdx <= lastBreakIdx || sl < trackPullbackLow))
               {
                  trackPullbackLow = sl;
                  trackPullbackLowT = slT;
                  trackPullbackLowIdx = p;
               }
            }
         }
      }

      // Also track raw extremes since last break cleanly so ProtectedLow/High never stays stale on fast V-moves
      if(b > lastBreakIdx)
      {
         if(st.bias >= 0 && rates[b].low < trackPullbackLow && rates[b].close >= st.protectedLow)
         {
            // Only update trailing pullback low if meaningful pullback occurred after break
            if(st.extHigh - rates[b].low >= minLeg * 0.65)
            {
               trackPullbackLow = rates[b].low;
               trackPullbackLowT = rates[b].time;
               trackPullbackLowIdx = b;
            }
         }
         if(st.bias <= 0 && rates[b].high > trackPullbackHigh && rates[b].close <= st.protectedHigh)
         {
            if(rates[b].high - st.extLow >= minLeg * 0.65)
            {
               trackPullbackHigh = rates[b].high;
               trackPullbackHighT = rates[b].time;
               trackPullbackHighIdx = b;
            }
         }
      }

      // Keep running impulse boundary updated until pullback settles
      if(st.setupArmed && st.setupDir > 0)
      {
         if(rates[b].high > st.rangeHigh) st.rangeHigh = rates[b].high;
         if(rates[b].high > st.extHigh) { st.extHigh = rates[b].high; st.extHighTime = rates[b].time; }
      }
      else if(st.setupArmed && st.setupDir < 0)
      {
         if(rates[b].low < st.rangeLow) st.rangeLow = rates[b].low;
         if(rates[b].low < st.extLow) { st.extLow = rates[b].low; st.extLowTime = rates[b].time; }
      }

      // 2. Check BoS / CHoCH Break Rules ("Wicks Do Not Count — Candle Close Required!")
      double breakHighPrice = InpRequireBodyClose ? rates[b].close : rates[b].high;
      double breakLowPrice  = InpRequireBodyClose ? rates[b].close : rates[b].low;

      // First determine Bearish Breakdown (Bear BoS in downtrend OR Bearish CHoCH in uptrend)
      if(st.bias >= 0)
      {
         // Check Bullish BoS vs Bearish CHoCH
         if(breakLowPrice < st.protectedLow && st.bias == 1)
         {
            // BEARISH CHoCH: Close strictly below External Higher Low!
            double newProtHigh = MathMax(st.extHigh, trackPullbackHigh);
            datetime newProtHighT = (trackPullbackHigh >= st.extHigh) ? trackPullbackHighT : st.extHighTime;
            int originIdx = MathMax(lastBreakIdx, trackPullbackHighIdx);

            // Save event for drawing
            if(drawOnChart && drawEvtCount < 40)
            {
               ArrayResize(drawEvents, drawEvtCount + 1);
               drawEvents[drawEvtCount].t1 = st.protectedLowTime;
               drawEvents[drawEvtCount].t2 = rates[b].time;
               drawEvents[drawEvtCount].price = st.protectedLow;
               drawEvents[drawEvtCount].label = "CHoCH";
               drawEvents[drawEvtCount].dir = -1;
               drawEvtCount++;
               swDrawCounter++;
               DrawSwingMarker("HL_" + IntegerToString(swDrawCounter), st.protectedLowTime, st.protectedLow, "HL", false, clrOrange);
            }

            st.bias = -1;
            st.protectedHigh = newProtHigh;
            st.protectedHighTime = newProtHighT;
            st.extLow = rates[b].low;
            st.extLowTime = rates[b].time;

            st.setupArmed = true;
            st.setupDir = -1;
            st.setupType = "CHoCH";
            st.setupTime = rates[b].time;
            st.setupBarOffset = (copied - 1) - b;
            st.rangeHigh = st.protectedHigh;
            st.rangeLow = rates[b].low;

            double eq = st.rangeLow + (st.rangeHigh - st.rangeLow) * (InpEquilibriumPct / 100.0);
            FindImpulsePOI(rates, copied, originIdx, b, -1, eq, st);

            // Reset trackers for new bearish trend
            trackPullbackHigh = rates[b].high;
            trackPullbackHighT = rates[b].time;
            trackPullbackHighIdx = b;
            trackPullbackLow = rates[b].low;
            trackPullbackLowT = rates[b].time;
            trackPullbackLowIdx = b;
            lastBreakIdx = b;
            continue;
         }
         else if(breakHighPrice > st.extHigh)
         {
            // BULLISH BoS (or initial Bullish structure establishment if bias == 0)
            double prevExtLow = (st.bias == 1) ? MathMax(st.protectedLow, trackPullbackLow) : trackPullbackLow;
            // Choose lowest pullback point between prior break and current break cleanly
            double swingLowVal = DBL_MAX;
            datetime swingLowT = rates[b].time;
            int swingLowIdx = lastBreakIdx;
            for(int k = lastBreakIdx; k < b; k++)
            {
               if(rates[k].low < swingLowVal) { swingLowVal = rates[k].low; swingLowT = rates[k].time; swingLowIdx = k; }
            }
            if(swingLowVal == DBL_MAX) { swingLowVal = st.protectedLow; swingLowT = st.protectedLowTime; }

            string evLabel = (st.bias == 0) ? "CHoCH" : "BoS";

            if(drawOnChart && drawEvtCount < 40)
            {
               ArrayResize(drawEvents, drawEvtCount + 1);
               drawEvents[drawEvtCount].t1 = st.extHighTime;
               drawEvents[drawEvtCount].t2 = rates[b].time;
               drawEvents[drawEvtCount].price = st.extHigh;
               drawEvents[drawEvtCount].label = evLabel;
               drawEvents[drawEvtCount].dir = 1;
               drawEvtCount++;
               swDrawCounter++;
               DrawSwingMarker("HH_" + IntegerToString(swDrawCounter), st.extHighTime, st.extHigh, "HH", true, clrLime);
            }

            st.bias = 1;
            st.protectedLow = swingLowVal;
            st.protectedLowTime = swingLowT;
            st.extHigh = rates[b].high;
            st.extHighTime = rates[b].time;

            st.setupArmed = true;
            st.setupDir = 1;
            st.setupType = evLabel;
            st.setupTime = rates[b].time;
            st.setupBarOffset = (copied - 1) - b;
            st.rangeLow = st.protectedLow;
            st.rangeHigh = rates[b].high;

            double eq = st.rangeLow + (st.rangeHigh - st.rangeLow) * (InpEquilibriumPct / 100.0);
            FindImpulsePOI(rates, copied, swingLowIdx, b, 1, eq, st);

            trackPullbackLow = rates[b].low;
            trackPullbackLowT = rates[b].time;
            trackPullbackLowIdx = b;
            trackPullbackHigh = rates[b].high;
            trackPullbackHighT = rates[b].time;
            trackPullbackHighIdx = b;
            lastBreakIdx = b;
            continue;
         }
         else if(InpRequireBodyClose)
         {
            // Check Liquidity Sweep (wick pierced, candle closed back inside)
            if(rates[b].high > st.extHigh && rates[b].close <= st.extHigh)
            {
               st.lastSweepText = "Bull High Sweep (No Close)";
               st.lastSweepTime = rates[b].time;
               if(drawOnChart && b >= copied - 25)
               {
                  swDrawCounter++;
                  DrawSwingMarker("SWP_" + IntegerToString(swDrawCounter), rates[b].time, rates[b].high, "SWEEP", true, clrGray);
               }
            }
            if(st.bias == 1 && rates[b].low < st.protectedLow && rates[b].close >= st.protectedLow)
            {
               st.lastSweepText = "Protected HL Sweep (Fakeout Protected)";
               st.lastSweepTime = rates[b].time;
               if(drawOnChart && b >= copied - 25)
               {
                  swDrawCounter++;
                  DrawSwingMarker("SWP_" + IntegerToString(swDrawCounter), rates[b].time, rates[b].low, "SWEEP", false, clrAqua);
               }
            }
         }
      }
      else // st.bias == -1 (Bearish Downtrend)
      {
         if(breakHighPrice > st.protectedHigh)
         {
            // BULLISH CHoCH: Close strictly above External Lower High!
            double swingLowVal = DBL_MAX;
            datetime swingLowT = rates[b].time;
            int originIdx = lastBreakIdx;
            for(int k = lastBreakIdx; k < b; k++)
            {
               if(rates[k].low < swingLowVal) { swingLowVal = rates[k].low; swingLowT = rates[k].time; originIdx = k; }
            }
            if(swingLowVal == DBL_MAX) { swingLowVal = st.extLow; swingLowT = st.extLowTime; }

            if(drawOnChart && drawEvtCount < 40)
            {
               ArrayResize(drawEvents, drawEvtCount + 1);
               drawEvents[drawEvtCount].t1 = st.protectedHighTime;
               drawEvents[drawEvtCount].t2 = rates[b].time;
               drawEvents[drawEvtCount].price = st.protectedHigh;
               drawEvents[drawEvtCount].label = "CHoCH";
               drawEvents[drawEvtCount].dir = 1;
               drawEvtCount++;
               swDrawCounter++;
               DrawSwingMarker("LH_" + IntegerToString(swDrawCounter), st.protectedHighTime, st.protectedHigh, "LH", true, clrGold);
            }

            st.bias = 1;
            st.protectedLow = swingLowVal;
            st.protectedLowTime = swingLowT;
            st.extHigh = rates[b].high;
            st.extHighTime = rates[b].time;

            st.setupArmed = true;
            st.setupDir = 1;
            st.setupType = "CHoCH";
            st.setupTime = rates[b].time;
            st.setupBarOffset = (copied - 1) - b;
            st.rangeLow = st.protectedLow;
            st.rangeHigh = rates[b].high;

            double eq = st.rangeLow + (st.rangeHigh - st.rangeLow) * (InpEquilibriumPct / 100.0);
            FindImpulsePOI(rates, copied, originIdx, b, 1, eq, st);

            trackPullbackLow = rates[b].low;
            trackPullbackLowT = rates[b].time;
            trackPullbackLowIdx = b;
            trackPullbackHigh = rates[b].high;
            trackPullbackHighT = rates[b].time;
            trackPullbackHighIdx = b;
            lastBreakIdx = b;
            continue;
         }
         else if(breakLowPrice < st.extLow)
         {
            // BEARISH BoS
            double swingHighVal = -DBL_MAX;
            datetime swingHighT = rates[b].time;
            int swingHighIdx = lastBreakIdx;
            for(int k = lastBreakIdx; k < b; k++)
            {
               if(rates[k].high > swingHighVal) { swingHighVal = rates[k].high; swingHighT = rates[k].time; swingHighIdx = k; }
            }
            if(swingHighVal == -DBL_MAX) { swingHighVal = st.protectedHigh; swingHighT = st.protectedHighTime; }

            if(drawOnChart && drawEvtCount < 40)
            {
               ArrayResize(drawEvents, drawEvtCount + 1);
               drawEvents[drawEvtCount].t1 = st.extLowTime;
               drawEvents[drawEvtCount].t2 = rates[b].time;
               drawEvents[drawEvtCount].price = st.extLow;
               drawEvents[drawEvtCount].label = "BoS";
               drawEvents[drawEvtCount].dir = -1;
               drawEvtCount++;
               swDrawCounter++;
               DrawSwingMarker("LL_" + IntegerToString(swDrawCounter), st.extLowTime, st.extLow, "LL", false, clrTomato);
            }

            st.bias = -1;
            st.protectedHigh = swingHighVal;
            st.protectedHighTime = swingHighT;
            st.extLow = rates[b].low;
            st.extLowTime = rates[b].time;

            st.setupArmed = true;
            st.setupDir = -1;
            st.setupType = "BoS";
            st.setupTime = rates[b].time;
            st.setupBarOffset = (copied - 1) - b;
            st.rangeHigh = st.protectedHigh;
            st.rangeLow = rates[b].low;

            double eq = st.rangeLow + (st.rangeHigh - st.rangeLow) * (InpEquilibriumPct / 100.0);
            FindImpulsePOI(rates, copied, swingHighIdx, b, -1, eq, st);

            trackPullbackHigh = rates[b].high;
            trackPullbackHighT = rates[b].time;
            trackPullbackHighIdx = b;
            trackPullbackLow = rates[b].low;
            trackPullbackLowT = rates[b].time;
            trackPullbackLowIdx = b;
            lastBreakIdx = b;
            continue;
         }
         else if(InpRequireBodyClose)
         {
            if(rates[b].low < st.extLow && rates[b].close >= st.extLow)
            {
               st.lastSweepText = "Bear Low Sweep (No Close)";
               st.lastSweepTime = rates[b].time;
               if(drawOnChart && b >= copied - 25)
               {
                  swDrawCounter++;
                  DrawSwingMarker("SWP_" + IntegerToString(swDrawCounter), rates[b].time, rates[b].low, "SWEEP", false, clrGray);
               }
            }
            if(rates[b].high > st.protectedHigh && rates[b].close <= st.protectedHigh)
            {
               st.lastSweepText = "Protected LH Sweep (Fakeout Protected)";
               st.lastSweepTime = rates[b].time;
               if(drawOnChart && b >= copied - 25)
               {
                  swDrawCounter++;
                  DrawSwingMarker("SWP_" + IntegerToString(swDrawCounter), rates[b].time, rates[b].high, "SWEEP", true, clrOrange);
               }
            }
         }
      }
   }

   // Draw recent BoS / CHoCH lines
   if(drawOnChart)
   {
      int startDraw = MathMax(0, drawEvtCount - 10);
      for(int d = startDraw; d < drawEvtCount; d++)
      {
         color clr = (drawEvents[d].label == "CHoCH")
            ? (drawEvents[d].dir > 0 ? clrGold : clrOrangeRed)
            : (drawEvents[d].dir > 0 ? clrLimeGreen : clrCrimson);
         ENUM_LINE_STYLE stStyle = (drawEvents[d].label == "CHoCH") ? STYLE_SOLID : STYLE_DASH;
         DrawBreakLine("EV_" + IntegerToString(d), drawEvents[d].t1, drawEvents[d].t2, drawEvents[d].price, drawEvents[d].label, clr, stStyle);
      }

      // Current live Protected Level line
      datetime nowT = rates[copied - 1].time;
      if(st.bias > 0)
         DrawBreakLine("PROTLOW", st.protectedLowTime, nowT + PeriodSeconds(tf) * 4, st.protectedLow, "Protected HL (CHoCH Line)", clrDodgerBlue, STYLE_DOT);
      else if(st.bias < 0)
         DrawBreakLine("PROTHIGH", st.protectedHighTime, nowT + PeriodSeconds(tf) * 4, st.protectedHigh, "Protected LH (CHoCH Line)", clrMagenta, STYLE_DOT);

      DrawActiveRangeVisuals(st, nowT);
   }

   // Persist zone-tag across ticks for the active setup break
   if(st.setupArmed && st.setupTime > 0 && st.setupTime == g_taggedForBreak)
      st.zoneTagged = true;

   st.valid = (st.bias != 0);
   return st.valid;
}

//+------------------------------------------------------------------+
//| Check Institutional Zone Tag (Discount / Premium / FVG / OB)     |
//+------------------------------------------------------------------+
bool CheckLocationAndTag(SSMStructureState &st, double &outRetracePct)
{
   outRetracePct = 0.0;
   if(!st.valid || !st.setupArmed || st.rangeHigh <= st.rangeLow)
      return false;

   double span = st.rangeHigh - st.rangeLow;
   double eq   = st.rangeLow + span * (InpEquilibriumPct / 100.0);
   double bid  = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double ask  = SymbolInfoDouble(_Symbol, SYMBOL_ASK);

   // Check recent closed Structure bars since setupTime + current forming price for zone tag
   double low1  = iLow(_Symbol, InpStructureTF, 1);
   double high1 = iHigh(_Symbol, InpStructureTF, 1);

   if(st.setupDir > 0)
   {
      outRetracePct = ((st.rangeHigh - bid) / span) * 100.0;
      if(outRetracePct > InpMaxRetracePct) return false; // Too close to breaking Protected HL

      if(InpLocationFilter == LOC_NONE_ANYWHERE)
      {
         if(!st.zoneTagged || g_taggedForBreak != st.setupTime) g_setupTaggedAt = TimeCurrent();
         st.zoneTagged = true;
         g_taggedForBreak = st.setupTime;
         return true;
      }

      bool inDiscount = (bid <= eq || low1 <= eq);
      bool inPOI = (!st.hasPOI || InpLocationFilter == LOC_DISCOUNT_PREMIUM)
         ? inDiscount
         : (inDiscount && (bid <= st.poiHigh || low1 <= st.poiHigh));

      if(inPOI)
      {
         if(!st.zoneTagged || g_taggedForBreak != st.setupTime) g_setupTaggedAt = TimeCurrent();
         st.zoneTagged = true;
         g_taggedForBreak = st.setupTime;
      }
      // Make sure price hasn't blasted far beyond rangeHigh before LTF entry triggers
      return (st.zoneTagged && bid <= st.rangeHigh + span * 0.05);
   }
   else
   {
      outRetracePct = ((ask - st.rangeLow) / span) * 100.0;
      if(outRetracePct > InpMaxRetracePct) return false;

      if(InpLocationFilter == LOC_NONE_ANYWHERE)
      {
         if(!st.zoneTagged || g_taggedForBreak != st.setupTime) g_setupTaggedAt = TimeCurrent();
         st.zoneTagged = true;
         g_taggedForBreak = st.setupTime;
         return true;
      }

      bool inPremium = (ask >= eq || high1 >= eq);
      bool inPOI = (!st.hasPOI || InpLocationFilter == LOC_DISCOUNT_PREMIUM)
         ? inPremium
         : (inPremium && (ask >= st.poiLow || high1 >= st.poiLow));

      if(inPOI)
      {
         if(!st.zoneTagged || g_taggedForBreak != st.setupTime) g_setupTaggedAt = TimeCurrent();
         st.zoneTagged = true;
         g_taggedForBreak = st.setupTime;
      }
      return (st.zoneTagged && ask >= st.rangeLow - span * 0.05);
   }
}

//+------------------------------------------------------------------+
//| Entry Trigger 1: Lower Timeframe (LTF) Internal CHoCH            |
//+------------------------------------------------------------------+
bool CheckLTFCHoCHTrigger(const SSMStructureState &st, double &outLtfSwingSL)
{
   outLtfSwingSL = 0.0;
   MqlRates lr[];
   ArraySetAsSeries(lr, false); // chronological, last = closed bar 1
   int barsNeed = 60;
   int copied = CopyRates(_Symbol, InpEntryTF, 1, barsNeed, lr);
   if(copied < InpLTFSwingLeft + InpLTFSwingRight + 6)
      return false;

   int last = copied - 1;
   if(lr[last].time < st.setupTime)
      return false;
   if(g_taggedForBreak == st.setupTime && g_setupTaggedAt > 0 && lr[last].time + PeriodSeconds(InpEntryTF) < g_setupTaggedAt)
      return false;

   // Only look for LTF confirmation AFTER setup time
   double lastLtfHigh = -DBL_MAX;
   double lastLtfLow  = DBL_MAX;
   double recentLow   = DBL_MAX;
   double recentHigh  = -DBL_MAX;

   for(int p = InpLTFSwingLeft; p <= last - InpLTFSwingRight - 1; p++)
   {
      if(lr[p].time < st.setupTime) continue;
      if(IsPivotHighChrono(lr, p, last, InpLTFSwingLeft, InpLTFSwingRight))
         lastLtfHigh = lr[p].high;
      if(IsPivotLowChrono(lr, p, last, InpLTFSwingLeft, InpLTFSwingRight))
         lastLtfLow = lr[p].low;
   }

   for(int k = MathMax(0, last - 8); k <= last; k++)
   {
      if(lr[k].low  < recentLow)  recentLow  = lr[k].low;
      if(lr[k].high > recentHigh) recentHigh = lr[k].high;
   }

   if(st.setupDir > 0)
   {
      if(lastLtfHigh > -DBL_MAX && lr[last].close > lastLtfHigh && lr[last - 1].close <= lastLtfHigh)
      {
         outLtfSwingSL = (lastLtfLow < DBL_MAX) ? MathMin(lastLtfLow, recentLow) : recentLow;
         return true;
      }
      // Fallback strong bullish engulfing inside Discount if minor LTF leg hasn't printed full left+right pivot
      if(lr[last].close > lr[last].open && lr[last - 1].close < lr[last - 1].open &&
         lr[last].close > lr[last - 1].high && lr[last].low <= lr[last - 1].low)
      {
         outLtfSwingSL = recentLow;
         return true;
      }
   }
   else
   {
      if(lastLtfLow < DBL_MAX && lr[last].close < lastLtfLow && lr[last - 1].close >= lastLtfLow)
      {
         outLtfSwingSL = (lastLtfHigh > -DBL_MAX) ? MathMax(lastLtfHigh, recentHigh) : recentHigh;
         return true;
      }
      if(lr[last].close < lr[last].open && lr[last - 1].close > lr[last - 1].open &&
         lr[last].close < lr[last - 1].low && lr[last].high >= lr[last - 1].high)
      {
         outLtfSwingSL = recentHigh;
         return true;
      }
   }
   return false;
}

//+------------------------------------------------------------------+
//| Entry Trigger 2: Structure TF Confirmation Rejection Candle      |
//+------------------------------------------------------------------+
bool CheckStructureCandleConfirm(const SSMStructureState &st, double &outSwingSL)
{
   outSwingSL = 0.0;
   MqlRates r[];
   ArraySetAsSeries(r, true); // 0=closed bar 1, 1=closed bar 2, 2=closed bar 3
   if(CopyRates(_Symbol, InpStructureTF, 1, 3, r) < 3)
      return false;
   if(r[0].time <= st.setupTime)
      return false;

   double rng = MathMax(_Point, r[0].high - r[0].low);
   if(st.setupDir > 0)
   {
      double lowerWick = MathMin(r[0].open, r[0].close) - r[0].low;
      bool bullClose = (r[0].close > r[0].open && (r[0].close > r[1].high || lowerWick >= rng * 0.40));
      if(bullClose)
      {
         outSwingSL = MathMin(r[0].low, r[1].low);
         return true;
      }
   }
   else
   {
      double upperWick = r[0].high - MathMax(r[0].open, r[0].close);
      bool bearClose = (r[0].close < r[0].open && (r[0].close < r[1].low || upperWick >= rng * 0.40));
      if(bearClose)
      {
         outSwingSL = MathMax(r[0].high, r[1].high);
         return true;
      }
   }
   return false;
}

//+------------------------------------------------------------------+
//| Count EA Open Positions for This Symbol                          |
//+------------------------------------------------------------------+
int CountOpenPositions(int dirFilter = 0)
{
   int cnt = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(!g_pos.SelectByIndex(i)) continue;
      if(g_pos.Symbol() != _Symbol || g_pos.Magic() != InpMagicNumber) continue;
      if(dirFilter > 0 && g_pos.PositionType() != POSITION_TYPE_BUY) continue;
      if(dirFilter < 0 && g_pos.PositionType() != POSITION_TYPE_SELL) continue;
      cnt++;
   }
   return cnt;
}

//+------------------------------------------------------------------+
//| Close Positions Opposing Confirmed CHoCH                         |
//+------------------------------------------------------------------+
void ClosePositionsByDirection(const int closeDir)
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(!g_pos.SelectByIndex(i)) continue;
      if(g_pos.Symbol() != _Symbol || g_pos.Magic() != InpMagicNumber) continue;
      if((closeDir > 0 && g_pos.PositionType() == POSITION_TYPE_BUY) ||
         (closeDir < 0 && g_pos.PositionType() == POSITION_TYPE_SELL))
      {
         g_trade.PositionClose(g_pos.Ticket());
      }
   }
}

//+------------------------------------------------------------------+
//| Calculate Risk-Based Normalized Lot Size                         |
//+------------------------------------------------------------------+
double CalculatePositionLots(const double slDistance)
{
   double minLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maxLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double stepLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   if(stepLot <= 0.0) stepLot = 0.01;

   double lots = InpFixedLots;
   if(InpLotMode == LOT_RISK_PERCENT && slDistance > 0.0)
   {
      double tickSize  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
      double tickValue = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
      if(tickSize > 0.0 && tickValue > 0.0)
      {
         double riskMoney = AccountInfoDouble(ACCOUNT_BALANCE) * (InpRiskPercent / 100.0);
         double lossPerLot = (slDistance / tickSize) * tickValue;
         if(lossPerLot > 0.0)
            lots = riskMoney / lossPerLot;
      }
   }

   lots = MathFloor(lots / stepLot) * stepLot;
   lots = MathMax(minLot, MathMin(maxLot, lots));
   return NormalizeDouble(lots, 2);
}

//+------------------------------------------------------------------+
//| Manage Open Positions (Break-Even + Optional Trailing Stop)      |
//+------------------------------------------------------------------+
void ManageOpenPositions()
{
   double atrBuf[1];
   double structAtr = _Point * 100.0;
   if(g_atrHandle != INVALID_HANDLE && CopyBuffer(g_atrHandle, 0, 1, 1, atrBuf) == 1)
      structAtr = atrBuf[0];

   int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double stopLvl = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point;
   double pip = PipSize();

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(!g_pos.SelectByIndex(i)) continue;
      if(g_pos.Symbol() != _Symbol || g_pos.Magic() != InpMagicNumber) continue;

      ulong  ticket = g_pos.Ticket();
      double openP  = g_pos.PriceOpen();
      double curSL  = g_pos.StopLoss();
      double curTP  = g_pos.TakeProfit();
      double bid    = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      double ask    = SymbolInfoDouble(_Symbol, SYMBOL_ASK);

      if(g_pos.PositionType() == POSITION_TYPE_BUY)
      {
         double initRisk = (curSL > 0.0 && openP > curSL) ? (openP - curSL) : (curTP > openP ? (curTP - openP) / InpFixedRR : structAtr);
         double newSL = curSL;

         if(InpUseBreakEven && initRisk > 0.0)
         {
            double beLevel = NormalizeDouble(openP + InpBELockPips * pip, digits);
            if((bid - openP) >= initRisk * InpBETriggerRR && (curSL < beLevel || curSL == 0.0))
               newSL = MathMax(newSL, beLevel);
         }
         if(InpUseTrailingStop && initRisk > 0.0 && (bid - openP) >= initRisk * InpTrailStartRR)
         {
            double trailSL = NormalizeDouble(bid - structAtr * InpTrailATRMult, digits);
            if(trailSL > newSL)
               newSL = trailSL;
         }
         if(newSL > curSL && newSL < bid - stopLvl && (curTP == 0.0 || newSL < curTP))
            g_trade.PositionModify(ticket, NormalizeDouble(newSL, digits), curTP);
      }
      else
      {
         double initRisk = (curSL > 0.0 && curSL > openP) ? (curSL - openP) : (curTP > 0.0 && openP > curTP ? (openP - curTP) / InpFixedRR : structAtr);
         double newSL = curSL;

         if(InpUseBreakEven && initRisk > 0.0)
         {
            double beLevel = NormalizeDouble(openP - InpBELockPips * pip, digits);
            if((openP - ask) >= initRisk * InpBETriggerRR && (curSL > beLevel || curSL == 0.0))
               newSL = (curSL == 0.0) ? beLevel : MathMin(newSL, beLevel);
         }
         if(InpUseTrailingStop && initRisk > 0.0 && (openP - ask) >= initRisk * InpTrailStartRR)
         {
            double trailSL = NormalizeDouble(ask + structAtr * InpTrailATRMult, digits);
            if(newSL == 0.0 || trailSL < newSL)
               newSL = trailSL;
         }
         if((curSL == 0.0 || newSL < curSL) && newSL > ask + stopLvl && (curTP == 0.0 || newSL > curTP))
            g_trade.PositionModify(ticket, NormalizeDouble(newSL, digits), curTP);
      }
   }
}

//+------------------------------------------------------------------+
//| Execute Trade Based on Confirmed SMC Setup                       |
//+------------------------------------------------------------------+
void TryExecuteSetup(const SSMStructureState &st, const double triggerSwingSL)
{
   if(CountOpenPositions() >= InpMaxOpenTrades) return;
   if(st.setupTime <= g_lastTradedBreak) return;

   int spread = (int)SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
   if(InpMaxSpreadPoints > 0 && spread > InpMaxSpreadPoints) return;

   if(InpUseSessionFilter)
   {
      MqlDateTime dt;
      TimeCurrent(dt);
      bool inSession = (InpSessionStartHour <= InpSessionEndHour)
         ? (dt.hour >= InpSessionStartHour && dt.hour < InpSessionEndHour)
         : (dt.hour >= InpSessionStartHour || dt.hour < InpSessionEndHour);
      if(!inSession) return;
   }

   double atrBuf[1];
   double atr = _Point * 150.0;
   if(g_atrHandle != INVALID_HANDLE && CopyBuffer(g_atrHandle, 0, 1, 1, atrBuf) == 1)
      atr = atrBuf[0];

   int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double stopLvl = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point;
   double buffer  = atr * InpSLBufferATR;
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);

   double entryPrice, sl, tp;
   if(st.setupDir > 0)
   {
      entryPrice = ask;
      double baseLow = (triggerSwingSL > 0.0) ? MathMin(st.protectedLow, triggerSwingSL) : st.protectedLow;
      sl = NormalizeDouble(baseLow - buffer, digits);
      double risk = entryPrice - sl;
      if(risk <= stopLvl + _Point * 10 || risk > atr * 6.0) return;

      double liqTarget = st.rangeHigh;
      double rrLiq = (liqTarget - entryPrice) / risk;
      if(InpTPMode == TP_EXT_LIQUIDITY_RR && rrLiq >= InpMinRR)
         tp = NormalizeDouble(liqTarget, digits);
      else
         tp = NormalizeDouble(entryPrice + risk * InpFixedRR, digits);

      if(tp - entryPrice <= stopLvl) return;
      double lots = CalculatePositionLots(risk);
      string comment = StringFormat("JB_SMC_%s_BUY", st.setupType);
      if(g_trade.Buy(lots, _Symbol, entryPrice, sl, tp, comment))
         g_lastTradedBreak = st.setupTime;
   }
   else
   {
      entryPrice = bid;
      double baseHigh = (triggerSwingSL > 0.0) ? MathMax(st.protectedHigh, triggerSwingSL) : st.protectedHigh;
      sl = NormalizeDouble(baseHigh + buffer, digits);
      double risk = sl - entryPrice;
      if(risk <= stopLvl + _Point * 10 || risk > atr * 6.0) return;

      double liqTarget = st.rangeLow;
      double rrLiq = (entryPrice - liqTarget) / risk;
      if(InpTPMode == TP_EXT_LIQUIDITY_RR && rrLiq >= InpMinRR)
         tp = NormalizeDouble(liqTarget, digits);
      else
         tp = NormalizeDouble(entryPrice - risk * InpFixedRR, digits);

      if(entryPrice - tp <= stopLvl) return;
      double lots = CalculatePositionLots(risk);
      string comment = StringFormat("JB_SMC_%s_SELL", st.setupType);
      if(g_trade.Sell(lots, _Symbol, entryPrice, sl, tp, comment))
         g_lastTradedBreak = st.setupTime;
   }
}

//+------------------------------------------------------------------+
//| Expert initialization function                                   |
//+------------------------------------------------------------------+
int OnInit()
{
   g_symbol.Name(_Symbol);
   g_trade.SetExpertMagicNumber(InpMagicNumber);
   g_trade.SetDeviationInPoints(InpSlippagePoints);
   g_trade.SetTypeFillingBySymbol(_Symbol);

   g_atrHandle = iATR(_Symbol, InpStructureTF, InpATRPeriod);
   if(g_atrHandle == INVALID_HANDLE)
   {
      Print("Failed to create Structure ATR handle");
      return INIT_FAILED;
   }

   if(InpUseHTFFilter)
   {
      g_htfAtrHandle = iATR(_Symbol, InpHTFTrendTF, InpATRPeriod);
      if(g_htfAtrHandle == INVALID_HANDLE)
      {
         Print("Failed to create HTF ATR handle");
         return INIT_FAILED;
      }
   }

   g_lastResetDay = CurrentDayKey();
   g_dayStartBalance = AccountInfoDouble(ACCOUNT_BALANCE);
   g_lastStructBarTime = 0;
   g_lastEntryBarTime  = 0;

   EvaluateMarketStructure(InpStructureTF, g_atrHandle, InpShowVisuals, g_state);
   UpdateHUD(g_state, 0, "Initialized - Waiting for Next Close");
   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
//| Expert deinitialization function                                 |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   if(g_atrHandle != INVALID_HANDLE) IndicatorRelease(g_atrHandle);
   if(g_htfAtrHandle != INVALID_HANDLE) IndicatorRelease(g_htfAtrHandle);
   ClearChartVisuals();
   Comment("");
}

//+------------------------------------------------------------------+
//| Expert tick function                                             |
//+------------------------------------------------------------------+
void OnTick()
{
   // Daily reset for Daily Drawdown Guard
   int today = CurrentDayKey();
   if(today != g_lastResetDay)
   {
      g_lastResetDay = today;
      g_dayStartBalance = AccountInfoDouble(ACCOUNT_BALANCE);
   }

   if(InpMaxDailyLossPct > 0.0 && g_dayStartBalance > 0.0)
   {
      double eq = AccountInfoDouble(ACCOUNT_EQUITY);
      if(((g_dayStartBalance - eq) / g_dayStartBalance) * 100.0 >= InpMaxDailyLossPct)
      {
         ManageOpenPositions();
         UpdateHUD(g_state, 0, "PAUSED: Daily Max Loss Limit Reached");
         return;
      }
   }

   // Manage Break-Even & Trailing Stop on every tick
   ManageOpenPositions();

   bool newStructBar = IsNewBar(InpStructureTF, g_lastStructBarTime);
   bool newEntryBar  = (InpEntryModel == ENTRY_LTF_CHOCH)
      ? IsNewBar(InpEntryTF, g_lastEntryBarTime)
      : newStructBar;

   // Re-evaluate External Market Structure whenever primary lane candle closes
   if(newStructBar || !g_state.valid)
   {
      EvaluateMarketStructure(InpStructureTF, g_atrHandle, InpShowVisuals, g_state);

      // Opposite CHoCH protection
      if(InpCloseOnOppCHoCH && g_state.valid && g_state.setupArmed && g_state.setupType == "CHoCH" && g_state.setupBarOffset == 0)
      {
         if(g_state.setupDir > 0) ClosePositionsByDirection(-1);
         else if(g_state.setupDir < 0) ClosePositionsByDirection(1);
      }
   }

   // Optional Higher Timeframe alignment check
   int htfBias = 0;
   if(InpUseHTFFilter)
   {
      SSMStructureState htfState;
      if(EvaluateMarketStructure(InpHTFTrendTF, g_htfAtrHandle, false, htfState))
         htfBias = htfState.bias;
   }

   if(!g_state.valid || !g_state.setupArmed)
   {
      UpdateHUD(g_state, htfBias, "Waiting for Clean BoS / CHoCH Close");
      return;
   }

   // Check Setup Type Filter (Both / BoS Only / CHoCH Only)
   if(InpSetupFilter == SETUP_BOS_ONLY && g_state.setupType != "BoS")
   {
      UpdateHUD(g_state, htfBias, "Skipped CHoCH (SetupFilter = BoS Only)");
      return;
   }
   if(InpSetupFilter == SETUP_CHOCH_ONLY && g_state.setupType != "CHoCH")
   {
      UpdateHUD(g_state, htfBias, "Skipped BoS (SetupFilter = CHoCH Only)");
      return;
   }

   // HTF Trend Alignment check
   if(InpUseHTFFilter && htfBias != 0 && htfBias != g_state.setupDir)
   {
      UpdateHUD(g_state, htfBias, "Waiting (Structure Conflicts with HTF Bias)");
      return;
   }

   // Setup Expiration & Already-Traded guard
   if(g_state.setupTime <= g_lastTradedBreak)
   {
      UpdateHUD(g_state, htfBias, "Setup Already Traded - Waiting Next Break");
      return;
   }
   if(g_state.setupBarOffset > InpSetupMaxBars)
   {
      UpdateHUD(g_state, htfBias, "Setup Expired - Waiting Fresh Break");
      return;
   }

   // Evaluate Immediate Momentum Entry if configured
   if(InpEntryModel == ENTRY_IMMEDIATE_BREAK)
   {
      if(newStructBar && g_state.setupBarOffset == 0)
         TryExecuteSetup(g_state, 0.0);
      UpdateHUD(g_state, htfBias, "Immediate Break Mode Active");
      return;
   }

   // Institutional Discount/Premium Location Check
   double retPct = 0.0;
   bool locationOK = CheckLocationAndTag(g_state, retPct);
   if(!locationOK)
   {
      string locMsg = StringFormat("Waiting Pullback into %s (Retrace: %.1f%%)",
         (g_state.setupDir > 0) ? "Discount" : "Premium", retPct);
      UpdateHUD(g_state, htfBias, locMsg);
      return;
   }

   // Trigger Entry Confirmation on Closed Entry/Structure Bar
   if(!newEntryBar)
   {
      UpdateHUD(g_state, htfBias, "In Zone! Waiting Closed Bar Confirmation...");
      return;
   }

   double trigSL = 0.0;
   bool confirmed = false;
   if(InpEntryModel == ENTRY_LTF_CHOCH)
      confirmed = CheckLTFCHoCHTrigger(g_state, trigSL);
   else
      confirmed = CheckStructureCandleConfirm(g_state, trigSL);

   if(confirmed)
   {
      TryExecuteSetup(g_state, trigSL);
      UpdateHUD(g_state, htfBias, "Confirmed Entry Signal Executed!");
   }
   else
   {
      UpdateHUD(g_state, htfBias, "In Zone! Scanning LTF for CHoCH Trigger...");
   }
}
//+------------------------------------------------------------------+
