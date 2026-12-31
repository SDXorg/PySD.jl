# Writing a model as ModelingToolkit code (`write_mtk`): the layout of Python
# PySD's ModelingToolkit backend, so the file runs on its own (`julia
# model.jl`) and opens in the tools that read that backend's models.
#
# The equations are written from the model as built: names resolved, the
# stateful operators taken out (each one hidden stocks, `_op<k>_s`, and its
# value, `_op<k>`). Their rates are the operators' own `rates!` and `output`,
# run on expressions instead of numbers (`_Code`), so nothing of their maths is
# written twice. The time a switch sees is the one of the model's ticks
# (`pysd_tick_time`), only in comparisons and the functions that round it, as
# the model's own code. Initial values come from the model's own start (the
# initial state it computes); parameters keep their values, as `@parameters`.

"An expression of the code being written: arithmetic on it writes the expression."
struct _Code <: Real
    ex::Any
end
_code(x::_Code) = x.ex
_code(x) = x
for f in (:+, :-, :*, :/, :^, :<, :<=, :>, :>=, :(==), :!=, :min, :max)
    @eval Base.$f(a::_Code, b::_Code) = _Code(Expr(:call, $(QuoteNode(f)), a.ex, b.ex))
    @eval Base.$f(a::_Code, b::Real) = _Code(Expr(:call, $(QuoteNode(f)), a.ex, b))
    @eval Base.$f(a::Real, b::_Code) = _Code(Expr(:call, $(QuoteNode(f)), a, b.ex))
end
for f in (:-, :abs, :sqrt, :exp, :log)
    @eval Base.$f(a::_Code) = _Code(Expr(:call, $(QuoteNode(f)), a.ex))
end
Base.ifelse(c::_Code, a, b) = _Code(Expr(:call, :ifelse, c.ex, _code(a), _code(b)))
Base.float(a::_Code) = a
Base.zero(::Type{_Code}) = _Code(0.0)
Base.zero(::_Code) = _Code(0.0)
Base.one(::Type{_Code}) = _Code(1.0)
Base.convert(::Type{_Code}, x::Real) = _Code(x)
Base.promote_rule(::Type{_Code}, ::Type{<:Real}) = _Code

"""
    write_mtk(model, folder; name = "model") -> String

Write `model` as ModelingToolkit code: `folder/<name>.jl`, in the layout of
Python PySD's ModelingToolkit backend (`translate_to_julia(…; backend =
"mtk")`). It runs on its own (`julia <name>.jl` saves the results next to
it, `include("<name>.jl"); sol = run_model()` returns the solution), with
ModelingToolkit, OrdinaryDiffEq and PySD in the environment. Returns the
file's path.

The equations are the model's, as written, but for what ModelingToolkit
needs: the stateful operators (`smooth`, `delay`, `trend`, `x(t₀)`) become
hidden stocks, `if` becomes `ifelse`, and the time switches see the model's
ticks (`pysd_tick_time`). Parameters keep their values (`@parameters`, so a
run can change them); the stocks' initial values are the model's own start.
Units, descriptions and limits are written as the comments that backend
writes.

Not written yet (an error says which): arrays, fixed delays, `sample_if_true`,
random draws, data series, time settings that are variables.

```julia
m = Model(teacup; time = 0:0.125:30, time_unit = u"minute")
write_mtk(m, "teacup_mtk"; name = "teacup")      # teacup_mtk/teacup.jl
```
"""
function write_mtk(m::Model, folder::AbstractString; name::AbstractString = "model")
    Base.isidentifier(name) || throw(ArgumentError("name must be a Julia identifier, not $(repr(name))"))
    isempty(m.changing) || throw(ArgumentError("write_mtk: time settings that are variables ($(join(keys(m.changing), ", "))) aren't written yet"))
    p = _runparams(m)
    u0 = Base.invokelatest(m.init.f, p)
    text = _mtk_text(m, p, u0, name)
    mkpath(folder)
    file = joinpath(folder, name * ".jl")
    write(file, text)
    return file
end

# a name of the model as a name of the code: a component's `c.x` → `c₊x` (ModelingToolkit's own separator)
_mtk_name(n::Symbol) = Symbol(replace(String(n), '.' => '₊'))

_mtk_unsupported(what) = throw(ArgumentError("write_mtk: $what isn't written as ModelingToolkit code yet"))

# the functions the time a switch sees goes through, as in the model's code (codegen.jl)
const _MTK_TICKED = Set([:<, :<=, :>, :>=, :(==), :!=, :≤, :≥, :≠, :floor, :ceil, :round, :trunc, :rem, :mod,
                         :pysd_quantum])

