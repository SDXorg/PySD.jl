# Running a model: fixed-step Euler, as Vensim, saving every `saveat`.

"""
    Results

What `run_model` returns: `res.time`, and the values of every name by name,
`res[:temperature]` (a vector over the saved times; parameters and constants
give their value).  [`select_variables`](@ref) and [`select_times`](@ref)
give results with only some names or times; [`save_results`](@ref) saves them.
"""
struct Results
    time::Vector{Float64}
    saved::Vector{Vector{Any}}            # at each saved time, the values in the order of _shown
    index::Dict{Symbol,Int}
    par::NamedTuple
    model::Model
    selected::Union{Nothing,Set{Symbol}}  # the names kept by select_variables (nothing: all)
end
Results(time, saved, index, par, model) = Results(time, saved, index, par, model, nothing)

# a name the results have: the model's, among those kept
_kept(r::Results, v) = v !== nothing && (r.selected === nothing || v.name in r.selected)

function Base.getindex(r::Results, name::Union{Symbol,AbstractString})
    v = get(r.model.byname, Symbol(name), nothing)
    _kept(r, v) || throw(KeyError(name))
    if v.kind in (:parameter, :constant)
        x = getfield(r.par, v.id)
        return isempty(v.dims) ? x : DimArray(x, v.dims)
    end
    i = r.index[v.name]
    return isempty(v.dims) ? [s[i] for s in r.saved] : [DimArray(s[i], v.dims) for s in r.saved]
end
Base.haskey(r::Results, name::Union{Symbol,AbstractString}) = _kept(r, get(r.model.byname, Symbol(name), nothing))
Base.keys(r::Results) = [v.name for v in r.model.vars if _kept(r, v)]

# what the generated code reads: parameters, captured values, inputs, the
# time, and the buffers it fills in place (one set per run)
function _runparams(m::Model; params::NamedTuple = (;), inputs::NamedTuple = (;))
    for k in keys(params)
        haskey(m.structural, k) &&
            error("`$k` can't change between runs: it fixes the structure of the operator at $(_where(m.structural[k])) " *
                  "(a delay's number of steps, an order); build the model again with its new value")
    end
    inp = merge(m.inputs, inputs)
    par = Base.invokelatest(m.params, inp, params, m.env, m.t0, m.dt)
    T = promote_type(_numtype(par), _numtype(m.env))
    work = NamedTuple{Tuple(first.(m.buffers))}(Tuple(zeros(T, last(b)) for b in m.buffers))
    # the histories of fixed delays and SAMPLE IF TRUE (src/dsl/history.jl)
    clock, delays, samples, randoms = _histories(m, T)
    # `zero`: the run's number type, as a value (a type in a field would not be inferred)
    return (; par, env = m.env, inputs = inp, t0 = m.t0, dt = m.dt, work, zero = zero(T),
            clock, delays, samples, randoms)
end

# The number type the state and the buffers hold: Float64, or what the
# parameters hold instead (ForwardDiff's Dual for derivatives, a Measurement
# for uncertainties), so that it goes through the whole run.
_numtype(x::Number) = typeof(float(x))
_numtype(x::AbstractArray{<:Number}) = typeof(float(zero(eltype(x))))
_numtype(x::Union{Tuple,NamedTuple}) = mapreduce(_numtype, promote_type, x; init = Float64)
_numtype(x) = Float64

_simulate(init, rhs!, observe, p, m::Model, pr = nothing) =
    _simulate(init, rhs!, observe, p, m, m.changing, pr)

# The progress of a run.  `progress = true`: as SciML's solvers report it
# (`solve(…; progress = true)`), log records at level -1 with an `_id` and a
# `progress`, the fraction of the time span done, then "done"; TerminalLoggers,
# VS Code and ProgressLogging show them as a bar.  `progress = f`: f(fraction,
# t) called instead, the last time with 1.0; what it throws stops the run (a
# logger can't stop it: Julia catches what a logger throws).
struct RunProgress{F}
    name::String
    id::Symbol
    every::Int      # steps between records
    f::F            # nothing: log records
end
RunProgress(name::AbstractString, nsteps::Integer, f = nothing) =
    RunProgress(String(name), gensym(:pysd_run), max(1, nsteps ÷ 100), f)

_fraction(t, t0, tf) = tf > t0 ? clamp((t - t0) / (tf - t0), 0.0, 1.0) : 0.0

_progress(::Nothing, n, t, t0, tf) = nothing
function _progress(pr::RunProgress, n, t, t0, tf)
    n % pr.every == 0 || return nothing
    _report(pr, pr.f, _fraction(t, t0, tf), t)
    return nothing
end
_progress_done(::Nothing, t) = nothing
_progress_done(pr::RunProgress, t) = (_report(pr, pr.f, "done", t); nothing)

_report(pr, ::Nothing, fraction, t) =
    Base.@logmsg Base.CoreLogging.LogLevel(-1) pr.name _id = pr.id message = "t = $(t)" progress = fraction
_report(pr, f, fraction, t) = f(fraction == "done" ? 1.0 : fraction, t)

# (t_final or Δt may be known only during the run: then a record every step)
function _runprogress(m::Model, progress, name)
    progress === false && return nothing
    progress === true || applicable(progress, 0.5, 0.0) ||
        throw(ArgumentError("progress: true, false or a function of (fraction, t)"))
    nsteps = (m.tf - m.t0) / m.dt
    return RunProgress(name, isfinite(nsteps) ? round(Int, nsteps) : 0, progress === true ? nothing : progress)
end

