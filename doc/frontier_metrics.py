# Round-1 frontier metrics from doc/deck_data.json (no new solves).
#
# Per region x {LINEAR, LOGISTIC}, using the realized multistart frontier
# (x = n_open facilities, y = multistart travel cost) and the baseline point
# B = (cells, cost):
#   S1   = (B_x, S1_y)   S1_y = min travel at the baseline facility count      (vertical drop)
#   S2   = (S2_x, B_y)   S2_x = min count at the baseline travel               (horizontal drop)
#   corner C = (S2_x, S1_y)                                                    (opposite rect corner)
#   rect_area = (B_x - S2_x) * (B_y - S1_y)        RAW units (facilities x travel-cost)
#   diag = segment B -> C; cross = diag ∩ frontier  (the balanced-improvement point)
#   lambda_cross = the λ of the LP frontier at the crossing's count (real EUR, λ = w·FACILITY_MIN_COSTS)
#
# The geometry is interpolated linearly between the two bracketing frontier
# points (chord interpolation). Convexity ⇒ chords slightly OVER-estimate the
# true frontier, so S1_y/rect_area are mild upper bounds — stated, not hidden.
#
# lambda_cross (since 23 Dec 2026): P and Q are the two LP solutions around the crossing's
# count (by the LP count sum_y; the multistart opens round(sum_y)), and lambda_cross is the λ
# at which they cost the same, (relax_Q - relax_P) / (sum_y_P - sum_y_Q): the slope of the
# LP frontier between them. When P and Q are neighbours on the LP frontier that is exactly
# the λ at the crossing; otherwise the true λ lies between their own λ's (lambda_band).
# pin_cross.jl narrows P and Q around every crossing and confirms neighbours where it can;
# its logs (logs/pin_<area>_<FUNC>.log, logs/pingroup_<country>_<FUNC>.log, and a second round
# in logs/pin_round2/, see pin_logs.py) set lambda_exact.
# For a country summed from its NUTS-1 regions only the w's every region solved count for P
# and Q (the deck interpolates the regions at the other w's). lambda_cross_interp keeps the
# earlier rule: w interpolated linearly between the two frontier points around the crossing.
# `bracketed` flags say whether the swept range actually spans the target;
# unbracketed S1/S2 are exactly what Round 2 / the Belgium-FRI high-λ runs fix.
#
# Writes doc/frontier_metrics_interp1.json (+ .csv) and prints a table.
import os, json, csv, sys, io
import pin_logs

sys.stdout = io.TextIOWrapper(sys.stdout.buffer, encoding="utf-8")
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FACILITY_MIN_COSTS = 100000
FUNCS = ["LINEAR", "LOGISTIC"]


def pareto_frontier(rows):
    """Lower-left Pareto envelope of (n_open, multi) points: keep a point only
    if no other has both >= count and <= travel. Returns list sorted by count
    ascending, travel descending — a monotone decreasing staircase."""
    pts = [(r["n_open"], r["multi"], r["w"]) for r in rows
           if r.get("n_open") and r.get("multi")]
    # dedup by count, keep the cheapest travel per count
    best = {}
    for x, y, w in pts:
        if x not in best or y < best[x][0]:
            best[x] = (y, w)
    pts = sorted(((x, y, w) for x, (y, w) in best.items()))
    # enforce monotone-decreasing travel as count rises (drop dominated)
    env = []
    for x, y, w in pts:
        while env and y >= env[-1][1]:   # this count is cheaper-or-equal ⇒ prior dominated
            env.pop()
        env.append((x, y, w))
    return env  # sorted by count ascending, travel strictly decreasing


def interp_y_at_x(env, x0):
    """Travel at count x0 by linear interpolation; (val, bracketed)."""
    xs = [p[0] for p in env]
    if x0 <= xs[0]:
        return env[0][1], (x0 == xs[0])
    if x0 >= xs[-1]:
        return env[-1][1], (x0 == xs[-1])
    for a, b in zip(env, env[1:]):
        if a[0] <= x0 <= b[0]:
            t = (x0 - a[0]) / (b[0] - a[0])
            return a[1] + t * (b[1] - a[1]), True
    return None, False


