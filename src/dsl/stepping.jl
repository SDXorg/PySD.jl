# A run step by step: CommonSolve's interface (init, step!, solve!, solve), as
# SciML's integrators and Agents.jl's models, so that a model can be read and
# changed between steps and coupled with other models.
#
# The steps are run_model's (src/dsl/run.jl): at each step the values at its
# start are saved (if it is a time to save), the rates computed, the stocks
# moved by Euler, the histories of fixed delays and samples advanced.  So a run
# stepped to its end gives exactly run_model's values.  What is saved at a time
# is saved when the step from there starts: a value set between two steps is
# then what the step used.  The values at the current time, not saved yet, are
# added by `results`.

"Fixed time settings: the step `n` is at t₀ + n·Δt; save every `every` steps and at the last."
struct FixedSteps
    nsteps::Int
    every::Int
end

"Time settings that change during the run: read at every step, as `_simulate`'s."
struct ChangingSteps{S,D,E}
    stop::S
    dt::D
    every::E
end

"""
    Simulation

A run of a [`Model`](@ref) in progress, from [`init`](@ref init(::Model)):
advance it with [`step!`](@ref step!(::Simulation)), read and set its names
with `sim[name]` and `sim[name] = x`, and get what it saved so far with
[`results`](@ref).

Its properties, as those of SciML's integrators:

- `sim.t`: the current time
- `sim.dt`: the step, Δt (the current one, if Δt changes during the run)
- `sim.u`: the state vector (the stocks, then the operators' hidden stocks)
- `sim.p`: what the model's code reads (parameters, buffers, histories)
- `sim.model`: the model

Iterating over a simulation steps it to the end: `for _ in sim … end` makes
one step per iteration.
"""
mutable struct Simulation{U<:AbstractVector,F<:Tuple,S}
    const model::Model
    const u::U                            # the state: stocks, then the operators' hidden stocks
    const du::U
    p::Any                                # _runparams: replaced when parameters or inputs change
    t::Float64
    n::Int                                # steps taken
    const times::Vector{Float64}
    const saved::Vector{Vector{Any}}
    now::Union{Nothing,Vector{Any}}       # the values at t (observe), once read
    overrides::NamedTuple                 # the parameters given to init or set since
    const fns::F                          # (init, rhs!, observe), the model's functions
    const steps::S                        # FixedSteps or ChangingSteps
    const index::Dict{Symbol,Int}         # stocks and auxiliaries: where in what observe gives
    const stocks::Dict{Symbol,UnitRange{Int}}
    const dependents::Dict{Symbol,Bool}   # a parameter: whether constants are computed from it
end

"""
    init(model; params = (;), inputs = (;), check_units = false) -> Simulation

Start a run of `model` to advance step by step (CommonSolve's `init`, as for
SciML problems): its state at t₀, with the parameters and input sheets given
as for [`run_model`](@ref).  [`step!`](@ref step!(::Simulation))
advances it, `sim[name]` reads a name now, `sim[name] = x` sets a parameter,
an input or a stock, and [`results`](@ref) gives what was saved so far.

`init` compiles nothing new: the model's code was compiled when the model was
built (or when it first ran), so a run starts as fast as `run_model`'s.

With the model `m` of a stock drained at a rate `k`:

```julia
m = Model(@equations(begin
              @parameters begin
                  k = 0.5, [unit = u"1/s"]
              end
              @variables begin
                  x(t), [unit = u"m"]
                  outflow(t), [unit = u"m/s"]
              end
              outflow ~ k * x
              ∂t(x) ~ -outflow
              x(t₀) ~ 100
          end); time = 0:0.5:4, time_unit = u"s")
```

```jldoctest stepping
julia> sim = init(m);

julia> sim.t, sim[:x]
(0.0, 100.0)
```
"""
function CommonSolve.init(m::Model; params::NamedTuple = (;), inputs::NamedTuple = (;),
                          check_units::Union{Bool,Symbol} = false)
    _check_units_first(m, check_units)
    p = _runparams(m; params, inputs)
    fns = (m.init.f, m.rhs!.f, m.observe.f)
    u = Base.invokelatest(first(fns), p)
    index = Dict(v.name => i for (i, v) in enumerate(_shown(m.vars)))
    return Simulation(m, u, similar(u), p, m.t0, 0, Float64[], Vector{Any}[], nothing, params, fns,
                      _steps(m, m.changing, index), index, _stock_ranges(m), Dict{Symbol,Bool}())
