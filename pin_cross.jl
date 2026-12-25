# Pin the crossing of the diagonal with the frontier: the cross-λ (doc/frontier_metrics.py),
# by the dichotomic (NISE) method for a bi-objective LP (Cohon 1979), with the sweep's own LP.
#
# The diagonal runs from today's network B = (locations, travel) to the far corner
# C = (locations of S2, travel of S1). Its crossing with the deck's frontier (the rounded
# multistart points) was interpolated between the two sweep points around it, and the
# cross-λ with it, linearly in w. Here the two LP points around the crossing (by the LP count
# sum_y; the multistart opens round(sum_y)) are P (more locations, lower w) and Q. The LP is
# solved at the λ where P and Q cost the same,
#     λ_tie = (relax_Q − relax_P) / (sum_y_P − sum_y_Q),
# the slope of the chord between them. A solution that is cheaper there than P and Q is a new
# vertex of the LP frontier between them: it replaces P or Q, the bracket narrows, and the
# step repeats. No cheaper solution means P and Q are neighbours on the LP frontier: the
# frontier between them is the chord, and λ_tie is exactly the λ at every point of it,
# the crossing included. Every solve is also rounded (multistart), so the deck's frontier
# gains a point there, and the crossing is computed again on the frontier with that point.
#
# Countries that the deck shows as the sum of their NUTS-1 regions (doc/build_deck_data.py,
# AGGREGATES) are pinned as a group: the LP separates by region, so the sum of the regions'
# LP optima at one λ is the country's LP optimum at that λ, and NISE runs on the sums. One
# process holds every region's LP and solves the regions side by side (Julia threads). It
# first pins each region's own crossing, then the country's. Only w's that every region
# solved count for the country's frontier here (the deck interpolates the others).
#
# Before the first NISE step every LP walks warm over the sweep's 1-2-5 grid up to just below
# its bracket, LP only. A cold solve in the middle of the frontier can take hours (the tail
# runs: PL9 LINEAR w=1.0 took 4 h cold), a warm grid step takes what it took in the sweep.
# The walk also checks that the OD table and the settings have not changed since the sweep:
# the LP optimum at a w is unique, so at every grid point the sweep logged, relax + λ·sum_y
# must equal the LP objective here (up to the log's rounding). A mismatch ends that area.
#
# Input: doc/cross_pin_tasks.tsv (doc/cross_pin_tasks.py writes it from doc/deck_data.json):
# per front the fixed diagonal (B, C) and every row of the deck's frontier; per country group
# its diagonal and its regions. The diagonal stays fixed during the run; doc/frontier_metrics.py
# recomputes everything from the new rows afterwards.
#
# Output (PIN_OUT_DIR, default logs/):
#   pin_<area>_<FUNC>.log        the new rows of an area as a "Combined sweep" table (which
#                                doc/build_deck_data.py merges into the area's frontier, like
#                                the tail_ logs), then the pin summary of the area's own crossing
#   pingroup_<group>_<FUNC>.log  the country's rows (sums of its regions) and its pin summary
#   A second round for a country (PIN_GROUP_ONLY=1) goes to PIN_OUT_DIR=logs/pin_round2.
#   NewPharmacies/<area>/lambda_sweep/<FUNC>/w=<w>/   arrows of every new row, as the sweep writes them
# stdout is the progress log; its last line is "pin run complete", or "pin run failed: <areas>"
# (exit code 1) when an area or the group ended with an error; such an area's log then ends in
# "pin status: failed" instead of "pin status: done".
#
# Usage, one travel function per process like the sweep:
#   PIN_AREA=Netherlands TRAVEL_FUNC=LINEAR julia --project=julia_env pin_cross.jl > logs/pinrun_Netherlands_LINEAR.log
#   PIN_GROUP=Spain TRAVEL_FUNC=LOGISTIC julia --project=julia_env --threads=6 pin_cross.jl > logs/pinrun_group_Spain_LOGISTIC.log
#   PIN_S1=1 PIN_AREA=Poland TRAVEL_FUNC=LINEAR julia --project=julia_env pin_cross.jl > logs/s1pinrun_Poland_LINEAR.log
#     (S1 again instead of the crossing, see PIN_S1; its log is s1pin_Poland_LINEAR.log)

# A solve in the middle of a big region's frontier can take more than the sweep's hour
# (Poland's direct sweep: 4.7 h at w = 0.1). A timed-out solve ends the area, so the default
# limit here is 4 h; LP_TIME_LIMIT overrides it.
haskey(ENV, "LP_TIME_LIMIT") || (ENV["LP_TIME_LIMIT"] = "14400")
ENV["COUNTRIES"] = ""                       # include the sweep's code without running it
include("lambda_sweep_simplex.jl")
using Dates

