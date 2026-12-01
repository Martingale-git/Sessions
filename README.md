# Sessions EA

Independent MQL5 Expert Advisor for trading the strongest live session moves.
It does not include or load Pepper modules at runtime.

## Strategy

1. Track Tokyo, London, New York, and Sydney as non-overlapping GMT sessions.
2. At five minutes after a session opens, normalize each instrument's live M1
   session ATR by its median from the last 30 complete matching sessions.
3. At the configured entry minute, require the session move to exceed its
   historical same-direction percentile. The percentile starts disabled (`0`)
   for backward compatibility.
4. Enter the top three eligible instruments in the direction of the current
   session percentage change.
5. Close on a confirmed momentum reversal:
   - default: two closed M1 bars against the position plus 0.25 ATR retracement;
   - 24-hour aligned: three bars plus 0.50 ATR;
   - 24-hour and 7-day aligned: four bars plus 0.75 ATR.
6. After a reversal close, wait five minutes before a possible re-entry. Re-entry
   requires at least ten minutes left in the session and is capped at two trades
   per symbol per session.
7. Use the 60th percentile of the last 30 complete same-session high-low ranges
   as the extension benchmark. Reaching it activates an ATR trail; it does not
   impose a fixed take-profit.
8. Close at session end or the Friday flat deadline.

## Risk controls

- Risk-based lot sizing targeting the configured USD loss at the ATR stop.
- Broker stop-loss on entry when enabled.
- Spread-cost cap and minimum 3:1 expected session move to spread-cost ratio.
- Projected margin cap.
- Daily-loss block and equity drawdown shutdown.
- Stale-feed, machine-gun, one-position-per-symbol, and end-of-session controls.
- Close-only exits still execute after entries are blocked.

## Statistical entry gate

For every complete historical matching session, Sessions records the absolute
move after the configured entry delay, separated into positive and negative
samples. The current move must be at least the selected percentile of the
same-direction history. A value of `0` disables the gate; `60`, for example,
requires an entry-time move larger than 60% of comparable historical moves.
If either direction has too few samples, that direction fails closed.

## Compilation

From this project directory:

```powershell
powershell -ExecutionPolicy Bypass -File tools\windows\compile.ps1
```

The script writes the MetaEditor result to `logs\compile_latest.log`.

## Strategy Tester

Run the baseline backtest from this project directory:

```powershell
powershell -ExecutionPolicy Bypass -File tools\windows\run_tester.ps1
```

The default run uses the previous calendar month, `BTCUSD` M1 as the tester
chart, every tick based on real ticks, and a USD 50,000 deposit. Sessions still
selects quotes and history for all four configured symbols.

For a focused range:

```powershell
powershell -ExecutionPolicy Bypass -File tools\windows\run_tester.ps1 `
  -From 2026.10.20 -To 2026.10.25
```

To run a genetic parameter search and maximize tester P&L:

```powershell
powershell -ExecutionPolicy Bypass -File tools\windows\run_tester.ps1 `
  -From 2026.11.16 -To 2026.11.22 -Optimize
```

Run an out-of-sample check with the selected staying-power profile:

```powershell
powershell -ExecutionPolicy Bypass -File tools\windows\run_tester.ps1 `
  -From 2026.11.23 -To 2026.11.29 `
  -Set tools\tester\Sessions-staying.set
```

The tester writes:

- `logs\tester_latest.log` for EA and agent output.
- `logs\tester.ini` for the exact run configuration.
- `logs\sessions_tester_report.htm` plus report charts.
- `logs\optimization_latest.csv` for optimization passes, best first.

The current optimization set varies entry delay, entry-noise threshold,
statistical entry-move percentile, and reversal distance. Stop, sizing, and
risk protections remain fixed.

## Operating notes

- Start with the tester, then use the same `.set` profile on a demo account.
- `SessionAtrScore` is deliberately dimensionless: live session ATR percentage
  divided by historical same-session ATR percentage. This prevents price scale
  from deciding the ranking.
- Reversals are close signals. A reversal is not a same-tick reverse order.
- A trade aligned with the 24-hour move receives more room. Alignment with both
  24-hour and seven-day moves receives the most room.
- The expected session range is an activation threshold for a trail, not a
  fixed profit cap.
- Historical data failures, absent symbol schedules, invalid broker properties,
  or insufficient session samples block that symbol rather than substituting a
  default.

## Test interpretation

Judge a run by net profit, profit factor, maximum balance/equity drawdown,
trade count, spread-cost rejections, stop quality, and whether reversals or
session-close exits dominate. A profitable run with too few trades is not
enough evidence to raise risk or enable live trading.