end

_steps(m::Model, ::NamedTuple{()}, index) =
    FixedSteps(round(Int, (m.tf - m.t0) / m.dt), max(1, round(Int, m.saveat / m.dt)))
_steps(m::Model, changing::NamedTuple, index) =
    ChangingSteps((_reader(get(changing, k, getfield(m, f)), m, index)
                   for (k, f) in ((:stop, :tf), (:dt, :dt), (:saveat, :saveat)))...)

# the stocks' places in the state vector, as Model lays them out (src/dsl/build.jl)
function _stock_ranges(m::Model)
    ranges, k = Dict{Symbol,UnitRange{Int}}(), 0
    for v in m.vars
        v.kind === :stock || continue
        len = prod(_size(v.dims); init = 1)
        ranges[v.name] = (k + 1):(k + len)
        k += len
    end
    return ranges
end

function Base.getproperty(sim::Simulation, name::Symbol)
    name === :dt && return Base.invokelatest(_dt, sim, getfield(sim, :steps))
    return getfield(sim, name)
end
Base.propertynames(::Simulation, private::Bool = false) =
    private ? (:dt, fieldnames(Simulation)...) : (:model, :u, :t, :dt, :p)

_dt(sim::Simulation, ::FixedSteps) = sim.model.dt
_dt(sim::Simulation, s::ChangingSteps) = _now(s.dt, _now!(sim), sim.p)

function Base.show(io::IO, sim::Simulation)
    print(io, "Simulation(", sim.model, ", t = ", sim.t, ", ", sim.n, " steps taken")
    s = getfield(sim, :steps)
    s isa FixedSteps && print(io, " of ", s.nsteps)
    print(io, ")")
end

# --- stepping ------------------------------------------------------------------------
#
# The public functions go into the newest world once (the model's functions
# are newer than the code that built it, src/dsl/codegen.jl), and the steps
# call the model's functions directly from there.

"""
    step!(sim)
    step!(sim, dt, stop_at_tdt = false)

Advance the simulation `sim` ([`init`](@ref init(::Model))) by
one step of Δt, or by `dt` (CommonSolve's `step!`, with the arguments of
SciML's integrators): as many steps as reach `sim.t + dt` or beyond, or, with
`stop_at_tdt = true`, exactly to `sim.t + dt`, which must then be a whole
number of steps away.  Returns `sim`.

The steps are [`run_model`](@ref)'s: stepping a simulation to its end gives
the same values, saved at the same times.  A step past t_final is an error,
and so is `step!(sim, dt)` when `sim.t + dt` is past t_final: then nothing
is stepped.

```jldoctest stepping
julia> sim = init(m);

julia> step!(sim);  sim.t
0.5

julia> step!(sim, 2.0, true);  sim.t
2.5

julia> sim[:x] ≈ 100 * (1 - 0.5 * 0.5)^5
true

julia> step!(sim, 10.0)
ERROR: ArgumentError: step!(sim, 10.0) goes to t = 12.5, past the run's end, t_final = 4.0
```

`dt` is a time, as in SciML, not a number of steps: `step!(sim, 2)` advances
two time units.  `for _ in sim … end` steps to the end, one step per
iteration.
"""
function CommonSolve.step!(sim::Simulation)
    Base.invokelatest(_step!, sim, getfield(sim, :steps))
    return sim
end

function CommonSolve.step!(sim::Simulation, dt::Real, stop_at_tdt::Bool = false)
    (isfinite(dt) && dt >= 0) ||
        throw(ArgumentError("step!(sim, dt): dt is a time to advance, finite and not negative, not $dt"))
    Base.invokelatest(_step_for!, sim, getfield(sim, :steps), Float64(dt), stop_at_tdt)
    return sim
end

"""
    solve!(sim) -> Results

Step the simulation `sim` to the end of the run and return its
[`Results`](@ref) (CommonSolve's `solve!`): all the values saved from t₀, as
[`run_model`](@ref) gives them.  From a simulation that was not changed
between steps they are exactly `run_model`'s.

```jldoctest stepping
julia> sim = init(m);

julia> step!(sim, 1.0);

julia> solve!(sim)[:x] == run_model(m)[:x]
true
```
"""
function CommonSolve.solve!(sim::Simulation)
    Base.invokelatest(_solve!, sim, getfield(sim, :steps))
    return results(sim)