# Euler steps, as Vensim; fixed delays and samples move by whole steps
function _simulate(init, rhs!, observe, p, m::Model, ::NamedTuple{()}, pr)
    u = init(p)
    du = similar(u)
    nsteps = round(Int, (m.tf - m.t0) / m.dt)
    every = max(1, round(Int, m.saveat / m.dt))
    times, saved = Float64[], Vector{Any}[]
    for n in 0:nsteps
        t = m.t0 + n * m.dt
        if n % every == 0 || n == nsteps
            push!(times, t)
            push!(saved, observe(u, p, t))
        end
        n == nsteps && break
        _progress(pr, n, t, m.t0, m.tf)
        rhs!(du, u, p, t)
        @. u += m.dt * du
        _advance_all!(p)
    end
    _progress_done(pr, m.t0 + nsteps * m.dt)
    return times, saved
end

# Time settings that change during the run, as Python PySD: at every step, Δt,
# t_final and saveat as their variables are then; a step while t + Δt·10⁻⁵ <
# t_final, a save where t - t₀ is a multiple of saveat (to Δt·10⁻⁵)
function _simulate(init, rhs!, observe, p, m::Model, changing::NamedTuple, pr)
    at = Dict(v.name => i for (i, v) in enumerate(_shown(m.vars)))
    stop, dt, every = (_reader(get(changing, k, getfield(m, f)), m, at)
                       for (k, f) in ((:stop, :tf), (:dt, :dt), (:saveat, :saveat)))
    u = init(p)
    du = similar(u)
    t = m.t0
    times, saved = Float64[], Vector{Any}[]
    n = 0
    while true
        now = observe(u, p, t)
        h = _now(dt, now, p)
        prec = h * 1e-5
        _saves(t - m.t0, _now(every, now, p), prec) && (push!(times, t); push!(saved, now))
        tf = _now(stop, now, p)
        t + prec < tf || break
        _progress(pr, n, t, m.t0, tf)
        n += 1
        rhs!(du, u, p, t)
        @. u += h * du
        _advance_all!(p)
        t += h
    end
    _progress_done(pr, t)
    return times, saved
end

# a time setting during the run: a number, a parameter's value, an auxiliary's now
struct ParameterValue
    id::Symbol
end
struct ObservedValue
    index::Int
end
_reader(x::Real, m, at) = Float64(x)
function _reader(x::Symbol, m, at)
    v = m.byname[x]
    return v.kind in (:parameter, :constant) ? ParameterValue(v.id) : ObservedValue(at[v.name])
end
_now(x::Float64, now, p) = x
_now(x::ParameterValue, now, p) = Float64(getfield(p.par, x.id))
_now(x::ObservedValue, now, p) = Float64(now[x.index])

_saves(elapsed, every, prec) = mod(elapsed, every) < prec || mod(-elapsed, every) < prec

"""
    run_model(model; params = (;), inputs = (;), check_units = false, progress = false,
              progress_name = "PySD")

Run `model` from t₀ to t_final with Euler steps of Δt, as Vensim, and save
every `saveat` (each read at every step where it is a variable).  `params` changes parameters by name (`(; τ = 5)`), `inputs`
input sheets (`(; scen_w = excel(…))`).  `check_units = true` checks the
units first ([`check_units`](@ref)) and stops if they don't add up;
`:warn` prints the issues and runs anyway.

`progress = true` reports the run's progress as SciML's solvers do (see
[Progress of a run](@ref)): about every 1% of the steps, a log record named
`progress_name` with the fraction of the time span done.  `progress = f`
calls `f(fraction, t)` instead, the last time with 1.0; an error it throws
stops the run.
"""
function run_model(m::Model; params::NamedTuple = (;), inputs::NamedTuple = (;),
                   check_units::Union{Bool,Symbol} = false, progress = false,
                   progress_name::AbstractString = "PySD")
    _check_units_first(m, check_units)
    p = _runparams(m; params, inputs)
    pr = _runprogress(m, progress, progress_name)
    times, saved = Base.invokelatest(_simulate, m.init.f, m.rhs!.f, m.observe.f, p, m, pr)
    return _results(m, p, times, saved)
end

function _check_units_first(m::Model, check_units)
    check_units === false && return
    issues = PySD.check_units(m)
    if !isempty(issues)
        msg = "units don't add up in $(length(issues)) equations:\n" * join(string.(issues), "\n")
        check_units === :warn ? @warn(msg) : error(msg)
    end
end

_results(m::Model, p, times, saved) =
    Results(times, saved, Dict(v.name => i for (i, v) in enumerate(_shown(m.vars))), p.par, m)

# the values of every name at the given times, from the states there (a
# solution of a SciML solver's)
_observed(m::Model, p, times, states) = [m.observe.f(u, p, t) for (u, t) in zip(states, times)]

"""
    @precompile_model name = expr

In a package: `const name = expr`, a [`Model`](@ref), built and run once while
Julia precompiles the package, so that the package saves the model with all
that building and running it compiled.  Later sessions load it ready to run:
`using MyModel; run_model(MyModel.name)`.

```julia
module MyModel
using PySD
@precompile_model model = include("../mymodel.jl")
end
```

Julia precompiles the package again when one of its files, or an Excel sheet
the model reads, changes.
"""
macro precompile_model(ex)
    (ex isa Expr && ex.head === :(=) && ex.args[1] isa Symbol) ||
        throw(ArgumentError("use @precompile_model name = Model(…)"))
    name, rhs = ex.args
    built = gensym(:built)
    # (all that's compiled inside @compile_workload is saved; a const can't be
    # assigned there, so the model built there is assigned after, or built then
    # if workloads are off)
    workload = Expr(:macrocall, GlobalRef(PrecompileTools, Symbol("@compile_workload")), __source__,
                    quote
                        $built[] = $rhs
                        $run_model($built[])
                    end)
    return esc(quote
        const $name = let $built = Ref{Any}(nothing)
            $workload
            $built[] === nothing ? $rhs : $built[]
        end
    end)
end
