//+------------------------------------------------------------------+
//| GoldPulse_M5_Session_EA.mq5                                      |
//| GoldPulse AI - M5 session trend-pullback bot for MetaTrader 5    |
//|                                                                  |
//| Built for 5-minute charts (not a copy of the H1 strategy):       |
//|  - trades only in the busy London / New York hours               |
//|  - trend must agree on H1 (price vs rising/falling EMA 50) and   |
//|    M15 (price vs EMA 20)                                         |
//|  - M5 price must have pulled back to its EMA 20 in the last few  |
//|    candles, then a candle closes back in the trend direction     |
//|    above/below the previous candle                               |
//|  - skips quiet markets: M5 ATR must be at least x its average    |
//|  - stop beyond the pullback low/high (1-3 ATR), target in R,     |
//|    time exit, max trades per day, daily loss limit, risk %       |
//|                                                                  |
//| SAFETY: demo accounts only unless AllowRealAccount is on.        |
//| Educational - not financial advice.                              |
//+------------------------------------------------------------------+
#property copyright "GoldPulse AI"
#property version   "1.00"
#property description "M5 session trend-pullback bot for XAUUSD. Demo-only by default."
#include <Trade/Trade.mqh>

input group "Session (server time)"
input int    InpStartHour      = 10;   // Start hour (IC Markets server ~ GMT+2: 10 = London open)
input int    InpEndHour        = 20;   // End hour (no new trades from this hour)
input group "Signal"
input int    InpPullbackBars   = 6;    // Pullback to M5 EMA 20 within this many candles
input double InpMinAtrRatio    = 1.0;  // M5 ATR must be >= this x its 100-candle average
input group "Risk"
input double InpRiskPct        = 1.0;  // Risk per trade (% of balance)
input double InpStopBufAtr     = 0.2;  // Stop buffer beyond the pullback extreme (x ATR)
input double InpMinStopAtr     = 1.0;  // Min stop distance (x ATR)
input double InpMaxStopAtr     = 3.0;  // Max stop distance (x ATR) - skip if wider
input double InpTargetR        = 2.0;  // Target (R)
input int    InpMaxHoldBars    = 36;   // Close after this many M5 candles (36 = 3 hours)
input int    InpMaxTradesDay   = 3;    // Max new trades per day
input double InpDailyLossPct   = 3.0;  // No new trades today after this % loss
input double InpMaxSpreadPts   = 40;   // Skip if spread is wider (points)
input group "Safety"
input bool   InpAllowRealAccount = false; // Allow trading on a REAL account (off = demo only)
input long   InpMagic          = 26112803; // Magic number

CTrade trade;
int hE20m5, hAtr, hE20m15, hE50h1;
datetime lastBar = 0;
string gStatus = "starting";

bool IsTesting() { return (bool)MQLInfoInteger(MQL_TESTER) || (bool)MQLInfoInteger(MQL_OPTIMIZATION); }

int OnInit()
  {
   hE20m5  = iMA(_Symbol, PERIOD_M5, 20, 0, MODE_EMA, PRICE_CLOSE);
   hAtr    = iATR(_Symbol, PERIOD_M5, 14);
   hE20m15 = iMA(_Symbol, PERIOD_M15, 20, 0, MODE_EMA, PRICE_CLOSE);
   hE50h1  = iMA(_Symbol, PERIOD_H1, 50, 0, MODE_EMA, PRICE_CLOSE);
   if(hE20m5 == INVALID_HANDLE || hAtr == INVALID_HANDLE || hE20m15 == INVALID_HANDLE || hE50h1 == INVALID_HANDLE)
      return(INIT_FAILED);
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(30);
   return(INIT_SUCCEEDED);
  }

void OnDeinit(const int reason) { Comment(""); }

datetime DayStart() { MqlDateTime d; TimeToStruct(TimeCurrent(), d); d.hour = 0; d.min = 0; d.sec = 0; return StructToTime(d); }

void TodayStats(int &trades, double &pl)
  {
   trades = 0; pl = 0;
   if(!HistorySelect(DayStart(), TimeCurrent() + 60)) return;
   for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
     {
      ulong d = HistoryDealGetTicket(i);
      if(HistoryDealGetInteger(d, DEAL_MAGIC) != InpMagic || HistoryDealGetString(d, DEAL_SYMBOL) != _Symbol) continue;
      if(HistoryDealGetInteger(d, DEAL_ENTRY) == DEAL_ENTRY_IN) trades++;
      pl += HistoryDealGetDouble(d, DEAL_PROFIT) + HistoryDealGetDouble(d, DEAL_SWAP) + HistoryDealGetDouble(d, DEAL_COMMISSION);
     }
  }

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

void Show()
  {
   if(IsTesting()) return;
   int n; double pl; TodayStats(n, pl);
   Comment(StringFormat("GoldPulse M5 session bot (%s)\nAccount: %s  Risk %.1f%%  Hours %02d-%02d server\nToday: %d trades, P/L %.2f\nStatus: %s\nEducational - not financial advice.",
                        _Symbol, AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_DEMO ? "DEMO" : "REAL",
                        InpRiskPct, InpStartHour, InpEndHour, n, pl, gStatus));
  }

double Lots(double stopDist)
  {
   double tv = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE), ts = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   double mn = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN), mx = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX), st = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   if(tv <= 0 || ts <= 0 || stopDist <= 0) return 0;
   double perLot = stopDist / ts * tv;
   double lots = MathFloor(AccountInfoDouble(ACCOUNT_BALANCE) * InpRiskPct / 100.0 / perLot / st) * st;
   if(lots < mn) { gStatus = StringFormat("Skipped: 0.01 lot risks %.2f - above Risk %%.", mn * perLot); return 0; }
   return MathMin(lots, mx);
  }