end

"""
    solve(model; params = (;), inputs = (;), check_units = false) -> Results

Run `model` to its end: `solve!(init(model; …))`, CommonSolve's `solve`.  It
gives exactly what [`run_model`](@ref) gives, with the same arguments.

```jldoctest stepping
julia> solve(m; params = (; k = 0.2))[:x] == run_model(m; params = (; k = 0.2))[:x]
true
```
"""
CommonSolve.solve(m::Model; kwargs...) = CommonSolve.solve!(CommonSolve.init(m; kwargs...))

# one Euler step of h from t, as run_model's (src/dsl/run.jl)
function _euler!(rhs!, u, du, p, t, h)
    rhs!(du, u, p, t)
    @. u += h * du
    _advance_all!(p)
    return nothing
end

# the values at the current time, from observe (read once until the state changes)
function _now!(sim::Simulation)
    now = getfield(sim, :now)
    now === nothing || return now
    return sim.now = sim.fns[3](sim.u, sim.p, sim.t)
end

function _record!(sim::Simulation, t)
    push!(sim.times, t)
    push!(sim.saved, _now!(sim))
end

function _moved!(sim::Simulation, t)
    sim.n += 1
    sim.t = t
    sim.now = nothing
end

@noinline _ended(sim::Simulation) =
    throw(ArgumentError("the run has ended at t = $(sim.t) (t_final = $(_tf(sim))): step! can't go past it; " *
                        "init(model) starts a new run"))
_tf(sim) = _tf(sim, getfield(sim, :steps))
_tf(sim, ::FixedSteps) = sim.model.tf
_tf(sim, s::ChangingSteps) = _now(s.stop, _now!(sim), sim.p)

_step!(sim::Simulation, s::FixedSteps) = _steps!(sim, s, 1)

# k steps of Δt, from inside one function that knows the run's types (sim.p
# can change type when a parameter is set: _fixed_steps! is compiled for each)
function _steps!(sim::Simulation, s::FixedSteps, k)
    sim.n + k <= s.nsteps || _ended(sim)
    k > 0 && _fixed_steps!(sim, s, k, sim.u, sim.du, sim.p, sim.fns[2], sim.fns[3])
    return nothing
end

function _fixed_steps!(sim, s, k, u, du, p, rhs!, observe)
    m, first = sim.model, sim.n
    for n in first:(first + k - 1)
        t = m.t0 + n * m.dt
        if n % s.every == 0
            push!(sim.times, t)
            push!(sim.saved, n == first ? _now!(sim) : observe(u, p, t))
        end
        _euler!(rhs!, u, du, p, t, m.dt)
    end
    sim.n = first + k
    sim.t = m.t0 + sim.n * m.dt
    sim.now = nothing
    return nothing
end

function _step!(sim::Simulation, s::ChangingSteps)
    t, now, p = sim.t, _now!(sim), sim.p
    h = _now(s.dt, now, p)
    prec = h * 1e-5
    t + prec < _now(s.stop, now, p) || _ended(sim)
    _saves(t - sim.model.t0, _now(s.every, now, p), prec) && _record!(sim, t)
    _euler!(sim.fns[2], sim.u, sim.du, p, t, h)
    _moved!(sim, t + h)
    return nothing
end

_finished(sim::Simulation, s::FixedSteps) = sim.n >= s.nsteps
function _finished(sim::Simulation, s::ChangingSteps)
    now, p = _now!(sim), sim.p
    return !(sim.t + _now(s.dt, now, p) * 1e-5 < _now(s.stop, now, p))
end

_solve!(sim::Simulation, s::FixedSteps) = _steps!(sim, s, s.nsteps - sim.n)
function _solve!(sim::Simulation, s::ChangingSteps)
    while !_finished(sim, s)
        _step!(sim, s)
    end
end

