//+------------------------------------------------------------------+
//| GoldPulse_Buy_Sell.mq5                                           |
//| GoldPulse AI - BUY / SELL indicator for MetaTrader 5             |
//|                                                                  |
//| GoldPulse strategy A ("confirmation entry"), plus the optional  |
//| strategy D H1 trend filter (InpTrendFilter, on by default).      |
//|  1. Trend engine: D1 + H4 + H1 scores from EMAs, swing structure,|
//|     DMI, MACD and RSI (same weights as the GoldPulse app).       |
//|  2. Setup only when the direction is clear, confidence >= 60     |
//|     and H1 ADX >= 18.                                            |
//|  3. Pullback zone at the H1 EMA 20; entry only after an H1       |
//|     candle CLOSES in the trade direction. Stop min 1 / max 2.5   |
//|     ATR beyond the zone, target 2R.                              |
//| Support/resistance handling is simplified and broker prices      |
//| differ from GoldPulse's feed, so signals are close to the app's, |
//| not identical. Signals only on CLOSED candles (no repainting).   |
//| It never places orders. Educational - not financial advice.      |
//| Use on an XAUUSD H1 chart.                                       |
//+------------------------------------------------------------------+
#property copyright "GoldPulse AI"
#property version   "1.30"
#property description "GoldPulse strategy D: BUY / SELL arrows, setup dots, results, alerts. Any timeframe M1-H4 (designed on H1)."
#property indicator_chart_window
#property indicator_buffers 8
#property indicator_plots   6

#property indicator_label1  "BUY"
#property indicator_type1   DRAW_ARROW
#property indicator_color1  clrLimeGreen
#property indicator_width1  3
#property indicator_label2  "SELL"
#property indicator_type2   DRAW_ARROW
#property indicator_color2  clrTomato
#property indicator_width2  3
#property indicator_label3  "Setup"
#property indicator_type3   DRAW_ARROW
#property indicator_color3  clrGoldenrod
#property indicator_width3  1
#property indicator_label4  "Target hit"
#property indicator_type4   DRAW_ARROW
#property indicator_color4  clrLimeGreen
#property indicator_width4  2
#property indicator_label5  "Stop hit"
#property indicator_type5   DRAW_ARROW
#property indicator_color5  clrTomato
#property indicator_width5  2
#property indicator_label6  "H1 EMA 20"
#property indicator_type6   DRAW_LINE
#property indicator_color6  clrGoldenrod
#property indicator_style6  STYLE_SOLID
#property indicator_width6  1

input int    InpMinConf    = 60;    // Min confidence (0-95)
input double InpMinAdx     = 18.0;  // Min H1 ADX
input double InpStopBuf    = 0.5;   // Stop buffer (x ATR)
input double InpMinStop    = 1.0;   // Min stop distance (x ATR)
input double InpMaxRisk    = 2.5;   // Max stop distance (x ATR)
input double InpTargetR    = 2.0;   // Target (R)
input int    InpValidBars  = 12;    // Setup valid for (signal candles)
input int    InpMaxHold    = 72;    // Close trade after (signal candles)
input int    InpHistory    = 1500;  // Candles to analyse (chart timeframe)
input bool   InpTrendFilter = true; // Strategy D: H1 close on trade side of EMA 20 + EMA 20 sloping that way
input bool   InpShowSetup  = true;  // Show setup dots
input bool   InpShowLevels = true;  // Show stop / target lines of the current trade
input bool   InpShowPanel  = true;  // Show status panel
input bool   InpAlerts     = true;  // Pop-up alert on new BUY / SELL
input bool   InpPush       = false; // Push notification to the MT5 phone app

double BuyBuf[], SellBuf[], SetupBuf[], WinBuf[], LossBuf[], EmaBuf[];
double StopBuf[], TgtBuf[];      // stop / target of each entry (read by GoldPulse_StrategyD_EA)

// handles: 0 = H1, 1 = H4, 2 = D1
// Works on any chart timeframe: the signal timeframe is the chart's, and the two higher
// "trend" timeframes keep roughly the H1 / H4 / D1 relationship of the original strategy.
ENUM_TIMEFRAMES TFS[3] = {PERIOD_H1, PERIOD_H4, PERIOD_D1};