def interp_x_at_y(env, y0):
    """Count at travel y0 (travel decreases as count rises); (val, bracketed)."""
    # env travel is decreasing in count; walk segments
    for a, b in zip(env, env[1:]):
        ylo, yhi = min(a[1], b[1]), max(a[1], b[1])
        if ylo <= y0 <= yhi:
            t = (y0 - a[1]) / (b[1] - a[1])
            return a[0] + t * (b[0] - a[0]), True
    # not bracketed: clamp to the end whose travel is closest
    if y0 > env[0][1]:      # want more travel than the lowest-count point offers
        return env[0][0], False
    return env[-1][0], False


def interp_w_at_x(env, x0):
    xs = [p[0] for p in env]
    if x0 <= xs[0]:
        return env[0][2]
    if x0 >= xs[-1]:
        return env[-1][2]
    for a, b in zip(env, env[1:]):
        if a[0] <= x0 <= b[0]:
            t = (x0 - a[0]) / (b[0] - a[0])
            return a[2] + t * (b[2] - a[2])
    return env[-1][2]


def seg_intersect(p1, p2, p3, p4):
    """Intersection of segment p1p2 with p3p4, or None. Points are (x,y)."""
    x1, y1 = p1; x2, y2 = p2; x3, y3 = p3; x4, y4 = p4
    den = (x1 - x2) * (y3 - y4) - (y1 - y2) * (x3 - x4)
    if abs(den) < 1e-12:
        return None
    t = ((x1 - x3) * (y3 - y4) - (y1 - y3) * (x3 - x4)) / den
    u = ((x1 - x3) * (y1 - y2) - (y1 - y3) * (x1 - x2)) / den
    if 0 <= t <= 1 and 0 <= u <= 1:
        return (x1 + t * (x2 - x1), y1 + t * (y2 - y1))
    return None


def diagonal_cross(env, B, C):
    """First intersection of the B->C diagonal with the frontier polyline."""
    for a, b in zip(env, env[1:]):
        pa = (a[0], a[1]); pb = (b[0], b[1])
        hit = seg_intersect(B, C, pa, pb)
        if hit is not None:
            return hit
    return None


def lp_pair(lp_rows, cx):
    """The two LP solutions around count cx: P the one with the highest w that still has
    sum_y >= cx, Q the next one up in w (the LP count falls with λ). None when unbracketed."""
    rs = sorted([r for r in lp_rows if r.get("sum_y") is not None and r.get("relax") is not None and r.get("w")],
                key=lambda r: r["w"])
    ip = None
    for i, r in enumerate(rs):
        if r["sum_y"] >= cx:
            ip = i
    if ip is None or ip == len(rs) - 1 or rs[ip]["sum_y"] == rs[ip + 1]["sum_y"]:
        return None
    return rs[ip], rs[ip + 1]


def lambda_tie(P, Q):
    return (Q["relax"] - P["relax"]) / (P["sum_y"] - Q["sum_y"])


def pin_summary(name, fn, group=False, members=None):
    """The pin summary of logs/pin_<name>_<FUNC>.log (an area's own crossing) or
    logs/pingroup_<name>_<FUNC>.log (a country's, of the regions in members): P and Q's w,
    lambda_tie, neighbours. Of several rounds (pin_logs.py) the latest that pinned this front
    counts; a group-only round (stop group_only) did not pin the areas' own fronts. A log
    older than its sweep log belongs to an earlier frontier and is left out."""
    for p in reversed(pin_logs.current_pin_log_paths("pingroup" if group else "pin", name, fn, members)):
        d = pin_summary_of(p)
        if d and not d.get("stop", "").startswith("group_only"):
            return d
    return None