void OnTick()
  {
   ulong ticket;
   if(MyPosition(ticket))
     {
      int held = iBarShift(_Symbol, PERIOD_M5, (datetime)PositionGetInteger(POSITION_TIME), false);
      if(held >= InpMaxHoldBars && trade.PositionClose(ticket)) gStatus = "Closed by time exit.";
     }
   datetime b0 = iTime(_Symbol, PERIOD_M5, 0);
   if(b0 == lastBar) return;
   lastBar = b0;

   if(!IsTesting() && AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_REAL && !InpAllowRealAccount)
     { gStatus = "REAL account - not trading (demo only)."; Show(); return; }
   if(MyPosition(ticket)) { gStatus = "Trade open."; Show(); return; }

   MqlDateTime t; TimeToStruct(TimeCurrent(), t);
   if(t.hour < InpStartHour || t.hour >= InpEndHour) { gStatus = "Outside session hours."; Show(); return; }
   int nToday; double plToday; TodayStats(nToday, plToday);
   if(nToday >= InpMaxTradesDay) { gStatus = "Daily trade limit reached."; Show(); return; }
   if(plToday <= -AccountInfoDouble(ACCOUNT_BALANCE) * InpDailyLossPct / 100.0) { gStatus = "Daily loss limit hit."; Show(); return; }

   int need = MathMax(100, InpPullbackBars + 2);
   double e5[], atr[], e15[], e50[];
   ArraySetAsSeries(e5, true); ArraySetAsSeries(atr, true); ArraySetAsSeries(e15, true); ArraySetAsSeries(e50, true);
   if(CopyBuffer(hE20m5, 0, 1, InpPullbackBars + 2, e5) <= 0 || CopyBuffer(hAtr, 0, 1, need, atr) != need ||
      CopyBuffer(hE20m15, 0, 1, 1, e15) != 1 || CopyBuffer(hE50h1, 0, 1, 6, e50) != 6)
     { gStatus = "Waiting for data."; Show(); return; }

   double atrNow = atr[0], atrAvg = 0;
   for(int i = 0; i < need; i++) atrAvg += atr[i];
   atrAvg /= need;
   if(atrNow < InpMinAtrRatio * atrAvg) { gStatus = "Quiet market - ATR below average."; Show(); return; }

   double h1c = iClose(_Symbol, PERIOD_H1, 1), m15c = iClose(_Symbol, PERIOD_M15, 1);
   int dir = 0;
   if(h1c > e50[0] && e50[0] > e50[5] && m15c > e15[0]) dir = 1;
   else if(h1c < e50[0] && e50[0] < e50[5] && m15c < e15[0]) dir = -1;
   if(dir == 0) { gStatus = "H1 / M15 trend not aligned."; Show(); return; }

   double o1 = iOpen(_Symbol, PERIOD_M5, 1), c1 = iClose(_Symbol, PERIOD_M5, 1);
   double h2 = iHigh(_Symbol, PERIOD_M5, 2), l2 = iLow(_Symbol, PERIOD_M5, 2);
   bool touched = false; double ext = dir == 1 ? DBL_MAX : -DBL_MAX;
   for(int i = 1; i <= InpPullbackBars; i++)
     {
      double hi = iHigh(_Symbol, PERIOD_M5, i), lo = iLow(_Symbol, PERIOD_M5, i);
      if(dir == 1) { if(lo <= e5[i - 1]) touched = true; ext = MathMin(ext, lo); }
      else         { if(hi >= e5[i - 1]) touched = true; ext = MathMax(ext, hi); }
     }
   if(!touched) { gStatus = "No pullback to M5 EMA 20."; Show(); return; }
   bool trig = dir == 1 ? (c1 > o1 && c1 > e5[0] && c1 > h2) : (c1 < o1 && c1 < e5[0] && c1 < l2);
   if(!trig) { gStatus = "Pullback seen - waiting for a trigger candle."; Show(); return; }

   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK), bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if((ask - bid) / _Point > InpMaxSpreadPts) { gStatus = "Spread too wide."; Show(); return; }
   double price = dir == 1 ? ask : bid;
   double stop = dir == 1 ? ext - InpStopBufAtr * atrNow : ext + InpStopBufAtr * atrNow;
   double dist = MathAbs(price - stop);
   if(dist < InpMinStopAtr * atrNow) { dist = InpMinStopAtr * atrNow; stop = price - dir * dist; }
   if(dist > InpMaxStopAtr * atrNow) { gStatus = "Stop would be too wide - skipped."; Show(); return; }
   double lots = Lots(dist);
   if(lots <= 0) { Show(); return; }
   int dg = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double sl = NormalizeDouble(stop, dg), tp = NormalizeDouble(price + dir * InpTargetR * dist, dg);
   bool ok = dir == 1 ? trade.Buy(lots, _Symbol, price, sl, tp, "GoldPulse M5") : trade.Sell(lots, _Symbol, price, sl, tp, "GoldPulse M5");
   gStatus = ok ? StringFormat("%s %.2f lot  SL %.2f  TP %.2f", dir == 1 ? "BUY" : "SELL", lots, sl, tp)
                : StringFormat("Order failed: %d", (int)trade.ResultRetcode());
   Show();
  }
//+------------------------------------------------------------------+
