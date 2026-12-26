# Parse logs/sweep_<region>_<FUNC>.log into doc/deck_data.json for the slide generator.
# Captures, per region x {LINEAR,LOGISTIC}: baseline (cells,cost,mean_t),
# the Combined-sweep Pareto rows, and the S1/S2 scenario summary.
import os, re, glob, json, io, sys, math, csv
import pin_logs

sys.stdout = io.TextIOWrapper(sys.stdout.buffer, encoding="utf-8")
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FUNCS = ["LINEAR", "LOGISTIC"]
# display order matches the existing deck
ORDER = ["Netherlands",
         "Luxembourg", "Estonia", "Latvia", "Slovenia", "Lithuania", "Croatia", "Ireland", "Norway", "Denmark", "Bulgaria", "Austria", "Portugal", "Czechia", "Belgium", "Poland_sweep", "Hungary", "Finland",
         "France", "Italy", "Sweden", "Poland", "Romania", "Spain",
         "FR1", "FRB", "FRC", "FRD", "FRE", "FRF", "FRG", "FRH",
         "FRI", "FRJ", "FRK", "FRL", "FRM", "ITC", "ITF", "ITG", "ITH", "ITI",
         "SE1", "SE2", "SE3",
         "PL2", "PL4", "PL5", "PL6", "PL7", "PL8", "PL9",
         "RO1", "RO2", "RO3", "RO4",
         "ES1", "ES2", "ES3", "ES4", "ES5", "ES6"]
NICE = {
    "Netherlands": ("NETHERLANDS", "Netherlands"),
    "Luxembourg": ("LUXEMBOURG", "Luxembourg"),
    "Estonia": ("ESTONIA", "Estonia"),
    "Latvia": ("LATVIA", "Latvia"),
    "Slovenia": ("SLOVENIA", "Slovenia"),
    "Lithuania": ("LITHUANIA", "Lithuania"),
    "Ireland": ("IRELAND", "Ireland"),
    "Norway": ("NORWAY", "Norway"),
    "Denmark": ("DENMARK", "Denmark"),
    "Austria": ("AUSTRIA", "Austria"),
    "Portugal": ("PORTUGAL", "Portugal"),
    "Czechia": ("CZECHIA", "Czechia"),
    "Belgium": ("BELGIUM", "Belgium"),
    "FR1": ("FRANCE · FR1", "Île-de-France"),
    "FRB": ("FRANCE · FRB", "Centre-Val de Loire"),
    "FRC": ("FRANCE · FRC", "Bourgogne-Franche-Comté"),
    "FRD": ("FRANCE · FRD", "Normandie"),
    "FRE": ("FRANCE · FRE", "Hauts-de-France"),
    "FRF": ("FRANCE · FRF", "Grand Est"),
    "FRG": ("FRANCE · FRG", "Pays de la Loire"),
    "FRH": ("FRANCE · FRH", "Bretagne"),
    "FRI": ("FRANCE · FRI", "Nouvelle-Aquitaine"),
    "FRJ": ("FRANCE · FRJ", "Occitanie"),
    "FRK": ("FRANCE · FRK", "Auvergne-Rhône-Alpes"),
    "FRL": ("FRANCE · FRL", "Provence-Alpes-Côte d'Azur"),
    "FRM": ("FRANCE · FRM", "Corse"),
    "ITC": ("ITALY · ITC", "Nord-Ovest"),
    "ITF": ("ITALY · ITF", "Sud"),
    "ITG": ("ITALY · ITG", "Isole"),
    "ITH": ("ITALY · ITH", "Nord-Est"),
    "ITI": ("ITALY · ITI", "Centro"),
    "SE1": ("SWEDEN · SE1", "Östra Sverige"),
    "SE2": ("SWEDEN · SE2", "Södra Sverige"),
    "SE3": ("SWEDEN · SE3", "Norra Sverige"),
    "Poland_sweep": ("POLAND · DIRECT COUNTRY SWEEP", "Poland (country-level sweep)"),
    "Poland": ("POLAND · 7 NUTS-1 AGGREGATED", "Poland"),
    "France": ("FRANCE · 13 NUTS-1 AGGREGATED", "France"),
    "Italy": ("ITALY · 5 NUTS-1 AGGREGATED", "Italy"),
    "Sweden": ("SWEDEN · 3 NUTS-1 AGGREGATED", "Sweden"),
    "Hungary": ("HUNGARY", "Hungary"),
    "Finland": ("FINLAND", "Finland"),
    "PL2": ("POLAND · PL2", "Południowy"),
    "PL4": ("POLAND · PL4", "Północno-Zachodni"),
    "PL5": ("POLAND · PL5", "Południowo-Zachodni"),
    "PL6": ("POLAND · PL6", "Północny"),
    "PL7": ("POLAND · PL7", "Centralny"),
    "PL8": ("POLAND · PL8", "Wschodni"),
    "PL9": ("POLAND · PL9", "Mazowiecki"),
    "Croatia": ("CROATIA", "Croatia"),
    "Bulgaria": ("BULGARIA", "Bulgaria"),
    "Romania": ("ROMANIA · 4 NUTS-1 AGGREGATED", "Romania"),
    "Spain": ("SPAIN · 6 NUTS-1 AGGREGATED, WITHOUT THE CANARY ISLANDS", "Spain"),
    "RO1": ("ROMANIA · RO1", "Macroregiunea Unu"),
    "RO2": ("ROMANIA · RO2", "Macroregiunea Doi"),
    "RO3": ("ROMANIA · RO3", "Macroregiunea Trei"),
    "RO4": ("ROMANIA · RO4", "Macroregiunea Patru"),
    "ES1": ("SPAIN · ES1", "Noroeste"),
    "ES2": ("SPAIN · ES2", "Noreste"),
    "ES3": ("SPAIN · ES3", "Comunidad de Madrid"),
    "ES4": ("SPAIN · ES4", "Centro"),
    "ES5": ("SPAIN · ES5", "Este"),
    "ES6": ("SPAIN · ES6", "Sur"),
}

