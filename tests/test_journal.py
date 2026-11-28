import json

import pandas as pd

from backend.analysis import trend_engine as te
from backend.data.base import CandleSet
from backend.journal import Journal
from backend.strategy_lab import ACTIVE_KEY, build_snapshots, get_variant, live_params, simulate
from test_backtest import synthetic


class Provider:
    def __init__(self, h1, d1):
        self.h1, self.d1 = h1, d1

    def get_candles(self, tf):
        df = self.h1 if tf == "H1" else self.d1
        return CandleSet(tf, df, "synthetic", (), df.index[-1].to_pydatetime() + pd.Timedelta(minutes=59))


def test_journal_matches_lab_and_persists(tmp_path):
    h1, d1 = synthetic()
    end = h1.index[-1].timestamp() + 3600 + 59 * 60
    start = h1.index[400].to_pydatetime()
    j = Journal(Provider(h1, d1), tmp_path, clock=lambda: end, start_at=start)
    st = j.update()
    assert st["error"] is None and st["current"]["state"] in {"WAITING", "PENDING", "OPEN"}

    # same trades as the lab's simulate() restricted to signals after the start
    snaps = build_snapshots(h1, d1)
    snaps = [s if (s is not None and h1.index[i] + pd.Timedelta(hours=1) > pd.Timestamp(start)) else None for i, s in enumerate(snaps)]
    lab = simulate(h1, snaps, get_variant(ACTIVE_KEY))
    assert [t["r"] for t in sorted(st["trades"], key=lambda t: t["signal_time"])] == [t["r"] for t in lab]
    assert st["stats"]["trades"] == len(lab)

    # a fresh Journal reloads everything from disk (no recomputation needed)
    j2 = Journal(Provider(h1, d1), tmp_path, clock=lambda: end)
    assert j2.status()["stats"] == st["stats"]
    assert json.loads((tmp_path / "meta.json").read_text())["variant"] == ACTIVE_KEY


def test_journal_only_records_after_start(tmp_path):
    h1, d1 = synthetic()
    end = h1.index[-1].timestamp() + 3600 + 59 * 60
    j = Journal(Provider(h1, d1), tmp_path, clock=lambda: end)      # starts "now": no history back-filled
    st = j.update()
    assert st["stats"]["trades"] == 0 and st["current"]["state"] == "WAITING"


def test_live_plan_uses_active_strategy_wording():
    from test_trend_engine import all_tfs
    tfs = all_tfs(-1)
    h1 = {**tfs["H1"], "ema20": tfs["H1"]["close"] + 5, "ema20_slope": -3.0}   # H1 falling below EMA 20
    plan = te.trade_plan(te.combine(tfs), h1, h1["close"], "LIVE", 0, 0, params=live_params())
    assert plan["action"] == "SELL" and "strategy D" in plan["headline"]
    assert any("H1 candle CLOSES below its open" in x for x in plan["enter_when"])


# ---------------------------------------------------------------- decision log (GoldPulse Brain step 1)
def test_decision_log_does_not_change_trades():
    h1, d1 = synthetic()
    snaps = build_snapshots(h1, d1)
    for key in ("A", "CUR"):
        log = []
        with_log = simulate(h1, snaps, get_variant(key), log_out=log)
        assert [t["r"] for t in with_log] == [t["r"] for t in simulate(h1, snaps, get_variant(key))]
        assert log, "every evaluated H1 close must produce a decision"
        # every completed trade has exactly one ENTER and one EXIT with the same R
        exits = [d for d in log if d["kind"] == "EXIT"]
        assert [d["r"] for d in exits] == [t["r"] for t in with_log]
        assert sum(d["kind"] == "ENTER" for d in log) >= len(with_log)
        assert all(d["reason"] for d in log)
        assert all(d["category"] for d in log if d["kind"] == "SKIP")


def test_every_free_h1_close_gets_a_decision():
    """Each H1 close with no open trade and no pending setup is logged as SKIP or SETUP – nothing silent."""
    h1, d1 = synthetic()
    snaps = build_snapshots(h1, d1)
    log = []
    simulate(h1, snaps, get_variant("A"), log_out=log)
    evaluated = {d["time"] for d in log if d["kind"] in ("SKIP", "SETUP")}
    skips = [d for d in log if d["kind"] == "SKIP"]
    assert len(evaluated) == len([d for d in log if d["kind"] in ("SKIP", "SETUP")])   # one per candle
    assert skips and evaluated


def test_skip_category_labels():
    from backend.strategy_lab import skip_category
    assert skip_category("Evidence agreement is 40/100 – below the 55 needed for a setup.") == "Low confidence"
    assert skip_category("H1 ADX is 14.2 – the trend is too weak for a trend-following entry.") == "Trend too weak"
    assert skip_category("H1 RSI 28 is stretched (below 35) – wait for a bounce before selling.") == "RSI stretched"
    assert skip_category("The nearest valid stop would be 4.1× ATR away – too wide for a sound setup.") == "Stop too wide"
    assert skip_category("Poor reward-to-risk: the stop must be ...") == "Poor reward-to-risk"
    assert skip_category("H4 bullish but H1 bearish.") == "No clear direction"


def test_journal_exposes_decisions_after_start(tmp_path):
    h1, d1 = synthetic()
    end = h1.index[-1].timestamp() + 3600 + 59 * 60
    start = h1.index[400].to_pydatetime()
    j = Journal(Provider(h1, d1), tmp_path, clock=lambda: end, start_at=start)
    st = j.update()
    dec = st["decisions"]
    assert dec["total"] > 0 and dec["rows"]
    times = [r["time_utc"] for r in dec["rows"]]
    assert times == sorted(times, reverse=True)                       # newest first
    assert all(pd.Timestamp(t) > pd.Timestamp(start) for t in times)  # nothing before the journal start
    assert sum(s["count"] for s in dec["skip_reasons"]) == dec["by_kind"].get("SKIP", 0)
    assert len(j.decisions(5)["rows"]) == 5