# steps of Δt to t + dt (fixed Δt: counted, and checked against t_final, first)
function _step_for!(sim::Simulation, s::FixedSteps, dt, stop_at_tdt)
    m = sim.model
    r = dt / m.dt                                    # the steps to go
    tol = 1e-9 * max(1.0, r)
    k = stop_at_tdt ? round(Int, r) : ceil(Int, r - tol)
    stop_at_tdt && abs(r - k) > tol &&
        throw(ArgumentError("step!(sim, $dt, true): $dt is not a whole number of steps of Δt = $(m.dt)"))
    sim.n + k > s.nsteps &&
        throw(ArgumentError("step!(sim, $dt) goes to t = $(sim.t + dt), past the run's end, t_final = $(m.tf)"))
    _steps!(sim, s, k)
end

# (Δt that changes: stepped while short of t + dt; the end is known only there)
function _step_for!(sim::Simulation, s::ChangingSteps, dt, stop_at_tdt)
    target = sim.t + dt
    while true
        h = _now(s.dt, _now!(sim), sim.p)
        prec = h * 1e-5
        sim.t + prec < target || break
        stop_at_tdt && sim.t + h > target + prec &&
            throw(ArgumentError("step!(sim, $dt, true): the step of $h from t = $(sim.t) goes past t + dt = $target"))
        _finished(sim, s) &&
            throw(ArgumentError("step!(sim, $dt) goes to t = $target, past the run's end, t_final = $(_tf(sim))"))
        _step!(sim, s)
    end
end

Base.IteratorSize(::Type{<:Simulation}) = Base.SizeUnknown()
Base.eltype(::Type{S}) where {S<:Simulation} = S
Base.iterate(sim::Simulation, _ = nothing) =
    Base.invokelatest(_finished, sim, getfield(sim, :steps)) ? nothing : (CommonSolve.step!(sim), nothing)

# --- results -------------------------------------------------------------------------

"""
    results(sim) -> Results

What the simulation `sim` saved from t₀ to now, as the [`Results`](@ref) of
[`run_model`](@ref): `results(sim)[:x]`, `results(sim).time`, and whatever
takes results (saving, tables, plots).  The current time is included when it
is a time to save.  The results are a copy: later steps don't change them.

Parameters give their current value (the one set last).

```jldoctest stepping
julia> sim = init(m);

julia> step!(sim, 1.0);

julia> results(sim).time
3-element Vector{Float64}:
 0.0
 0.5
 1.0
```
"""
results(sim::Simulation) = Base.invokelatest(_results_now, sim, getfield(sim, :steps))

function _results_now(sim::Simulation, s)
    times, saved = copy(sim.times), copy(sim.saved)
    if _saves_now(sim, s)
        push!(times, sim.t)
        push!(saved, _now!(sim))
    end
    return _results(sim.model, sim.p, times, saved)
end

_saves_now(sim::Simulation, s::FixedSteps) = sim.n % s.every == 0 || sim.n == s.nsteps
function _saves_now(sim::Simulation, s::ChangingSteps)
    now, p = _now!(sim), sim.p
    return _saves(sim.t - sim.model.t0, _now(s.every, now, p), _now(s.dt, now, p) * 1e-5)
end

# --- reading names -------------------------------------------------------------------

"""
    sim[name]

The value of `name` now, at `sim.t`: a stock, an auxiliary or a flow (from
the state now), a parameter or a constant (its value in this run), or an
input sheet given to the run.  Arrays come with their dimensions, as
`DimArray`s, and are copies: changing one changes nothing in the run (set it
back with `sim[name] = x`).

```jldoctest stepping
julia> sim = init(m);

julia> sim[:outflow], sim[:k]
(50.0, 0.5)
```
"""
Base.getindex(sim::Simulation, name::Union{Symbol,AbstractString}) =
    Base.invokelatest(_get, sim, Symbol(name))

function _get(sim::Simulation, name::Symbol)
    v = get(sim.model.byname, name, nothing)
    if v === nothing
        haskey(sim.p.inputs, name) && return sim.p.inputs[name]
        throw(KeyError(name))
    end
    if v.kind in (:parameter, :constant)
        x = getfield(sim.p.par, v.id)
    elseif v.kind === :stock
        r = sim.stocks[name]
        x = isempty(v.dims) ? sim.u[first(r)] : reshape(sim.u[r], _size(v.dims))
    else
        x = _now!(sim)[sim.index[name]]
    end
    return isempty(v.dims) || !(x isa AbstractArray{<:Number}) ? x : DimArray(copy(x), v.dims)