FLT = r"([-+]?[\d.]+(?:[eE][-+]?\d+)?)"

# Countries swept as NUTS-1 regions get a country entry that is the SUM of their regions
# at common λ (exact by separability, the rule of the deck's aggregate slide): on the
# w's every region solved, each region log-interpolated between its own grid points. The
# entry carries "aggregated_from" and appears in the per-country tables and the
# cross-lambda table; the region slides, the rankings and the 43-area aggregate keep the
# NUTS-1 regions. Poland's direct country sweep stays as "Poland_sweep" (its slide; the S1 of
# its LINEAR sweep predates #52 and comes from an S1 run, see below); "Poland" is its
# aggregate, like the three countries never swept whole.
AGGREGATES = {
    "France": ["FR1", "FRB", "FRC", "FRD", "FRE", "FRF", "FRG", "FRH", "FRI", "FRJ", "FRK", "FRL", "FRM"],
    "Italy": ["ITC", "ITF", "ITG", "ITH", "ITI"],
    "Sweden": ["SE1", "SE2", "SE3"],
    "Poland": ["PL2", "PL4", "PL5", "PL6", "PL7", "PL8", "PL9"],
    "Romania": ["RO1", "RO2", "RO3", "RO4"],
    "Spain": ["ES1", "ES2", "ES3", "ES4", "ES5", "ES6"],
}


def _interp_at(rows, w):
    """Log-w interpolate a region's row values at w (exact at its own grid points)."""
    lo = hi = None
    for r in rows:
        if r["w"] <= w and (lo is None or r["w"] > lo["w"]):
            lo = r
        if r["w"] >= w and (hi is None or r["w"] < hi["w"]):
            hi = r
    if lo is None or hi is None:
        return None
    if lo["w"] == hi["w"]:
        return lo
    f = (math.log(w) - math.log(lo["w"])) / (math.log(hi["w"]) - math.log(lo["w"]))
    return {k: lo[k] + f * (hi[k] - lo[k]) for k in ("sum_y", "relax", "lb", "multi", "n_open", "frac", "mean_t")}