def pin_summary_of(p):
    t = open(p, encoding="utf-8", errors="replace").read()
    i = t.rfind("Cross pin summary")
    if i < 0 or "pin status: done" not in t[i:]:
        return None
    d = {}
    for ln in t[i:].splitlines():
        ln = ln.strip()
        if ln.startswith("P: w = "):
            d["P_w"] = float(ln.split()[3])
        elif ln.startswith("Q: w = "):
            d["Q_w"] = float(ln.split()[3])
        elif ln.startswith("lambda_tie:"):
            d["lambda_tie"] = float(ln.split()[1])
        elif ln.startswith("neighbours:"):
            d["neighbours"] = ln.split()[1] == "yes"
        elif ln.startswith("stop:"):
            d["stop"] = ln.split()[1]
    return d if "P_w" in d and "Q_w" in d else None


def metrics_for(base, rows, lp_rows=None, pin=None):
    """lp_rows: the rows that are real LP solutions (default: all rows); pin: the pin summary
    of this front (pin_summary), which marks lambda_cross exact when P and Q lie inside the
    neighbours it confirmed."""
    if not rows or "cells" not in base or "cost" not in base:
        return None
    env = pareto_frontier(rows)
    if len(env) < 2:
        return None
    Bx, By = base["cells"], base["cost"]
    S1y, s1_br = interp_y_at_x(env, Bx)
    S2x, s2_br = interp_x_at_y(env, By)
    C = (S2x, S1y)
    rect_area = (Bx - S2x) * (By - S1y)
    # Rectangle RELATIVE to the region's own baseline facility-cost × travel-cost.
    # denominator = (Bx·FACILITY_MIN_COSTS)·By, numerator = ((Bx−S2x)·FACILITY_MIN_COSTS)·(By−S1y)
    # ⇒ the €/facility constant cancels, leaving fractional-facility-saving ×
    # fractional-travel-saving, dimensionless in [0,1] and size-independent (the raw
    # area mostly ranks by region size; this ranks by improvement potential).
    rect_rel = ((Bx - S2x) / Bx) * ((By - S1y) / By) if Bx and By else None
    cross = diagonal_cross(env, (Bx, By), C)
    lam_interp = lam = None
    band = pair_w = None
    exact = False
    if cross is not None:
        lam_interp = interp_w_at_x(env, cross[0]) * FACILITY_MIN_COSTS
        pq = lp_pair(rows if lp_rows is None else lp_rows, cross[0])
        if pq:
            P, Q = pq
            lam = lambda_tie(P, Q)
            band = [P["w"] * FACILITY_MIN_COSTS, Q["w"] * FACILITY_MIN_COSTS]
            pair_w = [P["w"], Q["w"]]
            if pin:
                same = abs(pin["P_w"] - P["w"]) <= 1e-9 * P["w"] and abs(pin["Q_w"] - Q["w"]) <= 1e-9 * Q["w"]
                inside = pin["P_w"] * (1 - 1e-9) <= P["w"] and Q["w"] <= pin["Q_w"] * (1 + 1e-9)
                exact = bool(pin.get("neighbours")) and inside
                if same:
                    lam = pin["lambda_tie"]          # full precision; the log rows carry relax rounded to the unit
        else:
            lam = lam_interp
    return {
        "B": [Bx, By], "S1": [Bx, S1y], "S2": [S2x, By], "corner": list(C),
        "rect_area": rect_area, "rect_rel": rect_rel,
        "cross": list(cross) if cross else None,
        "lambda_cross": lam, "lambda_cross_interp": lam_interp, "lambda_band": band,
        "lambda_exact": exact, "cross_lp_pair_w": pair_w,
        "s1_bracketed": s1_br, "s2_bracketed": s2_br,
        "frontier_count_range": [env[0][0], env[-1][0]],
        "n_frontier_pts": len(env),
    }


def lp_rows_of(e, by, fn):
    """The rows of entry e that are real LP solutions: all of an area's; of a country summed
    from its regions only those at a w that every region solved."""
    rows = e["func"][fn]["rows"]
    parts = e.get("aggregated_from")
    if not parts:
        return rows
    common = None
    for p in parts:
        ws = {round(r["w"], 9) for r in by[p]["func"][fn]["rows"]}
        common = ws if common is None else common & ws
    return [r for r in rows if round(r["w"], 9) in common]


