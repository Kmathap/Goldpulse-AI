//+------------------------------------------------------------------+
//| GoldPulse_Brain_EA.mq5                                           |
//| GoldPulse AI - "Brain": all GoldPulse strategies vote (XAUUSD)   |
//|                                                                  |
//| At every H1 candle close, five strategies each vote BUY, SELL or |
//| nothing:                                                         |
//|   1. Momentum   - confidence score of the last 10 H1 candles     |
//|                   >= MomMinScore (same formula as Momentum bot)  |
//|   2. Trend      - Strategy D's higher-timeframe trend filter:    |
//|                   H4 EMA50 sloping + price on that side, and     |
//|                   D1 close on the same side of D1 EMA20          |
//|   3. M5 pullback- M5 session bot: H1/M15 trend aligned, a pull-  |
//|                   back to the M5 EMA20 and a trigger candle in   |
//|                   the last hour, during London/NY hours          |
//|   4. VolExp     - last H1 candle's range > 1.8x ATR with a       |
//|                   strong body, with the EMA50 trend              |
//|   5. Breakout   - H1 close beyond the Asian range in the London  |
//|                   window (same rules as the London Breakout bot) |
//| Trade only when at least MinVotes agree and NONE votes against.  |
//| Then the usual filters: news, spread, Friday rule, -2% day,      |
//| -6% month, one trade at a time, 1% risk, ATR stop, 2R target,    |
//| partial / breakeven / trailing management, time exit.            |
//| Every decision is written to the Experts log ("Votes: ...").     |
//|                                                                  |
//| SAFETY: demo accounts only unless AllowRealAccount is on.        |
//| Educational - not financial advice.                              |
//+------------------------------------------------------------------+
#property copyright "GoldPulse AI"
#property version   "1.00"
#property description "GoldPulse Brain: strategies vote, trades when >= 2 agree and none opposes. Demo-only by default. Attach to XAUUSD H1."
#include <Trade/Trade.mqh>

input group "Voting"
input int    InpMinVotes          = 2;         // Trade when at least this many strategies agree
input bool   InpNoOpposition      = true;      // ...and none votes the other way
input bool   InpUseMomentum       = true;      // Voter 1: Momentum score
input int    InpMomMinScore       = 60;        //   Momentum: vote when score >= this
input int    InpMomLookback       = 10;        //   Momentum: candles scored
input bool   InpUseTrend          = true;      // Voter 2: Trend (Strategy D H4/D1 filter)
input bool   InpUseM5             = true;      // Voter 3: M5 session pullback
input int    InpM5StartHour       = 10;        //   M5: start hour (server)
input int    InpM5EndHour         = 20;        //   M5: end hour (server)
input bool   InpUseVolExp         = true;      // Voter 4: Volatility expansion
input double InpVolAtrMult        = 1.8;       //   VolExp: candle range > this x ATR
input bool   InpUseBreakout       = true;      // Voter 5: London breakout
input int    InpRangeStartHour    = 3;         //   Breakout: Asian range start (server)
input int    InpRangeEndHour      = 10;        //   Breakout: Asian range end / London open
input int    InpLondonEndHour     = 14;        //   Breakout: London window end
input bool   InpLogVotes          = true;      // Write each decision to the Experts log
input group "Risk"
input double InpRiskPct           = 1.0;       // Risk per trade (% of balance)
input double InpSlAtr             = 1.5;       // Stop (x H1 ATR)
input double InpTpR               = 2.0;       // Target (R)
input int    InpMaxHoldBars       = 24;        // Close after this many H1 candles
input int    InpCooldownBars      = 1;         // Wait this many candles after a trade closes
input int    InpMaxTradesDay      = 6;         // Max new trades per day
input double InpDailyLossPct      = 2.0;       // No new trades today after this % loss
input double InpMonthlyLossPct    = 6.0;       // No new trades this month after this % loss (0 = off)
input group "Trade management"
input double InpPartialR          = 1.0;       // Close part at this profit (R, 0 = off)
input double InpPartialPct        = 50.0;      // % closed at the partial target
input double InpBreakevenR        = 1.0;       // Stop to entry at this profit (R, 0 = off)
input double InpBeLockR           = 0.1;       // ...plus this much locked (R)
input double InpTrailStartR       = 1.5;       // Start trailing at this profit (R, 0 = off)
input double InpTrailAtr          = 1.0;       // Trailing distance (x ATR)
input group "Friday / weekend (server time; IST = server + 3:30)"
input bool   InpFridayRule        = true;      // Use the Friday rule
input int    InpFriNoNewHour      = 20;        // Friday: no new trades from this hour
input int    InpFriProfitHour     = 21;        // Friday: close a trade in profit from this hour
input int    InpFriCloseHour      = 23;        // Friday: close any open trade at this hour
input group "News filter"
input bool   InpNewsFilter        = true;      // Skip big US news
input int    InpNewsBeforeMin     = 60;        // Minutes before news: no new trades
input int    InpNewsAfterMin      = 60;        // Minutes after news: no new trades
input bool   InpCloseBeforeNews   = true;      // Close an open trade 15 min before big news
input double InpMaxSpreadPts      = 60;        // Skip if spread is wider (points)
input group "Safety"
input bool   InpAllowRealAccount  = false;     // Allow trading on a REAL account (off = demo only)
input long   InpMagic             = 26120702;  // Magic number