def _cross(rows, key, target, descending):
    """The point on the row polyline where `key` equals `target`: linear in key for the
    values, log-linear in w -- the rule of the deck's S1/S2 tables. None when unbracketed."""
    rs = sorted(rows, key=lambda r: r["w"])
    for a, b in zip(rs, rs[1:]):
        xa, xb = a[key], b[key]
        if xa == xb or not (min(xa, xb) <= target <= max(xa, xb)):
            continue
        f = (target - xa) / (xb - xa)
        pt = {k: a[k] + f * (b[k] - a[k]) for k in ("sum_y", "relax", "lb", "multi", "n_open", "frac", "mean_t")}
        pt["w"] = math.exp(math.log(a["w"]) + f * (math.log(b["w"]) - math.log(a["w"])))
        pt["n_open"] = round(pt["n_open"]); pt["frac"] = round(pt["frac"])
        return pt
    return None


def aggregate_group(parts, fn):
    """The {baseline, rows, scen} of the sum of `parts` (region entries) for function fn."""
    regs = [e for e in parts if fn in e["func"] and e["func"][fn].get("rows")]
    if len(regs) != len(parts):
        return None
    pop = {e["region"]: e["func"]["LINEAR"]["baseline"]["cost"] / e["func"]["LINEAR"]["baseline"]["mean_t"] for e in regs}
    tot = sum(pop.values())
    per = {e["region"]: sorted([r for r in e["func"][fn]["rows"] if r["w"] > 0], key=lambda r: r["w"]) for e in regs}
    w_lo = max(rows[0]["w"] for rows in per.values())
    w_hi = min(rows[-1]["w"] for rows in per.values())
    union = sorted(set(round(r["w"], 12) for rows in per.values() for r in rows if w_lo <= r["w"] <= w_hi))
    rows = []
    for w in union:
        agg = dict(w=w, sum_y=0.0, relax=0.0, lb=0.0, multi=0.0, n_open=0.0, frac=0.0, mean_t=0.0)
        vs = {reg: _interp_at(rr, w) for reg, rr in per.items()}
        if any(v is None for v in vs.values()):
            continue
        for reg, v in vs.items():
            for k in ("sum_y", "relax", "lb", "multi", "n_open", "frac"):
                agg[k] += v[k]
            agg["mean_t"] += v["mean_t"] * pop[reg] / tot
        agg["n_open"] = round(agg["n_open"]); agg["frac"] = round(agg["frac"])
        rows.append(agg)
    base = dict(cells=sum(e["func"][fn]["baseline"]["cells"] for e in regs),
                cost=sum(e["func"][fn]["baseline"]["cost"] for e in regs),
                mean_t=sum(e["func"][fn]["baseline"]["mean_t"] * pop[e["region"]] for e in regs) / tot)
    for k in ("pop", "unreach_cells", "unreach_pop"):
        if all(k in e["func"][fn]["baseline"] for e in regs):
            base[k] = sum(e["func"][fn]["baseline"][k] for e in regs)
    scen = {}
    for lbl, key, target in (("S1", "sum_y", base["cells"]), ("S2", "multi", base["cost"])):
        pt = _cross(rows, key, target, key == "sum_y")
        if pt:
            pt["interpolated"] = True
            pt["st"] = [0, 0, sum((e["func"][fn].get("scen", {}).get(lbl, {}).get("st") or [0, 0, 0])[2] for e in regs)]
            scen[lbl] = pt
    return {"baseline": base, "rows": rows, "scen": scen}


def add_aggregates(out):
    by = {e["region"]: e for e in out}
    for name, parts in AGGREGATES.items():
        missing = [r for r in parts if r not in by]
        if missing:
            print(f"  {name}: not aggregated, missing {missing}")
            continue
        entry = {"region": name, "title": NICE[name][0], "name": NICE[name][1], "aggregated_from": parts, "func": {}}
        for fn in FUNCS:
            fd = aggregate_group([by[r] for r in parts], fn)
            if fd:
                entry["func"][fn] = fd
        if entry["func"]:
            out.append(entry)


