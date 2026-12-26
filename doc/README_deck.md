# Lambda-sweep results deck — generation pipeline

The per-region results deck (`lambda_sweep6.2.pptx` since 26 December 2026; each version is
a new file, earlier ones keep their names) is **generated from the sweep logs**, not
hand-edited. Three concept slides come from `lambda_sweep4.pptx` (its slides 2–4; its
title slide is dropped); every other slide, the title included, is generated.

The slide order is not fixed: `build_deck.mjs` computes every page number from the data (how
many areas, how many parts the descriptive tables need) and writes them to
`doc/deck_pages.json`, with the base-deck slides to move and the page references on base
slides to patch. Every page reference on a generated slide comes from the same numbers,
and `merge_deck.ps1` and `rebuild_analysis_slides.ps1` read the file.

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

# 0d. optional: extra grid points where an LP timed out. run_resweep_batch.ps1 -TailFrom/-TailTo
#     solves the grid between two w's (SWEEP_TAIL_ONLY=1) and writes logs/tail_<area>_<FUNC>.log,
#     whose rows step 1 merges; SWEEP_MULTS sets the grid within a decade. Belgium LOGISTIC,
#     26 Dec 2026: w = 0.002 to 0.005 in steps of 0.0005, where the sweep's step to 0.005 had
#     hit the hour (it stopped the summed frontier at 0.002). No recompute_mean_t.jl needed:
#     tail rows log their mean_t with the stranded clients at the cutoff. Their multistart
#     sets rounded 21-54% above the bound, so step 1b polished them (POLISH_ONLY=Belgium).
#     The tail run also re-solves its -TailFrom w and overwrites that w's folder, while step 1
#     keeps the sweep's row there; step 1b then calls that row "stale": put its earlier line
#     back in doc/full_swap_polish_<FUNC>.csv (its polished set is untouched).
SWEEP_MULTS=2,2.5,3,3.5,4,4.5,5 powershell -File ../run_resweep_batch.ps1 -Areas Belgium -Funcs LOGISTIC -TailFrom 0.002 -TailTo 0.005 -TailLimit 3600 -Tag be_tail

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
#    and the aggregate over the disjoint areas -> doc/agg_data.json. A w where an LP did
#    not solve (failed_w in deck_data.json, from the "LP at w=... FAILED" lines of the logs,
#    in December 2026 all time limits) splits a curve: no line is drawn across it, only a
#    faint dotted bridge, and the aggregate leaves out every w that some area cannot reach
#    without interpolating across such a gap.
PYTHONIOENCODING=utf-8 python build_charts.py
#    the S1/S2 travel time by degree of urbanisation (DEGURBA 2021): per-client travel times
#    from the baseline and pinned S1/S2 arrows (degurba_gains.jl, called per area), classed
#    and averaged -> doc/degurba_gains.csv, then the two bar charts -> doc/charts/degurba_<FUNC>.png
PYTHONIOENCODING=utf-8 python degurba_gains.py       # --reuse keeps the per-client files in LocalData
PYTHONIOENCODING=utf-8 python degurba_chart.py
#    and the Netherlands maps (baseline | S1 | S2 travel time per 1-km cell, from the arrows
#    the sweep wrote)  ->  doc/charts/maps_Netherlands_LINEAR.png; build_deck.mjs puts it on
#    the slide after the Netherlands results slide
julia --startup-file=no nl_maps.jl Netherlands LINEAR
PYTHONIOENCODING=utf-8 python nl_maps.py Netherlands LINEAR

# 3. assemble region + summary slides  ->  doc/region_summary.pptx      (Node + pptxgenjs)
#    The cross-λ columns of the S1/S2 tables come from frontier_metrics_interp3.json,
#    which step 5 writes: after new sweep data run it first, or those columns lag one build.
PYTHONIOENCODING=utf-8 python frontier_metrics.py interp3
npm install        # first time only (installs pptxgenjs locally)
node build_deck.mjs                 # flags: --only <REGION>, --no-summary, --out <file>

# 4. merge concept slides 1-4 + new slides  ->  doc/lambda_sweep6.2.pptx  (PowerPoint COM);
#    give a new deck a new name with -Out rather than overwrite an earlier version
powershell -ExecutionPolicy Bypass -File merge_deck.ps1 -Out lambda_sweep6.2.pptx