void SetTimeframes(ENUM_TIMEFRAMES base)
  {
   TFS[0] = base;
   switch(base)
     {
      case PERIOD_M1:  TFS[1] = PERIOD_M5;  TFS[2] = PERIOD_M30; break;
      case PERIOD_M5:  TFS[1] = PERIOD_M15; TFS[2] = PERIOD_H1;  break;
      case PERIOD_M15: TFS[1] = PERIOD_H1;  TFS[2] = PERIOD_H4;  break;
      case PERIOD_M30: TFS[1] = PERIOD_H2;  TFS[2] = PERIOD_H12; break;
      case PERIOD_H4:  TFS[1] = PERIOD_D1;  TFS[2] = PERIOD_W1;  break;
      default:         TFS[0] = PERIOD_H1;  TFS[1] = PERIOD_H4;  TFS[2] = PERIOD_D1; break;
     }
  }

string TfName(ENUM_TIMEFRAMES tf) { string s = EnumToString(tf); StringReplace(s, "PERIOD_", ""); return s; }
int hE20[3], hE50[3], hE200[3], hAdx[3], hMacd[3], hRsi[3];
int hAtr = INVALID_HANDLE;
datetime lastBar = 0;
bool     firstRun = true;
string   PFX = "GPBS_";

// per-timeframe results (chronological: index 0 = oldest)
struct TFData { datetime t[]; double score[]; double adx[]; int n; int secs; };
TFData TD[3];

//+------------------------------------------------------------------+
int OnInit()
  {
   SetIndexBuffer(0, BuyBuf,   INDICATOR_DATA);
   SetIndexBuffer(1, SellBuf,  INDICATOR_DATA);
   SetIndexBuffer(2, SetupBuf, INDICATOR_DATA);
   SetIndexBuffer(3, WinBuf,   INDICATOR_DATA);
   SetIndexBuffer(4, LossBuf,  INDICATOR_DATA);
   SetIndexBuffer(5, EmaBuf,   INDICATOR_DATA);
   SetIndexBuffer(6, StopBuf,  INDICATOR_CALCULATIONS);
   SetIndexBuffer(7, TgtBuf,   INDICATOR_CALCULATIONS);
   PlotIndexSetInteger(0, PLOT_ARROW, 233);   // up arrow
   PlotIndexSetInteger(1, PLOT_ARROW, 234);   // down arrow
   PlotIndexSetInteger(2, PLOT_ARROW, 159);   // dot
   PlotIndexSetInteger(3, PLOT_ARROW, 252);   // check mark
   PlotIndexSetInteger(4, PLOT_ARROW, 251);   // cross
   for(int p = 0; p < 6; p++)
      PlotIndexSetDouble(p, PLOT_EMPTY_VALUE, EMPTY_VALUE);
   IndicatorSetString(INDICATOR_SHORTNAME, "GoldPulse B/S");

   SetTimeframes((ENUM_TIMEFRAMES)_Period);
   if(TFS[0] != _Period) Print("GoldPulse B/S: unsupported chart timeframe - using H1 / H4 / D1.");
   for(int k = 0; k < 3; k++)
     {
      hE20[k]  = iMA(_Symbol, TFS[k], 20, 0, MODE_EMA, PRICE_CLOSE);
      hE50[k]  = iMA(_Symbol, TFS[k], 50, 0, MODE_EMA, PRICE_CLOSE);
      hE200[k] = iMA(_Symbol, TFS[k], 200, 0, MODE_EMA, PRICE_CLOSE);
      hAdx[k]  = iADX(_Symbol, TFS[k], 14);
      hMacd[k] = iMACD(_Symbol, TFS[k], 12, 26, 9, PRICE_CLOSE);
      hRsi[k]  = iRSI(_Symbol, TFS[k], 14, PRICE_CLOSE);
      if(hE20[k] == INVALID_HANDLE || hE50[k] == INVALID_HANDLE || hE200[k] == INVALID_HANDLE ||
         hAdx[k] == INVALID_HANDLE || hMacd[k] == INVALID_HANDLE || hRsi[k] == INVALID_HANDLE)
         return(INIT_FAILED);
     }
   hAtr = iATR(_Symbol, TFS[0], 14);
   if(hAtr == INVALID_HANDLE)
      return(INIT_FAILED);
   return(INIT_SUCCEEDED);
  }

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   ObjectsDeleteAll(0, PFX);
   Comment("");
  }

//+------------------------------------------------------------------+
double Sign(double x) { return x > 0 ? 1.0 : (x < 0 ? -1.0 : 0.0); }

