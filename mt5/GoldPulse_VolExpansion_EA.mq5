//+------------------------------------------------------------------+
//| GoldPulse_VolExpansion_EA.mq5                                    |
//| GoldPulse AI - Volatility Expansion bot for MetaTrader 5         |
//|                                                                  |
//| Rule: when the last CLOSED candle's true range is bigger than    |
//| ATR x multiplier and the candle closes strongly in one direction |
//| (body >= min body % of the range), enter in that direction.      |
//| Optional filters: EMA trend, trading hours, max spread.          |
//| Stop = ATR-based, target = R multiple, risk % sizing, one trade  |
//| at a time, daily trade + daily loss limits, time exit.           |
//|                                                                  |
//| SAFETY: trades on DEMO accounts only unless AllowRealAccount is  |
//| switched on by you. High-risk strategy - test in the Strategy    |
//| Tester and on demo first. Educational - not financial advice.    |
//+------------------------------------------------------------------+
#property copyright "GoldPulse AI"
#property version   "1.00"
#property description "Volatility Expansion bot: enters when a candle's range bursts above ATR x multiplier. Demo-only by default."
#include <Trade/Trade.mqh>

input group "Signal"
input ENUM_TIMEFRAMES InpTF        = PERIOD_H1; // Signal timeframe
input int    InpAtrPeriod          = 14;        // ATR period (average volatility)
input double InpAtrMult            = 1.8;       // Burst: candle range > ATR x this
input double InpMinBodyPct         = 60;        // Candle body must be >= this % of its range
input bool   InpUseTrendFilter     = true;      // Only trade with the EMA trend
input int    InpTrendEma           = 50;        // Trend EMA period
input group "Risk"
input double InpRiskPct            = 1.0;       // Risk per trade (% of balance)
input double InpSlAtr              = 1.2;       // Stop distance (x ATR)
input double InpTpR                = 2.0;       // Target (R multiple of the stop)
input int    InpMaxHoldBars        = 24;        // Close the trade after this many candles
input int    InpMaxTradesPerDay    = 2;         // Max new trades per day
input double InpDailyLossPct       = 3.0;       // Stop trading for the day after this % loss
input double InpMaxSpreadPts       = 60;        // Skip if spread is wider (points)
input bool   InpAllowBiggerMinLot  = false;     // Allow 0.01 lot even if it risks more than Risk %
input group "Hours (server time)"
input bool   InpUseHours           = true;      // Trade only between these hours
input int    InpStartHour          = 8;         // Start hour (server time)
input int    InpEndHour            = 20;        // End hour (server time)
input group "Safety"
input bool   InpAllowRealAccount   = false;     // Allow trading on a REAL account (off = demo only)
input long   InpMagic              = 26112801;  // Magic number (identifies this bot's trades)

CTrade   trade;
int      hAtr = INVALID_HANDLE, hEma = INVALID_HANDLE;
datetime lastBarTime = 0;
string   gStatus = "starting";

//+------------------------------------------------------------------+
int OnInit()
  {
   hAtr = iATR(_Symbol, InpTF, InpAtrPeriod);
   hEma = iMA(_Symbol, InpTF, InpTrendEma, 0, MODE_EMA, PRICE_CLOSE);
   if(hAtr == INVALID_HANDLE || hEma == INVALID_HANDLE) return(INIT_FAILED);
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(30);
   if(!IsTesting() && AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_REAL && !InpAllowRealAccount)
      gStatus = "REAL account detected - bot will NOT trade (demo only). Turn on AllowRealAccount only if you accept the risk.";
   ShowStatus();
   return(INIT_SUCCEEDED);
  }

void OnDeinit(const int reason) { Comment(""); }

bool IsTesting() { return (bool)MQLInfoInteger(MQL_TESTER) || (bool)MQLInfoInteger(MQL_OPTIMIZATION); }

