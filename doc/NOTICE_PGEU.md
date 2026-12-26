# Spanish pharmacy data: PGEU disclaimer

The Spanish pharmacy locations used in this project come from PGEU (Pharmaceutical Group of the European Union), received through the OECD in December 2026. PGEU allows their use for the Optimal project only, no publication of data per pharmacy, and requires this disclaimer, verbatim, with every result that uses them:

> Although this information is based on public sources, it is the result of cross-referencing various databases at a specific point in time and therefore represents a snapshot; as such, we cannot guarantee that it is fully up to date.

The disclaimer applies to every figure for Spain and its NUTS-1 regions ES1 to ES6, and to every total that includes them, in these files in `doc/`:

- `deck_data.json`, `agg_data.json`, `mean_t_stranded.csv`, `full_swap_polish_LINEAR.csv`, `full_swap_polish_LOGISTIC.csv`: the sweep results per area and their sum over all areas;
- `pharmacy_descriptives.csv`, `pharmacy_descriptives_nuts1.csv`: residents per pharmacy and per location today;
- `degurba_gains.csv`: travel time per degree of urbanisation;
- `frontier_metrics_interp3.json`, `frontier_metrics_interp3.csv`, `cross_lambda_table.csv`, `cross_lambda_residuals_LINEAR.csv`, `cross_lambda_residuals_LOGISTIC.csv`, `cross_pin_tasks.tsv`, `issue48_crossings.csv`, `issue48_sweep_results.csv`: the frontier metrics and the cross-λ;
- `lambda_sweep6.pptx`, `lambda_sweep6.1.pptx`, `lambda_sweep6.2.pptx` and `img/cross_lambda_map_*.png`, which carry the disclaimer themselves.

A new slide, chart or table with Spanish results needs the disclaimer as well (see `README_deck.md`).