CTrade trade;
const ENUM_TIMEFRAMES TF = PERIOD_H1;
int hAtr, hEma10, hEma50, hE50h4, hE20d1, hE20m5, hAtrM5, hE20m15;
datetime lastBar = 0, lastClose = 0;
string gStatus = "starting", gVotes = "";

bool IsTesting() { return (bool)MQLInfoInteger(MQL_TESTER) || (bool)MQLInfoInteger(MQL_OPTIMIZATION); }

int OnInit()
  {
   if(_Period != PERIOD_H1) Print("Brain bot is designed for an H1 chart - signals use H1 regardless.");
   hAtr    = iATR(_Symbol, TF, 14);
   hEma10  = iMA(_Symbol, TF, 10, 0, MODE_EMA, PRICE_CLOSE);
   hEma50  = iMA(_Symbol, TF, 50, 0, MODE_EMA, PRICE_CLOSE);
   hE50h4  = iMA(_Symbol, PERIOD_H4, 50, 0, MODE_EMA, PRICE_CLOSE);
   hE20d1  = iMA(_Symbol, PERIOD_D1, 20, 0, MODE_EMA, PRICE_CLOSE);
   hE20m5  = iMA(_Symbol, PERIOD_M5, 20, 0, MODE_EMA, PRICE_CLOSE);
   hAtrM5  = iATR(_Symbol, PERIOD_M5, 14);
   hE20m15 = iMA(_Symbol, PERIOD_M15, 20, 0, MODE_EMA, PRICE_CLOSE);
   if(hAtr == INVALID_HANDLE || hEma10 == INVALID_HANDLE || hEma50 == INVALID_HANDLE || hE50h4 == INVALID_HANDLE ||
      hE20d1 == INVALID_HANDLE || hE20m5 == INVALID_HANDLE || hAtrM5 == INVALID_HANDLE || hE20m15 == INVALID_HANDLE)
      return(INIT_FAILED);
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

//---------------- news filter (same as the other GoldPulse bots)
string FOMC_2026[] = {"2026.01.28", "2026.03.18", "2026.04.29", "2026.06.17", "2026.07.29", "2026.09.16", "2026.10.28", "2026.12.09"};
bool NearTime(datetime now, datetime ev, int beforeMin, int afterMin) { return now >= ev - beforeMin * 60 && now <= ev + afterMin * 60; }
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
      if(CalendarEventById(v[i].event_id, e) && e.importance == CALENDAR_IMPORTANCE_HIGH) { what = e.name; return true; }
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
   Comment(StringFormat("GoldPulse Brain bot (%s H1)\nAccount: %s  Risk %.1f%%  needs %d votes%s\nLast votes: %s\nStatus: %s\nEducational - not financial advice.",
                        _Symbol, AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_DEMO ? "DEMO" : "REAL",
                        InpRiskPct, InpMinVotes, InpNoOpposition ? ", none against" : "", gVotes, gStatus));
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

//==================================================================
// VOTERS: each returns +1 (BUY), -1 (SELL) or 0 (no vote)
//==================================================================
int VoteMomentum(int &score)
  {
   score = 0;
   int N = InpMomLookback;
   double ema[];
   ArraySetAsSeries(ema, true);
   if(CopyBuffer(hEma10, 0, 1, N, ema) != N) return 0;
   int up = 0, down = 0, aboveE = 0, belowE = 0;
   double path = 0;
   for(int i = 1; i <= N; i++)
     {
      double c = iClose(_Symbol, TF, i), p = iClose(_Symbol, TF, i + 1);
      if(c > p) up++; else if(c < p) down++;
      path += MathAbs(c - p);
      if(c > ema[i - 1]) aboveE++; else if(c < ema[i - 1]) belowE++;
     }
   double net = iClose(_Symbol, TF, 1) - iClose(_Symbol, TF, N + 1);
   int dir = net > 0 ? 1 : (net < 0 ? -1 : 0);
   if(dir == 0) return 0;
   double share = (dir == 1 ? up : down) / (double)N;
   double eff = path > 0 ? MathAbs(net) / path : 0;
   double side = (dir == 1 ? aboveE : belowE) / (double)N;
   score = (int)MathRound(100.0 * (0.35 * share + 0.40 * eff + 0.25 * side));
   return score >= InpMomMinScore ? dir : 0;
  }

int VoteTrend()
  {
   double e4[], d1[1];
   ArraySetAsSeries(e4, true);
   if(CopyBuffer(hE50h4, 0, 1, 4, e4) != 4 || CopyBuffer(hE20d1, 0, 1, 1, d1) != 1) return 0;
   double c = iClose(_Symbol, TF, 1), dc = iClose(_Symbol, PERIOD_D1, 1);
   if(c > e4[0] && e4[0] > e4[3] && dc > d1[0]) return 1;
   if(c < e4[0] && e4[0] < e4[3] && dc < d1[0]) return -1;
   return 0;
  }

// M5 session pullback: did a valid trigger candle happen in the last hour?
int VoteM5()
  {
   MqlDateTime t; TimeToStruct(iTime(_Symbol, TF, 1), t);       // hour of the H1 candle that just closed
   if(t.hour < InpM5StartHour || t.hour >= InpM5EndHour) return 0;
   double e50[], e15[1];
   ArraySetAsSeries(e50, true);
   if(CopyBuffer(hEma50, 0, 1, 6, e50) != 6 || CopyBuffer(hE20m15, 0, 1, 1, e15) != 1) return 0;
   double h1c = iClose(_Symbol, TF, 1), m15c = iClose(_Symbol, PERIOD_M15, 1);
   int dir = 0;
   if(h1c > e50[0] && e50[0] > e50[5] && m15c > e15[0]) dir = 1;
   else if(h1c < e50[0] && e50[0] < e50[5] && m15c < e15[0]) dir = -1;
   if(dir == 0) return 0;
   const int PB = 6, LOOK = 12;                                 // pullback window, last hour of M5 candles
   double e5[], atr[];
   ArraySetAsSeries(e5, true); ArraySetAsSeries(atr, true);
   if(CopyBuffer(hE20m5, 0, 1, LOOK + PB + 2, e5) != LOOK + PB + 2 || CopyBuffer(hAtrM5, 0, 1, 100, atr) != 100) return 0;
   double avg = 0; for(int i = 0; i < 100; i++) avg += atr[i]; avg /= 100;
   for(int k = 1; k <= LOOK; k++)                               // trigger candle = M5 bar k
     {
      if(atr[k - 1] < avg) continue;                           // quiet market
      double o = iOpen(_Symbol, PERIOD_M5, k), c = iClose(_Symbol, PERIOD_M5, k);
      double hPrev = iHigh(_Symbol, PERIOD_M5, k + 1), lPrev = iLow(_Symbol, PERIOD_M5, k + 1);
      bool trig = dir == 1 ? (c > o && c > e5[k - 1] && c > hPrev) : (c < o && c < e5[k - 1] && c < lPrev);
      if(!trig) continue;
      for(int i = k; i < k + PB; i++)
        {
         double hi = iHigh(_Symbol, PERIOD_M5, i), lo = iLow(_Symbol, PERIOD_M5, i);
         if((dir == 1 && lo <= e5[i - 1]) || (dir == -1 && hi >= e5[i - 1])) return dir;
        }
     }
   return 0;
  }

int VoteVolExp()
  {
   double atr[1], e50[1];
   if(CopyBuffer(hAtr, 0, 2, 1, atr) != 1 || CopyBuffer(hEma50, 0, 1, 1, e50) != 1 || atr[0] <= 0) return 0;
   double o = iOpen(_Symbol, TF, 1), h = iHigh(_Symbol, TF, 1), l = iLow(_Symbol, TF, 1), c = iClose(_Symbol, TF, 1), pc = iClose(_Symbol, TF, 2);
   double tr = MathMax(h, pc) - MathMin(l, pc);
   if(tr < InpVolAtrMult * atr[0] || MathAbs(c - o) < 0.6 * tr) return 0;
   int dir = c > o ? 1 : -1;
   if((dir == 1 && c <= e50[0]) || (dir == -1 && c >= e50[0])) return 0;
   return dir;
  }

int VoteBreakout()
  {
   datetime bt = iTime(_Symbol, TF, 1);                         // the H1 candle that just closed
   MqlDateTime t; TimeToStruct(bt, t);
   if(t.hour < InpRangeEndHour || t.hour >= InpLondonEndHour) return 0;
   datetime day = bt - (bt % 86400);
   MqlRates r[];
   int n = CopyRates(_Symbol, PERIOD_M5, day + InpRangeStartHour * 3600, day + InpRangeEndHour * 3600 - 1, r);
   if(n < 12) return 0;
   double hi = r[0].high, lo = r[0].low;
   for(int i = 1; i < n; i++) { hi = MathMax(hi, r[i].high); lo = MathMin(lo, r[i].low); }
   double atr[1];
   if(CopyBuffer(hAtr, 0, 1, 1, atr) != 1 || atr[0] <= 0) return 0;
   double size = (hi - lo) / atr[0];
   if(size < 0.8 || size > 4.0) return 0;
   double c = iClose(_Symbol, TF, 1), buf = 0.1 * atr[0];
   return c > hi + buf ? 1 : (c < lo - buf ? -1 : 0);
  }

string V(int v) { return v == 1 ? "BUY" : (v == -1 ? "SELL" : "-"); }

//---------------- trade management (same as the Momentum bot)
bool PartialDone(long posId, double volNow)
  {
   if(!HistorySelectByPosition(posId)) return false;
   for(int i = 0; i < HistoryDealsTotal(); i++)
     {
      ulong d = HistoryDealGetTicket(i);
      if(HistoryDealGetInteger(d, DEAL_ENTRY) == DEAL_ENTRY_IN) return volNow < HistoryDealGetDouble(d, DEAL_VOLUME) - 1e-8;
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
   double R = MathAbs(tp - open) / InpTpR;
   if(R <= 0) return;
   double px = dir == 1 ? SymbolInfoDouble(_Symbol, SYMBOL_BID) : SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double profitR = (px - open) * dir / R;
   int dg = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double minDist = (SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) + 5) * _Point;
   if(InpPartialR > 0 && profitR >= InpPartialR && !PartialDone(pid, vol))
     {
      double st = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP), mn = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
      double part = MathFloor(vol * InpPartialPct / 100.0 / st) * st;
      if(part >= mn && vol - part >= mn - 1e-8 && trade.PositionClosePartial(ticket, part))
        { gStatus = StringFormat("Took partial profit: closed %.2f lot at +%.1fR", part, profitR); return; }
     }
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

void Decide(string result)
  {
   gStatus = result;
   if(InpLogVotes && gVotes != "") PrintFormat("Votes: %s => %s", gVotes, result);
   Show();
  }

void OnTick()
  {
   ulong ticket;
   MqlDateTime ft; TimeToStruct(TimeCurrent(), ft);
   if(MyPosition(ticket) && PositionSelectByTicket(ticket))
     {
      double pp = PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
      if(InpFridayRule && ft.day_of_week == 5)
        {
         if(ft.hour >= InpFriCloseHour && trade.PositionClose(ticket)) { gStatus = StringFormat("Closed before the weekend (%.2f).", pp); Show(); return; }
         if(ft.hour >= InpFriProfitHour && pp > 0 && trade.PositionClose(ticket)) { gStatus = StringFormat("Friday: locked profit %.2f.", pp); Show(); return; }
        }
      ManageTrade(ticket);
      if(MyPosition(ticket))
        {
         int held = iBarShift(_Symbol, TF, (datetime)PositionGetInteger(POSITION_TIME), false);
         if(held >= InpMaxHoldBars && trade.PositionClose(ticket)) gStatus = "Closed by time exit.";
         string nw;
         if(InpCloseBeforeNews && MyPosition(ticket) && NewsNear(15, 0, nw) && trade.PositionClose(ticket)) gStatus = "Closed before news: " + nw;
        }
     }
   datetime b0 = iTime(_Symbol, TF, 0);
   if(b0 == lastBar) return;
   lastBar = b0;

   //---- collect the votes
   int score = 0;
   int vM = InpUseMomentum ? VoteMomentum(score) : 0;
   int vT = InpUseTrend    ? VoteTrend()         : 0;
   int v5 = InpUseM5       ? VoteM5()            : 0;
   int vV = InpUseVolExp   ? VoteVolExp()        : 0;
   int vB = InpUseBreakout ? VoteBreakout()      : 0;
   int vs[5]; vs[0] = vM; vs[1] = vT; vs[2] = v5; vs[3] = vV; vs[4] = vB;
   int buys = 0, sells = 0;
   for(int i = 0; i < 5; i++) { if(vs[i] == 1) buys++; else if(vs[i] == -1) sells++; }
   gVotes = StringFormat("Momentum %s(%d) Trend %s M5 %s VolExp %s Breakout %s [%d buy / %d sell]",
                         V(vM), score, V(vT), V(v5), V(vV), V(vB), buys, sells);
   if(buys + sells == 0) gVotes = "";                           // nothing to log this hour

   if(!IsTesting() && AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_REAL && !InpAllowRealAccount)
     { Decide("REAL account - not trading (demo only)."); return; }

   int dir = 0;
   if(buys >= InpMinVotes && (!InpNoOpposition || sells == 0)) dir = 1;
   else if(sells >= InpMinVotes && (!InpNoOpposition || buys == 0)) dir = -1;
   if(dir == 0)
     {
      if(buys >= InpMinVotes || sells >= InpMinVotes) Decide("Strategies disagree - no trade.");
      else Decide(StringFormat("Not enough agreement (%d buy / %d sell, need %d) - no trade.", buys, sells, InpMinVotes));
      return;
     }
   if(MyPosition(ticket)) { Decide("Agreed, but a trade is already open."); return; }
   if(lastClose > 0 && iBarShift(_Symbol, TF, lastClose, false) < InpCooldownBars) { Decide("Agreed, but cooling down after last trade."); return; }
   int n; double pl; PeriodStats(DayStart(), n, pl);
   if(n >= InpMaxTradesDay) { Decide("Agreed, but daily trade limit reached."); return; }
   if(pl <= -AccountInfoDouble(ACCOUNT_BALANCE) * InpDailyLossPct / 100.0) { Decide("Agreed, but daily loss limit hit."); return; }
   int mn; double mpl; PeriodStats(MonthStart(), mn, mpl);
   if(InpMonthlyLossPct > 0 && mpl <= -AccountInfoDouble(ACCOUNT_BALANCE) * InpMonthlyLossPct / 100.0) { Decide("Agreed, but monthly loss limit hit."); return; }
   string nw;
   if(NewsNear(InpNewsBeforeMin, InpNewsAfterMin, nw)) { Decide("Agreed, but big news near (" + nw + ")."); return; }
   if(InpFridayRule && ft.day_of_week == 5 && ft.hour >= InpFriNoNewHour) { Decide("Agreed, but Friday night - no new trades."); return; }

   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK), bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if((ask - bid) / _Point > InpMaxSpreadPts) { Decide("Agreed, but spread too wide."); return; }
   double atr[1];
   if(CopyBuffer(hAtr, 0, 1, 1, atr) != 1 || atr[0] <= 0) { Decide("Waiting for ATR."); return; }
   double dist = InpSlAtr * atr[0];
   double lots = Lots(dist);
   if(lots <= 0) { Decide(gStatus); return; }
   int dg = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double price = dir == 1 ? ask : bid;
   double sl = NormalizeDouble(price - dir * dist, dg), tp = NormalizeDouble(price + dir * InpTpR * dist, dg);
   string cmt = StringFormat("Brain %db/%ds", buys, sells);
   bool ok = dir == 1 ? trade.Buy(lots, _Symbol, price, sl, tp, cmt) : trade.Sell(lots, _Symbol, price, sl, tp, cmt);
   Decide(ok ? StringFormat("%s %.2f lot  SL %.2f  TP %.2f", dir == 1 ? "BUY" : "SELL", lots, sl, tp)
             : StringFormat("Order failed: %d", (int)trade.ResultRetcode()));
  }
//+------------------------------------------------------------------+