//+------------------------------------------------------------------+
//| Score every bar of one timeframe (same formula as the app).      |
//+------------------------------------------------------------------+
bool ComputeTF(int k, int count)
  {
   ENUM_TIMEFRAMES tf = TFS[k];
   int avail = Bars(_Symbol, tf);
   if(avail < 260) return(false);
   count = MathMin(count, avail);
   double c[], h[], l[], e20[], e50[], e200[], adx[], pdi[], mdi[], macd[], sig[], rsi[];
   datetime t[];
   ArraySetAsSeries(c, false);
   if(CopyTime(_Symbol, tf, 0, count, t) != count) return(false);
   if(CopyClose(_Symbol, tf, 0, count, c) != count) return(false);
   if(CopyHigh(_Symbol, tf, 0, count, h) != count) return(false);
   if(CopyLow(_Symbol, tf, 0, count, l) != count) return(false);
   if(CopyBuffer(hE20[k], 0, 0, count, e20) != count) return(false);
   if(CopyBuffer(hE50[k], 0, 0, count, e50) != count) return(false);
   if(CopyBuffer(hE200[k], 0, 0, count, e200) != count) return(false);
   if(CopyBuffer(hAdx[k], 0, 0, count, adx) != count) return(false);
   if(CopyBuffer(hAdx[k], 1, 0, count, pdi) != count) return(false);
   if(CopyBuffer(hAdx[k], 2, 0, count, mdi) != count) return(false);
   if(CopyBuffer(hMacd[k], 0, 0, count, macd) != count) return(false);
   if(CopyBuffer(hMacd[k], 1, 0, count, sig) != count) return(false);
   if(CopyBuffer(hRsi[k], 0, 0, count, rsi) != count) return(false);

   ArrayResize(TD[k].t, count);
   ArrayResize(TD[k].score, count);
   ArrayResize(TD[k].adx, count);
   TD[k].n = count;
   TD[k].secs = PeriodSeconds(tf);

   double lastH = EMPTY_VALUE, prevH = EMPTY_VALUE, lastL = EMPTY_VALUE, prevL = EMPTY_VALUE;
   for(int i = 0; i < count; i++)
     {
      // swing pivots (3 bars each side) become known 3 bars later
      int p = i - 3;
      if(p >= 3)
        {
         bool isH = true, isL = true;
         for(int j = p - 3; j <= p + 3; j++)
           {
            if(j == p) continue;
            if(h[j] >= h[p]) isH = false;
            if(l[j] <= l[p]) isL = false;
           }
         if(isH) { prevH = lastH; lastH = h[p]; }
         if(isL) { prevL = lastL; lastL = l[p]; }
        }
      double emaC = ((c[i] > e20[i] ? 1 : -1) + (c[i] > e50[i] ? 1 : -1) + (c[i] > e200[i] ? 1 : -1) + (e20[i] > e50[i] ? 1 : -1)) / 4.0;
      double stC = 0;
      if(prevH != EMPTY_VALUE && prevL != EMPTY_VALUE)
        {
         if(lastH > prevH && lastL > prevL) stC = 1;
         else if(lastH < prevH && lastL < prevL) stC = -1;
        }
      double hist  = macd[i] - sig[i];
      double macdC = 0.5 * Sign(hist) + 0.5 * Sign(macd[i]);
      double rsiC  = rsi[i] > 55 ? 1 : (rsi[i] < 45 ? -1 : 0);
      double diC   = Sign(pdi[i] - mdi[i]);
      TD[k].t[i]     = t[i];
      TD[k].score[i] = 100.0 * (0.30 * emaC + 0.25 * stC + 0.20 * diC + 0.15 * macdC + 0.10 * rsiC);
      TD[k].adx[i]   = adx[i];
     }
   return(true);
  }

//+------------------------------------------------------------------+
//| Last bar of timeframe k that had CLOSED by time `when`.          |
//+------------------------------------------------------------------+
int ClosedIndex(int k, datetime when)
  {
   int lo = 0, hi = TD[k].n - 1, ans = -1;
   while(lo <= hi)
     {
      int m = (lo + hi) / 2;
      if(TD[k].t[m] + TD[k].secs <= when) { ans = m; lo = m + 1; }
      else hi = m - 1;
     }
   return(ans);
  }

int Lbl(double s) { return s >= 40 ? 1 : (s <= -40 ? -1 : 0); }

//+------------------------------------------------------------------+
void HLine(string name, double price, color col, string text)
  {
   string n = PFX + name;
   if(ObjectFind(0, n) < 0)
      ObjectCreate(0, n, OBJ_HLINE, 0, 0, price);
   ObjectSetDouble(0, n, OBJPROP_PRICE, price);
   ObjectSetInteger(0, n, OBJPROP_COLOR, col);
   ObjectSetInteger(0, n, OBJPROP_STYLE, STYLE_DASH);
   ObjectSetString(0, n, OBJPROP_TEXT, text);
   ObjectSetInteger(0, n, OBJPROP_SELECTABLE, false);
  }

