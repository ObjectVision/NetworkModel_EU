# Lambda-sweep results deck — generation pipeline

The per-region results deck (`lambda_sweep5.pptx`) is **generated from the sweep logs**,
not hand-edited. Concept slides 1–4 are carried over from `lambda_sweep4.pptx`; the
region slides and the summary are regenerated.

## Run order (from `doc/`)

```bash
# 0. after any new sweep/refine/tail run: the mean_t of every rounded row and of S1/S2,
#    recomputed from the per-w traveltime arrows with stranded clients at the 120-min cutoff
#    -> doc/mean_t_stranded.csv  (rows logged before 15 Sep 2026 counted them at 0 min)
julia --startup-file=no recompute_mean_t.jl

# 0b. optional (#48): pin the cross-λ of every front with extra LP solves around its crossing
#     (see "The cross-λ" below). cross_pin_tasks.py writes the diagonal and the frontier rows
#     of every front -> doc/cross_pin_tasks.tsv; pin_cross.jl (repo root, one travel function
#     per process, usage in its header) writes logs/pin_<area>_<FUNC>.log and
#     logs/pingroup_<country>_<FUNC>.log, whose rows step 1 merges and whose summaries step 5 reads.
#     A second round of a country's own front only: PIN_GROUP_ONLY=1 PIN_OUT_DIR=logs/pin_round2.
PYTHONIOENCODING=utf-8 python cross_pin_tasks.py
cd .. && PIN_AREA=Netherlands TRAVEL_FUNC=LINEAR julia --project=julia_env pin_cross.jl > logs/pinrun_Netherlands_LINEAR.log
cd doc

# 0c. optional: S1 again, for a sweep whose S1 predates the #52 bisection (Poland as a whole,
#     LINEAR, done 25 Dec 2026). pin_cross.jl with PIN_S1=1 bisects today's location count on
#     the current LP and writes logs/s1pin_<area>_<FUNC>.log; step 1 merges its rows and takes
#     its S1, and the S1 arrows in LocalData are replaced. Run step 0b afterwards if the
#     crossing leaves its pinned pair.
cd .. && PIN_S1=1 PIN_AREA=Poland TRAVEL_FUNC=LINEAR julia --project=julia_env pin_cross.jl > logs/s1pinrun_Poland_LINEAR.log
cd doc

# 1. parse logs/{sweep,refine,tail}_<region>_<FUNC>.log  ->  doc/deck_data.json
#    (also writes doc/polish_rows.tsv, the rows with their multistart travel, for step 1b)
PYTHONIOENCODING=utf-8 python build_deck_data.py
PYTHONIOENCODING=utf-8 python check_s1s2.py       # S1 within max(1, 1%) of today's count, S2 within 1% of today's travel

# 1b. optional (#55): polish the stored multistart sets of rows whose gap vs the bound at
#     their count is >= FULL_SWAP_MIN_GAP %, by unrestricted swaps, without re-solving the LP;
#     only sets that still match their log row are used ("stale" ones are listed and left).
#     -> doc/full_swap_polish_<FUNC>.csv (+ arrows under lambda_sweep/<FUNC>/polished/);
#     then re-run step 1, which applies them (multi/mean_t of polished rows; multi_ms keeps
#     the multistart value) and warns if a polished row would move S2.
cd .. && FULL_SWAP_MIN_GAP=1 TRAVEL_FUNC=LINEAR   julia --startup-file=no polish_tail.jl
         FULL_SWAP_MIN_GAP=1 TRAVEL_FUNC=LOGISTIC julia --startup-file=no polish_tail.jl
cd doc && PYTHONIOENCODING=utf-8 python build_deck_data.py

# 2. render the per-region charts  ->  doc/charts/<region>_<FUNC>.png   (matplotlib)
PYTHONIOENCODING=utf-8 python build_charts.py
#    and the Netherlands maps (baseline | S1 | S2 travel time per 1-km cell, from the arrows
#    the sweep wrote)  ->  doc/charts/maps_Netherlands_LINEAR.png; build_deck.mjs puts it on
#    the slide after the Netherlands results slide
julia --startup-file=no nl_maps.jl Netherlands LINEAR
PYTHONIOENCODING=utf-8 python nl_maps.py Netherlands LINEAR

# 3. assemble region + summary slides  ->  doc/region_summary.pptx      (Node + pptxgenjs)
#    The cross-λ columns of the S1/S2 tables (p62-63) come from frontier_metrics_interp3.json,
#    which step 5 writes: after new sweep data run it first, or those columns lag one build.
PYTHONIOENCODING=utf-8 python frontier_metrics.py interp3
npm install        # first time only (installs pptxgenjs locally)
node build_deck.mjs                 # flags: --only <REGION>, --no-summary, --out <file>

# 4. merge concept slides 1-4 + new slides  ->  doc/lambda_sweep5.pptx  (PowerPoint COM)
powershell -ExecutionPolicy Bypass -File merge_deck.ps1

# 5. the analysis section at the end of the deck  (PowerPoint COM; idempotent)
PYTHONIOENCODING=utf-8 python frontier_metrics.py interp3                    # rectangle, crossing, lambda_cross
METRIC_SUFFIX=interp3 PYTHONIOENCODING=utf-8 python frontier_charts.py       # ranked lists + point clouds
METRIC_SUFFIX=interp3 PYTHONIOENCODING=utf-8 python cross_lambda_scatter.py          # cross-lambda vs residents per location, by archetype
PYTHONIOENCODING=utf-8 python cross_lambda_table.py                             # the cross-lambda csv (also the input of cfg/cross_lambda_map.dms)
powershell -ExecutionPolicy Bypass -File run_cross_lambda_map.ps1               # UNSANDBOXED: the GeoDMS GUI draws the two maps and copies them to the clipboard
PYTHONIOENCODING=utf-8 python cross_lambda_map_figure.py LINEAR                 # crop + legend -> charts/cross_lambda_map_LINEAR[_slide].png
PYTHONIOENCODING=utf-8 python cross_lambda_map_figure.py LOGISTIC
PYTHONIOENCODING=utf-8 python lambda_axis_chart.py            # the sweep along lambda: AGGREGATE + Netherlands
powershell -ExecutionPolicy Bypass -File rebuild_analysis_slides.ps1   # from the repo root: doc\...
```

