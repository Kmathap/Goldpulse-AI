# GoldPulse BUY / SELL indicator for TradingView

`GoldPulse_Buy_Sell.pine` shows GoldPulse strategy A's BUY and SELL signals on any
TradingView gold chart, with stop / target lines, a status panel and alerts.

## Add it to TradingView (PC – needed once)
1. Open tradingview.com → a chart → symbol **XAUUSD** (e.g. OANDA:XAUUSD).
2. Set the timeframe to **1 hour (1h)**.
3. At the bottom click **Pine Editor**, delete everything in it.
4. Copy all of `GoldPulse_Buy_Sell.pine` and paste it in.
5. Click **Save** (name it "GoldPulse B/S"), then **Add to chart**.

The indicator is now in your account and also appears in the TradingView phone app
(Indicators → My scripts).

## Phone alerts
Right-click the chart (or the clock icon) → **Create alert** → Condition:
**GoldPulse B/S → GoldPulse BUY** (repeat for SELL). Choose "Once per bar close".

## What you see
- ▲ **BUY** / ▼ **SELL** – entry after an H1 confirmation close (strategy A)
- gold dot – setup found, waiting for price to reach the zone
- red / green dashed lines – stop-loss and target (2R)
- ✓ / ✗ – target or stop hit
- panel (top right) – direction, confidence, H1 ADX, current status

## Honest notes
- It is an approximation of the GoldPulse app's rules (support/resistance handling is
  simplified) and TradingView's gold price differs a few dollars from GoldPulse's feed,
  so signals are close but not identical. The GoldPulse journal is the official record.
- Signals appear only on closed candles – they do not repaint.
- Strategy A is still being tested (see the Signal journal). Use demo only until it has
  20–30 trades with a positive result. Educational – not financial advice.
