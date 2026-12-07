//+------------------------------------------------------------------+
//| GoldPulse_London_Breakout_EA.mq5                                 |
//| GoldPulse AI - Asian-range breakout at the London open (XAUUSD)  |
//|                                                                  |
//| Idea: gold often moves sideways in the quiet Asian session, then |
//| breaks out when London opens. The bot:                           |
//|   1. marks the Asian range (high/low) between RangeStart and     |
//|      RangeEnd (server time),                                     |
//|   2. after London opens, waits for a CLOSED candle beyond that   |
//|      range (+ a small ATR buffer) and trades in that direction,  |
//|   3. ATR stop, 2R target, 1% risk, one London trade per day,     |
//|   4. optional second chance at the New York open (off).          |
//| Skips days when the Asian range is too wide (move already        |
//| happened) or too narrow (no real range).                         |
//| Same safety as the Momentum bot: demo only, daily/monthly loss   |
//| stops, big-news filter, Friday rule, spread check.               |
//|                                                                  |
//| Server time = IST - 3:30.  Defaults:                             |
//|   Asian range 03:00-10:00 server (6:30 am - 1:30 pm IST)         |
//|   London trades 10:00-14:00 server (1:30 pm - 5:30 pm IST)       |
//|   NY trades 16:30-19:00 server (8:00 pm - 10:30 pm IST, off)     |
//|   Close any open trade at 22:00 server (1:30 am IST)             |
//| Attach to XAUUSD M15 (signal timeframe = chart timeframe).       |
//|                                                                  |
//| SAFETY: demo accounts only unless AllowRealAccount is on.        |
//| Educational - not financial advice.                              |
//+------------------------------------------------------------------+
#property copyright "GoldPulse AI"
#property version   "1.00"
#property description "Asian-range breakout at the London open. Demo-only by default."
#include <Trade/Trade.mqh>

input group "Asian range (server time)"
input int    InpRangeStartHour    = 3;         // Range starts (3 = 6:30 am IST)
input int    InpRangeEndHour      = 10;        // Range ends / London opens (10 = 1:30 pm IST)
input double InpMinRangeAtr       = 0.8;       // Skip if range is smaller than this x H1 ATR
input double InpMaxRangeAtr       = 4.0;       // Skip if range is bigger than this x H1 ATR
input group "Breakout entry"
input ENUM_TIMEFRAMES InpTFIn     = PERIOD_CURRENT; // Signal candles (current = chart, use M15)
input int    InpLondonEndHour     = 14;        // No new London trades from this hour (14 = 5:30 pm IST)
input double InpBufferAtr         = 0.10;      // Close must be this x H1 ATR beyond the range
input bool   InpUseNY             = false;     // Also trade a breakout at the New York open
input int    InpNYStartHour       = 16;        // NY window start hour (16:30 server = 8 pm IST)
input int    InpNYStartMin        = 30;        // NY window start minute
input int    InpNYEndHour         = 19;        // NY window end hour (19 = 10:30 pm IST)
input group "Risk"
input double InpRiskPct           = 1.0;       // Risk per trade (% of balance)
input double InpSlAtr             = 1.0;       // Stop (x H1 ATR)
input bool   InpSlAtRangeMid      = false;     // Use the range middle as stop if it is closer
input double InpTpR               = 2.0;       // Target (R)
input int    InpExitHour          = 22;        // Close an open trade at this hour (22 = 1:30 am IST)
input int    InpMaxTradesDay      = 2;         // Max new trades per day
input double InpDailyLossPct      = 2.0;       // No new trades today after this % loss
input double InpMonthlyLossPct    = 6.0;       // No new trades this month after this % loss (0 = off)
input group "Trade management"
input double InpBreakevenR        = 0.0;       // Move stop to entry at this profit (in R, 0 = off)
input double InpBeLockR           = 0.1;       // ...plus this much profit locked (in R)
input double InpTrailStartR       = 0.0;       // Start trailing at this profit (in R, 0 = off)
input double InpTrailAtr          = 1.0;       // Trailing distance (x H1 ATR)
input group "Friday / weekend (server time; IST = server + 3:30)"
input bool   InpFridayRule        = true;      // Use the Friday rule
input int    InpFriNoNewHour      = 20;        // Friday: no new trades from this hour
input int    InpFriProfitHour     = 21;        // Friday: close a trade in profit from this hour
input int    InpFriCloseHour      = 23;        // Friday: close any open trade at this hour
input group "News filter"
input bool   InpNewsFilter        = true;      // Skip big US news (NFP, FOMC, CPI live; NFP+FOMC in tester)
input int    InpNewsBeforeMin     = 60;        // Minutes before news: no new trades
input int    InpNewsAfterMin      = 60;        // Minutes after news: no new trades
input bool   InpCloseBeforeNews   = true;      // Close an open trade 15 min before big news
input double InpMaxSpreadPts      = 60;        // Skip if spread is wider (points)
input group "Safety"
input bool   InpAllowRealAccount  = false;     // Allow trading on a REAL account (off = demo only)
input long   InpMagic             = 26120701;  // Magic number (different from the Momentum bot)

