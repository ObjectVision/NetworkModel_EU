# Where the logs of pin_cross.jl are (issue #48). The first round is in logs/, a second round
# in logs/pin_round2/: pin_cross.jl with PIN_GROUP_ONLY=1 and PIN_OUT_DIR=logs/pin_round2, which
# pins only a country's front. doc/build_deck_data.py merges the rows of every round,
# doc/cross_pin_tasks.py merges them into the next round's tasks, and doc/frontier_metrics.py
# takes a front's summary from the latest round that pinned that front.
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PIN_LOG_DIRS = [os.path.join(ROOT, "logs"), os.path.join(ROOT, "logs", "pin_round2")]


def pin_log_paths(kind, name, fn):
    """The existing logs of one front, first round first; kind is "pin" (an area) or
    "pingroup" (a country summed from its NUTS-1 regions)."""
    paths = (os.path.join(d, f"{kind}_{name}_{fn}.log") for d in PIN_LOG_DIRS)
    return [p for p in paths if os.path.exists(p)]