# --- parameters ----------------------------------------------------------------------------
# Stop when the w of P and Q differ by at most this factor. 1.01 is the floor the sweep's
# S1/S2 bisection uses (bisect!: below it the multistart rounding noise dominates); the true
# cross-λ then lies within 1 % of λ_tie, and usually much closer. Once the bracket is that
# narrow, one more solve at λ_tie tells whether P and Q are neighbours (λ_tie exact).
const PIN_W_RATIO    = parse(Float64, get(ENV, "PIN_W_RATIO", "1.01"))
# At most this many NISE solves per front (an area's own, or a country group's).
const PIN_MAX_SOLVES = parse(Int, get(ENV, "PIN_MAX_SOLVES", "8"))
# The solve's w is λ_tie / FACILITY_MIN_COSTS rounded to this many significant digits: the
# sweep's logs print w with 5, so the logged w is the w that was solved.
const PIN_W_SIGDIGITS = 5
# Relative tolerance on LP objective values: below it two values count as equal.
const PIN_REL_TOL    = parse(Float64, get(ENV, "PIN_REL_TOL", "1e-7"))
# How far (relative) a new LP value may lie BELOW a logged one before the run stops. A row
# logged before 10 July 2026 comes from the LP in which every client had to be served (Σx = 1);
# the current LP may leave a client unserved at the price BIG (build_lp_warmstart), which can
# only lower the optimum, and does so once λ is high enough that a facility for a few remote
# clients costs more than leaving them unserved. Of the sweep logs only those of Poland as a
# whole (sweep_Poland_LINEAR.log of 4 July, sweep_Poland_LOGISTIC.log of 5 July) are from that
# LP: at w = 0.1 (LINEAR) the current LP is 8.0e-6 lower. The gap tends to grow with λ; 1e-3 leaves room
# for it around the crossings, and a larger gap would mean that the logged rows are too far
# from the current LP to locate the crossing. A new value inside this band is reported
# (DIFFERS, with HiGHS's residuals) and the run goes on with it; a new value above the log
# keeps the strict tolerance. A changed OD table or setting would show at the small w of the
# walk as well, so the band is used only after the area's walk matched a logged row within the
# strict tolerance.
const PIN_LOWER_REL  = parse(Float64, get(ENV, "PIN_LOWER_REL", "1e-3"))
# A row read from a log carries relax rounded to the unit and sum_y to 0.01, so its objective
# relax + λ·sum_y is known to 0.5 + 0.005·λ; this margin (doubled) is added per logged row
# in the walk's check. NISE itself compares exact values only: a logged row that becomes P or
# Q is solved again (LP only) first, which also checks it against the log.
log_tol(λ) = 1.0 + 0.01 * λ
const PIN_TASKS      = get(ENV, "PIN_TASKS", joinpath(@__DIR__, "doc", "cross_pin_tasks.tsv"))
const PIN_OUT_DIR    = get(ENV, "PIN_OUT_DIR", joinpath(@__DIR__, "logs"))
# Arrows of every new row, and of a new S1 (PIN_S1); PIN_WRITE_ARROWS=0 writes none (a test run).
const PIN_WRITE_ARROWS = get(ENV, "PIN_WRITE_ARROWS", "1") == "1"
# A second round for a country (PIN_GROUP_ONLY=1, with PIN_GROUP) pins only the country's front;
# the regions' own fronts keep the first round's pins. A new solve at a w that only one region
# has would change the deck's interpolation of that region at the w's around it, and with it
# the country's S1, S2 and diagonal: after the first round the crossings of three countries
# moved just outside their pinned pair that way. The group's own solves are at w's that every
# region gets, so the deck sums them without interpolating. Write a second round to its own
# PIN_OUT_DIR, logs/pin_round2 (doc/pin_logs.py), so the first round's logs stay.
const PIN_GROUP_ONLY = get(ENV, "PIN_GROUP_ONLY", "0") == "1"
# S1 again (PIN_S1=1, with PIN_AREA): instead of the crossing, pin S1, the frontier point at
# today's number of locations, by bisection on the LP count as the sweep does it (bisect! in
# lambda_sweep_simplex.jl, #52): between the two LP rows of the area's frontier around today's
# count, after the same warm walk. For a sweep whose S1 predates the bisection of #52 and whose
# refine run did not finish, such as Poland as a whole (LINEAR, swept 4 July 2026).
# A new S1 replaces the area's S1 arrows (the label folder S1 that the .dms reads)
# and its summary goes to s1pin_<area>_<FUNC>.log, which doc/build_deck_data.py takes instead of
# the sweep's S1. The new S1 is only written when it is closer to today's count than every row
# of the frontier.
const PIN_S1 = get(ENV, "PIN_S1", "0") == "1"
# The bisection's tolerance on the LP count, relative to today's count (at least 1 location),
# and its maximum number of solves: the sweep's REFINE_TOL and REFINE_ITERS, with their
# defaults. It also stops when the bracket's w ratio is at most PIN_W_RATIO (the sweep's 1.01).
const S1_TOL_REL    = parse(Float64, get(ENV, "REFINE_TOL", "0.002"))
const S1_MAX_SOLVES = parse(Int, get(ENV, "REFINE_ITERS", "8"))
# HiGHS's own simplex log; off by default because threads interleave it.
const PIN_HIGHS_OUTPUT = get(ENV, "PIN_HIGHS_OUTPUT", "0") == "1"
# The sweep's grid (lambda_sweep_simplex.jl: 1-2-5 per decade from 1e-4).
const SWEEP_GRID = sort([m * 10.0^d for d in -4:1 for m in (1.0, 2.0, 5.0)])

# --- frontier geometry, as doc/frontier_metrics.py computes it ----------------------------
mutable struct PinRow
    w::Float64; lam::Float64; sum_y::Float64; relax::Float64; n_open::Int; multi::Float64
    exact::Bool            # solved in this run (full precision), not read from a log
    ntol::Int              # number of logged rows summed into it (a group row), for log_tol
end

# Lower-left envelope of (n_open, multi): per count the cheapest, then drop every point
# that a point with more locations matches or beats (frontier_metrics.pareto_frontier).
function pareto_env(rows)
    best = Dict{Int, Tuple{Float64, Float64}}()
    for r in rows
        (r.n_open > 0 && isfinite(r.multi)) || continue
        (!haskey(best, r.n_open) || r.multi < best[r.n_open][1]) && (best[r.n_open] = (r.multi, r.w))
    end
    env = Tuple{Float64, Float64, Float64}[]
    for x in sort(collect(keys(best)))
        y, w = best[x]
        while !isempty(env) && y >= env[end][2]
            pop!(env)
        end
        push!(env, (Float64(x), y, w))
    end
    return env
end

function seg_intersect(p1, p2, p3, p4)
    x1, y1 = p1; x2, y2 = p2; x3, y3 = p3; x4, y4 = p4
    den = (x1 - x2) * (y3 - y4) - (y1 - y2) * (x3 - x4)
    abs(den) < 1e-12 && return nothing
    t = ((x1 - x3) * (y3 - y4) - (y1 - y3) * (x3 - x4)) / den
    u = ((x1 - x3) * (y1 - y2) - (y1 - y3) * (x1 - x2)) / den
    (0 <= t <= 1 && 0 <= u <= 1) || return nothing
    return (x1 + t * (x2 - x1), y1 + t * (y2 - y1))
