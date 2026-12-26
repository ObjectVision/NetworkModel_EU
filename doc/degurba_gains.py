# The S1/S2 gains by degree of urbanisation, for the deck: the population-weighted mean
# travel time to the nearest open pharmacy today, at S1 (today's number of locations, travel
# minimised) and at S2 (today's travel, fewest locations), per DEGURBA class, over all
# disjoint study areas and per country, for both travel-cost functions.
#
# Per-client travel times come from degurba_gains.jl (the arrows the sweep wrote for the
# baseline and the pinned S1/S2; a stranded cell at 120 min, as the deck's mean travel
# times); the class of a cell from the DEGURBA 2021 grid, grouped as in
# cfg/main/SourceData/Locations.dms (Degrees_of_urbanization): Cities (130), Towns and
# suburbs (221-223), Villages (313), Sparse rural (311-312; 310 is water).
#
#   PYTHONIOENCODING=utf-8 python degurba_gains.py [--reuse]
#   -> doc/degurba_gains.csv  (func, scope, degurba, pop, mean_t_base, mean_t_S1, mean_t_S2)
#      --reuse: keep the per-client files in %NM_LOCALDATA_PROJ_DIR%/degurba if present
import csv, json, os, subprocess, sys
from collections import defaultdict
import numpy as np
from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
LOCAL = os.environ.get("NM_LOCALDATA_PROJ_DIR", r"C:\LocalData\NetworkModel_EU")
DATA_DIR = os.environ.get("NM_DATA_DIR", r"F:\SourceData\NetworkModel_EU")
DGUR_TIF = os.path.join(DATA_DIR, "Population", "DGUR_LEVEL2_GRD_1KM_2021.tif")
GRID_X0, GRID_Y0, CELL = 943000.0, 5416000.0, 1000.0     # upper-left corner of the 1 km grid (EPSG:3035)
FUNCS = ["LINEAR", "LOGISTIC"]

# DEGURBA level-2 code -> class of Locations.dms (Degrees_of_urbanization), in display order
CLASSES = ["Cities", "Towns and suburbs", "Villages", "Sparse rural"]
CODE2CLASS = {130: "Cities", 221: "Towns and suburbs", 222: "Towns and suburbs", 223: "Towns and suburbs",
              313: "Villages", 311: "Sparse rural", 312: "Sparse rural", 310: "Sparse rural"}
# a study area summed from NUTS-1 regions belongs to its country
PREFIX2COUNTRY = {"FR": "France", "IT": "Italy", "SE": "Sweden", "PL": "Poland", "RO": "Romania", "ES": "Spain"}


def country_of(area):
    p = area[:2]
    return PREFIX2COUNTRY[p] if p in PREFIX2COUNTRY and len(area) == 3 else area


def disjoint_areas():
    """The areas of the aggregate: every deck entry except the country sums and Poland's
    direct country sweep (its NUTS-1 regions are in)."""
    data = json.load(open(os.path.join(HERE, "deck_data.json"), encoding="utf-8"))
    return [e["region"] for e in data if not e.get("aggregated_from") and e["region"] != "Poland_sweep"]


def client_file(func, areas, reuse):
    out = os.path.join(LOCAL, "degurba", f"clients_{func}.csv")
    if reuse and os.path.exists(out):
        return out
    cmd = ["julia", "--startup-file=no", os.path.join(HERE, "degurba_gains.jl"), out, func] + areas
    subprocess.run(cmd, check=True, cwd=os.path.dirname(HERE))
    return out


def main():
    reuse = "--reuse" in sys.argv
    areas = disjoint_areas()
    Image.MAX_IMAGE_PIXELS = None
    dgur = np.array(Image.open(DGUR_TIF))
    nrow, ncol = dgur.shape
    rows = []
    for func in FUNCS:
        path = client_file(func, areas, reuse)
        # acc[scope][class] = [pop, pop*t_base, pop*t_S1, pop*t_S2]
        acc = defaultdict(lambda: defaultdict(lambda: np.zeros(4)))
        unknown = 0.0
        with open(path, encoding="utf-8") as f:
            r = csv.reader(f)
            next(r)
            for area, x, y, pop, tb, t1, t2 in r:
                col = int((float(x) - GRID_X0) // CELL)
                row = int((GRID_Y0 - float(y)) // CELL)
                code = int(dgur[row, col]) if 0 <= row < nrow and 0 <= col < ncol else None
                cls = CODE2CLASS.get(code)
                p = float(pop)
                if cls is None:
                    unknown += p
                    continue
                v = np.array([p, p * float(tb), p * float(t1), p * float(t2)])
                for scope in ("All areas", country_of(area)):
                    acc[scope][cls] += v
                    acc[scope]["All classes"] += v
        if unknown:
            print(f"{func}: {unknown:,.0f} residents on cells without a DEGURBA class (left out)")
        for scope in acc:
            for cls in CLASSES + ["All classes"]:
                if cls not in acc[scope]:
                    continue
                p, sb, s1, s2 = acc[scope][cls]
                rows.append([func, scope, cls, f"{p:.0f}", f"{sb / p:.4f}", f"{s1 / p:.4f}", f"{s2 / p:.4f}"])
    out = os.path.join(HERE, "degurba_gains.csv")
    with open(out, "w", newline="", encoding="utf-8") as f:
        w = csv.writer(f)
        w.writerow(["func", "scope", "degurba", "pop", "mean_t_base", "mean_t_S1", "mean_t_S2"])
        w.writerows(rows)
    print(f"wrote {out}: {len(rows)} rows over {len(areas)} areas")


if __name__ == "__main__":
    main()
