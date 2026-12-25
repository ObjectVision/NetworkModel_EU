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


def current_pin_log_paths(kind, name, fn, members=None):
    """pin_log_paths without the logs that are older than the sweep they pinned: the area's
    own logs/sweep_<name>_<FUNC>.log, or for a group the newest sweep log of its regions
    (members). A sweep run again after the pin run has a new frontier, so the pin log's rows
    and summary belong to the old one; doc/build_deck_data.py skips such a log too (with a
    warning). cross_pin_tasks.py and frontier_metrics.py use this, so the next pin round and
    the summary rest on the rows that deck_data.json holds."""
    sweeps = [os.path.join(ROOT, "logs", f"sweep_{m}_{fn}.log") for m in (members or [name])]
    t = max((os.path.getmtime(s) for s in sweeps if os.path.exists(s)), default=0.0)
    return [p for p in pin_log_paths(kind, name, fn) if os.path.getmtime(p) > t]