//+------------------------------------------------------------------+
void ShowStatus()
  {
   if(IsTesting()) return;
   Comment(StringFormat("GoldPulse Volatility Expansion bot  (%s, %s)\nAccount: %s   Risk %.1f%%  SL %.1fxATR  TP %.1fR\nToday: %d trades, P/L %.2f\nStatus: %s\nHigh risk - demo first. Educational - not financial advice.",
                        _Symbol, EnumToString(InpTF),
                        AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_DEMO ? "DEMO" : "REAL",
                        InpRiskPct, InpSlAtr, InpTpR, TradesToday(), ProfitToday(), gStatus));
  }

//+------------------------------------------------------------------+
bool MyPosition(ulong &ticket)
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t > 0 && PositionGetString(POSITION_SYMBOL) == _Symbol && PositionGetInteger(POSITION_MAGIC) == InpMagic)
        { ticket = t; return(true); }
     }
   return(false);
  }

datetime DayStart() { MqlDateTime d; TimeToStruct(TimeCurrent(), d); d.hour = 0; d.min = 0; d.sec = 0; return StructToTime(d); }

int TradesToday()
  {
   int n = 0;
   if(!HistorySelect(DayStart(), TimeCurrent() + 60)) return 0;
   for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
     {
      ulong d = HistoryDealGetTicket(i);
      if(HistoryDealGetInteger(d, DEAL_MAGIC) == InpMagic && HistoryDealGetString(d, DEAL_SYMBOL) == _Symbol &&
         HistoryDealGetInteger(d, DEAL_ENTRY) == DEAL_ENTRY_IN) n++;
     }
   return n;
  }

double ProfitToday()
  {
   double p = 0;
   if(!HistorySelect(DayStart(), TimeCurrent() + 60)) return 0;
   for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
     {
      ulong d = HistoryDealGetTicket(i);
      if(HistoryDealGetInteger(d, DEAL_MAGIC) == InpMagic && HistoryDealGetString(d, DEAL_SYMBOL) == _Symbol)
         p += HistoryDealGetDouble(d, DEAL_PROFIT) + HistoryDealGetDouble(d, DEAL_SWAP) + HistoryDealGetDouble(d, DEAL_COMMISSION);
     }
   return p;
  }

//+------------------------------------------------------------------+
//| Lot size so that the stop loses about Risk % of the balance.     |
//+------------------------------------------------------------------+
double LotsForRisk(double stopDist)
  {
   double tickVal  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   double tickSize = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   double minLot   = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maxLot   = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double step     = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   if(tickVal <= 0 || tickSize <= 0 || stopDist <= 0) return 0;
   double lossPerLot = stopDist / tickSize * tickVal;
   double riskMoney  = AccountInfoDouble(ACCOUNT_BALANCE) * InpRiskPct / 100.0;
   double lots = MathFloor(riskMoney / lossPerLot / step) * step;
   if(lots < minLot)
     {
      if(!InpAllowBiggerMinLot)
        {
         gStatus = StringFormat("Skipped: 0.01 lot would risk %.2f (%.1f%% of balance) - above Risk %%.", minLot * lossPerLot,
                               100.0 * minLot * lossPerLot / AccountInfoDouble(ACCOUNT_BALANCE));
         return 0;
        }
      lots = minLot;
     }
   return MathMin(lots, maxLot);
  }