end

function diagonal_cross(rows, B, C)
    env = pareto_env(rows)
    for (a, b) in zip(env, env[2:end])
        hit = seg_intersect(B, C, (a[1], a[2]), (b[1], b[2]))
        hit === nothing || return hit
    end
    return nothing
end

# The LP rows around count xc: P the one with the highest w that still has sum_y ≥ xc,
# Q the next one up in w (the LP count falls monotonically with λ).
function lp_pair(rows, xc)
    rs = sort(rows, by=r -> r.w)
    ip = findlast(r -> r.sum_y >= xc, rs)
    (ip === nothing || ip == length(rs)) && return nothing
    return rs[ip], rs[ip + 1]
end

lam_tie(P, Q) = (Q.relax - P.relax) / (P.sum_y - Q.sum_y)
objective(r, λ) = r.relax + λ * r.sum_y
obj_tol(r, λ) = PIN_REL_TOL * abs(objective(r, λ)) + (r.exact ? 0.0 : r.ntol * log_tol(λ))

# --- one front (an area's own, or a group's) -----------------------------------------------
mutable struct PinFront
    name::String
    B::Tuple{Float64, Float64}
    C::Tuple{Float64, Float64}
    rows::Vector{PinRow}
    solves::Int
    refreshes::Int         # logged rows of P or Q solved again, LP only (not counted in solves)
    confirmed::Bool        # the bracket reached PIN_W_RATIO and got its one confirming solve
    stop::String           # "" while running; neighbours | ratio | max_solves | no_crossing | failed: …
    pair::Any              # (P, Q) at the stop
    cross::Any
end
PinFront(name, B, C, rows) = PinFront(name, B, C, rows, 0, 0, false, "", nothing, nothing)

# The next w to solve for front f, or nothing when f is done (f.stop says why). refresh!(r)
# replaces a logged row's LP values by exact ones (an LP-only solve at its w); without it
# (refresh! === nothing) the pair is only located, as for the end of the walk.
function next_w!(f::PinFront, refresh!)
    f.stop == "neighbours" && return nothing
    local pq
    for _ in 1:4                       # a refresh can move sum_y across the crossing: locate again
        xc = diagonal_cross(f.rows, f.B, f.C)
        if xc === nothing
            f.stop = "no_crossing"; return nothing
        end
        f.cross = xc
        pq = lp_pair(f.rows, xc[1])
        if pq === nothing
            f.stop = "no_lp_bracket"; return nothing
        end
        f.pair = pq
        (refresh! === nothing || all(r -> r.exact, pq)) && break
        for r in pq
            r.exact || (refresh!(r); f.refreshes += 1)
        end
    end
    P, Q = f.pair
    f.solves >= PIN_MAX_SOLVES && (f.stop = "max_solves"; return nothing)
    if Q.w / P.w <= PIN_W_RATIO
        f.confirmed && (f.stop = "ratio"; return nothing)
        refresh! === nothing || (f.confirmed = true)
    end
    w = round(lam_tie(P, Q) / FACILITY_MIN_COSTS, sigdigits=PIN_W_SIGDIGITS)
    if !(P.w < w < Q.w)        # λ_tie outside the bracket: only through the log's rounding
        w = round(sqrt(P.w * Q.w), sigdigits=PIN_W_SIGDIGITS)
        (P.w < w < Q.w) || (f.stop = "ratio"; return nothing)
    end
    return w
end

# After solving f's pair at w (row r): is r a new vertex between P and Q?
function record!(f::PinFront, r::PinRow)
    P, Q = f.pair
    λ = r.w * FACILITY_MIN_COSTS
    f.solves += 1
    push!(f.rows, r)
    new_vertex = objective(r, λ) < min(objective(P, λ) - obj_tol(P, λ), objective(Q, λ) - obj_tol(Q, λ))
    new_vertex || (f.stop = "neighbours")
    return new_vertex
end

# --- an area: its data, its LP and its rows -------------------------------------------------
mutable struct PinArea
    name::String
    target_cells::Int
    front::PinFront
    data::Any
    state::Any
    ptot::Float64          # Σ client population, the constant BIG·Σp of the LP objective
    new_rows::Vector{Any}  # the solve_at_w! results of this run, for the log table
    walk::Vector{String}
    status::String         # ok | failed: …
    matches::Int           # logged rows that matched within obj_tol (walk and refresh)
    differs::Vector{String}  # logged rows above the new LP value inside the PIN_LOWER_REL band
    retries::Vector{String}  # solves that HiGHS stopped with an error and that were solved again from scratch
end

const LOGLOCK = ReentrantLock()
plog(args...) = lock(LOGLOCK) do
    println(Dates.format(now(), "HH:MM:SS"), " ", args...); flush(stdout)
end

function read_tasks(path, func)
    fronts = Dict{String, Any}(); groups = Dict{String, Any}()
    for ln in eachline(path)
        f = split(ln, '\t')
        (length(f) < 3 || f[1] == "rec" || f[3] != func) && continue
        if f[1] == "front"
            fronts[f[2]] = (B=(parse(Float64, f[4]), parse(Float64, f[5])),
                            C=(parse(Float64, f[6]), parse(Float64, f[7])), rows=PinRow[])
        elseif f[1] == "row"
            push!(fronts[f[2]].rows, PinRow(parse(Float64, f[4]), parse(Float64, f[5]), parse(Float64, f[6]),
                                            parse(Float64, f[7]), parse(Int, f[8]), parse(Float64, f[9]), false, 1))
        elseif f[1] == "group"
            groups[f[2]] = (B=(parse(Float64, f[4]), parse(Float64, f[5])),
                            C=(parse(Float64, f[6]), parse(Float64, f[7])), members=String.(split(f[8])))
        end
    end
    return fronts, groups
end