Step 5 deletes any earlier analysis slides (matched by title prefix) and appends the current
chart set, so it can be re-run after regenerating any of its charts. Check that PowerPoint is
not open before running it: the script quits the COM instance it attaches to.

## What each region chart shows  (per `build_charts.py`)

x = `sum_y` (LP-relaxed facility count). Two charts per region: LINEAR | LOGISTIC.

- **left axis** — total travel cost: `travel_relax` (LP lower bound, dashed grey) and
  `travel_multi` (multistart, solid blue). `travel_topp` / `travel_greedy` are intentionally omitted.
- **2nd left axis** — `frac_x` (count of fractional x-variables), green, shaded.
- **right axis** — `log₁₀(w)` (the sweep weight used at each point), amber dashed.
- **★ baseline** = current network at `(cells, cost)`; **◆ S1**, **■ S2** on the multistart curve.
- LINEAR y starts at 0; **LOGISTIC y is stretched** to the data (non-zero origin) so the
  small relax↔multi gap is visible.

## The cross-λ  (per `frontier_metrics.py`)

B is today's network (locations, travel). S1 is the frontier point at today's number of
locations and S2 the frontier point at today's travel; both are read off the multistart
frontier by linear interpolation between the two points around them. The diagonal runs from
B to C = (locations of S2, travel of S1), and its crossing with the frontier is the point
that saves locations and travel in the same proportion.

`lambda_cross` is the λ of the LP frontier at the crossing (λ = w · 100,000). Since
23 December 2026 it is computed from the two LP solutions around the crossing's count,
P (more locations) and Q: it is the λ at which P and Q cost the same,
(relax_Q − relax_P) / (sum_y_P − sum_y_Q). The true λ at the crossing lies between the λ's
of P and Q (`lambda_band`, with `cross_lp_pair_w` their w's). `pin_cross.jl` narrows that
pair to a w ratio of at most 1.01, or until P and Q are neighbours on the LP frontier; then
the λ is exact (`lambda_exact`). When P and Q are the pair of the pin log, `lambda_cross` is
the pin log's `lambda_tie` at full precision. `lambda_cross_interp` keeps the earlier rule
(w interpolated linearly between the two frontier points around the crossing), for comparison.
`export_issue48.py`, and through it `cross_lambda_table.py`, takes the cross-λ from the same
function (`metrics_of`), with the λ's of P and Q as extra columns.

For a country summed from its NUTS-1 regions only the w's that every region solved count
for P and Q. The deck interpolates a region at the other w's, so new rows of a region change
the country's frontier between the common w's, and with it S1, S2 and the diagonal. The
same holds for a single area when new rows land near S1 or S2. After a pin run the crossing
can therefore lie just outside the pinned pair; `lambda_cross` then comes from the pair that
does hold it, and `lambda_band` shows how wide that pair is. A second round of the country's
front (step 0b) narrows it again.

## Notes
- Rendering / QA on this machine (no LibreOffice): PowerPoint COM `Slide.Export(png,"PNG",1600,900)`.
- `merge_deck.ps1` never calls `$pp.Quit()` — COM may attach to a running PowerPoint where
  the base deck is open, and Quit would close the user's session. It edits a temp **copy**.
- `doc/node_modules`, `doc/charts`, `doc/region_summary.pptx` are git-ignored (regenerated).
- Methodology: see the project memory (greedy-rounding, parse-compare). Sweep logs are the
  inputs; regenerate them only when re-running the optimisation (slow).
