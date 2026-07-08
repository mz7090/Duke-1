"""
Duke Dantalion - Monte Carlo Validation
=========================================
Reads the CSV trade log produced by TradeLogger.mqh
(DukeDantalion_TradeLog_<symbol>_<magic>.csv) and answers the question
a single backtest curve CANNOT answer on its own:

    "If my trades had happened in a different order, how bad could
     my drawdown have gotten, and what's the chance I would have
     breached the prop-firm Max Loss limit?"

Usage:
    python monte_carlo_analysis.py path/to/DukeDantalion_TradeLog_XAUUSD_991100.csv \
        --starting-balance 100000 --max-loss-pct 10 --sims 5000

Notes:
- Only rows with IsPartial == FINAL are used as one "trade" (TP1 partial
  rows are excluded so a single position isn't double counted). If you
  want partials included in P&L, use --include-partials.
- This resamples the ORDER of your actual historical trade results, not
  the market itself - it is not a market simulator. It answers "given
  this exact set of trade outcomes, how much did trade sequencing alone
  affect my drawdown/breach risk", which is exactly what prop-firm
  planning needs.
"""

import argparse
import sys
import numpy as np
import pandas as pd


def load_trades(csv_path: str, include_partials: bool) -> pd.DataFrame:
    df = pd.read_csv(csv_path)
    if not include_partials and "IsPartial" in df.columns:
        df = df[df["IsPartial"] == "FINAL"]
    if df.empty:
        sys.exit("No trades found in the log after filtering. "
                  "Run the EA longer or pass --include-partials.")
    return df


def run_monte_carlo(profits: np.ndarray, starting_balance: float,
                     max_loss_pct: float, sims: int, seed: int = 42):
    rng = np.random.default_rng(seed)

    max_dd_pct = np.zeros(sims)
    final_balance = np.zeros(sims)
    breached_max_loss = np.zeros(sims, dtype=bool)

    max_loss_floor = starting_balance * (1 - max_loss_pct / 100.0)

    for s in range(sims):
        order = rng.permutation(profits)
        equity_curve = starting_balance + np.cumsum(order)
        running_peak = np.maximum.accumulate(
            np.concatenate(([starting_balance], equity_curve))
        )[1:]
        drawdown_pct = (running_peak - equity_curve) / running_peak * 100.0

        max_dd_pct[s] = drawdown_pct.max()
        final_balance[s] = equity_curve[-1]
        breached_max_loss[s] = equity_curve.min() <= max_loss_floor

    return max_dd_pct, final_balance, breached_max_loss


def main():
    ap = argparse.ArgumentParser(
        description="Monte Carlo trade-order resampling for prop-firm risk validation")
    ap.add_argument("csv_path", help="Path to DukeDantalion_TradeLog_*.csv")
    ap.add_argument("--starting-balance", type=float, default=100000.0)
    ap.add_argument("--max-loss-pct", type=float, default=10.0)
    ap.add_argument("--sims", type=int, default=5000)
    ap.add_argument("--include-partials", action="store_true")
    args = ap.parse_args()

    df = load_trades(args.csv_path, args.include_partials)
    profits = df["Profit"].to_numpy(dtype=float)

    print(f"Loaded {len(profits)} trades from {args.csv_path}")
    print(f"Historical win rate: {(profits > 0).mean() * 100:.1f}%")
    print(f"Historical total P&L: {profits.sum():.2f}")
    if "RMultiple" in df.columns:
        print(f"Historical avg R-multiple: {df['RMultiple'].mean():.2f}")
    print()

    max_dd_pct, final_balance, breached = run_monte_carlo(
        profits, args.starting_balance, args.max_loss_pct, args.sims
    )

    print(f"=== Monte Carlo results over {args.sims} reshuffles ===")
    print(f"Max drawdown - median:   {np.median(max_dd_pct):.2f}%")
    print(f"Max drawdown - 95th pct: {np.percentile(max_dd_pct, 95):.2f}%  <-- plan for this, not the average")
    print(f"Max drawdown - worst:    {max_dd_pct.max():.2f}%")
    print()
    print(f"Probability of breaching Max Loss Limit ({args.max_loss_pct:.1f}%): "
          f"{breached.mean() * 100:.2f}%")
    print()
    print(f"Final balance - median:  {np.median(final_balance):.2f}")
    print(f"Final balance - 5th pct: {np.percentile(final_balance, 5):.2f}  <-- bad-luck scenario")
    print()
    print("Interpretation:")
    if breached.mean() > 0.05:
        print("  -> Breach probability above 5% is high for a prop-firm challenge.")
        print("     Consider lowering risk-per-trade or tightening the confluence")
        print("     score threshold (InpMinConfluenceScore) before running this live.")
    else:
        print("  -> Breach probability is low based on this trade sample.")
        print("     Still treat this as a lower bound: the sample only reflects")
        print("     market conditions actually seen during logging.")
    print()
    print("NOTE: Daily Loss Limit breach probability is NOT computed here because")
    print("Monte Carlo reshuffling destroys real trade dates/grouping. For a true")
    print("daily-loss breach estimate, rely on MT5 Strategy Tester itself: the")
    print("EA's own PropFirmGuard logic runs tick-by-tick during backtest too,")
    print("so a backtest report already reflects real daily-loss enforcement.")


if __name__ == "__main__":
    main()
