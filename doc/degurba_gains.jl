# Per-client travel time today and at the pinned S1/S2, for the deck's slide on the S1/S2
# gains by degree of urbanisation. Reads, per study area, the client cells of the sweep
# (NewPharmacies/<area>_i.arrow, cells with residents outside the NUTS regions that #49
# leaves out, by excluded_nuts_regions of settings.jl, and in the sweep's OD, so within
# 120 min of some candidate location) and the travel times the sweep wrote
# for the baseline and the pinned S1/S2 (lambda_sweep/<FUNC>/{baseline,S1,S2}/traveltime.arrow).
# A client cell absent from a scenario's arrow has no open pharmacy in its choice set
# (stranded) and is written with t = 120 min, the cutoff the deck's mean travel times use.
# degurba_gains.py calls this script, adds the DEGURBA class of each cell and aggregates.
#   julia --startup-file=no doc/degurba_gains.jl <out.csv> <FUNC> <area> [<area> ...]
#   -> <out.csv>: area, x, y, pop, t_base, t_S1, t_S2
using Arrow, Printf
include(joinpath(@__DIR__, "..", "settings.jl"))

length(ARGS) >= 3 || error("usage: degurba_gains.jl <out.csv> <FUNC> <area> [<area> ...]")
out, func, areas = ARGS[1], ARGS[2], ARGS[3:end]
const T_STRANDED = 120.0

function tmap(dir)
    t = Arrow.Table(joinpath(dir, "traveltime.arrow"))
    Dict{Int,Float64}(zip(Int.(t[:id]), Float64.(t[:t_ij])))
end

mkpath(dirname(out))
open(out, "w") do io
    println(io, "area,x,y,pop,t_base,t_S1,t_S2")
    for area in areas
        base = joinpath(LOCAL_DATA_PROJ_DIR, "ExistingPharmacies", area, "lambda_sweep", func, "baseline")
        newd = joinpath(LOCAL_DATA_PROJ_DIR, "NewPharmacies", area, "lambda_sweep", func)
        loc = Arrow.Table(joinpath(LOCAL_DATA_PROJ_DIR, "NewPharmacies", "$(area)_i.arrow"))
        ids = Int.(loc[:id]); xs = Float64.(loc[:x]); ys = Float64.(loc[:y])
        pop = Float64.(collect(client_weight_col(loc)))
        excl, lvl, _ = excluded_nuts_regions(area)      # #49: the regions the sweep leaves out
        out_of_scope = in_excluded_region(loc, excl, lvl)
        # a cell that no candidate location reaches within 120 min is not in the sweep's OD;
        # the sweep's mean travel times leave it out, so this script does too
        inod = falses(length(ids))
        for r in Arrow.Table(joinpath(LOCAL_DATA_PROJ_DIR, "NewPharmacies", "$(area)_od.arrow"))[:client_rel]
            inod[r + 1] = true
        end
        out_of_scope .|= .!inod
        tb, t1, t2 = tmap(base), tmap(joinpath(newd, "S1")), tmap(joinpath(newd, "S2"))
        f(d, id) = get(d, id, T_STRANDED)
        n = 0
        for k in eachindex(ids)
            pop[k] > 0 && !out_of_scope[k] || continue
            @printf(io, "%s,%.0f,%.0f,%.0f,%.3f,%.3f,%.3f\n", area, xs[k], ys[k], pop[k],
                    f(tb, ids[k]), f(t1, ids[k]), f(t2, ids[k]))
            n += 1
        end
        println("$area $func: $n client cells")
        flush(stdout)
    end
end
println("wrote $out")