def num(s):
    return float(s)


def lagrangian_lb(r, p):
    """Lower bound on the travel optimum with exactly p open locations, from the LP
    solved at r's price: weak duality gives opt_p >= LP(lambda) - lambda*p
    = relax + lambda*(sum_y - p). Valid for every integer p (#55)."""
    return r["relax"] + r["lam"] * (r["sum_y"] - p)


# doc/recompute_mean_t.jl: the mean_t of every rounded row and of S1/S2, recomputed from
# the per-w traveltime arrows with the stranded clients at the 120-min cutoff (rows logged
# before 15 Sep 2026 counted them at 0 min; the baseline never did). Keyed by
# (region, func, label) with label "S1"/"S2" or the row's w rounded as the log prints it.
MEAN_T = {}
mp = os.path.join(ROOT, "doc", "mean_t_stranded.csv")
if os.path.exists(mp):
    for ln in open(mp, encoding="utf-8").read().splitlines()[1:]:
        area, fn, label, w, _, m, _, _ = ln.split(",")
        MEAN_T[(area, fn, label if label != "row" else round(float(w), 9))] = float(m)


# polish_tail.jl (#55): rows beyond S2 whose stored multistart set was polished by
# unrestricted swaps (FULL_SWAP) without a new LP solve. Keyed like MEAN_T by (area as in
# the logs, func, w rounded to 9 digits); only rows with status "polished" (strictly
# better, verified against the log before polishing) are applied.
POLISH = {}
for pp in sorted(glob.glob(os.path.join(ROOT, "doc", "full_swap_polish_*.csv"))):
    with open(pp, encoding="utf-8") as fh:
        for row in csv.DictReader(fh):
            if row["status"] == "polished":
                POLISH[(row["area"], row["func"], round(float(row["w"]), 9))] = (
                    float(row["multi_polished"]), float(row["mean_t_polished"]))


def apply_polish(reg, fn, rows, scen):
    """Replace multi/mean_t of polished rows, keeping the multistart value as multi_ms
    (which polish_rows.tsv passes back to polish_tail.jl, so re-running it is idempotent)."""
    for r in rows:
        k = (reg, fn, round(r["w"], 9))
        if k in POLISH:
            r["multi_ms"] = r.get("multi_ms", r["multi"])
            r["multi"], r["mean_t"] = POLISH[k]
            r["polished"] = True
    for lbl, d in scen.items():
        k = (reg, fn, round(d.get("w", -1.0), 9))
        if k in POLISH:
            d["multi_ms"] = d.get("multi_ms", d.get("multi"))
            d["multi"], d["mean_t"] = POLISH[k]
            d["polished"] = True


def write_polish_rows(out):
    """doc/polish_rows.tsv: every region row the deck uses, with its multistart travel,
    for polish_tail.jl (Julia has no JSON reader here). w/lam are written exactly (repr)."""
    dest = os.path.join(ROOT, "doc", "polish_rows.tsv")
    n = 0
    with open(dest, "w", encoding="utf-8", newline="") as fh:
        fh.write("region\tarea\tfunc\tw\tlam\tsum_y\trelax\tlb\tmulti_ms\tn_open\n")
        for e in out:
            if e.get("aggregated_from"):
                continue
            area = "Poland" if e["region"] == "Poland_sweep" else e["region"]
            for fn, fd in e["func"].items():
                for r in fd["rows"]:
                    if "lam" not in r:
                        continue
                    fh.write("\t".join([e["region"], area, fn, repr(r["w"]), repr(r["lam"]),
                                         repr(r["sum_y"]), repr(r["relax"]), repr(r["lb"]),
                                         repr(r.get("multi_ms", r["multi"])), str(r["n_open"])]) + "\n")
                    n += 1
    return dest, n