function load_area(name, t)
    data = load_from(NEW_PATH, name)
    state = build_lp_warmstart(data)
    set_optimizer_attribute(state.model, "output_flag", PIN_HIGHS_OUTPUT)
    set_optimizer_attribute(state.model, "time_limit", LP_TIME_LIMIT)
    ptot = sum(Float64(data.wpop[rows[1]]) for (_, rows) in data.locations)
    return PinArea(name, round(Int, t.B[1]), PinFront(name, t.B, t.C, copy(t.rows)), data, state, ptot,
                   Any[], String[], "ok", 0, String[], String[])
end

# HiGHS's own measure of how far the last LP solution is from feasible and from optimal.
function highs_residuals(model)
    opt = unsafe_backend(model)
    info(name) = (p = Ref{Cdouble}(NaN); HiGHS.Highs_getDoubleInfoValue(opt, name, p); round(p[], sigdigits=3))
    return "HiGHS max/sum primal infeasibility $(info("max_primal_infeasibility"))/$(info("sum_primal_infeasibilities")), " *
           "max/sum dual infeasibility $(info("max_dual_infeasibility"))/$(info("sum_dual_infeasibilities"))"
end

# HiGHS can stop a warm-started simplex with OTHER_ERROR at a point that it solves without trouble
# along another path of earlier solves: ES3 LINEAR stopped at w=0.12626 every time after the walk
# of the Spain group (up to w=0.05), and solved that point in 0.2 s after the walk of ES3 alone
# (up to w=0.1), 24 December 2026. After such an error the basis is dropped and f is run once more,
# from scratch; a second error, or a time limit, ends the run as before.
function retry_cold!(f, a::PinArea, w)
    try
        return f()
    catch e
        (e isa ErrorException && occursin("did not solve", e.msg) && !occursin("TIME_LIMIT", e.msg)) || rethrow()
        line = "w=$(fmtw(w)): $(e.msg)"
        plog("[$(a.name)] $line Solving once more from scratch.")
        HiGHS.Highs_clearSolver(unsafe_backend(a.state.model))
        t = @elapsed res = f()
        push!(a.retries, "$line Solved again from scratch in $(round(t, digits=1)) s.")
        plog("[$(a.name)] w=$(fmtw(w)) solved from scratch in $(round(t, digits=1)) s")
        return res
    end
end

# Checks the LP objective v at λ against the logged row r (see PIN_LOWER_REL). Returns the
# difference, a tag for the log line ("" for a match, DIFFERS for a lower value inside the band,
# MISMATCH otherwise) and, for a MISMATCH, the error message the caller throws.
function check_logged!(a::PinArea, r::PinRow, λ, v, what)
    d = v - objective(r, λ)
    tol = obj_tol(r, λ)
    if abs(d) <= tol
        a.matches += 1
        return d, "", ""
    end
    rel = round(d / abs(objective(r, λ)), sigdigits=2)
    line = "$what w=$(fmtw(r.w)): objective $(round(v, digits=1)), log $(round(objective(r, λ), digits=1)), " *
           "difference $(round(d, digits=2)), relative $rel (tolerance $(round(tol, digits=2)), band below the log " *
           "$(round(PIN_LOWER_REL * abs(objective(r, λ)), digits=2))); $(highs_residuals(a.state.model))"
    if d < 0 && -d <= tol + PIN_LOWER_REL * abs(objective(r, λ)) && a.matches > 0
        push!(a.differs, line)
        plog("[$(a.name)] DIFFERS: $line")
        return d, "  DIFFERS (relative $rel)", ""
    end
    return d, "  MISMATCH", "$what check failed: $line" * (a.matches == 0 ? " (no earlier match within the tolerance)" : "") *
                            ": the OD table or the settings changed since the sweep"
end

# LP only at w; returns relax + λ·sum_y (the objective plus its constant BIG·Σp).
function lp_value!(a::PinArea, w)
    (; model, y) = a.state
    λ = w * FACILITY_MIN_COSTS
    for j in a.data.facilities
        set_objective_coefficient(model, y[j], λ)
    end
    return retry_cold!(a, w) do
        optimize!(model)
        ts = termination_status(model)
        ts in (OPTIMAL, LOCALLY_SOLVED, ALMOST_OPTIMAL) || error("LP at w=$w did not solve ($ts)")
        objective_value(model) + big_cost() * a.ptot
    end
end

# Walk warm over the grid up to w_end, checking every grid point the logs hold.
function walk!(a::PinArea, w_end)
    logged = Dict(round(r.w, sigdigits=9) => r for r in a.front.rows)
    for w in SWEEP_GRID
        w <= w_end * (1 + 1e-9) || break
        t = @elapsed v = lp_value!(a, w)
        λ = w * FACILITY_MIN_COSTS
        r = get(logged, round(w, sigdigits=9), nothing)
        if r === nothing
            push!(a.walk, "w=$(fmtw(w))  $(round(t, digits=1)) s  (no logged row)")
        else
            d, tag, err = check_logged!(a, r, λ, v, "walk")
            push!(a.walk, "w=$(fmtw(w))  $(round(t, digits=1)) s  objective $(round(v, digits=1)), log $(round(objective(r, λ), digits=1)), " *
                          "difference $(round(d, digits=2)) (tolerance $(round(obj_tol(r, λ), digits=2)))" * tag)
            isempty(err) || error(err)
        end
        plog("[$(a.name)] walk w=$(fmtw(w)) in $(round(t, digits=1)) s")
    end
end

# Solve at w with rounding (the sweep's solve_at_w!), write the arrows, keep the row.
function solve_row!(a::PinArea, w)
    t = @elapsed r = retry_cold!(() -> solve_at_w!(a.state, w; rounding=true), a, w)
    PIN_WRITE_ARROWS && write_sweep_arrows(a.name, a.data, r)
    push!(a.new_rows, r)
    plog("[$(a.name)] solved w=$w in $(round(t, digits=1)) s: sum_y $(round(r.sum_y, digits=2)), n_open $(r.n_open), ",
         "relax $(round(r.travel_relax, digits=0)), multi $(round(r.travel_c_multi, digits=0))")
    return PinRow(w, r.λ, r.sum_y, r.travel_relax, r.n_open, r.travel_c_multi, true, 0)
