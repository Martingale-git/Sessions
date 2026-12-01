# AGENTS.md

This workspace contains the independent Sessions session-momentum EA.

## Primary entry points

- Main EA: [Sessions.mq5](Sessions.mq5)
- Session history/statistics: [Include/SessionsStats.mqh](Include/SessionsStats.mqh)
- Risk and sizing: [Include/SessionsRisk.mqh](Include/SessionsRisk.mqh)
- Strategy contract: [README.md](README.md)

## Philosophy

- Keep the strategy simple enough to explain as one page.
- A session has one decision: rank, enter, manage, re-enter once, or close.
- Prefer explicit state and direct code over frameworks, abstractions, and
  speculative flexibility.
- Do not add indicators, entry models, filters, or management modes without a
  measured requirement.
- Preserve readability: small functions, descriptive names, shallow nesting,
  and comments only for non-obvious market logic.
- Keep files focused. If a file grows too large, split only cohesive market,
  statistics, execution, or management responsibilities; do not create one
  helper per line.
- Never import Pepper at runtime. Sessions must compile and run independently.
- Inherit trading discipline and proven ideas from Pepper, not its momentum,
  Fibonacci, microstructure, or display complexity.

## Immutable strategy flow

1. Build complete historical session statistics.
2. Identify the active broker-clipped session.
3. At the configured delay, rank eligible symbols by normalized ATR.
4. Enter only with the session percentage-change direction.
5. Check spread, expected reward, risk sizing, margin, and loss limits.
6. Manage stop, reversal, range extension, trail, and session close.
7. Allow at most the configured limited re-entry after the cooldown.

## Trading disciplines

- Closed-bar data is required for momentum-flip confirmation. Do not replace it
  with a tick-level sign change.
- The 60th percentile is the expected session range benchmark, not a fixed TP.
- Let good trades run with a trail after the benchmark is reached.
- Re-entry is delayed, limited, and disabled near session close.
- Preserve broker SL, daily-loss, drawdown, stale-feed, spread-cost, margin-cap,
  machine-gun, and flat-deadline protections.
- Fail closed when session history, quotes, symbol properties, or risk
  calculations are unavailable or invalid.
- Do not silently turn an error into a no-trade result: log actionable context.

## Change workflow

1. Read the affected code and `README.md` before changing strategy behavior.
2. Make the smallest coherent change.
3. Update the strategy notes when inputs, thresholds, exits, or risk behavior
   change.
4. Compile with `tools\windows\compile.ps1`.
5. Run the smallest relevant Strategy Tester pass with
   `tools\windows\run_tester.ps1`.
6. Report errors, warning count, trades, final balance, profit, and the main
   rejection/exit causes. Do not claim a result without report evidence.

## MQL5 compatibility

Use https://www.mql5.com/en/docs as the authoritative API reference. Confirm
array ordering, broker-time conversion, order filling, margin/profit
calculation, and Strategy Tester multi-symbol behavior for affected changes.