struct _MtkW
    m::Model
    p::Any
    lookups::Dict{Symbol,Any}          # name → its function (written as a registered function)
end

# a resolved expression of the model → the code's
_mtk_ex(w, x, ticked = false) = x
_mtk_ex(w, r::VarRef, ticked = false) = (v = w.m.byname[r.name]; _mtk_name(v.name))
_mtk_ex(w, r::OpRef, ticked = false) = Symbol("_op", r.k)
function _mtk_ex(w, r::EnvRef, ticked = false)
    x = getfield(w.m.env, r.key)
    x isa Real ? x : _mtk_unsupported("a value of the code around the equations that isn't a number (`$(r.key)`)")
end
_mtk_ex(w, ::InputRef, ticked = false) = _mtk_unsupported("an input sheet in an equation that changes with time")
_mtk_ex(w, s::Symbol, ticked = false) = s === :t && ticked ? :(pysd_tick_time(_ticks, t)) : s
function _mtk_ex(w, ex::Expr, ticked = false)
    h = ex.head
    if h === :call
        f = ex.args[1]
        fname = f isa Symbol ? f : f isa Function ? nameof(f) : f isa VarRef ? nothing : nothing
        if f isa VarRef
            v = w.m.byname[f.name]
            haskey(w.lookups, v.name) || _mtk_unsupported("a call of `$(v.name)`, which isn't a lookup")
            return Expr(:call, _mtk_name(v.name), (_mtk_ex(w, a, ticked) for a in ex.args[2:end])...)
        end
        fname === nothing && _mtk_unsupported("a call of $(repr(f))")
        t2 = ticked || fname in _MTK_TICKED
        args = Any[_mtk_ex(w, a, t2) for a in ex.args[2:end]]
        fname in (:sum_over, :prod_over, :maximum_over, :minimum_over, :vector_sort_order, :vector_rank,
                  :vector_reorder, :vector_select, :allocate_by_priority, :allocate_available, :allocate_land,
                  :inv, :previous, :constant, :lookup, :data) && _mtk_unsupported("`$fname`")
        f isa Function && parentmodule(f) === PySD && !Base.isexported(PySD, fname) &&
            return Expr(:call, Expr(:., :PySD, QuoteNode(fname)), args...)
        return Expr(:call, fname, args...)
    elseif h === :comparison                 # a < b < c → (a < b) & (b < c)
        parts = Any[]
        for i in 1:2:length(ex.args)-2
            push!(parts, Expr(:call, ex.args[i+1], _mtk_ex(w, ex.args[i], true), _mtk_ex(w, ex.args[i+2], true)))
        end
        return foldl((a, b) -> Expr(:call, :&, a, b), parts)
    elseif h === :if || h === :elseif
        c = _mtk_ex(w, ex.args[1], ticked)
        a = _mtk_ex(w, _mtk_block(ex.args[2]), ticked)
        b = length(ex.args) > 2 ? _mtk_ex(w, _mtk_block(ex.args[3]), ticked) : _mtk_unsupported("an `if` without `else`")
        return Expr(:call, :ifelse, c, a, b)
    elseif h === :&&
        return Expr(:call, :&, _mtk_ex(w, ex.args[1], ticked), _mtk_ex(w, ex.args[2], ticked))
    elseif h === :||
        return Expr(:call, :|, _mtk_ex(w, ex.args[1], ticked), _mtk_ex(w, ex.args[2], ticked))
    elseif h === :block
        return _mtk_ex(w, _mtk_block(ex), ticked)
    elseif h === :ref
        _mtk_unsupported("arrays")
    end
    _mtk_unsupported("`$(h)` in an equation")
end
function _mtk_block(ex)
    ex isa Expr && ex.head === :block || return ex
    xs = [a for a in ex.args if !(a isa LineNumberNode)]
    length(xs) == 1 || _mtk_unsupported("a block of several expressions")
    xs[1]
end

_mtk_str(ex) = replace(string(Base.remove_linenums!(deepcopy(ex))), r"#=[^=]*=#\s*" => "")
_mtk_num(x::Real) = (y = float(x); isinteger(y) && abs(y) < 1e15 ? repr(y) : repr(y))

function _mtk_comment(v::Var)
    u = _unit_text(_meta(v, :unit, NoUnits))
    d = replace(string(_meta(v, :description, "")), '\n' => ' ')
    isempty(u) && isempty(d) && return nothing
    "# units:" * (isempty(u) ? "" : " " * u) * (isempty(d) ? "" : " | " * d)
