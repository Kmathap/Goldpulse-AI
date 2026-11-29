//+------------------------------------------------------------------+
//| GoldPulse_StrategyD_EA.mq5                                       |
//| GoldPulse AI - Strategy D trading bot for MetaTrader 5           |
//|                                                                  |
//| Trades exactly the BUY / SELL signals of the GoldPulse_Buy_Sell  |
//| indicator (strategy D = confirmation entry + H1 trend filter),   |
//| with the indicator's own stop-loss and target. One source of     |
//| rules: if the indicator changes, the bot follows.                |
//|                                                                  |
//| Adds: risk % lot sizing, max spread, one trade at a time, daily  |
//| loss limit, time exit (72 H1 candles, same as the indicator).    |
//|                                                                  |
//| SAFETY: trades on DEMO accounts only unless AllowRealAccount is  |
//| switched on by you. Educational - not financial advice.          |
//| Needs GoldPulse_Buy_Sell.ex5 in MQL5\Indicators.                 |
//+------------------------------------------------------------------+
#property copyright "GoldPulse AI"
#property version   "1.10"
#property description "Trades GoldPulse strategy D signals (from the GoldPulse_Buy_Sell indicator). Demo-only by default. Use on XAUUSD."
#property tester_indicator "GoldPulse_Buy_Sell.ex5"
#include <Trade/Trade.mqh>

input group "Timeframe"
input ENUM_TIMEFRAMES InpTF       = PERIOD_M5; // Signal timeframe (M5 = trend from M15 + H1; H1 = H4 + D1)
input int    InpHistory           = 800;      // Candles the indicator replays (more = slower in the tester)
input group "Risk"
input double InpRiskPct           = 1.0;      // Risk per trade (% of balance)
input double InpMaxSpreadPts      = 60;       // Skip if spread is wider (points)
input double InpDailyLossPct      = 3.0;      // No new trades today after this % loss
input int    InpMaxHoldBars       = 72;       // Close after this many signal candles (same as indicator)
input bool   InpAllowBiggerMinLot = false;    // Allow 0.01 lot even if it risks more than Risk %
input group "Alerts"
input bool   InpPush              = false;    // Push notification to the MT5 phone app on each trade
input group "Safety"
input bool   InpAllowRealAccount  = false;    // Allow trading on a REAL account (off = demo only)
input long   InpMagic             = 26112802; // Magic number (identifies this bot's trades)

CTrade   trade;
int      hSig = INVALID_HANDLE;
datetime lastBarTime = 0;
string   gStatus = "starting";

bool IsTesting() { return (bool)MQLInfoInteger(MQL_TESTER) || (bool)MQLInfoInteger(MQL_OPTIMIZATION); }
bool RealBlocked() { return !IsTesting() && AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_REAL && !InpAllowRealAccount; }

//+------------------------------------------------------------------+
int OnInit()
  {
   // indicator inputs in order: MinConf, MinAdx, StopBuf, MinStop, MaxRisk, TargetR, ValidBars, MaxHold, History
   hSig = iCustom(_Symbol, InpTF, "GoldPulse_Buy_Sell", 60, 18.0, 0.5, 1.0, 2.5, 2.0, 12, InpMaxHoldBars, InpHistory);
   if(hSig == INVALID_HANDLE)
     {
      Print("GoldPulse_Buy_Sell indicator not found - install it in MQL5\\Indicators and compile it first.");
      return(INIT_FAILED);
     }
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(30);
   if(RealBlocked()) gStatus = "REAL account detected - bot will NOT trade (demo only).";
   ShowStatus();
   return(INIT_SUCCEEDED);
  }

void OnDeinit(const int reason) { Comment(""); }

//+------------------------------------------------------------------+
datetime DayStart() { MqlDateTime d; TimeToStruct(TimeCurrent(), d); d.hour = 0; d.min = 0; d.sec = 0; return StructToTime(d); }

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