//+------------------------------------------------------------------+
//| Per-candle inputs, filled once per new candle                    |
//+------------------------------------------------------------------+
int    gDir[];
double gConf[], gAdx[], gAtr[], gEma[], gSlope[];

struct SimResult
  {
   int    trades, wins;
   double totalR;
   int    state, side, lastSignal, lastSignalBar;
   double zLo, zHi, stopP, tgtP, entryP;
  };

bool TrendOk(int dir, double price, double ema, double slope)
  {
   if(dir == 1)  return price > ema && slope > 0;
   if(dir == -1) return price < ema && slope < 0;
   return false;
  }

//+------------------------------------------------------------------+
//| Replay the rules over closed candles. draw=true fills the plots. |
//+------------------------------------------------------------------+
SimResult Simulate(bool filter, bool draw, int start, int rates_total, const datetime &time[],
                   const double &open[], const double &high[], const double &low[], const double &close[])
  {
   SimResult R;
   R.trades = 0; R.wins = 0; R.totalR = 0; R.state = 0; R.side = 0; R.lastSignal = 0; R.lastSignalBar = -1;
   R.zLo = 0; R.zHi = 0; R.stopP = 0; R.tgtP = 0; R.entryP = 0;
   int    state = 0, side = 0, sigBar = 0, fillBar = 0;
   bool   touched = false;
   double zLo = 0, zHi = 0, stopP = 0, tgtP = 0, entryP = 0, riskMax = 0;
   const double cost = 0.40;                           // spread + commission + slippage per oz (same as the app)

   for(int i = start + 250; i < rates_total - 1; i++)  // closed candles only, after warm-up
     {
      double atr = gAtr[i], ema = gEma[i], pad = atr * 0.3;
      int dir = gDir[i];
      bool done = false;
      if(state == 2)
        {
         bool hitSL = side == 1 ? low[i] <= stopP : high[i] >= stopP;
         bool hitTP = side == 1 ? high[i] >= tgtP : low[i] <= tgtP;
         double exitPx = 0; bool closed = false;
         if(hitSL)      { exitPx = stopP; closed = true; if(draw) LossBuf[i] = side == 1 ? low[i] - pad : high[i] + pad; }
         else if(hitTP) { exitPx = tgtP;  closed = true; if(draw) WinBuf[i]  = side == 1 ? high[i] + pad : low[i] - pad; }
         else if(i - fillBar >= InpMaxHold) { exitPx = close[i]; closed = true; }
         if(closed)
           {
            double risk = MathAbs(entryP - stopP);
            double r = ((exitPx - entryP) * side - cost) / risk;
            R.trades++; if(r > 0) R.wins++; R.totalR += r;
            state = 0; done = true;
           }
        }
      else if(state == 1)
        {
         bool brokeStop = side == 1 ? low[i] <= stopP : high[i] >= stopP;
         if(brokeStop) state = 0;
         else
           {
            if(!touched) touched = side == 1 ? low[i] <= zHi : high[i] >= zLo;
            if(touched)
              {
               bool confirmed = side == 1 ? (close[i] > open[i] && close[i] >= zLo) : (close[i] < open[i] && close[i] <= zHi);
               if(confirmed && filter && !TrendOk(side, close[i], ema, gSlope[i])) confirmed = false;
               if(confirmed)
                 {
                  double risk = side == 1 ? close[i] - stopP : stopP - close[i];
                  if(risk > 0 && risk <= riskMax)
                    {
                     entryP = close[i];
                     tgtP = side == 1 ? close[i] + InpTargetR * risk : close[i] - InpTargetR * risk;
                     fillBar = i; state = 2; done = true;
                     if(draw) { if(side == 1) BuyBuf[i] = low[i] - pad; else SellBuf[i] = high[i] + pad; StopBuf[i] = stopP; TgtBuf[i] = tgtP; }
                     R.lastSignal = side; R.lastSignalBar = i;
                    }
                  else state = 0;
                 }
              }
            if(state == 1 && i - sigBar >= InpValidBars) state = 0;
           }
        }
      if(state == 0 && !done && dir != 0 && gConf[i] >= InpMinConf && gAdx[i] >= InpMinAdx && atr > 0
         && (!filter || TrendOk(dir, close[i], ema, gSlope[i])))
        {
         double ref = dir == 1 ? ema - 0.5 * atr : ema + 0.5 * atr;
         double lo, hi;
         if(dir == 1) { lo = MathMin(close[i], MathMin(ema, ref)); hi = MathMin(close[i], MathMax(ema, ref)); }
         else         { lo = MathMax(close[i], MathMin(ema, ref)); hi = MathMax(close[i], MathMax(ema, ref)); }
         if(hi - lo < 0.2 * atr) { double mid = (hi + lo) / 2; lo = mid - 0.15 * atr; hi = mid + 0.15 * atr; }
         double entry = (lo + hi) / 2;
         double swingH = high[i], swingL = low[i];
         for(int j = i - 9; j < i; j++) { swingH = MathMax(swingH, high[j]); swingL = MathMin(swingL, low[j]); }
         double anchor = dir == 1 ? lo : hi;
         if(dir == 1 && swingL < lo && swingL >= lo - 1.5 * atr) anchor = swingL;
         if(dir == -1 && swingH > hi && swingH <= hi + 1.5 * atr) anchor = swingH;
         double stp = dir == 1 ? MathMin(anchor - InpStopBuf * atr, entry - InpMinStop * atr)
                               : MathMax(anchor + InpStopBuf * atr, entry + InpMinStop * atr);
         if(MathAbs(stp - entry) <= InpMaxRisk * atr)
           {
            side = dir; zLo = lo; zHi = hi; stopP = stp; riskMax = InpMaxRisk * atr;
            touched = false; sigBar = i; state = 1;
            if(draw && InpShowSetup) SetupBuf[i] = side == 1 ? low[i] - pad * 0.5 : high[i] + pad * 0.5;
           }
        }
     }
   R.state = state; R.side = side; R.zLo = zLo; R.zHi = zHi; R.stopP = stopP; R.tgtP = tgtP; R.entryP = entryP;
   return(R);
  }