def warn_s2_shift(reg, fn, base, rows, scen):
    """A polished row beyond S2 whose travel now falls to the baseline cost would move S2
    to fewer locations; S2 itself comes from the sweep, so flag it rather than move it."""
    s2 = scen.get("S2") or {}
    if not s2.get("n_open") or not base.get("cost"):
        return
    for r in rows:
        if r.get("polished") and r["n_open"] < s2["n_open"] and r["multi"] <= base["cost"]:
            print(f"  WARNING {reg} {fn}: polished row w={r['w']} (n_open {r['n_open']}) reaches the "
                  f"baseline travel below S2's n_open {s2['n_open']}: S2 may move (#55)")


def apply_mean_t(reg, fn, rows, scen):
    for r in rows:
        k = (reg, fn, round(r["w"], 9))
        if k in MEAN_T:
            r["mean_t"] = MEAN_T[k]
    for lbl, d in scen.items():
        if (reg, fn, lbl) in MEAN_T:
            d["mean_t"] = MEAN_T[(reg, fn, lbl)]


def parse(path):
    t = open(path, encoding="utf-8", errors="replace").read().splitlines()
    base = {}
    for ln in t:
        m = re.search(r"facilities used \(cells\):\s+(\d+)", ln)
        if m and "cells" not in base:
            base["cells"] = int(m.group(1))
        m = re.search(r"total travel cost\(c\):\s+" + FLT, ln)
        if m and "cost" not in base:
            base["cost"] = num(m.group(1))
        m = re.search(r"mean travel time \(min\):\s+" + FLT, ln)
        if m and "mean_t" not in base:
            base["mean_t"] = num(m.group(1))
        m = re.search(r"total client population:\s+(\d+)", ln)
        if m and "pop" not in base:
            base["pop"] = int(m.group(1))
        # residents with no existing pharmacy within t_max, priced at BIG in the baseline
        m = re.search(r"unreachable clients:\s+(\d+) cells / (\d+) residents", ln)
        if m and "unreach_cells" not in base:
            base["unreach_cells"], base["unreach_pop"] = int(m.group(1)), int(m.group(2))

    # Combined sweep table
    rows, in_tbl, seen = [], False, False
    for ln in t:
        if ln.startswith("Combined sweep"):
            in_tbl, seen = True, False
            continue
        if in_tbl:
            if ln.startswith("w "):
                seen = True
                continue
            if not seen:
                continue
            if ln.strip() == "" or ln.startswith("="):
                break
            f = ln.split()
            if len(f) < 12:
                continue
            try:
                r = dict(w=num(f[0]), lam=num(f[1]), sum_y=num(f[2]), relax=num(f[3]),
                         topp=num(f[4]), greedy=num(f[5]), multi=num(f[6]),
                         n_open=int(f[7]), mean_t=num(f[9]), frac=int(f[10]))
            except ValueError:
                continue
            # relax bounds the optimum at the fractional count sum_y; the bound at the
            # integer count n_open the rounding opened is the Lagrangian one (#55):
            # opt_p >= relax + lambda*(sum_y - p), lambda = the log's objective price.
            r["lb"] = lagrangian_lb(r, r["n_open"])
            rows.append(r)

    # S1/S2 scenario summary
    scen, cur = {}, None
    for ln in t:
        if ln.startswith("S1 —"):
            cur = "S1"
            scen[cur] = {}
        elif ln.startswith("S2 —"):
            cur = "S2"
            scen[cur] = {}
        elif cur:
            d = scen[cur]
            m = re.search(r"sum_[xy]\s*:\s*" + FLT, ln)
            if m and "sum_y" not in d:
                d["sum_y"] = num(m.group(1))
            m = re.search(r"n_open\s*:\s*(\d+)\s+frac_[xy]:\s*(\d+)", ln)
            if m:
                d["n_open"] = int(m.group(1)); d["frac"] = int(m.group(2))
            m = re.search(r"stranded\s*:\s*topp (\d+)\s+greedy (\d+)\s+multi (\d+)", ln)
            if m:
                d["st"] = [int(m.group(1)), int(m.group(2)), int(m.group(3))]
            m = re.search(r"travel_c \(multistart\):\s*" + FLT, ln)
            if m and "multi" not in d:
                d["multi"] = num(m.group(1))
            m = re.search(r"mean t \(min\)\s*:\s*" + FLT, ln)
            if m and "mean_t" not in d:
                d["mean_t"] = num(m.group(1))
                cur = None  # mean t is the last line of each block

    # attach the w used by S1/S2 by matching sum_x to nearest sweep row, and pull
    # the relax/topp/greedy at that w from the combined table
    for k, d in scen.items():
        if "sum_y" not in d or not rows:
            continue
        r = min(rows, key=lambda r: abs(r["sum_y"] - d["sum_y"]))
        d["w"] = r["w"]
        for key in ("relax", "topp", "greedy"):
            d.setdefault(key, r[key])
        d.setdefault("multi", r["multi"])
        d.setdefault("lb", lagrangian_lb(r, d.get("n_open", r["n_open"])))
    return base, rows, scen