end

Base.haskey(sim::Simulation, name::Union{Symbol,AbstractString}) =
    haskey(sim.model.byname, Symbol(name)) || haskey(sim.p.inputs, Symbol(name))
Base.keys(sim::Simulation) = [v.name for v in sim.model.vars]

# --- setting names between steps -----------------------------------------------------

"""
    sim[name] = x

Set `name` from now on, between two steps of the simulation `sim`:

- a **parameter**: its value for the rest of the run.  The constants computed
  from it are computed again; what the model fixed when it started (initial
  values, the stocks' and the operators') stays.  A data series takes a
  function of time, or a number to hold from now on.
- an **input** given to the run (`inputs`, such as an Excel sheet or the
  sources of data series): the parameters read from it are read again.
- a **stock**: its value now (the state), from which the next step goes on.

Auxiliaries, flows and constants are computed from their equations: setting
one is an error, which names what it is computed from.  An array takes a
whole value: a `DimArray` with the variable's dimensions (in any order, with
the same elements), a plain array of the variable's size, or a number for
every element; to change one element, read the array, change it and set it
back.

```jldoctest stepping
julia> sim = init(m);

julia> sim[:k] = 0.1;

julia> sim[:outflow]
10.0

julia> sim[:x] = 50;

julia> sim[:outflow]
5.0

julia> sim[:outflow] = 1
ERROR: ArgumentError: `outflow` is computed at every step from its equation: set what it is computed from instead (parameters: k; stocks: x)
```
"""
function Base.setindex!(sim::Simulation, x, name::Union{Symbol,AbstractString})
    Base.invokelatest(_set!, sim, x, Symbol(name))
    return sim
end

function _set!(sim::Simulation, x, name::Symbol)
    m = sim.model
    v = get(m.byname, name, nothing)
    if v === nothing
        haskey(sim.p.inputs, name) && return _set_input!(sim, x, name)
        throw(KeyError(name))
    end
    v.kind === :stock && return _set_stock!(sim, v, x)
    v.kind === :parameter && return _set_parameter!(sim, v, x)
    _not_settable(m, v)
end

@noinline function _not_settable(m::Model, v::Var)
    params, stocks = _sources(m, v)
    what = [isempty(params) ? nothing : "parameters: " * join(sort!(collect(params)), ", "),
            isempty(stocks) ? nothing : "stocks: " * join(sort!(collect(stocks)), ", ")]
    what = filter(!isnothing, what)
    how = isempty(what) ? "" : " (" * join(what, "; ") * ")"
    when = v.kind === :constant ? "once, when the run starts," : "at every step"
    throw(ArgumentError("`$(v.name)` is computed $when from its equation: set what it is computed from instead$how"))
end

# the parameters and stocks an equation is computed from, through auxiliaries,
# constants and the operators' arguments
function _sources(m::Model, v::Var)
    params, stocks, seen = Set{Symbol}(), Set{Symbol}(), Set{Any}()
    function walk(x)
        if x isa VarRef
            from(m.byname[x.name])
        elseif x isa OpRef && !(x.k in seen)
            push!(seen, x.k)
            call = m.operators[x.k].call
            foreach(walk, call.args)
            foreach(walk, values(call.kwargs))
        elseif x isa Expr
            foreach(walk, x.args)
        end
    end
    function from(w)
        w.name in seen && return
        push!(seen, w.name)
        w.kind === :parameter ? push!(params, w.name) :
        w.kind === :stock ? push!(stocks, w.name) : foreach(q -> walk(q.rhs), w.parts)
    end
    foreach(q -> walk(q.rhs), v.parts)
    return params, stocks
end

# A value for a variable, checked against its dimensions: a number, or a plain
# array in the order of its dimensions.
_conform(v::Var, x::Number) = x
function _conform(v::Var, x::AbstractDimArray)
    isempty(v.dims) && throw(DimensionMismatch("`$(v.name)` has no dimensions: give it a number, not an array"))
    names = map(DimensionalData.name, v.dims)
    for d in DimensionalData.dims(x)
        k = findfirst(==(DimensionalData.name(d)), names)
        k === nothing &&
            throw(DimensionMismatch("`$(v.name)` has no dimension `$(DimensionalData.name(d))`: its dimensions are " *
                                    join(names, ", ")))
        _labels(d) == _labels(v.dims[k]) ||
            throw(DimensionMismatch("`$(v.name)`: the elements of `$(names[k])` are $(_labels(v.dims[k])), " *
                                    "not $(_labels(d))"))
    end
    return parent(_align(x, v.dims))