string StatLine(string name, SimResult &R)
  {
   if(R.trades == 0) return(name + ": no trades yet");
   return(StringFormat("%s: %d trades, win %.0f%%, total %+.1fR (avg %+.2fR)", name, R.trades,
                       100.0 * R.wins / R.trades, R.totalR, R.totalR / R.trades));
  }

//+------------------------------------------------------------------+
int OnCalculate(const int rates_total, const int prev_calculated,
                const datetime &time[], const double &open[], const double &high[],
                const double &low[], const double &close[], const long &tick_volume[],
                const long &volume[], const int &spread[])
  {
   if(rates_total < 300) return(0);
   // recompute only when a new candle opens (all decisions use closed candles)
   if(prev_calculated > 0 && time[rates_total - 1] == lastBar) return(rates_total);

   int h1Count = MathMin(rates_total, InpHistory + 300);
   if(!ComputeTF(0, h1Count) || !ComputeTF(1, 1500) || !ComputeTF(2, 800))
      return(0);                                   // data still loading - try again on next tick
   double atrA[];
   int start = rates_total - h1Count;
   if(CopyBuffer(hAtr, 0, 0, h1Count, atrA) != h1Count) return(0);

   ArrayResize(gDir, rates_total); ArrayResize(gConf, rates_total); ArrayResize(gAdx, rates_total);
   ArrayResize(gAtr, rates_total); ArrayResize(gEma, rates_total); ArrayResize(gSlope, rates_total);
   for(int i = 0; i < rates_total; i++)
     {
      BuyBuf[i] = EMPTY_VALUE; SellBuf[i] = EMPTY_VALUE; SetupBuf[i] = EMPTY_VALUE;
      WinBuf[i] = EMPTY_VALUE; LossBuf[i] = EMPTY_VALUE; EmaBuf[i] = EMPTY_VALUE;
      StopBuf[i] = EMPTY_VALUE; TgtBuf[i] = EMPTY_VALUE;
      gDir[i] = 0; gConf[i] = 0; gAdx[i] = 0; gAtr[i] = 0; gEma[i] = 0; gSlope[i] = 0;
     }

   // ---------------------------------------------------------- per-candle trend engine
   const double k20 = 2.0 / 21.0;
   double ema = close[start];
   int dirNow = 0; double confNow = 0, adxNow = 0;
   for(int i = start; i < rates_total - 1; i++)
     {
      ema = (i == start) ? close[i] : ema + k20 * (close[i] - ema);
      EmaBuf[i] = ema; gEma[i] = ema; gAtr[i] = atrA[i - start];
      gSlope[i] = i - start >= 5 ? ema - gEma[i - 5] : 0;
      datetime closeT = time[i] + PeriodSeconds(TFS[0]);
      int i1 = ClosedIndex(0, closeT), i4 = ClosedIndex(1, closeT), id = ClosedIndex(2, closeT);
      if(i1 < 0) continue;
      double s1 = TD[0].score[i1], a1 = TD[0].adx[i1];
      double s4 = i4 >= 0 ? TD[1].score[i4] : 0.0, sd = id >= 0 ? TD[2].score[id] : 0.0;
      double combo = (0.20 * sd + 0.25 * s4 + 0.25 * s1) / 0.70;
      int dir = 0;
      if(combo >= 30 && Lbl(s1) != -1 && Lbl(s4) != -1) dir = 1;
      else if(combo <= -30 && Lbl(s1) != 1 && Lbl(s4) != 1) dir = -1;
      int d = dir != 0 ? dir : (combo > 0 ? 1 : -1);
      double agree = ((Lbl(sd) == d ? 0.20 : 0.0) + (Lbl(s4) == d ? 0.25 : 0.0) + (Lbl(s1) == d ? 0.25 : 0.0)) / 0.70;
      gDir[i] = dir; gAdx[i] = a1;
      gConf[i] = dir == 0 ? 0 : MathMin(95.0, MathRound(0.5 * MathAbs(combo) + 50.0 * agree));
      dirNow = dir; confNow = gConf[i]; adxNow = a1;
     }

   // ---------------------------------------------------------- replay: compare A and D, draw the chosen one
   SimResult rA = Simulate(false, !InpTrendFilter, start, rates_total, time, open, high, low, close);
   SimResult rD = Simulate(true,  InpTrendFilter,  start, rates_total, time, open, high, low, close);
   SimResult R = InpTrendFilter ? rD : rA;

   // ---------------------------------------------------------- current trade levels
   ObjectsDeleteAll(0, PFX);
   if(InpShowLevels && R.state >= 1)
     {
      HLine("stop", R.stopP, clrTomato, "GoldPulse stop");
      if(R.state == 2) HLine("target", R.tgtP, clrLimeGreen, "GoldPulse target");
      else { HLine("zlo", R.zLo, clrGoldenrod, "GoldPulse zone"); HLine("zhi", R.zHi, clrGoldenrod, "GoldPulse zone"); }
     }

   // ---------------------------------------------------------- alerts (only for a brand-new signal)
   if(!firstRun && R.lastSignalBar == rates_total - 2)
     {
      string msg = StringFormat("GoldPulse %s %s at %.2f  SL %.2f  TP %.2f", R.lastSignal == 1 ? "BUY" : "SELL", _Symbol, R.entryP, R.stopP, R.tgtP);
      if(InpAlerts) Alert(msg);
      if(InpPush) SendNotification(msg);
     }

   // ---------------------------------------------------------- status panel
   if(InpShowPanel)
     {
      string dirTxt = dirNow == 1 ? "BULLISH" : (dirNow == -1 ? "BEARISH" : "NEUTRAL");
      string stTxt = R.state == 2 ? StringFormat("%s OPEN  entry %.2f  SL %.2f  TP %.2f", R.side == 1 ? "BUY" : "SELL", R.entryP, R.stopP, R.tgtP)
                   : R.state == 1 ? StringFormat("%s setup - wait for zone %.2f-%.2f + H1 close  (SL %.2f)", R.side == 1 ? "BUY" : "SELL", R.zLo, R.zHi, R.stopP)
                   : "No setup - wait";
      Comment(StringFormat("GoldPulse B/S  (%s signals, trend from %s + %s)   showing strategy %s\nDirection: %s   Confidence: %s   %s ADX: %.1f\nStatus: %s\n\nBacktest on this chart (last %d candles, after costs):\n  %s\n  %s\nEducational - not financial advice. Trade demo first.",
                           TfName(TFS[0]), TfName(TFS[1]), TfName(TFS[2]), InpTrendFilter ? "D (trend filter)" : "A",
                           dirTxt, dirNow == 0 ? "-" : StringFormat("%.0f/100", confNow), TfName(TFS[0]), adxNow, stTxt,
                           rates_total - 1 - start - 250, StatLine("A (old)        ", rA), StatLine("D (trend filter)", rD)));
     }

   lastBar = time[rates_total - 1];
   firstRun = false;
   return(rates_total);
  }
//+------------------------------------------------------------------+
