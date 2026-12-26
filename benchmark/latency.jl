# Time to first run, and later runs, of models written in the DSL.
#
# usage: julia --project=<an environment with PySD and DimensionalData> latency.jl [<model.jl> …]
#
# Without files it times the synthetic models of synthetic.jl (a small, a
# mid-size and a large one).  Run it in a fresh session: the first model's
# numbers include compiling what every model needs and PySD's precompile
# workload left out, the others only what is their own.  For each model:
#
#   build         include the file: @equations (parsing) and Model (resolving,
#                 lowering, computing the parameters, generating the code)
#   first run     run_model: compiling the model's equations, and running it
#   later run     run_model again, the fastest of three: all compiled
#
# each with the time, the share of it spent compiling and the memory it
# allocated; then the session's peak memory.
using PySD, DimensionalData

secs(t) = lpad(round(t; digits = 3), 10)
row(name, s) = println(rpad(name, 12), secs(s.time), secs(s.compile_time), lpad(round(s.bytes / 2^20; digits = 1), 10))

function time_model(load)
    build = @timed load()
    m = build.value
    first = @timed run_model(m)
    runs = [@timed(run_model(m)) for _ in 1:3]
    later = runs[argmin([s.time for s in runs])]
    println(m)
    println(rpad("", 12), lpad("seconds", 10), lpad("compiling", 10), lpad("MiB", 10))
    row("build", build)
    row("first run", first)
    row("later run", later)
    println("max RSS ", round(Sys.maxrss() / 2^30; digits = 2), " GiB")
    return m
end

function include_in_module(file)
    mod = Module()
    Core.eval(mod, :(using PySD, DimensionalData))
    Core.eval(mod, :(include(p) = Base.include($mod, p)))
    return Base.include(mod, abspath(file))
end

if isempty(ARGS)
    include(joinpath(@__DIR__, "synthetic.jl"))
    for n in (50, 500, 2000)
        println("\n== synthetic model, $n names")
        code = synthetic_model(n)
        time_model(() -> include_string(Module(), "using PySD, DimensionalData\n" * code))
    end
else
    for file in ARGS
        println("\n== ", basename(file))
        time_model(() -> include_in_module(file))
    end
end