end
function _conform(v::Var, x::AbstractArray)
    isempty(v.dims) && throw(DimensionMismatch("`$(v.name)` has no dimensions: give it a number, not an array"))
    size(x) == _size(v.dims) ||
        throw(DimensionMismatch("`$(v.name)` has dimensions of size $(_size(v.dims)), not $(size(x))"))
    return x
end
_conform(v::Var, x) = throw(ArgumentError("`$(v.name)` takes a number or an array, not a $(typeof(x))"))

function _set_stock!(sim::Simulation, v::Var, x)
    vals = _conform(v, x)
    r = sim.stocks[v.name]
    T = eltype(sim.u)
    try
        isempty(v.dims) ? (sim.u[first(r)] = vals) : (view(sim.u, r) .= vec(vals isa Number ? fill(vals, length(r)) : vals))
    catch e
        e isa Union{InexactError,MethodError} || rethrow()
        throw(ArgumentError("`$(v.name)`: the run's numbers are $T; a $(typeof(x)) doesn't convert to them"))
    end
    sim.now = nothing
    return sim
end

function _set_parameter!(sim::Simulation, v::Var, x)
    m = sim.model
    haskey(m.structural, v.name) &&
        throw(ArgumentError("`$(v.name)` can't change during a run: it fixes the structure of the operator at " *
                            "$(_where(m.structural[v.name])) (a delay's number of steps, an order, a seed)"))
    x isa AbstractDimArray && _conform(v, x)          # its dimensions, before they are aligned
    sim.overrides = merge(sim.overrides, NamedTuple{(v.name,)}((x,)))
    p = sim.p
    if get!(() -> _has_dependents(m, v.name), sim.dependents, v.name)
        par = _match_all(p.par, m.params(p.inputs, sim.overrides, m.env, m.t0, m.dt))
    else                                               # only it changes
        new = _match(getfield(p.par, v.id), _plain(_with_dims(x, v.dims), v.dims), v.name)
        par = merge(p.par, NamedTuple{(v.id,)}((new,)))
    end
    sim.p = merge(p, (; par))
    sim.now = nothing
    return sim
end

function _set_input!(sim::Simulation, x, name::Symbol)
    m, p = sim.model, sim.p
    inputs = merge(p.inputs, NamedTuple{(name,)}((x,)))
    par = _match_all(p.par, m.params(inputs, sim.overrides, m.env, m.t0, m.dt))
    sim.p = merge(p, (; par, inputs))
    sim.now = nothing
    return sim
end

# whether constants are computed from the parameter `name`
_has_dependents(m::Model, name::Symbol) =
    any(v -> v.kind === :constant && any(q -> name in _parameters_of(q.rhs, m.byname), v.parts), m.vars)

# The new values in the run's number types: the code was compiled for them,
# and the state and buffers hold them.  (A data series given a number holds it.)
_match_all(old::NamedTuple{K}, new::NamedTuple) where {K} =
    NamedTuple{K}(map((k, a, b) -> _match(a, b, k), K, Tuple(old), Tuple(new[K])))

function _match(old, new, name)
    if old isa Number && new isa Number
        return _convert(typeof(old), new, name)
    elseif old isa Array{<:Number} && new isa AbstractArray{<:Number}
        size(old) == size(new) ||
            throw(DimensionMismatch("`$name` has dimensions of size $(size(old)), not $(size(new))"))
        return _convert(typeof(old), new, name)
    elseif new isa Number && !(old isa Union{Number,AbstractArray})
        return Returns(float(new))                     # a data series: the number from now on
    end
    return new
end

function _convert(::Type{T}, x, name) where {T}
    try
        return convert(T, x)
    catch e
        e isa Union{InexactError,MethodError} || rethrow()
        throw(ArgumentError("`$name`: the run's numbers are $(T); a $(typeof(x)) doesn't convert to them"))
    end
end