end
function _mtk_limits(v::Var)
    l = _limits(_meta(v, :limits, nothing))
    l === nothing && return ""
    "  #= limits: [" * join((isfinite(x) ? repr(x) : (x < 0 ? "-Inf" : "Inf") for x in l[1:2]), ", ") * "] =#"
end

# a lookup's (or data series') points and how it reads between them, as pysd_build_tab_itp builds it
function _mtk_points(f)
    f isa LinearInterpolation && return (f.t, f.u, :interpolate)
    f isa ConstantInterpolation && return (f.t, f.u, f.dir === :right ? :look_forward : :hold_backward)
    f isa _RawSeries && return (f.times, f.vals, :raw)
    return nothing
end

# a lookup as code: its points, and a function of them registered for ModelingToolkit
function _mtk_lookup_code(name, f)
    pts = _mtk_points(f)
    pts === nothing && _mtk_unsupported("the lookup `$name` ($(nameof(typeof(f))))")
    xs, ys, how = pts
    return "const _$(name)_itp = PySD.pysd_build_tab_itp($(repr(Float64.(collect(ys)))), $(repr(Float64.(collect(xs)))), :$how)\n" *
           "$(name)(x::Real) = _$(name)_itp(x)\n@register_symbolic $(name)(x::Real)\n"
end

function _mtk_text(m::Model, p, u0, name)
    io = IOBuffer()
    lookups = Dict{Symbol,Any}()
    for v in m.vars
        v.kind === :parameter || continue
        x = getfield(p.par, v.id)
        x isa Real || x isa AbstractArray || (lookups[v.name] = x)
    end
    w = _MtkW(m, p, lookups)
    for v in m.vars
        isempty(v.dims) || _mtk_unsupported("arrays (`$(v.name)` has dimensions)")
    end
    for o in m.operators
        o.op isa HistoryOperator && _mtk_unsupported("`$(o.call.kind)`")
        isempty(o.dims) || _mtk_unsupported("arrays")
    end

    println(io, "# Model ", name)
    println(io, "# Written by PySD.jl ", pkgversion(PySD), " (write_mtk) as ModelingToolkit code")
    println(io)
    println(io, "using ModelingToolkit, OrdinaryDiffEq, OrdinaryDiffEqLowOrderRK, PySD, NCDatasets")
    println(io)
    println(io, "check_compat(v\"", pkgversion(PySD), "\")")
    println(io)
    println(io, "@independent_variables t")
    println(io, "D = Differential(t)")
    println(io)

    # lookups: registered functions of their points
    if !isempty(lookups)
        println(io, "# Lookups")
        for v in m.vars
            haskey(lookups, v.name) || continue
            c = _mtk_comment(v)
            c === nothing || println(io, c)
            print(io, _mtk_lookup_code(_mtk_name(v.name), lookups[v.name]))
        end
        println(io)
    end

    # declarations
    println(io, "# State and auxiliary variables")
    for v in m.vars
        v.kind in (:stock, :aux, :constant) || continue
        println(io, "@variables ", _mtk_name(v.name), "(t)", v.kind === :stock ? " [irreducible = true]" : "")
    end
    for (k, o) in enumerate(m.operators)
        n = length(o.range)
        n == 0 && continue
        println(io, "@variables _op$(k)_s(t)", n == 1 ? "" : "[1:$n]", " [irreducible = true]")
        println(io, "@variables _op$(k)(t)")
    end
    params = [v for v in m.vars if v.kind === :parameter && !haskey(lookups, v.name)]
    if !isempty(params)
        println(io)
        println(io, "# Parameters")
        for v in params
            c = _mtk_comment(v)
            c === nothing || println(io, c)
            println(io, "@parameters ", _mtk_name(v.name), " = ", _mtk_num(getfield(p.par, v.id)), _mtk_limits(v))
        end
    end
    println(io)
    println(io, "# Simulation control")
    println(io, "initial_time = ", _mtk_num(m.t0))
    println(io, "final_time   = ", _mtk_num(m.tf))
    println(io, "time_step    = ", _mtk_num(m.dt))
    println(io, "saveper      = ", m.saveat == m.dt ? "time_step" : _mtk_num(m.saveat))
    println(io, "tspan = (initial_time, final_time)")
    println(io)
    println(io, "# the time switches see: the model's ticks (PySD.jl's PySDTicks)")
    println(io, "const _ticks = PySDTicks(initial_time, time_step)")
    println(io)

    # equations
    println(io, "eqs = Equation[")
    for v in m.vars
        v.kind in (:stock, :aux, :constant) || continue
        c = _mtk_comment(v)
        c === nothing || println(io, "    ", c)
        x = _mtk_name(v.name)
        if v.kind === :stock
            rate = isempty(v.rate) ? 0.0 : _mtk_ex(w, only(v.rate).rhs)
            println(io, "    D(", x, ") ~ ", _mtk_str(rate), ",", _mtk_limits(v))
        else
            println(io, "    ", x, " ~ ", _mtk_str(_mtk_ex(w, only(v.parts).rhs)), ",", _mtk_limits(v))
        end
    end
    for (k, o) in enumerate(m.operators)
        _mtk_operator(io, w, k, o)
    end
    println(io, "]")
    println(io)

    # initial values: the model's own start
    println(io, "u0 = [")
    for v in m.vars
        v.kind === :stock || continue
        r = _state_range(m, v)
        println(io, "    ", _mtk_name(v.name), " => ", _mtk_num(u0[only(r)]), ",")
    end
    for (k, o) in enumerate(m.operators)
        n = length(o.range)
        n == 0 && continue
        for (i, j) in enumerate(o.range)
            println(io, "    ", n == 1 ? "_op$(k)_s" : "_op$(k)_s[$i]", " => ", _mtk_num(u0[j]), ",")
        end
    end
    println(io, "]")
    println(io)
    print(io, """
        @named sys = System(eqs, t)
        sys = mtkcompile(sys)

        u0_map = Dict(Symbolics.unwrap(k) => v for (k, v) in u0)
        u0_full = isempty(unknowns(sys)) ? u0 :
            [x => get(u0_map, x, 0.0) for x in unknowns(sys)]
        prob = ODEProblem(sys, u0_full, tspan; build_initializeprob = false)

        # the model's ticks, recorded at each step of time_step (nothing to record: switches on the time only)
        _record_ticks!(u, t, p = prob.p) = nothing
        _ticks_callback(t_final = final_time) =
            pysd_ticks_callback(_ticks, (u, t) -> _record_ticks!(u, t); t_final)
        prob = remake(prob; callback = _ticks_callback())

        function run_model(; p=nothing, u0=nothing, tspan=tspan, dt=time_step, solver=Euler())
            # the model's parameters and initial values unless others are given
            prob_local = remake(prob; tspan=tspan, callback=_ticks_callback(tspan[2]))
            p === nothing || (prob_local = remake(prob_local; p=p))
            u0 === nothing || (prob_local = remake(prob_local; u0=u0))
            sol = solve(prob_local, solver; dt=dt, saveat=tspan[1]:saveper:tspan[2], adaptive=false)
            pysd_free_ticks!(_ticks)
            return sol
        end
        const _dim_labels = Dict{String,Vector{String}}()
        if abspath(PROGRAM_FILE) == @__FILE__
            println("Running model…")
            sol = run_model()
            println("Saving results to $(name)_results.nc…")
            save_results(sol, sys, _dim_labels, joinpath(@__DIR__, "$(name)_results.nc"))
            println("Done.")
        end
        """)
    String(take!(io))