## Baseline test: November 2026

Run on 2026.11.01 through 2026.11.30, BTCUSD M1, every tick based on real
ticks, USD 50,000 deposit:

| Metric | Result |
| --- | ---: |
| History quality | 100% real ticks |
| Trades | 238 |
| Win rate | 27.31% |
| Short win rate | 30.09% |
| Long win rate | 24.80% |
| Net profit | -$3,195.11 |
| Final balance | $46,804.89 |
| Gross profit / loss | $3,639.12 / -$6,834.23 |
| Profit factor | 0.53 |
| Expected payoff | -$13.42 |
| Maximum drawdown | 6.39% |
| Recovery factor | -1.00 |
| Sharpe ratio | -5.00 |

This is a valid infrastructure test, not a viable baseline strategy. The
EA-managed exit log contained 69 early reversal exits, 25 24-hour-aligned
exits, 20 24-hour-and-7-day-aligned exits, and 19 spread-expansion exits.
There were no logged ATR-stop or session-close closes because broker-side
stops account for stop exits and completed trades did not reach session close
in this period. A substantial portion of attempted entries was blocked by
the intended USD spread-cost discipline.

Do not infer live readiness from this run. The first research questions are
whether the entry noise threshold is too small, the reversal confirmation is
too fast, and the two closed-bar criterion re-enters in normal M1 noise too
often. Compare controlled parameter changes one at a time rather than
optimizing all inputs simultaneously.

## One-week staying-power optimization

Genetic search over 2026.11.16 through 2026.11.22, every tick based on real
ticks:

| Parameter | Current | Best weekly pass |
| --- | ---: | ---: |
| EntryNoiseAtrFraction | 0.05 | 0.65 |
| ReversalBars | 2 | 3 |
| ReversalAtrFraction | 0.25 | 0.25 |
| TrailAtrFraction | 0.50 | 1.00 |

Best result: **-$103.65 net P&L**, 66 trades, profit factor 0.94, expected
payoff -$1.57, equity drawdown 1.89%, and Sharpe ratio -3.80. This is an
improvement toward breakeven, but no profitable pass was found in 125 genetic
results. Do not promote these values to defaults from an in-sample week alone.

Some initial passes were rejected because the experimental reversal bar range
could exceed fixed aligned-reversal thresholds. The tester profile now keeps
the experimental range valid. Validation must use a different calendar week
before these values can be considered robust.

### Out-of-sample rejection

The best weekly parameters were checked on 2026.11.23 through 2026.11.29:

| Metric | Result |
| --- | ---: |
| Net profit | -$580.82 |
| Final balance | $49,419.18 |
| Trades | 52 |
| Profit factor | 0.67 |
| Expected payoff | -$11.17 |
| Maximum equity drawdown | 1.79% |
| Recovery factor | -0.65 |
| Sharpe ratio | -5.00 |

The combination is therefore rejected and the original strategy defaults remain
unchanged. Staying longer alone is not enough; the next research step should
improve entry quality or reduce reversal re-entry cost rather than widening
exits again.

## Delayed statistical-entry experiment

The explicit 10-minute / 60th-percentile proposal was tested on
2026.11.16 through 2026.11.22 and lost $549.70 across 42 trades
(profit factor 0.51).

A 123-pass search then found profitable in-sample timing results. The best pass
used a 15-minute entry delay and 0.65 ATR noise threshold, but did not use the
statistical percentile:

| Metric | Best overall | Best with percentile gate |
| --- | ---: | ---: |
| Delay | 15 minutes | 15 minutes |
| Momentum percentile | 0 (off) | 20th |
| Reversal ATR | 0.50 | 0.25 |
| Net profit | $472.09 | $409.77 |
| Profit factor | 1.40 | 1.43 |
| Trades | 46 | 40 |
| Equity drawdown | 0.82% | 0.77% |

Neither profile validated on the next week, 2026.11.23 through 2026.11.29:

| Metric | Ungated 15-minute | 20th-percentile gate |
| --- | ---: | ---: |
| Net profit | -$618.78 | -$299.01 |
| Profit factor | 0.61 | 0.76 |
| Trades | 56 | 48 |
| Equity drawdown | 2.18% | 1.64% |

The percentile gate cut the out-of-sample loss by roughly half, but neither
profile is promotable. Defaults remain unchanged. The next controlled test
should focus on tightening the significance gate while reducing re-entry
frequency, rather than treating 15 minutes alone as an established edge.