CTrade trade;
ENUM_TIMEFRAMES InpTF = PERIOD_M15;
int hAtr;                                     // H1 ATR(14)
datetime lastBar = 0;
datetime rangeDay = 0;                        // day the range below belongs to
double rHigh = 0, rLow = 0;
bool rangeOk = false, londonDone = false, nyDone = false;
string gStatus = "starting";

bool IsTesting() { return (bool)MQLInfoInteger(MQL_TESTER) || (bool)MQLInfoInteger(MQL_OPTIMIZATION); }

int OnInit()
  {
   InpTF = InpTFIn == PERIOD_CURRENT ? (ENUM_TIMEFRAMES)_Period : InpTFIn;
   if(PeriodSeconds(InpTF) > 3600) { Print("Use M5, M15 or M30 for this bot."); return(INIT_PARAMETERS_INCORRECT); }
   hAtr = iATR(_Symbol, PERIOD_H1, 14);
   if(hAtr == INVALID_HANDLE) return(INIT_FAILED);
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(30);
   return(INIT_SUCCEEDED);
  }
void OnDeinit(const int reason) { Comment(""); }

datetime DayStart() { MqlDateTime d; TimeToStruct(TimeCurrent(), d); d.hour = 0; d.min = 0; d.sec = 0; return StructToTime(d); }
datetime MonthStart() { MqlDateTime d; TimeToStruct(TimeCurrent(), d); d.day = 1; d.hour = 0; d.min = 0; d.sec = 0; return StructToTime(d); }

void PeriodStats(datetime from, int &n, double &pl)
  {
   n = 0; pl = 0;
   if(!HistorySelect(from, TimeCurrent() + 60)) return;
   for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
     {
      ulong d = HistoryDealGetTicket(i);
      if(HistoryDealGetInteger(d, DEAL_MAGIC) != InpMagic || HistoryDealGetString(d, DEAL_SYMBOL) != _Symbol) continue;
      if(HistoryDealGetInteger(d, DEAL_ENTRY) == DEAL_ENTRY_IN) n++;
      pl += HistoryDealGetDouble(d, DEAL_PROFIT) + HistoryDealGetDouble(d, DEAL_SWAP) + HistoryDealGetDouble(d, DEAL_COMMISSION);
     }
  }

//---------------- news filter (same as the Momentum bot)
string FOMC_2026[] = {"2026.01.28", "2026.03.18", "2026.04.29", "2026.06.17", "2026.07.29", "2026.09.16", "2026.10.28", "2026.12.09"};

bool NearTime(datetime now, datetime ev, int beforeMin, int afterMin)
  { return now >= ev - beforeMin * 60 && now <= ev + afterMin * 60; }

bool ScheduledNews(datetime now, int beforeMin, int afterMin, string &what)
  {
   for(int k = 0; k <= 1; k++)
     {
      datetime day = now - (now % 86400) + k * 86400;
      MqlDateTime d; TimeToStruct(day, d);
      if(d.day_of_week == 5 && d.day <= 7 && NearTime(now, day + 15 * 3600 + 30 * 60, beforeMin, afterMin)) { what = "US jobs report (NFP)"; return true; }
      string ds = TimeToString(day, TIME_DATE);
      for(int i = 0; i < ArraySize(FOMC_2026); i++)
         if(ds == FOMC_2026[i] && NearTime(now, day + 21 * 3600, beforeMin, afterMin)) { what = "Fed rate decision (FOMC)"; return true; }
     }
   return false;
  }

bool CalendarNews(datetime now, int beforeMin, int afterMin, string &what)
  {
   MqlCalendarValue v[];
   if(CalendarValueHistory(v, now - afterMin * 60, now + beforeMin * 60, NULL, "USD") <= 0) return false;
   for(int i = 0; i < ArraySize(v); i++)
     {
      MqlCalendarEvent e;
      if(CalendarEventById(v[i].event_id, e) && e.importance == CALENDAR_IMPORTANCE_HIGH)
        { what = e.name; return true; }
     }
   return false;
  }

