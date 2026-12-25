# Input of pin_cross.jl: doc/cross_pin_tasks.tsv, from doc/deck_data.json.
#
# Per sweep front (area x function): the diagonal as doc/frontier_metrics.py draws it,
# B = today's (locations, travel) and C = (locations of S2, travel of S1), and every row of
# the area's frontier (w, λ, sum_y, relax, n_open, multi). Per country that the deck shows as
# the sum of its NUTS-1 regions (build_deck_data.AGGREGATES): its diagonal and its regions.
# Areas are named as in the logs (the direct Poland sweep, "Poland_sweep" in the deck, is
# "Poland"; the sum of its regions is the group "Poland").
#
# Rows of logs/pin_<area>_<FUNC>.log (and of a second round in logs/pin_round2/, pin_logs.py)
# that deck_data.json does not hold yet are merged in (and the country sums rebuilt from them),
# so a second pass of pin_cross.jl continues from the first even before build_deck_data.py has
# been run again.
#
# Usage: python doc/cross_pin_tasks.py            writes doc/cross_pin_tasks.tsv and prints the
#                                                   current bracket of every crossing
import os, sys, json, csv
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import frontier_metrics as fm
_stdout = sys.stdout                       # frontier_metrics and build_deck_data both rewrap stdout
import build_deck_data as bdd
import pin_logs

ROOT = os.path.dirname(HERE)
DEST = os.path.join(HERE, "cross_pin_tasks.tsv")


def logname(region):
    return "Poland" if region == "Poland_sweep" else region


def merged_entries():
    data = json.load(open(os.path.join(HERE, "deck_data.json"), encoding="utf-8"))
    regions = [e for e in data if not e.get("aggregated_from")]
    added = 0
    for e in regions:
        for fn, fd in e["func"].items():
            for p in pin_logs.current_pin_log_paths("pin", logname(e["region"]), fn):   # every round, first round first
                _, prow, _ = bdd.parse(p)
                have = {round(r["w"], 9) for r in fd["rows"]}
                new = [r for r in prow if round(r["w"], 9) not in have]
                fd["rows"] = sorted(fd["rows"] + new, key=lambda r: r["w"])
                added += len(new)
    by = {e["region"]: e for e in regions}
    aggs = []
    for name, parts in bdd.AGGREGATES.items():
        if all(p in by for p in parts):
            entry = {"region": name, "aggregated_from": parts, "func": {}}
            for fn in fm.FUNCS:
                fd = bdd.aggregate_group([by[p] for p in parts], fn)
                if fd:
                    entry["func"][fn] = fd
            aggs.append(entry)
    return regions, aggs, added


def main():
    regions, aggs, added = merged_entries()
    lines = [["rec", "name", "func", "a", "b", "c", "d", "e", "f"]]
    report = []
    for e in regions:
        area = logname(e["region"])
        for fn in fm.FUNCS:
            fd = e["func"].get(fn)
            if not fd:
                continue
            m = fm.metrics_for(fd["baseline"], fd["rows"])
            if not m or not m["cross"]:
                report.append((area, fn, "no crossing"))
                continue
            lines.append(["front", area, fn, repr(float(m["B"][0])), repr(float(m["B"][1])),
                          repr(float(m["corner"][0])), repr(float(m["corner"][1]))])
            for r in fd["rows"]:
                if r.get("sum_y") is None or r.get("relax") is None:
                    continue
                lines.append(["row", area, fn, repr(r["w"]), repr(r["lam"]), repr(r["sum_y"]), repr(r["relax"]),
                              str(int(r["n_open"])), repr(r["multi"])])
            report.append((area, fn, m))
    for e in aggs:
        for fn in fm.FUNCS:
            fd = e["func"].get(fn)
            if not fd:
                continue
            m = fm.metrics_for(fd["baseline"], fd["rows"])
            if not m or not m["cross"]:
                report.append((e["region"] + " (sum)", fn, "no crossing"))
                continue
            lines.append(["group", e["region"], fn, repr(float(m["B"][0])), repr(float(m["B"][1])),
                          repr(float(m["corner"][0])), repr(float(m["corner"][1])),
                          " ".join(logname(p) for p in e["aggregated_from"])])
            report.append((e["region"] + " (sum)", fn, m))
    with open(DEST, "w", encoding="utf-8", newline="") as fh:
        for ln in lines:
            fh.write("\t".join(ln) + "\n")
    n_front = sum(1 for ln in lines if ln[0] == "front")
    n_group = sum(1 for ln in lines if ln[0] == "group")
    print(f"wrote {DEST}: {n_front} area fronts, {n_group} country fronts" +
          (f"; {added} rows merged from logs/pin_*.log" if added else ""), file=_stdout, flush=True)
    for area, fn, m in report:
        if isinstance(m, str):
            print(f"  {area:16} {fn:8} {m}", file=_stdout, flush=True)


if __name__ == "__main__":
    main()