void ShowStatus()
  {
   if(IsTesting()) return;
   Comment(StringFormat("GoldPulse Strategy D bot  (%s, " + EnumToString(InpTF) + ")\nAccount: %s   Risk %.1f%% per trade   Today P/L %.2f\nStatus: %s\nSignals = GoldPulse_Buy_Sell indicator (strategy D). Educational - not financial advice.",
                        _Symbol, AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_DEMO ? "DEMO" : "REAL",
                        InpRiskPct, ProfitToday(), gStatus));
  }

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
   double bal = AccountInfoDouble(ACCOUNT_BALANCE);
   double lots = MathFloor(bal * InpRiskPct / 100.0 / lossPerLot / step) * step;
   if(lots < minLot)
     {
      if(!InpAllowBiggerMinLot)
        {
         gStatus = StringFormat("Signal skipped: 0.01 lot would risk %.2f (%.1f%% of balance), above Risk %%.",
                                minLot * lossPerLot, 100.0 * minLot * lossPerLot / bal);
         return 0;
        }
      lots = minLot;
     }
   return MathMin(lots, maxLot);
  }

//+------------------------------------------------------------------+
void OnTick()
  {
   ulong ticket;
   if(MyPosition(ticket))
     {
      int held = iBarShift(_Symbol, InpTF, (datetime)PositionGetInteger(POSITION_TIME), false);
      if(held >= InpMaxHoldBars && trade.PositionClose(ticket)) gStatus = "Closed by time exit.";
     }

   datetime bar0 = iTime(_Symbol, InpTF, 0);
   if(bar0 == lastBarTime) return;

   // the indicator recalculates once per new candle; read its decision for the candle that just closed
   double buy[1], sell[1], stp[1], tgt[1];
   if(CopyBuffer(hSig, 0, 1, 1, buy) != 1 || CopyBuffer(hSig, 1, 1, 1, sell) != 1 ||
      CopyBuffer(hSig, 6, 1, 1, stp) != 1 || CopyBuffer(hSig, 7, 1, 1, tgt) != 1)
     { gStatus = "Waiting for the indicator."; ShowStatus(); return; }   // try again next tick
   lastBarTime = bar0;

   bool isBuy = buy[0] != EMPTY_VALUE, isSell = sell[0] != EMPTY_VALUE;
   if(!isBuy && !isSell) { if(!MyPosition(ticket)) gStatus = "No new signal - waiting."; else gStatus = "Trade open - managing."; ShowStatus(); return; }

   if(RealBlocked()) { gStatus = "Signal ignored: REAL account (demo only)."; ShowStatus(); return; }
   if(MyPosition(ticket)) { gStatus = "Signal ignored: a trade is already open."; ShowStatus(); return; }
   if(ProfitToday() <= -AccountInfoDouble(ACCOUNT_BALANCE) * InpDailyLossPct / 100.0) { gStatus = "Signal ignored: daily loss limit hit."; ShowStatus(); return; }
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK), bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if((ask - bid) / _Point > InpMaxSpreadPts) { gStatus = StringFormat("Signal ignored: spread %.0f pts too wide.", (ask - bid) / _Point); ShowStatus(); return; }

   int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double sl = NormalizeDouble(stp[0], digits), tp = NormalizeDouble(tgt[0], digits);
   double price = isBuy ? ask : bid;
   if(stp[0] == EMPTY_VALUE || tgt[0] == EMPTY_VALUE || (isBuy && (sl >= price || tp <= price)) || (isSell && (sl <= price || tp >= price)))
     { gStatus = "Signal ignored: price already moved past the stop or target."; ShowStatus(); return; }

   double lots = LotsForRisk(MathAbs(price - sl));
   if(lots <= 0) { ShowStatus(); return; }
   bool ok = isBuy ? trade.Buy(lots, _Symbol, price, sl, tp, "GoldPulse D")
                   : trade.Sell(lots, _Symbol, price, sl, tp, "GoldPulse D");
   gStatus = ok ? StringFormat("%s %.2f lot at %.2f  SL %.2f  TP %.2f", isBuy ? "BUY" : "SELL", lots, price, sl, tp)
                : StringFormat("Order failed: %d %s", (int)trade.ResultRetcode(), trade.ResultRetcodeDescription());
   if(ok && InpPush && !IsTesting()) SendNotification("GoldPulse D bot: " + gStatus);
   ShowStatus();
  }
//+------------------------------------------------------------------+
