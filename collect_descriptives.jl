# Collect the per-study-area Pharmacies_Descriptives/<area>.arrow files (written by
# /Analyses/Pharmacies/Descriptives/Table) into CSV tables for the deck:
#   <out_csv>            country level (NL + the countries with data)
#   <out_csv>_nuts1.csv  same, with each country's NUTS1 regions listed below it
#   julia collect_descriptives.jl <arrow_dir> [out_csv]
include(joinpath(@__DIR__, "settings.jl"))   # Arrow, and the region exclusion of the model (issue #49)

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
    n_res = sum(Float64(Arrow.Table(f).n_residents[1]) for f in rows)
    return cells_row(name, [cnt[k] for k in ks], [cat[k] for k in ks], n_res)
end

# The row of France without its overseas regions: they lie within the country polygon, so their
# pharmacies are in the study area, but outside the population grid, so their residents are not.
# The pharmacies per cell come from /Analyses/Pharmacies/Descriptives/LocationTable
# (<arrow_dir>/locations) and the catchments from the stored OD table of the country: every
# client goes to its fastest pharmacy, the first one in the table on a tie, as min_index does.
const WITHOUT_OVERSEAS = ["France"]

function row_within_population_grid(name; keep_overseas = false)
    loc = Arrow.Table(joinpath(dir, "locations", name * ".arrow"))
    src(s) = Arrow.Table(joinpath(LOCAL_DATA_PROJ_DIR, "ExistingPharmacies", "$(name)_$(s).arrow"))
    clients, cells, od = src("i"), src("j"), src("od")
    loc.x == cells.x && loc.y == cells.y || error("$name: LocationTable and the OD table list other cells")
    pop     = Float64.(clients.total_pop)
    nearest = zeros(Int, length(pop))
    t_min   = fill(Inf32, length(pop))
    for (c, f, t) in zip(od.client_rel, od.facility_rel, od.t_ij)
        t < t_min[c+1] && (t_min[c+1] = t; nearest[c+1] = f + 1)
    end
    catchment = zeros(length(cells.x))
    for i in eachindex(pop)
        nearest[i] > 0 && (catchment[nearest[i]] += pop[i])
    end
    keep = keep_overseas ? trues(length(catchment)) : loc.in_population_grid .== 1
    all(==(0.0), catchment[.!keep]) || error("$name: a pharmacy outside the population grid has a catchment")
    println("  $name: $(count(!, keep)) cell(s) with $(sum(Int.(loc.n_pharmacies[.!keep]))) pharmacies outside the population grid left out")
    return cells_row(name, Int.(loc.n_pharmacies[keep]), catchment[keep], sum(pop))
end

# The row of an area from the pharmacies and the catchment of each of its 1 km cells.
function cells_row(name, c_cnt, c_cat, n_res)
    p_cat = vcat([fill(c_cat[i] / c_cnt[i], c_cnt[i]) for i in eachindex(c_cnt)]...)
    multi = c_cnt .> 1
    row = Dict{Symbol,Any}(
        :study_area => name,
        :n_pharmacies => sum(c_cnt), :n_pharmacy_cells => length(c_cnt),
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

# Residents of the NUTS regions that the model leaves out because no pharmacy can be reached
# there: the Azores and Madeira, for which there are no pharmacy data. The table leaves them out
# as well, so that its residents are those of the S1/S2 results.
function excluded_residents(a)
    excluded, level, _ = excluded_nuts_regions(a)
    isempty(excluded) && return 0.0
    clients = Arrow.Table(joinpath(LOCAL_DATA_PROJ_DIR, "ExistingPharmacies", a * "_i.arrow"))
    return sum(Float64.(clients.total_pop)[in_excluded_region(clients, excluded, level)])
end

# One row per area: the GeoDMS arrow of the area, the pooled row of Romania and Spain, or the
# row of France without its overseas regions.
function area_row(a)
    haskey(pooled, a) && return pooled_row(a, pooled[a])
    a in WITHOUT_OVERSEAS && return row_within_population_grid(a)
    f = joinpath(dir, a * ".arrow")
    isfile(f) || return nothing
    t = Arrow.Table(f)
    row = Dict{Symbol,Any}(c => getproperty(t, c)[1] for c in propertynames(t))
    n_out = excluded_residents(a)
    if n_out > 0
        println("  $a: $(round(Int, n_out)) residents of regions without pharmacy data left out")
        row[:n_residents] -= n_out
        row[:residents_per_pharmacy] = row[:n_residents] / row[:n_pharmacies]
    end
    return row
end

function write_table(order, path)
    rows = [(a, area_row(a)) for a in order]
    rows = [(a, r) for (a, r) in rows if r !== nothing]
    isempty(rows) && (println("  (no arrow files for $path)"); return rows)
    first_file = first(joinpath(dir, a * ".arrow") for (a, _) in rows if !haskey(pooled, a) && !(a in WITHOUT_OVERSEAS))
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