FAILED_RE = re.compile(r"LP at w=" + FLT + r" FAILED")


def failed_ws(path):
    """The w's at which the LP of this log did not solve (time limit or otherwise)."""
    return {num(m.group(1)) for m in FAILED_RE.finditer(open(path, encoding="utf-8", errors="replace").read())}


def main():
    out = []
    # Optional partial-deck filter: DECK_ONLY="Netherlands,ITG,..." restricts to a subset
    # (used for preview decks while a re-run is still finishing the other regions).
    only = os.environ.get("DECK_ONLY", "").strip()
    only_set = set(s.strip() for s in only.split(",") if s.strip()) if only else None
    for reg in ORDER:
        if only_set is not None and reg not in only_set:
            continue
        if reg in AGGREGATES:
            continue                       # built from its parts below
        entry = {"region": reg, "title": NICE.get(reg, (reg, reg))[0],
                 "name": NICE.get(reg, (reg, reg))[1], "func": {}}
        ok = False
        logreg = "Poland" if reg == "Poland_sweep" else reg     # the direct sweep's logs
        for fn in FUNCS:
            p = os.path.join(ROOT, "logs", f"sweep_{logreg}_{fn}.log")
            if not os.path.exists(p):
                continue
            base, rows, scen = parse(p)
            failed = failed_ws(p)
            # A refine-only rerun (#52: SWEEP_STOP_AFTER_REFINE=1, written to
            # logs/refine_<reg>_<FN>.log) pins S1/S2 by bisection without re-sweeping the
            # frontier. When it is newer than the sweep it supplies the S1/S2 summary, and
            # its rows (the bracket walk + bisection points) join the frontier at w's the
            # sweep did not solve.
            rp = os.path.join(ROOT, "logs", f"refine_{logreg}_{fn}.log")
            if os.path.exists(rp) and os.path.getmtime(rp) > os.path.getmtime(p):
                rbase, rrows, rscen = parse(rp)
                failed |= failed_ws(rp)
                if rscen.get("S1") and rscen.get("S2"):
                    have = {round(r["w"], 9) for r in rows}
                    rows = sorted(rows + [r for r in rrows if round(r["w"], 9) not in have],
                                  key=lambda r: r["w"])
                    scen = rscen
                    base = rbase or base
            # A tail-only run (SWEEP_TAIL_ONLY=1, logs/tail_<reg>_<FN>.log) continues the
            # sweep's grid beyond its tail stop with a longer time limit; its rows extend the
            # frontier at the w's the sweep did not reach. S1/S2 stay the sweep's (or refine's).
            tp = os.path.join(ROOT, "logs", f"tail_{logreg}_{fn}.log")
            if os.path.exists(tp) and os.path.getmtime(tp) > os.path.getmtime(p):
                _, trows, _ = parse(tp)
                failed |= failed_ws(tp)
                have = {round(r["w"], 9) for r in rows}
                rows = sorted(rows + [r for r in trows if round(r["w"], 9) not in have],
                              key=lambda r: r["w"])
            # A pin run (pin_cross.jl, logs/pin_<reg>_<FN>.log) solves the LP around the crossing
            # of the diagonal with the frontier (the cross-λ); its rows join the frontier at the
            # w's not yet present, first round first (pin_logs.py: a second round is in
            # logs/pin_round2/). A pin log older than the sweep belongs to an earlier sweep and
            # is skipped. frontier_metrics.py reads its summary from the same logs.
            for pp in pin_logs.pin_log_paths("pin", logreg, fn):
                if os.path.getmtime(pp) > os.path.getmtime(p):
                    _, prows, _ = parse(pp)
                    failed |= failed_ws(pp)
                    have = {round(r["w"], 9) for r in rows}
                    rows = sorted(rows + [r for r in prows if round(r["w"], 9) not in have],
                                  key=lambda r: r["w"])
                else:
                    print(f"  WARNING {reg} {fn}: {os.path.basename(pp)} is older than the sweep log; skipped")
            # An S1 run (pin_cross.jl with PIN_S1=1, logs/s1pin_<reg>_<FN>.log) bisects today's
            # location count again on the current LP, for a sweep whose S1 predates #52 (Poland
            # as a whole). Its rows join the frontier like the pin rows, and its S1, written only
            # when it is closer to today's count than every earlier row, replaces the summary's
            # S1. It replaces it after apply_mean_t: the S1 entry of mean_t_stranded.csv belongs
            # to the old S1, and the new row's logged mean_t already counts the stranded clients
            # at the cutoff (rows logged since 15 Sep 2026).
            s1_new = None
            sp = os.path.join(ROOT, "logs", f"s1pin_{logreg}_{fn}.log")
            if os.path.exists(sp) and os.path.getmtime(sp) > os.path.getmtime(p):
                _, srows, sscen = parse(sp)
                failed |= failed_ws(sp)
                have = {round(r["w"], 9) for r in rows}
                rows = sorted(rows + [r for r in srows if round(r["w"], 9) not in have],
                              key=lambda r: r["w"])
                s1_new = sscen.get("S1")
            apply_mean_t(logreg, fn, rows, scen)
            if s1_new:
                scen["S1"] = s1_new
            apply_polish(logreg, fn, rows, scen)
            warn_s2_shift(reg, fn, base, rows, scen)
            # the w's no log solved: a chart must not draw the frontier across them. A row
            # logs its w to 5 significant digits and a failure to full precision, so a failed
            # w that another log solved is matched within a relative 2e-4.
            failed_w = sorted(f for f in failed if not any(abs(r["w"] - f) <= 2e-4 * f for r in rows))
            entry["func"][fn] = {"baseline": base, "rows": rows, "scen": scen, "failed_w": failed_w}
            ok = True
        if ok:
            out.append(entry)
    if only_set is None:
        prow, nrow = write_polish_rows(out)
        add_aggregates(out)
    dest = os.path.join(ROOT, "doc", "deck_data.json")
    json.dump(out, open(dest, "w", encoding="utf-8"), ensure_ascii=False, indent=1)
    print(f"wrote {dest}: {len(out)} regions" +
          (f"; mean_t from mean_t_stranded.csv ({len(MEAN_T)} entries)" if MEAN_T else
           "; mean_t as logged (no doc/mean_t_stranded.csv)") +
          (f"; {len(POLISH)} rows polished (full_swap_polish_*.csv)" if POLISH else ""))
    if only_set is None:
        print(f"wrote {prow}: {nrow} region rows for polish_tail.jl")
    for e in out:
        fs = ",".join(e["func"].keys())
        rc = {f: len(e["func"][f]["rows"]) for f in e["func"]}
        sc = {f: list(e["func"][f]["scen"].keys()) for f in e["func"]}
        agg = f" = sum of {len(e['aggregated_from'])} NUTS-1" if e.get("aggregated_from") else ""
        print(f"  {e['region']:>12} [{fs}] rows={rc} scen={sc}{agg}")


if __name__ == "__main__":
    main()
