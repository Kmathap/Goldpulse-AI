//+------------------------------------------------------------------+
//| GoldPulse_Momentum_Score_EA.mq5                                  |
//| GoldPulse AI - "pattern recognition" momentum scorer for MT5     |
//|                                                                  |
//| Our own version of the "AI Pattern Recognition" idea:            |
//| confidence score (0-100) for how consistently price has moved    |
//| one way over the last N closed candles, from three parts:        |
//|   - share of candles closing in that direction                   |
//|   - efficiency: net move / total candle-to-candle movement       |
//|   - closes on the right side of a short EMA                      |
//| Enters when the score >= threshold. ATR stop, R target, time     |
//| exit, one trade at a time, daily limits, risk % sizing.          |
//| v1.10: daily -2% stop, monthly -6% stop, big-news filter.        |
//| v1.20: breakeven stop, partial take profit, trailing stop.       |
//| v1.30: optional "overextended" filter - skip late entries far    |
//|        from the 20-EMA (in ATR). Off by default (0).             |
//| v1.40: Friday rule - no new trades late Friday, take profit       |
//|        early Friday night, close everything before the weekend.  |
//|                                                                  |
//| SAFETY: demo accounts only unless AllowRealAccount is on.        |
//| Educational - not financial advice.                              |
//+------------------------------------------------------------------+
#property copyright "GoldPulse AI"
#property version   "1.40"
#property description "Momentum confidence-score bot (our own 'AI pattern' version). Demo-only by default."
#include <Trade/Trade.mqh>

input group "Signal"
input ENUM_TIMEFRAMES InpTFIn     = PERIOD_CURRENT; // Timeframe (current = chart / tester timeframe)
input int    InpLookback          = 10;        // Candles scored
input int    InpEmaPeriod         = 10;        // Short EMA for the score
input int    InpMinScore          = 70;        // Enter when confidence score >= this (0-100)
input double InpMaxExtAtr         = 0.0;       // Skip if price is more than this x ATR from the 20-EMA (0 = off)
input bool   InpUseHours          = false;     // Trade only between these hours
input int    InpStartHour         = 10;        // Start hour (server time)
input int    InpEndHour           = 20;        // End hour (server time)
input group "Risk"
input double InpRiskPct           = 1.0;       // Risk per trade (% of balance)
input double InpSlAtr             = 1.5;       // Stop (x ATR)
input double InpTpR               = 2.0;       // Target (R)
input int    InpMaxHoldBars       = 24;        // Close after this many candles
input int    InpCooldownBars      = 3;         // Wait this many candles after a trade closes
input int    InpMaxTradesDay      = 3;         // Max new trades per day
input double InpDailyLossPct      = 2.0;       // No new trades today after this % loss
input double InpMonthlyLossPct    = 6.0;       // No new trades this month after this % loss (0 = off)
input group "Trade management"
input double InpPartialR          = 1.0;       // Close part of the trade at this profit (in R, 0 = off)
input double InpPartialPct        = 50.0;      // % of the trade to close at the partial target
input double InpBreakevenR        = 1.0;       // Move stop to entry at this profit (in R, 0 = off)
input double InpBeLockR           = 0.1;       // ...plus this much profit locked (in R, covers costs)
input double InpTrailStartR       = 1.5;       // Start trailing the stop at this profit (in R, 0 = off)
input double InpTrailAtr          = 1.0;       // Trailing distance (x ATR)
input group "Friday / weekend (server time; IST = server + 3:30)"
input bool   InpFridayRule        = true;      // Use the Friday rule
input int    InpFriNoNewHour      = 20;        // Friday: no new trades from this hour (20 = 11:30 pm IST)
input int    InpFriProfitHour     = 21;        // Friday: close a trade that is in profit from this hour (21 = 12:30 am IST)
input int    InpFriCloseHour      = 23;        // Friday: close any open trade at this hour (23 = 2:30 am IST)
input group "News filter"
input bool   InpNewsFilter        = true;      // Skip big US news (NFP, FOMC, CPI live; NFP+FOMC in tester)
input int    InpNewsBeforeMin     = 60;        // Minutes before news: no new trades
input int    InpNewsAfterMin      = 60;        // Minutes after news: no new trades
input bool   InpCloseBeforeNews   = true;      // Close an open trade 15 min before big news
input double InpMaxSpreadPts      = 60;        // Skip if spread is wider (points)
input group "Safety"
input bool   InpAllowRealAccount  = false;     // Allow trading on a REAL account (off = demo only)
input long   InpMagic             = 26112804;  // Magic number

