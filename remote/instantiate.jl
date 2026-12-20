# Installs the pinned packages of julia_env (run with --project=<code>\julia_env) and reports
# the versions, so a worker can show it runs the same solver as the machine that built the inputs.
using Pkg
Pkg.instantiate()
Pkg.precompile()
using Arrow, JuMP, HiGHS
println("Julia ", VERSION, ", Arrow ", pkgversion(Arrow), ", JuMP ", pkgversion(JuMP),
        ", HiGHS.jl ", pkgversion(HiGHS), ", HiGHS ", unsafe_string(HiGHS.Highs_version()))