end

# A logged row solved again, LP only: exact sum_y and relax in place of the log's rounded
# ones, after checking the objective against the log (the walk's check, at a non-grid w too).
function refresh!(a::PinArea, r::PinRow)
    t = @elapsed res = retry_cold!(() -> solve_at_w!(a.state, r.w; rounding=false), a, r.w)
    λ = r.w * FACILITY_MIN_COSTS
    v = res.travel_relax + λ * res.sum_y
    d, tag, err = check_logged!(a, r, λ, v, "refresh")
    plog("[$(a.name)] refreshed logged row w=$(fmtw(r.w)) in $(round(t, digits=1)) s: sum_y $(round(r.sum_y, digits=2)) -> ",
         "$(round(res.sum_y, digits=4)), objective difference $(round(d, digits=2)) (tolerance $(round(obj_tol(r, λ), digits=2)))", tag)
    isempty(err) || error(err)
    r.sum_y = res.sum_y; r.relax = res.travel_relax; r.exact = true; r.ntol = 0
    return r
end

fmtw(w) = string(round(w, sigdigits=PIN_W_SIGDIGITS))

# The sweep's table format (print_sweep_header / print_sweep_row of lambda_sweep_simplex.jl),
# written to io: doc/build_deck_data.py parses these logs with the sweep's parser.
function write_sweep_table(io, results, target_cells)
    println(io, rpad("w", 12), rpad("λ (€)", 14), rpad("sum_y", 12),
            rpad("travel_relax", 16), rpad("travel_topp", 16), rpad("travel_greedy", 16), rpad("travel_multi", 16),
            rpad("n_open", 10), rpad("fac_€", 14), rpad("mean_t", 10), rpad("frac_y", 10), rpad("n-cells", 10), "")
    for r in sort(results, by=x -> x.w)
        println(io, rpad(round(r.w, sigdigits=5), 12), rpad(round(r.λ, digits=2), 14), rpad(round(r.sum_y, digits=2), 12),
                rpad(round(r.travel_relax, digits=0), 16), rpad(round(r.travel_c_topp, digits=0), 16),
                rpad(round(r.travel_c_greedy, digits=0), 16), rpad(round(r.travel_c_multi, digits=0), 16),
                rpad(r.n_open, 10), rpad(round(r.sum_y * FACILITY_MIN_COSTS, digits=0), 14),
                rpad(round(r.mean_t, digits=4), 10), rpad(r.n_frac, 10), rpad(r.n_open - target_cells, 10), "")
    end
end

function summary_lines(f::PinFront, label)
    L = String["", "Cross pin summary ($label):"]
    if f.pair === nothing
        push!(L, "  stop: $(f.stop)"); push!(L, "  solves: $(f.solves)")
        return L
    end
    P, Q = f.pair
    lt = lam_tie(P, Q)
    push!(L, "  diagonal: B = ($(f.B[1]), $(round(f.B[2], digits=1))), C = ($(round(f.C[1], digits=2)), $(round(f.C[2], digits=1)))")
    f.cross === nothing || push!(L, "  crossing: x = $(round(f.cross[1], digits=3)), y = $(round(f.cross[2], digits=1))")
    push!(L, "  P: w = $(fmtw(P.w))  sum_y = $(round(P.sum_y, digits=3))  relax = $(round(P.relax, digits=1))  n_open = $(P.n_open)  multi = $(round(P.multi, digits=1))")
    push!(L, "  Q: w = $(fmtw(Q.w))  sum_y = $(round(Q.sum_y, digits=3))  relax = $(round(Q.relax, digits=1))  n_open = $(Q.n_open)  multi = $(round(Q.multi, digits=1))")
    push!(L, "  w ratio Q/P: $(round(Q.w / P.w, digits=5))")
    push!(L, "  lambda_tie: $(round(lt, digits=3))  (w = $(round(lt / FACILITY_MIN_COSTS, sigdigits=7)))")
    push!(L, "  neighbours: $(f.stop == "neighbours" ? "yes" : "no")")
    push!(L, "  stop: $(f.stop)")
    push!(L, "  solves: $(f.solves)  (and $(f.refreshes) logged rows of P or Q solved again, LP only)")
    return L
end

function write_area_log(a::PinArea, group, done)
    path = joinpath(PIN_OUT_DIR, "pin_$(a.name)_$(travel_func_name).log")
    tmp = path * ".tmp"
    open(tmp, "w") do io
        println(io, "Cross pin: $(a.name) ($travel_func_name), pin_cross.jl, $(Dates.format(now(), "yyyy-mm-dd HH:MM"))")
        group === nothing || println(io, "Group: $group (the area's rows include the group's solves)")
        PIN_GROUP_ONLY && println(io, "Group only (PIN_GROUP_ONLY): this run pinned only the group's front; the area's own front is not pinned here")
        println(io, "Stop rule: w ratio <= $PIN_W_RATIO, neighbours, or $PIN_MAX_SOLVES solves")
        println(io, "Status: $(a.status)")
        write_walk(io, a)
        println(io)
        println(io, "Combined sweep, sorted by w:")
        write_sweep_table(io, a.new_rows, a.target_cells)
        println(io)
        foreach(s -> println(io, s), summary_lines(a.front, "own front of $(a.name)"))
        println(io, !done ? "pin status: running" : a.status == "ok" ? "pin status: done" : "pin status: failed")
    end
    mv(tmp, path; force=true)
end

# The walk's checks, the logged rows inside the PIN_LOWER_REL band and the retries of an area.
function write_walk(io, a::PinArea)
    println(io, "Walk over the sweep grid, LP only (check against the logged LP objective):")
    foreach(s -> println(io, "  ", s), a.walk)
    if !isempty(a.differs)
        println(io, "Logged rows above the new LP value by more than the tolerance but at most $(PIN_LOWER_REL) relative, ",
                "as for a row from the LP before 10 July 2026 (the run went on with the new LP values):")
        foreach(s -> println(io, "  ", s), a.differs)
    end
    if !isempty(a.retries)
        println(io, "LP solves that HiGHS stopped with an error and that were solved again from scratch:")
        foreach(s -> println(io, "  ", s), a.retries)
    end
