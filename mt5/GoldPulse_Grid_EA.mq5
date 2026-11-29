//+------------------------------------------------------------------+
//| GoldPulse_Grid_EA.mq5                                            |
//| GoldPulse AI - grid / averaging bot (the "Telegram robot" type)  |
//|                                                                  |
//| How it works (like the bots shown in social-media reels):        |
//|  - opens a small trade in the H1 trend direction (EMA 50)        |
//|  - if price moves against it by StepUsd, opens another trade     |
//|    in the SAME direction (averaging), up to MaxLevels trades     |
//|  - closes ALL trades together once price moves TpUsd in profit   |
//|    from the average entry                                        |
//|  - optional lot multiplier (martingale) - OFF by default         |
//|  - safety: closes the whole basket if its loss reaches           |
//|    BasketStopPct of the balance (0 = no stop, like most reels)   |
//|                                                                  |
//| Wins very often, but one long move against the grid can take     |
//| many small wins back at once. Test it before trusting it.        |
//| SAFETY: demo accounts only unless AllowRealAccount is on.        |
//| Educational - not financial advice.                              |
//+------------------------------------------------------------------+
#property copyright "GoldPulse AI"
#property version   "1.10"
#property description "Grid / averaging bot for XAUUSD, built to test the 'Telegram robot' idea. Demo-only by default."
#include <Trade/Trade.mqh>

input group "Grid"
input double InpLotPer1000      = 0.01;  // Lot per 1,000 of STARTING balance for each grid trade (fixed, no compounding)
input double InpStepUsd         = 5.0;   // Add a trade every $ against the position
input int    InpMaxLevels       = 8;     // Max trades in one basket
input double InpLotMult         = 1.0;   // Lot multiplier per level (1.0 = no martingale)
input double InpTpUsd           = 3.0;   // Close all when price is $ in profit from the average entry
input group "Safety"
input double InpBasketStopPct   = 20.0;  // Close basket at this % loss of balance (0 = no stop)
input int    InpEmaPeriod       = 50;    // H1 EMA for the starting direction
input double InpMaxSpreadPts    = 60;    // Don't open new trades if spread is wider (points)
input bool   InpAllowRealAccount = false; // Allow trading on a REAL account (off = demo only)
input long   InpMagic           = 26112805; // Magic number

CTrade trade;
int hEma;
double startBalance = 0;
int    baskets = 0, basketWins = 0, basketStops = 0, maxLevelSeen = 0;
string gStatus = "starting";

bool IsTesting() { return (bool)MQLInfoInteger(MQL_TESTER) || (bool)MQLInfoInteger(MQL_OPTIMIZATION); }

int OnInit()
  {
   startBalance = AccountInfoDouble(ACCOUNT_BALANCE);
   hEma = iMA(_Symbol, PERIOD_H1, InpEmaPeriod, 0, MODE_EMA, PRICE_CLOSE);
   if(hEma == INVALID_HANDLE) return(INIT_FAILED);
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(30);
   return(INIT_SUCCEEDED);
  }

void OnDeinit(const int reason)
  {
   Comment("");
   PrintFormat("GoldPulse Grid: baskets %d, closed in profit %d, stopped out %d, deepest grid %d trades",
               baskets, basketWins, basketStops, maxLevelSeen);
  }

double LotFor(int level)
  {
   double st = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP), mn = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN), mx = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double base = startBalance / 1000.0 * InpLotPer1000;
   double lots = base * MathPow(InpLotMult, level);
   lots = MathFloor(lots / st) * st;
   return MathMax(mn, MathMin(mx, lots));
  }

// basket = all open positions of this bot on this symbol
int Basket(int &dir, double &lots, double &avg, double &profit, double &lastPrice)
  {
   int n = 0; dir = 0; lots = 0; avg = 0; profit = 0; lastPrice = 0;
   datetime newest = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t == 0 || PositionGetString(POSITION_SYMBOL) != _Symbol || PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      double v = PositionGetDouble(POSITION_VOLUME), p = PositionGetDouble(POSITION_PRICE_OPEN);
      dir = PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY ? 1 : -1;
      lots += v; avg += v * p; n++;
      profit += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
      datetime ot = (datetime)PositionGetInteger(POSITION_TIME);
      if(ot >= newest) { newest = ot; lastPrice = p; }
     }
   if(lots > 0) avg /= lots;
   return n;
  }

void CloseAll()
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong t = PositionGetTicket(i);
      if(t > 0 && PositionGetString(POSITION_SYMBOL) == _Symbol && PositionGetInteger(POSITION_MAGIC) == InpMagic)
         trade.PositionClose(t);
     }
  }

void Show(int n, double profit)
  {
   if(IsTesting()) return;
   Comment(StringFormat("GoldPulse Grid bot (%s)  - HIGH RISK, demo only\nOpen grid: %d trades, P/L %.2f\nBaskets: %d  won %d  stopped %d  deepest %d\nStatus: %s",
                        _Symbol, n, profit, baskets, basketWins, basketStops, maxLevelSeen, gStatus));
  }

void OnTick()
  {
   if(!IsTesting() && AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_REAL && !InpAllowRealAccount)
     { gStatus = "REAL account - not trading (demo only)."; Show(0, 0); return; }

   int dir; double lots, avg, profit, lastPrice;
   int n = Basket(dir, lots, avg, profit, lastPrice);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID), ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   bool spreadOk = (ask - bid) / _Point <= InpMaxSpreadPts;

   if(n > 0)
     {
      double exitPx = dir == 1 ? bid : ask;
      // 1) take profit for the whole basket
      if((exitPx - avg) * dir >= InpTpUsd)
        { CloseAll(); basketWins++; gStatus = StringFormat("Basket of %d closed in profit %.2f", n, profit); Show(0, 0); return; }
      // 2) safety stop for the whole basket
      if(InpBasketStopPct > 0 && profit <= -startBalance * InpBasketStopPct / 100.0)
        { CloseAll(); basketStops++; gStatus = StringFormat("Basket of %d STOPPED at %.2f", n, profit); Show(0, 0); return; }
      // 3) add a level when price has moved StepUsd against the newest trade
      double entryPx = dir == 1 ? ask : bid;
      if(n < InpMaxLevels && spreadOk && (lastPrice - entryPx) * dir >= InpStepUsd)
        {
         bool ok = dir == 1 ? trade.Buy(LotFor(n), _Symbol, ask, 0, 0, "GoldPulse grid") : trade.Sell(LotFor(n), _Symbol, bid, 0, 0, "GoldPulse grid");
         if(ok) { maxLevelSeen = MathMax(maxLevelSeen, n + 1); gStatus = StringFormat("Added level %d", n + 1); }
        }
      else gStatus = StringFormat("Grid open: %d trades, avg %.2f", n, avg);
      Show(n, profit);
      return;
     }

   // 4) no basket: start one in the H1 EMA direction
   double ema[1];
   if(CopyBuffer(hEma, 0, 1, 1, ema) != 1 || !spreadOk) return;
   double h1c = iClose(_Symbol, PERIOD_H1, 1);
   int d = h1c > ema[0] ? 1 : -1;
   bool ok = d == 1 ? trade.Buy(LotFor(0), _Symbol, ask, 0, 0, "GoldPulse grid") : trade.Sell(LotFor(0), _Symbol, bid, 0, 0, "GoldPulse grid");
   if(ok) { baskets++; maxLevelSeen = MathMax(maxLevelSeen, 1); gStatus = StringFormat("New basket: %s", d == 1 ? "BUY" : "SELL"); }
   Show(ok ? 1 : 0, 0);
  }
//+------------------------------------------------------------------+