bool NewsNear(int beforeMin, int afterMin, string &what)
  {
   if(!InpNewsFilter) return false;
   datetime now = TimeCurrent();
   if(ScheduledNews(now, beforeMin, afterMin, what)) return true;
   if(!IsTesting() && CalendarNews(now, beforeMin, afterMin, what)) return true;
   return false;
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
   string rng = rangeDay > 0 ? StringFormat("%.2f - %.2f (%s)", rLow, rHigh, rangeOk ? "OK" : "skip") : "not set yet";
   Comment(StringFormat("GoldPulse London Breakout bot (%s %s)\nAccount: %s  Risk %.1f%%\nAsian range: %s\nLondon: %s   NY: %s\nStatus: %s\nEducational - not financial advice.",
                        _Symbol, EnumToString(InpTF), AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_DEMO ? "DEMO" : "REAL",
                        InpRiskPct, rng, londonDone ? "done" : "waiting", InpUseNY ? (nyDone ? "done" : "waiting") : "off", gStatus));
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

//---------------- Asian range for today (uses closed M5 candles)
void BuildRange(datetime today)
  {
   rangeDay = today; rangeOk = false; londonDone = false; nyDone = false;
   datetime from = today + InpRangeStartHour * 3600, to = today + InpRangeEndHour * 3600;
   MqlRates r[];
   int n = CopyRates(_Symbol, PERIOD_M5, from, to - 1, r);
   if(n < 12) { gStatus = "Not enough Asian-session candles - no trade today."; return; }
   rHigh = r[0].high; rLow = r[0].low;
   for(int i = 1; i < n; i++) { rHigh = MathMax(rHigh, r[i].high); rLow = MathMin(rLow, r[i].low); }
   double atr[1];
   if(CopyBuffer(hAtr, 0, 1, 1, atr) != 1 || atr[0] <= 0) { gStatus = "Waiting for ATR."; return; }
   double size = (rHigh - rLow) / atr[0];
   if(size < InpMinRangeAtr) { gStatus = StringFormat("Asian range %.1f ATR - too small, no trade today.", size); return; }
   if(size > InpMaxRangeAtr) { gStatus = StringFormat("Asian range %.1f ATR - too big (move already done), no trade today.", size); return; }
   rangeOk = true;
   gStatus = StringFormat("Range set: %.2f - %.2f (%.1f ATR). Waiting for a breakout.", rLow, rHigh, size);
  }

void ManageTrade(ulong ticket)
  {
   if(!PositionSelectByTicket(ticket)) return;
   int    dir  = PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY ? 1 : -1;
   double open = PositionGetDouble(POSITION_PRICE_OPEN), sl = PositionGetDouble(POSITION_SL), tp = PositionGetDouble(POSITION_TP);
   if(tp <= 0 || InpTpR <= 0) return;
   double R = MathAbs(tp - open) / InpTpR;
   if(R <= 0) return;
   double px = dir == 1 ? SymbolInfoDouble(_Symbol, SYMBOL_BID) : SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double profitR = (px - open) * dir / R;
   int dg = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double minDist = (SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) + 5) * _Point;
   double newSl = sl;
   if(InpBreakevenR > 0 && profitR >= InpBreakevenR)
     {
      double be = open + dir * InpBeLockR * R;
      if(sl == 0 || (be - sl) * dir > _Point) newSl = be;
     }
   if(InpTrailStartR > 0 && profitR >= InpTrailStartR)
     {
      double atr[1];
      if(CopyBuffer(hAtr, 0, 1, 1, atr) == 1)
        {
         double tr = px - dir * InpTrailAtr * atr[0];
         if((tr - newSl) * dir > _Point) newSl = tr;
        }
     }
   newSl = NormalizeDouble(newSl, dg);
   if(newSl != sl && (px - newSl) * dir > minDist && trade.PositionModify(ticket, newSl, tp))
      gStatus = StringFormat("Stop moved to %.2f (trade at +%.1fR)", newSl, profitR);
  }