end

# --- S1 again (PIN_S1) ----------------------------------------------------------------------
mutable struct S1Pin
    lo0::PinRow; hi0::PinRow   # the frontier's LP rows around today's count at the start
    tol::Float64               # on the LP count
    best::Any                  # the solve_at_w! result closest to today's count, or nothing
    stop::String               # tolerance | ratio | max_solves, and why S1 was not replaced
    replaced::Bool             # the new S1 beat every row of the frontier and was written
end

# The walk to the bracket's lower end, then bisection at the geometric midpoint, as bisect! in
# lambda_sweep_simplex.jl: every solve is rounded (multistart) and gets its arrows.
function run_s1!(a::PinArea, s::S1Pin)
    target = a.target_cells
    lo, hi = s.lo0, s.hi0
    walk!(a, lo.w)
    write_s1_log(a, s, false)
    for _ in 1:S1_MAX_SOLVES
        w = round(sqrt(lo.w * hi.w), sigdigits=PIN_W_SIGDIGITS)
        if hi.w / lo.w <= PIN_W_RATIO || !(lo.w < w < hi.w)
            s.stop = "ratio"; break
        end
        plog("[$(a.name)] S1: lo w=$(fmtw(lo.w)) sum_y=$(round(lo.sum_y, digits=2)), hi w=$(fmtw(hi.w)) ",
             "sum_y=$(round(hi.sum_y, digits=2)), target $target; solving w=$w")
        r = solve_row!(a, w)
        res = a.new_rows[end]
        (s.best === nothing || abs(res.sum_y - target) < abs(s.best.sum_y - target)) && (s.best = res)
        write_s1_log(a, s, false)
        if abs(r.sum_y - target) <= s.tol
            s.stop = "tolerance"; break
        end
        r.sum_y > target ? (lo = r) : (hi = r)    # the LP count falls with w
    end
    isempty(s.stop) && (s.stop = "max_solves")
end

# The S1 block in the sweep's format (lambda_sweep_simplex.jl, scenario summary), which
# doc/build_deck_data.py parses; base_cost is today's travel (the front's B).
function s1_lines(b, target, base_cost)
    return String[
        "S1 — closest to sum_y = $target (baseline cells):",
        "  w = $(round(b.w, sigdigits=5))   λ = $(round(b.λ, digits=2)) €",
        "  sum_y         : $(round(b.sum_y, digits=2))      (target $target)",
        "  n_open        : $(b.n_open)         frac_y: $(b.n_frac)",
        "  travel_relax  : $(round(b.travel_relax, digits=0))     (LP1 with all fractional x)",
        "  travel_lb     : $(round(b.travel_lb, digits=0))     (Lagrangian bound for the integer count: relax + λ·(sum_y − n_open))",
        "  travel_topp   : $(round(b.travel_c_topp, digits=0))   greedy: $(round(b.travel_c_greedy, digits=0))   multi: $(round(b.travel_c_multi, digits=0))",
        "  stranded      : topp $(b.uncov_topp)   greedy $(b.uncov_greedy)   multi $(b.uncov_multi)",
        "  travel_c ($(b.rounding)): $(round(b.cost_c, digits=0))     (selected; baseline $(round(base_cost, digits=0)))",
        "  travel change (ph2): $(round((b.cost_c - base_cost) / base_cost * 100, digits=2))%",
        "  facility €    : $(round(b.sum_y * FACILITY_MIN_COSTS, digits=0))     (baseline $(round(target * FACILITY_MIN_COSTS, digits=0)))",
        "  mean t (min)  : $(round(b.mean_t, digits=4))"]
end

function write_s1_log(a::PinArea, s::S1Pin, done)
    path = joinpath(PIN_OUT_DIR, "s1pin_$(a.name)_$(travel_func_name).log")
    tmp = path * ".tmp"
    target = a.target_cells
    open(tmp, "w") do io
        println(io, "S1 pin: $(a.name) ($travel_func_name), pin_cross.jl with PIN_S1=1, $(Dates.format(now(), "yyyy-mm-dd HH:MM"))")
        println(io, "Target: LP count sum_y = $target (today's locations), tolerance $(round(s.tol, digits=2)); ",
                "stop at w ratio <= $PIN_W_RATIO or after $S1_MAX_SOLVES solves")
        println(io, "Bracket from the frontier's LP rows: w = $(fmtw(s.lo0.w)) (sum_y $(round(s.lo0.sum_y, digits=2))) ",
                "to w = $(fmtw(s.hi0.w)) (sum_y $(round(s.hi0.sum_y, digits=2)))")
        println(io, "Status: $(a.status)")
        write_walk(io, a)
        println(io)
        println(io, "Combined sweep, sorted by w:")
        write_sweep_table(io, a.new_rows, target)
        println(io)
        if s.replaced
            foreach(l -> println(io, l), s1_lines(s.best, target, a.front.B[2]))
            println(io, PIN_WRITE_ARROWS ? "  S1 arrows → $(sweep_dir(NEW_PATH, a.name, "S1"))  (w=$(s.best.w))" :
                                           "  S1 arrows not written (PIN_WRITE_ARROWS=0)")
            println(io)
        end
        println(io, "S1 pin summary:")
        println(io, "  stop: $(isempty(s.stop) ? "running" : s.stop)")
        println(io, "  solves: $(length(a.new_rows))")
        s.best === nothing || println(io, "  closest new point: w = $(fmtw(s.best.w))  sum_y = $(round(s.best.sum_y, digits=2))  ",
                                      "n_open = $(s.best.n_open)  ($(round((s.best.n_open - target) / target * 100, digits=2)) % from today's count)")
        println(io, "  S1 replaced: $(s.replaced ? "yes" : "no")")
        println(io, !done ? "s1 pin status: running" : a.status == "ok" ? "s1 pin status: done" : "s1 pin status: failed")
    end
    mv(tmp, path; force=true)