# 5. the analysis section at the end of the deck  (PowerPoint COM; idempotent)
PYTHONIOENCODING=utf-8 python frontier_metrics.py interp3                    # rectangle, crossing, lambda_cross
METRIC_SUFFIX=interp3 PYTHONIOENCODING=utf-8 python frontier_charts.py       # ranked lists + point clouds
METRIC_SUFFIX=interp3 PYTHONIOENCODING=utf-8 python cross_lambda_scatter.py          # cross-lambda vs residents per location, by archetype
PYTHONIOENCODING=utf-8 python cross_lambda_table.py                             # the cross-lambda csv (also the input of cfg/cross_lambda_map.dms)
powershell -ExecutionPolicy Bypass -File run_cross_lambda_map.ps1               # UNSANDBOXED: the GeoDMS GUI draws the two maps and copies them to the clipboard
PYTHONIOENCODING=utf-8 python cross_lambda_map_figure.py LINEAR 861 169 1963 997   # crop + legend -> charts/cross_lambda_map_LINEAR[_slide].png
PYTHONIOENCODING=utf-8 python cross_lambda_map_figure.py LOGISTIC 861 169 1963 997
#    the four numbers are the crop box in the capture's pixels (left top right bottom); the
#    default fits a 1035-px capture, the box above the 2804 x 997 capture of December 2026.
#    Check the composed figure: a capture on another screen needs another box.
PYTHONIOENCODING=utf-8 python lambda_axis_chart.py            # the sweep along lambda: AGGREGATE + Netherlands
powershell -ExecutionPolicy Bypass -File rebuild_analysis_slides.ps1 -Deck doc\lambda_sweep6.2.pptx   # from the repo root
```

Step 5 deletes any earlier analysis slides (matched by title prefix) and appends the current
chart set, so it can be re-run after regenerating any of its charts. At the end it sets the author and
the last editor in the file properties to Object Vision; saving the deck in PowerPoint afterwards
writes the name of the Windows user again. Check that PowerPoint is
not open before running it: the script quits the COM instance it attaches to.

## What each region chart shows  (per `build_charts.py`)

x = `sum_y` (LP-relaxed facility count). Two charts per region: LINEAR | LOGISTIC.

- **left axis** — total travel cost: `travel_relax` (LP lower bound, dashed grey) and
  `travel_multi` (multistart, solid blue). `travel_topp` / `travel_greedy` are intentionally omitted.
- **2nd left axis** — `frac_x` (count of fractional x-variables), green, shaded.
- **right axis** — `log₁₀(w)` (the sweep weight used at each point), amber dashed.
- **★ baseline** = current network at `(cells, cost)`; **◆ S1**, **■ S2** on the multistart curve.
- a faint dotted grey line bridges w's where the LP did not solve (legend "not computed (LP
  time limit)"); S1 and S2 are never interpolated across such a gap.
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
- The Spanish pharmacy data come from PGEU, which requires a disclaimer, verbatim, with every result
  that uses them. `build_deck.mjs` (`pgeuNote`), `rebuild_analysis_slides.ps1` and the titled map in
  `doc/img` add it wherever a Spanish area is in the figures; a new slide with Spanish results needs it too.
- Rendering / QA on this machine (no LibreOffice): PowerPoint COM `Slide.Export(png,"PNG",1600,900)`.
- `merge_deck.ps1` never calls `$pp.Quit()` — COM may attach to a running PowerPoint where
  the base deck is open, and Quit would close the user's session. It edits a temp **copy**.
- `doc/node_modules`, `doc/charts`, `doc/region_summary.pptx` are git-ignored (regenerated).
- The ranked lists, point clouds and the cross-λ scatter leave out every country summed from
  its NUTS-1 regions (`aggregated_from` in deck_data.json) and the direct Poland sweep, so
  each area counts once. An area without a row in `policy_typology.csv` is drawn grey as "no
  typology" or "no archetype"; a new country gets its row in `policy_typology.py`, from the OECD
  slides in `Typology_Countries_to_share.pptx`, before the charts are drawn.
- Methodology: see the project memory (greedy-rounding, parse-compare). Sweep logs are the
  inputs; regenerate them only when re-running the optimisation (slow).