end

# a stock's place in the state vector
function _state_range(m::Model, v::Var)
    k = 0
    for w in m.vars
        w.kind === :stock || continue
        len = prod(_size(w.dims); init = 1)
        w === v && return (k + 1):(k + len)
        k += len
    end
    error("`$(v.name)` is not a stock")
end

# an operator: its hidden stocks' rates and its value, from its own rates! and output on expressions
function _mtk_operator(io, w, k, o::Operator)
    n = length(o.range)
    s = n == 1 ? [_Code(Symbol("_op$(k)_s"))] : [_Code(:(($(Symbol("_op$(k)_s")))[$i])) for i in 1:n]
    args = [_Code(_mtk_ex(w, a)) for a in o.call.args]
    op = o.op
    if op isa Initial
        # the value at t₀: a hidden stock that doesn't move
        println(io, "    D(_op$(k)_s) ~ 0.0,")
        println(io, "    _op$(k) ~ _op$(k)_s,")
        return
    end
    d = Vector{_Code}(undef, n)
    rates!(d, op, s, args...)
    for i in 1:n
        lhs = n == 1 ? "D(_op$(k)_s)" : "D(_op$(k)_s[$i])"
        println(io, "    ", lhs, " ~ ", _mtk_str(_code(d[i])), ",")
    end
    println(io, "    _op$(k) ~ ", _mtk_str(_code(output(op, s, args...))), ",")
end
