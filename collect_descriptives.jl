# Collect the per-study-area Pharmacies_Descriptives/<area>.arrow files (written by
# /Analyses/Pharmacies/Descriptives/Table) into CSV tables for the deck:
#   <out_csv>            country level (NL + the countries with data)
#   <out_csv>_nuts1.csv  same, with each country's NUTS1 regions listed below it
#   julia collect_descriptives.jl <arrow_dir> [out_csv]
using Arrow

dir      = length(ARGS) >= 1 ? ARGS[1] : "C:/LocalData/networkmodel_eu/Pharmacies_Descriptives"
out_csv  = length(ARGS) >= 2 ? ARGS[2] : joinpath(dir, "descriptive_table.csv")
nuts_csv = replace(out_csv, r"\.csv$" => "_nuts1.csv")

# Iceland omitted: outside the Ardeco population grid (0 residents → meaningless catchments).
# Romania and Spain are run per NUTS1 region only (Spain as a country would include the Canary
# Islands, outside the population grid). Their country row pools the pharmacy cells that
# /Analyses/Pharmacies/Descriptives/CellTable writes per region into <arrow_dir>/cells. The
# residents of a region are assigned to the road-nearest pharmacy in that region, as in the
# regional rows.
pooled = Dict("Romania" => ["RO1", "RO2", "RO3", "RO4"],
              "Spain"   => ["ES1", "ES2", "ES3", "ES4", "ES5", "ES6"])
country_order = ["Austria", "Belgium", "Bulgaria", "Croatia", "Czechia", "Denmark", "Estonia",
                 "Finland", "France", "Hungary", "Ireland", "Italy", "Latvia", "Lithuania",
                 "Luxembourg", "Netherlands", "Norway", "Poland", "Portugal", "Romania", "Slovenia",
                 "Spain", "Sweden"]
nuts1_order   = ["Netherlands",
                 "France", "FR1", "FRB", "FRC", "FRD", "FRE", "FRF", "FRG", "FRH", "FRI", "FRJ", "FRK", "FRL", "FRM",
                 "Italy", "ITC", "ITF", "ITG", "ITH", "ITI",
                 "Sweden", "SE1", "SE2", "SE3",
                 "Romania", "RO1", "RO2", "RO3", "RO4",
                 "Spain", "ES1", "ES2", "ES3", "ES4", "ES5", "ES6"]

fmt(x) = x isa AbstractFloat ? (isinteger(x) ? string(Int(round(x))) : string(round(x; digits = 1))) : string(x)

# The percentile of rth_element in GeoDMS: linear interpolation at rank r·(n−1) of the sorted
# values, with r as the float32 that Analyses.dms passes (0.10f etc.). Checked against the
# regional rows, which it reproduces exactly.
function rth(sorted_v, r)
    n = length(sorted_v)
    h = Float64(Float32(r)) * (n - 1)
    lo = floor(Int, h)
    hi = min(lo + 1, n - 1)
    return sorted_v[lo+1] + (h - lo) * (sorted_v[hi+1] - sorted_v[lo+1])
end

# The row of a pooled country, with the columns of /Analyses/Pharmacies/Descriptives/Table.
# A 1 km cell with pharmacies in two regions (on their border) appears in both regional
# exports; it becomes one cell here, with the pharmacies and catchments of both added up.
function pooled_row(name, regions)
    rows  = [joinpath(dir, r * ".arrow") for r in regions]
    cells = [joinpath(dir, "cells", r * ".arrow") for r in regions]
    all(isfile, rows) && all(isfile, cells) || return nothing
    cnt = Dict{Tuple{Int32,Int32},Int}()
    cat = Dict{Tuple{Int32,Int32},Float64}()
    n_listed = 0
    for f in cells
        t = Arrow.Table(f)
        for i in eachindex(t.catchment)
            k = (t.grid_row[i], t.grid_col[i])
            cnt[k] = get(cnt, k, 0) + Int(t.n_pharmacies[i])
            cat[k] = get(cat, k, 0.0) + Float64(t.catchment[i])
            n_listed += 1
        end
    end
    n_merged = n_listed - length(cnt)
    n_merged > 0 && println("  $name: $n_merged cell(s) on a regional border merged")
    ks    = collect(keys(cnt))
    c_cnt = [cnt[k] for k in ks]
    c_cat = [cat[k] for k in ks]
    p_cat = vcat([fill(c_cat[i] / c_cnt[i], c_cnt[i]) for i in eachindex(ks)]...)
    n_res = sum(Float64(Arrow.Table(f).n_residents[1]) for f in rows)
    multi = c_cnt .> 1
    row = Dict{Symbol,Any}(
        :study_area => name,
        :n_pharmacies => sum(c_cnt), :n_pharmacy_cells => length(ks),
        :n_residents => n_res, :residents_per_pharmacy => n_res / sum(c_cnt),
        :n_cells_multi => count(multi),
        :avg_pharm_in_multi => any(multi) ? sum(c_cnt[multi]) / count(multi) : NaN,
        :max_pharm_in_cell => maximum(c_cnt))
    for (pre, v) in (("cell_", c_cat), ("pharm_", p_cat))
        sv = sort(v)
        nz = filter(>(0.0), sv)
        row[Symbol(pre * "n_empty")] = count(==(0.0), sv)
        row[Symbol(pre * "min_nz")]  = isempty(nz) ? NaN : nz[1]
        row[Symbol(pre * "min")]     = sv[1]
        for r in (0.10, 0.25, 0.50, 0.75, 0.90)
            row[Symbol(pre * "p" * string(round(Int, 100 * r)))] = rth(sv, r)
        end
        row[Symbol(pre * "max")] = sv[end]
        row[Symbol(pre * "avg")] = sum(sv) / length(sv)
    end
    return row
end

# One row per area: the GeoDMS arrow of the area, or the pooled row of Romania and Spain.
function area_row(a)
    haskey(pooled, a) && return pooled_row(a, pooled[a])
    f = joinpath(dir, a * ".arrow")
    isfile(f) || return nothing
    t = Arrow.Table(f)
    return Dict{Symbol,Any}(c => getproperty(t, c)[1] for c in propertynames(t))
end

function write_table(order, path)
    rows = [(a, area_row(a)) for a in order]
    rows = [(a, r) for (a, r) in rows if r !== nothing]
    isempty(rows) && (println("  (no arrow files for $path)"); return rows)
    first_file = first(joinpath(dir, a * ".arrow") for (a, _) in rows if !haskey(pooled, a))
    cols = collect(propertynames(Arrow.Table(first_file)))
    for (a, r) in rows
        missing_cols = setdiff(cols, keys(r))
        isempty(missing_cols) || error("$a lacks the columns $missing_cols")
    end
    open(path, "w") do io
        println(io, join(string.(cols), ","))
        for (a, r) in rows
            println(io, join([fmt(r[c]) for c in cols], ","))
        end
    end
    println("wrote $path  ($(length(rows)) rows, $(length(cols)) cols)")
    return rows
end

write_table(country_order, out_csv)
files = write_table(nuts1_order, nuts_csv)

# compact echo of the headline columns (full table)
key = [:study_area, :n_pharmacies, :n_pharmacy_cells, :residents_per_pharmacy, :max_pharm_in_cell, :cell_p50]
println(join(rpad.(string.(key), 14), " "))
for (a, r) in files
    println(join([rpad(fmt(get(r, c, "")), 14) for c in key], " "))
end