def pin_of(e, fn):
    if e.get("aggregated_from"):
        return pin_summary(e["region"], fn, group=True, members=e["aggregated_from"])
    return pin_summary("Poland" if e["region"] == "Poland_sweep" else e["region"], fn)


def metrics_of(e, by, fn):
    f = e["func"][fn]
    return metrics_for(f["baseline"], f["rows"], lp_rows_of(e, by, fn), pin_of(e, fn))


def main():
    # optional suffix: `python frontier_metrics.py interp2` → frontier_metrics_interp2.*
    suffix = sys.argv[1] if len(sys.argv) > 1 else "interp1"
    data = json.load(open(os.path.join(ROOT, "doc", "deck_data.json"), encoding="utf-8"))
    by = {e["region"]: e for e in data}
    out = {}
    table = []
    for e in data:
        reg = e["region"]
        out[reg] = {}
        for fn in FUNCS:
            f = e["func"].get(fn)
            if not f:
                continue
            m = metrics_of(e, by, fn)
            if m is None:
                continue
            out[reg][fn] = m
            table.append((reg, fn, m))
    dest = os.path.join(ROOT, "doc", f"frontier_metrics_{suffix}.json")
    json.dump(out, open(dest, "w", encoding="utf-8"), indent=1)

    # CSV
    csv_path = os.path.join(ROOT, "doc", f"frontier_metrics_{suffix}.csv")
    with open(csv_path, "w", newline="", encoding="utf-8") as fh:
        wtr = csv.writer(fh)
        wtr.writerow(["region", "func", "B_x", "B_y", "S1_y", "S2_x",
                      "rect_area", "rect_rel", "cross_x", "cross_y", "lambda_cross",
                      "lambda_lo", "lambda_hi", "lambda_exact", "lambda_cross_interp",
                      "s1_bracketed", "s2_bracketed"])
        for reg, fn, m in table:
            wtr.writerow([reg, fn, m["B"][0], f'{m["B"][1]:.0f}', f'{m["S1"][1]:.0f}',
                          f'{m["S2"][0]:.1f}', f'{m["rect_area"]:.3e}',
                          f'{m["rect_rel"]:.5f}' if m["rect_rel"] is not None else "",
                          f'{m["cross"][0]:.1f}' if m["cross"] else "",
                          f'{m["cross"][1]:.0f}' if m["cross"] else "",
                          f'{m["lambda_cross"]:.1f}' if m["lambda_cross"] else "",
                          f'{m["lambda_band"][0]:.1f}' if m["lambda_band"] else "",
                          f'{m["lambda_band"][1]:.1f}' if m["lambda_band"] else "",
                          m["lambda_exact"],
                          f'{m["lambda_cross_interp"]:.1f}' if m["lambda_cross_interp"] else "",
                          m["s1_bracketed"], m["s2_bracketed"]])

    print(f"wrote {dest}\nwrote {csv_path}\n")
    hdr = f'{"region":>12} {"fn":>4} {"B_x":>7} {"B_y":>13} {"S1_y":>13} ' \
          f'{"S2_x":>8} {"rect_area":>11} {"λ_cross":>10} {"S1?":>4} {"S2?":>4}'
    print(hdr); print("-" * len(hdr))
    for reg, fn, m in table:
        lam = f'{m["lambda_cross"]:.0f}' if m["lambda_cross"] else "—"
        print(f'{reg:>12} {fn:>4} {m["B"][0]:>7} {m["B"][1]:>13,.0f} '
              f'{m["S1"][1]:>13,.0f} {m["S2"][0]:>8.1f} {m["rect_area"]:>11.2e} '
              f'{lam:>10} {"Y" if m["s1_bracketed"] else "n":>4} '
              f'{"Y" if m["s2_bracketed"] else "n":>4}')


if __name__ == "__main__":
    main()