//+------------------------------------------------------------------+
void OnTick()
  {
   // ---------- manage an open trade: time exit
   ulong ticket;
   bool hasPos = MyPosition(ticket);
   if(hasPos)
     {
      datetime opened = (datetime)PositionGetInteger(POSITION_TIME);
      int barsHeld = iBarShift(_Symbol, InpTF, opened, false);
      if(barsHeld >= InpMaxHoldBars)
        {
         if(trade.PositionClose(ticket)) gStatus = "Closed by time exit.";
        }
     }

   // ---------- act once per new candle
   datetime bar0 = iTime(_Symbol, InpTF, 0);
   if(bar0 == lastBarTime) { return; }
   lastBarTime = bar0;

   if(!IsTesting() && AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_REAL && !InpAllowRealAccount)
     { gStatus = "REAL account - not trading (demo only)."; ShowStatus(); return; }
   if(MyPosition(ticket)) { gStatus = "Trade open - managing."; ShowStatus(); return; }

   double atr[], ema[];
   if(CopyBuffer(hAtr, 0, 2, 1, atr) != 1 || CopyBuffer(hEma, 0, 1, 1, ema) != 1) { gStatus = "Waiting for data."; ShowStatus(); return; }
   double o = iOpen(_Symbol, InpTF, 1), h = iHigh(_Symbol, InpTF, 1), l = iLow(_Symbol, InpTF, 1), c = iClose(_Symbol, InpTF, 1);
   double prevC = iClose(_Symbol, InpTF, 2);
   double tr = MathMax(h, prevC) - MathMin(l, prevC);       // true range of the last closed candle
   double body = MathAbs(c - o);
   double avgAtr = atr[0];                                  // ATR up to the candle BEFORE (the "normal" volatility)

   // ---------- checks, each with a reason
   if(InpUseHours)
     {
      MqlDateTime t; TimeToStruct(TimeCurrent(), t);
      if(t.hour < InpStartHour || t.hour >= InpEndHour) { gStatus = StringFormat("Outside trading hours (%02d-%02d server).", InpStartHour, InpEndHour); ShowStatus(); return; }
     }
   if(TradesToday() >= InpMaxTradesPerDay) { gStatus = "Daily trade limit reached."; ShowStatus(); return; }
   if(ProfitToday() <= -AccountInfoDouble(ACCOUNT_BALANCE) * InpDailyLossPct / 100.0) { gStatus = "Daily loss limit hit - no more trades today."; ShowStatus(); return; }
   if(avgAtr <= 0 || tr < InpAtrMult * avgAtr)
     { gStatus = StringFormat("No burst: range %.2f < %.1f x ATR %.2f.", tr, InpAtrMult, avgAtr); ShowStatus(); return; }
   if(tr <= 0 || 100.0 * body / tr < InpMinBodyPct)
     { gStatus = StringFormat("Burst but weak close: body %.0f%% of range (< %.0f%%).", 100.0 * body / tr, InpMinBodyPct); ShowStatus(); return; }
   int dir = c > o ? 1 : -1;
   if(InpUseTrendFilter && ((dir == 1 && c <= ema[0]) || (dir == -1 && c >= ema[0])))
     { gStatus = StringFormat("Burst against the EMA %d trend - skipped.", InpTrendEma); ShowStatus(); return; }
   double spreadPts = (SymbolInfoDouble(_Symbol, SYMBOL_ASK) - SymbolInfoDouble(_Symbol, SYMBOL_BID)) / _Point;
   if(spreadPts > InpMaxSpreadPts) { gStatus = StringFormat("Spread %.0f pts too wide.", spreadPts); ShowStatus(); return; }

   // ---------- order
   double stopDist = InpSlAtr * avgAtr;
   double lots = LotsForRisk(stopDist);
   if(lots <= 0) { ShowStatus(); return; }
   int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   bool ok;
   if(dir == 1)
     {
      double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      ok = trade.Buy(lots, _Symbol, ask, NormalizeDouble(ask - stopDist, digits), NormalizeDouble(ask + InpTpR * stopDist, digits), "GoldPulse VolExp");
     }
   else
     {
      double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      ok = trade.Sell(lots, _Symbol, bid, NormalizeDouble(bid + stopDist, digits), NormalizeDouble(bid - InpTpR * stopDist, digits), "GoldPulse VolExp");
     }
   gStatus = ok ? StringFormat("%s %.2f lot opened (burst %.1f x ATR).", dir == 1 ? "BUY" : "SELL", lots, tr / avgAtr)
               : StringFormat("Order failed: %d %s", (int)trade.ResultRetcode(), trade.ResultRetcodeDescription());
   ShowStatus();
  }
//+------------------------------------------------------------------+