end

function main_s1(a::PinArea)
    target = a.target_cells
    pq = lp_pair(a.front.rows, target)
    pq === nothing && error("$(a.name): no two LP rows around today's count $target in $PIN_TASKS")
    s = S1Pin(pq[1], pq[2], max(1.0, S1_TOL_REL * target), nothing, "", false)
    plog("[$(a.name)] S1 pin: today's count $target, bracket w=$(fmtw(s.lo0.w)) to $(fmtw(s.hi0.w)), tolerance $(round(s.tol, digits=2))")
    try
        run_s1!(a, s)
        closest_logged = minimum(abs(r.sum_y - target) for r in a.front.rows)
        if s.best !== nothing && abs(s.best.sum_y - target) < closest_logged
            PIN_WRITE_ARROWS && write_scenario_arrows(a.name, a.data, s.best, "S1")
            s.replaced = true
            plog("[$(a.name)] new S1 at w=$(s.best.w)", PIN_WRITE_ARROWS ? ", arrows written to $(sweep_dir(NEW_PATH, a.name, "S1"))" :
                                                         " (PIN_WRITE_ARROWS=0: S1 arrows not written)")
        else
            s.stop *= "; no new point closer to today's count than the frontier's rows, S1 not replaced"
        end
    catch e
        a.status = "failed: " * sprint(showerror, e)
        plog("[$(a.name)] FAILED: $(a.status)")
    end
    write_s1_log(a, s, true)
    if a.status != "ok"
        plog("pin run failed: $(a.name)")
        exit(1)
    end
    plog("pin run complete")
end

function write_group_log(name, f::PinFront, members, done)
    path = joinpath(PIN_OUT_DIR, "pingroup_$(name)_$(travel_func_name).log")
    open(path * ".tmp", "w") do io
        println(io, "Cross pin group: $name ($travel_func_name), sum of $(join(members, ' ')), pin_cross.jl, $(Dates.format(now(), "yyyy-mm-dd HH:MM"))")
        println(io, "Stop rule: w ratio <= $PIN_W_RATIO, neighbours, or $PIN_MAX_SOLVES solves")
        PIN_GROUP_ONLY && println(io, "Group only (PIN_GROUP_ONLY): the regions' own fronts were not pinned in this run")
        println(io)
        println(io, "Group rows (sums over the regions at w's every region solved):")
        println(io, rpad("w", 12), rpad("lambda", 14), rpad("sum_y", 14), rpad("relax", 18), rpad("n_open", 10), rpad("multi", 18), "LP values")
        for r in sort(f.rows, by=x -> x.w)
            println(io, rpad(fmtw(r.w), 12), rpad(round(r.lam, digits=2), 14), rpad(round(r.sum_y, digits=2), 14),
                    rpad(round(r.relax, digits=0), 18), rpad(r.n_open, 10), rpad(round(r.multi, digits=0), 18),
                    r.exact ? "exact" : "logs")
        end
        foreach(s -> println(io, s), summary_lines(f, "group $name"))
        println(io, !done ? "pin status: running" : startswith(f.stop, "failed") ? "pin status: failed" : "pin status: done")
    end
    mv(path * ".tmp", path; force=true)
end

# Runs body(a) for every area, side by side when Julia has threads; a failure marks the area.
function each_area(body, areas)
    Threads.@threads :dynamic for a in areas
        if a.status == "ok"
            try
                body(a)
            catch e
                a.status = "failed: " * sprint(showerror, e)
                plog("[$(a.name)] FAILED: $(a.status)")
            end
        end
    end
end

# The group's rows: per w that every region has, the sums (n_open and multi of the rounded
# sets add up too: the regions are separate problems).
function group_rows(areas)
    keyset = nothing
    for a in areas
        ks = Set(round(r.w, sigdigits=9) for r in a.front.rows)
        keyset = keyset === nothing ? ks : intersect(keyset, ks)
    end
    rows = PinRow[]
    for k in keyset
        rs = [a.front.rows[findfirst(r -> round(r.w, sigdigits=9) == k, a.front.rows)] for a in areas]
        push!(rows, PinRow(rs[1].w, rs[1].lam, sum(r.sum_y for r in rs), sum(r.relax for r in rs),
                           sum(r.n_open for r in rs), sum(r.multi for r in rs), all(r.exact for r in rs),
                           sum(r.exact ? 0 : 1 for r in rs)))
    end
    return rows
end