void OnTick()
  {
   MqlDateTime t; TimeToStruct(TimeCurrent(), t);
   ulong ticket;

   //---- manage an open trade
   if(MyPosition(ticket) && PositionSelectByTicket(ticket))
     {
      double pp = PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
      if(InpFridayRule && t.day_of_week == 5)
        {
         if(t.hour >= InpFriCloseHour && trade.PositionClose(ticket)) { gStatus = StringFormat("Closed before the weekend (%.2f).", pp); Show(); return; }
         if(t.hour >= InpFriProfitHour && pp > 0 && trade.PositionClose(ticket)) { gStatus = StringFormat("Friday: locked profit %.2f.", pp); Show(); return; }
        }
      if(t.hour >= InpExitHour && trade.PositionClose(ticket)) { gStatus = StringFormat("Closed at end of day (%.2f).", pp); Show(); return; }
      string nw;
      if(InpCloseBeforeNews && NewsNear(15, 0, nw) && trade.PositionClose(ticket)) { gStatus = "Closed before news: " + nw; Show(); return; }
      ManageTrade(ticket);
     }

   //---- once per closed signal candle
   datetime b0 = iTime(_Symbol, InpTF, 0);
   if(b0 == lastBar) return;
   lastBar = b0;

   datetime today = DayStart();
   if(t.hour >= InpRangeEndHour && rangeDay != today) BuildRange(today);
   if(rangeDay != today) { gStatus = "Building the Asian range..."; Show(); return; }

   if(!IsTesting() && AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_REAL && !InpAllowRealAccount)
     { gStatus = "REAL account - not trading (demo only)."; Show(); return; }
   if(!rangeOk) { Show(); return; }
   if(MyPosition(ticket)) { gStatus = "Trade open."; Show(); return; }

   // which window are we in?
   int mins = t.hour * 60 + t.min;
   bool inLondon = !londonDone && mins >= InpRangeEndHour * 60 && mins < InpLondonEndHour * 60;
   bool inNY = InpUseNY && !nyDone && mins >= InpNYStartHour * 60 + InpNYStartMin && mins < InpNYEndHour * 60;
   if(!inLondon && !inNY) { gStatus = "Outside breakout windows."; Show(); return; }

   int n; double pl; PeriodStats(today, n, pl);
   if(n >= InpMaxTradesDay) { gStatus = "Daily trade limit reached."; Show(); return; }
   if(pl <= -AccountInfoDouble(ACCOUNT_BALANCE) * InpDailyLossPct / 100.0) { gStatus = "Daily loss limit hit - resting until tomorrow."; Show(); return; }
   int mn; double mpl; PeriodStats(MonthStart(), mn, mpl);
   if(InpMonthlyLossPct > 0 && mpl <= -AccountInfoDouble(ACCOUNT_BALANCE) * InpMonthlyLossPct / 100.0) { gStatus = "Monthly loss limit hit."; Show(); return; }
   string nw;
   if(NewsNear(InpNewsBeforeMin, InpNewsAfterMin, nw)) { gStatus = "Big news near (" + nw + ") - no new trades."; Show(); return; }
   if(InpFridayRule && t.day_of_week == 5 && t.hour >= InpFriNoNewHour) { gStatus = "Friday night - no new trades."; Show(); return; }

   // breakout check on the last closed candle
   double atr[1];
   if(CopyBuffer(hAtr, 0, 1, 1, atr) != 1 || atr[0] <= 0) { gStatus = "Waiting for ATR."; Show(); return; }
   double c1 = iClose(_Symbol, InpTF, 1), buf = InpBufferAtr * atr[0];
   int dir = c1 > rHigh + buf ? 1 : (c1 < rLow - buf ? -1 : 0);
   if(dir == 0) { gStatus = StringFormat("Inside range (%.2f - %.2f) - waiting.", rLow, rHigh); Show(); return; }

   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK), bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if((ask - bid) / _Point > InpMaxSpreadPts) { gStatus = "Spread too wide."; Show(); return; }
   double price = dir == 1 ? ask : bid;
   double dist = InpSlAtr * atr[0];
   if(InpSlAtRangeMid)
     {
      double mid = (rHigh + rLow) / 2.0, dMid = (price - mid) * dir;
      if(dMid > 0.3 * atr[0] && dMid < dist) dist = dMid;
     }
   double lots = Lots(dist);
   if(lots <= 0) { Show(); return; }
   int dg = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double sl = NormalizeDouble(price - dir * dist, dg), tp = NormalizeDouble(price + dir * InpTpR * dist, dg);
   string tag = inLondon ? "London" : "NY";
   bool ok = dir == 1 ? trade.Buy(lots, _Symbol, price, sl, tp, "GoldPulse " + tag + " breakout")
                      : trade.Sell(lots, _Symbol, price, sl, tp, "GoldPulse " + tag + " breakout");
   if(ok) { if(inLondon) londonDone = true; else nyDone = true; }
   gStatus = ok ? StringFormat("%s breakout %s %.2f lot  SL %.2f  TP %.2f", tag, dir == 1 ? "BUY" : "SELL", lots, sl, tp)
                : StringFormat("Order failed: %d", (int)trade.ResultRetcode());
   Show();
  }
//+------------------------------------------------------------------+
