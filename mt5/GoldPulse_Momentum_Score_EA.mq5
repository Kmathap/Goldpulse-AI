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
//|                                                                  |
//| SAFETY: demo accounts only unless AllowRealAccount is on.        |
//| Educational - not financial advice.                              |
//+------------------------------------------------------------------+
#property copyright "GoldPulse AI"
#property version   "1.00"
#property description "Momentum confidence-score bot (our own 'AI pattern' version). Demo-only by default."
#include <Trade/Trade.mqh>

input group "Signal"
input ENUM_TIMEFRAMES InpTFIn     = PERIOD_CURRENT; // Timeframe (current = chart / tester timeframe)
input int    InpLookback          = 10;        // Candles scored
input int    InpEmaPeriod         = 10;        // Short EMA for the score
input int    InpMinScore          = 70;        // Enter when confidence score >= this (0-100)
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
input double InpDailyLossPct      = 3.0;       // No new trades today after this % loss
input double InpMaxSpreadPts      = 60;        // Skip if spread is wider (points)
input group "Safety"
input bool   InpAllowRealAccount  = false;     // Allow trading on a REAL account (off = demo only)
input long   InpMagic             = 26112804;  // Magic number

CTrade trade;
ENUM_TIMEFRAMES InpTF = PERIOD_H1;
int hEma, hAtr;
datetime lastBar = 0, lastClose = 0;
string gStatus = "starting";

bool IsTesting() { return (bool)MQLInfoInteger(MQL_TESTER) || (bool)MQLInfoInteger(MQL_OPTIMIZATION); }

int OnInit()
  {
   InpTF = InpTFIn == PERIOD_CURRENT ? (ENUM_TIMEFRAMES)_Period : InpTFIn;
   hEma = iMA(_Symbol, InpTF, InpEmaPeriod, 0, MODE_EMA, PRICE_CLOSE);
   hAtr = iATR(_Symbol, InpTF, 14);
   if(hEma == INVALID_HANDLE || hAtr == INVALID_HANDLE) return(INIT_FAILED);
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(30);
   return(INIT_SUCCEEDED);
  }
void OnDeinit(const int reason) { Comment(""); }

datetime DayStart() { MqlDateTime d; TimeToStruct(TimeCurrent(), d); d.hour = 0; d.min = 0; d.sec = 0; return StructToTime(d); }

void TodayStats(int &n, double &pl)
  {
   n = 0; pl = 0;
   if(!HistorySelect(DayStart(), TimeCurrent() + 60)) return;
   for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
     {
      ulong d = HistoryDealGetTicket(i);
      if(HistoryDealGetInteger(d, DEAL_MAGIC) != InpMagic || HistoryDealGetString(d, DEAL_SYMBOL) != _Symbol) continue;
      if(HistoryDealGetInteger(d, DEAL_ENTRY) == DEAL_ENTRY_IN) n++;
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

void OnTick()
  {
   ulong ticket;
   if(MyPosition(ticket))
     {
      int held = iBarShift(_Symbol, InpTF, (datetime)PositionGetInteger(POSITION_TIME), false);
      if(held >= InpMaxHoldBars && trade.PositionClose(ticket)) gStatus = "Closed by time exit.";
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
   int n; double pl; TodayStats(n, pl);
   if(n >= InpMaxTradesDay) { gStatus = "Daily trade limit reached."; Show(score, dir); return; }
   if(pl <= -AccountInfoDouble(ACCOUNT_BALANCE) * InpDailyLossPct / 100.0) { gStatus = "Daily loss limit hit."; Show(score, dir); return; }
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