function main()
    pin_area = get(ENV, "PIN_AREA", ""); pin_group = get(ENV, "PIN_GROUP", "")
    isempty(pin_area) == isempty(pin_group) && error("set exactly one of PIN_AREA and PIN_GROUP")
    PIN_GROUP_ONLY && isempty(pin_group) && error("PIN_GROUP_ONLY=1 needs PIN_GROUP")
    PIN_S1 && isempty(pin_area) && error("PIN_S1=1 needs PIN_AREA")
    fronts, groups = read_tasks(PIN_TASKS, travel_func_name)
    members = isempty(pin_group) ? [pin_area] : groups[pin_group].members
    mkpath(PIN_OUT_DIR)
    plog("pin_cross.jl $travel_func_name: $(isempty(pin_group) ? "area $pin_area" : "group $pin_group = $(join(members, ' '))"), ",
         "$(Threads.nthreads()) threads, stop at w ratio <= $PIN_W_RATIO or neighbours or $PIN_MAX_SOLVES solves, ",
         "LP time limit $(LP_TIME_LIMIT) s, tasks $PIN_TASKS",
         PIN_GROUP_ONLY ? ", only the group's front (PIN_GROUP_ONLY), logs in $PIN_OUT_DIR" : "")
    areas = PinArea[]
    for m in members
        haskey(fronts, m) || error("$m: no front in $PIN_TASKS for $travel_func_name")
        t = @elapsed a = load_area(m, fronts[m])
        plog("[$m] loaded and built in $(round(t, digits=1)) s: N=$(a.data.N) OD rows, M=$(a.data.M) candidates")
        push!(areas, a)
    end
    PIN_S1 && return main_s1(areas[1])
    gfront = nothing
    if !isempty(pin_group)
        g = groups[pin_group]
        gfront = PinFront(pin_group, g.B, g.C, group_rows(areas))
    end

    # where each walk ends: the highest grid point at or below the lowest bracket it will need
    for a in areas
        next_w!(a.front, nothing)
        a.front.stop = ""
    end
    gfront === nothing || (next_w!(gfront, nothing); gfront.stop = "")
    each_area(areas) do a
        lows = Float64[]
        PIN_GROUP_ONLY || a.front.pair === nothing || push!(lows, a.front.pair[1].w)
        gfront === nothing || gfront.pair === nothing || push!(lows, gfront.pair[1].w)
        w_end = isempty(lows) ? SWEEP_GRID[1] : minimum(lows)
        walk!(a, w_end)
        write_area_log(a, isempty(pin_group) ? nothing : pin_group, false)
    end

    # each area's own crossing (not in a group-only round: its summary then says stop group_only,
    # and doc/frontier_metrics.py keeps the first round's summary of the area)
    PIN_GROUP_ONLY && foreach(a -> (a.front.stop = "group_only"), areas)
    PIN_GROUP_ONLY || each_area(areas) do a
        f = a.front
        while (w = next_w!(f, r -> refresh!(a, r))) !== nothing
            P, Q = f.pair
            plog("[$(a.name)] own front: P w=$(fmtw(P.w)) sum_y=$(round(P.sum_y, digits=2)), Q w=$(fmtw(Q.w)) sum_y=$(round(Q.sum_y, digits=2)), ",
                 "crossing x=$(round(f.cross[1], digits=2)); solving at λ_tie, w=$w")
            r = solve_row!(a, w)
            record!(f, r)
            write_area_log(a, isempty(pin_group) ? nothing : pin_group, false)
        end
        plog("[$(a.name)] own front done: stop $(f.stop) after $(f.solves) solves")
    end

    # the group's crossing: every region at the same w per step
    if gfront !== nothing
        while all(a -> a.status == "ok", areas)
            gfront.rows = group_rows(areas)
            # a group row read from the logs: every region solves its row at that w again
            grefresh!(gr) = begin
                k = round(gr.w, sigdigits=9)
                each_area(areas) do a
                    r = a.front.rows[findfirst(x -> round(x.w, sigdigits=9) == k, a.front.rows)]
                    r.exact || refresh!(a, r)
                end
                all(a -> a.status == "ok", areas) || error("a region failed while solving w=$(gr.w) again")
                rs = [a.front.rows[findfirst(x -> round(x.w, sigdigits=9) == k, a.front.rows)] for a in areas]
                gr.sum_y = sum(x.sum_y for x in rs); gr.relax = sum(x.relax for x in rs); gr.exact = true; gr.ntol = 0
            end
            w = try
                next_w!(gfront, grefresh!)
            catch e
                gfront.stop = "failed: " * sprint(showerror, e); nothing
            end
            w === nothing && break
            P, Q = gfront.pair
            plog("[$pin_group] group front: P w=$(fmtw(P.w)) sum_y=$(round(P.sum_y, digits=2)), Q w=$(fmtw(Q.w)) sum_y=$(round(Q.sum_y, digits=2)), ",
                 "crossing x=$(round(gfront.cross[1], digits=2)); all regions at w=$w")
            each_area(areas) do a
                haskey(Dict(round(r.w, sigdigits=9) => 1 for r in a.front.rows), round(w, sigdigits=9)) && return
                push!(a.front.rows, solve_row!(a, w))
                write_area_log(a, pin_group, false)
            end
            all(a -> a.status == "ok", areas) || (gfront.stop = "failed: a region failed"; break)
            rs = [a.front.rows[findfirst(r -> round(r.w, sigdigits=9) == round(w, sigdigits=9), a.front.rows)] for a in areas]
            gr = PinRow(w, w * FACILITY_MIN_COSTS, sum(r.sum_y for r in rs), sum(r.relax for r in rs),
                        sum(r.n_open for r in rs), sum(r.multi for r in rs), all(r.exact for r in rs), sum(r.exact ? 0 : 1 for r in rs))
            gfront.rows = filter(r -> round(r.w, sigdigits=9) != round(w, sigdigits=9), gfront.rows)
            record!(gfront, gr)
            write_group_log(pin_group, gfront, members, false)
        end
        isempty(gfront.stop) && (gfront.stop = "failed: a region failed")
        gfront.rows = group_rows(areas)
        xc = diagonal_cross(gfront.rows, gfront.B, gfront.C)
        xc === nothing || (gfront.cross = xc)
        write_group_log(pin_group, gfront, members, true)
        foreach(s -> plog(s), summary_lines(gfront, "group $pin_group"))
    end

    for a in areas
        f = a.front
        xc = diagonal_cross(f.rows, f.B, f.C)        # the crossing on the final rows (group solves included)
        if xc !== nothing
            f.cross = xc
            pq = lp_pair(f.rows, xc[1])
            if pq !== nothing && pq != f.pair         # the group's solves narrowed the area's bracket further
                f.pair = pq
                f.stop == "neighbours" || (f.stop = f.stop * "+group")
            end
        end
        a.status == "ok" || (f.stop = a.status)
        write_area_log(a, isempty(pin_group) ? nothing : pin_group, true)
        foreach(s -> plog(s), summary_lines(f, "own front of $(a.name)"))
    end
    # A run is complete only when every area (and the group) ended without an error: the runner
    # and collect_sweep_results.ps1 take a run log that ends in "pin run complete" as done.
    failed = [a.name for a in areas if a.status != "ok"]
    gfront === nothing || !startswith(gfront.stop, "failed") || push!(failed, "group $pin_group")
    if !isempty(failed)
        plog("pin run failed: $(join(failed, ", "))")
        exit(1)
    end
    plog("pin run complete")
end

main()