CTrade trade;
ENUM_TIMEFRAMES InpTF = PERIOD_H1;
int hEma, hAtr, hEma20;
datetime lastBar = 0, lastClose = 0;
string gStatus = "starting";

bool IsTesting() { return (bool)MQLInfoInteger(MQL_TESTER) || (bool)MQLInfoInteger(MQL_OPTIMIZATION); }

int OnInit()
  {
   InpTF = InpTFIn == PERIOD_CURRENT ? (ENUM_TIMEFRAMES)_Period : InpTFIn;
   hEma = iMA(_Symbol, InpTF, InpEmaPeriod, 0, MODE_EMA, PRICE_CLOSE);
   hAtr = iATR(_Symbol, InpTF, 14);
   hEma20 = iMA(_Symbol, InpTF, 20, 0, MODE_EMA, PRICE_CLOSE);
   if(hEma == INVALID_HANDLE || hAtr == INVALID_HANDLE) return(INIT_FAILED);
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

//---------------- news filter
// Server time: IC Markets runs New York close = 00:00, so 08:30 New York = 15:30 server and
// 14:00 New York = 21:00 server, all year round.
// 2026 FOMC decision days (Federal Reserve calendar).
string FOMC_2026[] = {"2026.01.28", "2026.03.18", "2026.04.29", "2026.06.17", "2026.07.29", "2026.09.16", "2026.10.28", "2026.12.09"};

bool NearTime(datetime now, datetime ev, int beforeMin, int afterMin)
  { return now >= ev - beforeMin * 60 && now <= ev + afterMin * 60; }

// Built-in schedule (works in the Strategy Tester): NFP = first Friday 15:30, FOMC = 21:00.
bool ScheduledNews(datetime now, int beforeMin, int afterMin, string &what)
  {
   // check today and tomorrow (a window can cross midnight)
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

// Live economic calendar: every high-importance USD event (CPI, NFP, FOMC, GDP...).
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

void Show(int score, int dir)
  {
   if(IsTesting()) return;
   Comment(StringFormat("GoldPulse Momentum Score bot (%s %s)\nAccount: %s  Risk %.1f%%  threshold %d\nLast score: %d %s\nStatus: %s\nEducational - not financial advice.",
                        _Symbol, EnumToString(InpTF), AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_DEMO ? "DEMO" : "REAL",
                        InpRiskPct, InpMinScore, score, dir == 1 ? "(up)" : dir == -1 ? "(down)" : "", gStatus));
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

void OnTradeTransaction(const MqlTradeTransaction &trans, const MqlTradeRequest &req, const MqlTradeResult &res)
  {
   if(trans.type == TRADE_TRANSACTION_DEAL_ADD && HistoryDealSelect(trans.deal) &&
      HistoryDealGetInteger(trans.deal, DEAL_MAGIC) == InpMagic && HistoryDealGetInteger(trans.deal, DEAL_ENTRY) == DEAL_ENTRY_OUT)
      lastClose = (datetime)HistoryDealGetInteger(trans.deal, DEAL_TIME);
  }


//---------------- trade management: partial close, breakeven, trailing
bool PartialDone(long posId, double volNow)
  {
   if(!HistorySelectByPosition(posId)) return false;
   for(int i = 0; i < HistoryDealsTotal(); i++)
     {
      ulong d = HistoryDealGetTicket(i);
      if(HistoryDealGetInteger(d, DEAL_ENTRY) == DEAL_ENTRY_IN)
         return volNow < HistoryDealGetDouble(d, DEAL_VOLUME) - 1e-8;
     }
   return false;
  }

void ManageTrade(ulong ticket)
  {
   if(!PositionSelectByTicket(ticket)) return;
   int    dir  = PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY ? 1 : -1;
   double open = PositionGetDouble(POSITION_PRICE_OPEN), sl = PositionGetDouble(POSITION_SL), tp = PositionGetDouble(POSITION_TP);
   double vol  = PositionGetDouble(POSITION_VOLUME);
   long   pid  = PositionGetInteger(POSITION_IDENTIFIER);
   if(tp <= 0 || InpTpR <= 0) return;
   double R = MathAbs(tp - open) / InpTpR;               // original risk distance (TP is never moved)
   if(R <= 0) return;
   double px = dir == 1 ? SymbolInfoDouble(_Symbol, SYMBOL_BID) : SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double profitR = (px - open) * dir / R;
   int dg = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double minDist = (SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) + 5) * _Point;

   // 1) partial take profit (once)
   if(InpPartialR > 0 && profitR >= InpPartialR && !PartialDone(pid, vol))
     {
      double st = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP), mn = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
      double part = MathFloor(vol * InpPartialPct / 100.0 / st) * st;
      if(part >= mn && vol - part >= mn - 1e-8 && trade.PositionClosePartial(ticket, part))
        { gStatus = StringFormat("Took partial profit: closed %.2f lot at +%.1fR", part, profitR); return; }
     }
   // 2) breakeven (+ small lock)
   double newSl = sl;
   if(InpBreakevenR > 0 && profitR >= InpBreakevenR)
     {
      double be = open + dir * InpBeLockR * R;
      if(sl == 0 || (be - sl) * dir > _Point) newSl = be;
     }
   // 3) trailing stop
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
   ulong ticket;
   if(InpFridayRule && MyPosition(ticket))
     {
      MqlDateTime ft; TimeToStruct(TimeCurrent(), ft);
      if(ft.day_of_week == 5 && PositionSelectByTicket(ticket))
        {
         double pp = PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
         if(ft.hour >= InpFriCloseHour && trade.PositionClose(ticket)) { gStatus = StringFormat("Closed before the weekend (%.2f).", pp); return; }
         if(ft.hour >= InpFriProfitHour && pp > 0 && trade.PositionClose(ticket)) { gStatus = StringFormat("Friday: locked profit %.2f before the weekend.", pp); return; }
        }
     }
   if(MyPosition(ticket))
     {
      ManageTrade(ticket);
      if(!MyPosition(ticket)) return;
      int held = iBarShift(_Symbol, InpTF, (datetime)PositionGetInteger(POSITION_TIME), false);
      if(held >= InpMaxHoldBars && trade.PositionClose(ticket)) gStatus = "Closed by time exit.";
      string nw;
      if(InpCloseBeforeNews && MyPosition(ticket) && NewsNear(15, 0, nw) && trade.PositionClose(ticket))
         gStatus = "Closed before news: " + nw;
     }
   datetime b0 = iTime(_Symbol, InpTF, 0);
   if(b0 == lastBar) return;
   lastBar = b0;

   // ---------- confidence score of the last N closed candles
   int N = InpLookback;
   double ema[], atr[];
   ArraySetAsSeries(ema, true);
   if(CopyBuffer(hEma, 0, 1, N, ema) != N || CopyBuffer(hAtr, 0, 1, 1, atr) != 1) { gStatus = "Waiting for data."; Show(0, 0); return; }
   int up = 0, down = 0, aboveE = 0, belowE = 0;
   double path = 0;
   for(int i = 1; i <= N; i++)
     {
      double c = iClose(_Symbol, InpTF, i), p = iClose(_Symbol, InpTF, i + 1);
      if(c > p) up++; else if(c < p) down++;
      path += MathAbs(c - p);
      if(c > ema[i - 1]) aboveE++; else if(c < ema[i - 1]) belowE++;
     }
   double net = iClose(_Symbol, InpTF, 1) - iClose(_Symbol, InpTF, N + 1);
   int dir = net > 0 ? 1 : (net < 0 ? -1 : 0);
   double share = (dir == 1 ? up : down) / (double)N;               // 0..1
   double eff = path > 0 ? MathAbs(net) / path : 0;                  // 0..1 (efficiency ratio)
   double side = (dir == 1 ? aboveE : belowE) / (double)N;          // 0..1
   int score = (int)MathRound(100.0 * (0.35 * share + 0.40 * eff + 0.25 * side));

   if(!IsTesting() && AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_REAL && !InpAllowRealAccount)
     { gStatus = "REAL account - not trading (demo only)."; Show(score, dir); return; }
   if(MyPosition(ticket)) { gStatus = "Trade open."; Show(score, dir); return; }
   if(lastClose > 0 && iBarShift(_Symbol, InpTF, lastClose, false) < InpCooldownBars) { gStatus = "Cooling down after last trade."; Show(score, dir); return; }
   if(InpUseHours)
     {
      MqlDateTime t; TimeToStruct(TimeCurrent(), t);
      if(t.hour < InpStartHour || t.hour >= InpEndHour) { gStatus = "Outside trading hours."; Show(score, dir); return; }
     }
   int n; double pl; PeriodStats(DayStart(), n, pl);
   if(n >= InpMaxTradesDay) { gStatus = "Daily trade limit reached."; Show(score, dir); return; }
   if(pl <= -AccountInfoDouble(ACCOUNT_BALANCE) * InpDailyLossPct / 100.0) { gStatus = "Daily loss limit hit - resting until tomorrow."; Show(score, dir); return; }
   int mn; double mpl; PeriodStats(MonthStart(), mn, mpl);
   if(InpMonthlyLossPct > 0 && mpl <= -AccountInfoDouble(ACCOUNT_BALANCE) * InpMonthlyLossPct / 100.0) { gStatus = "Monthly loss limit hit - resting until next month."; Show(score, dir); return; }
   string nw;
   if(NewsNear(InpNewsBeforeMin, InpNewsAfterMin, nw)) { gStatus = "Big news near (" + nw + ") - no new trades."; Show(score, dir); return; }
   if(InpFridayRule)
     {
      MqlDateTime ft2; TimeToStruct(TimeCurrent(), ft2);
      if(ft2.day_of_week == 5 && ft2.hour >= InpFriNoNewHour) { gStatus = "Friday night - no new trades before the weekend."; Show(score, dir); return; }
     }
   if(InpMaxExtAtr > 0)
     {
      double e20[1];
      if(CopyBuffer(hEma20, 0, 1, 1, e20) == 1 && atr[0] > 0)
        {
         double ext = (iClose(_Symbol, InpTF, 1) - e20[0]) * dir / atr[0];
         if(ext > InpMaxExtAtr) { gStatus = StringFormat("Score %d but price %.1f ATR from EMA20 - too late, no trade.", score, ext); Show(score, dir); return; }
        }
     }
   if(dir == 0 || score < InpMinScore) { gStatus = StringFormat("Score %d below %d - no trade.", score, InpMinScore); Show(score, dir); return; }

   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK), bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if((ask - bid) / _Point > InpMaxSpreadPts) { gStatus = "Spread too wide."; Show(score, dir); return; }
   double dist = InpSlAtr * atr[0];
   double lots = Lots(dist);
   if(lots <= 0) { Show(score, dir); return; }
   int dg = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double price = dir == 1 ? ask : bid;
   double sl = NormalizeDouble(price - dir * dist, dg), tp = NormalizeDouble(price + dir * InpTpR * dist, dg);
   bool ok = dir == 1 ? trade.Buy(lots, _Symbol, price, sl, tp, "GoldPulse Momentum") : trade.Sell(lots, _Symbol, price, sl, tp, "GoldPulse Momentum");
   gStatus = ok ? StringFormat("%s %.2f lot (score %d)  SL %.2f  TP %.2f", dir == 1 ? "BUY" : "SELL", lots, score, sl, tp)
                : StringFormat("Order failed: %d", (int)trade.ResultRetcode());
   Show(score, dir);
  }
//+------------------------------------------------------------------+
