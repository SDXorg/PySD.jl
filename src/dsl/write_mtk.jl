# Writing a model as ModelingToolkit code (`write_mtk`): the layout of Python
# PySD's ModelingToolkit backend, so the file runs on its own (`julia
# model.jl`) and opens in the tools that read that backend's models.
#
# The equations are written from the model as built: names resolved, the
# stateful operators taken out (each one hidden stocks, `_op<k>_s`, and its
# value, `_op<k>`). Their rates are the operators' own `rates!` and `output`,
# run on expressions instead of numbers (`_Code`), so nothing of their maths is
# written twice. Arrays are written element by element: an equation is a
# comprehension over its dimensions (`[x[_i0, _i1] ~ … for _i0 in 1:N_A, _i1
# in 1:N_B]...`), and its expression reads each array at the element's
# indices, as the lowering lines the arrays up by dimension name (its
# `_shape` and `_selection` tell the dimensions). The time a switch sees is
# the one of the model's ticks (`pysd_tick_time`), only in comparisons and the
# functions that round it, as the model's own code. Initial values come from
# the model's own start; parameters keep their values, as `@parameters`;
# constants are equations when they can be written so, else their values.

"""
An expression of the code being written: arithmetic on it writes the expression.
Only `_Code` with `_Code` is defined; a number with a `_Code` meets it through
promotion, as Base's numbers do, so no method overlaps another package's.
"""
struct _Code <: Real
    ex::Union{Expr,Symbol,QuoteNode,AbstractFloat,Integer}
    _Code(ex::Union{Expr,Symbol,QuoteNode,AbstractFloat,Integer}) = new(ex)
end
_code(x::_Code) = x.ex
_code(x) = x
for f in (:+, :-, :*, :/, :^, :<, :<=, :>, :>=, :(==), :!=, :min, :max)
    @eval Base.$f(a::_Code, b::_Code) = _Code(Expr(:call, $(QuoteNode(f)), a.ex, b.ex))
end
# powers by integers, written as such and not multiplied out
Base.:^(a::_Code, b::Integer) = _Code(Expr(:call, :^, a.ex, b))
for f in (:-, :abs, :sqrt, :exp, :log)
    @eval Base.$f(a::_Code) = _Code(Expr(:call, $(QuoteNode(f)), a.ex))
end
Base.ifelse(c::_Code, a, b) = _Code(Expr(:call, :ifelse, c.ex, _code(a), _code(b)))
Base.float(a::_Code) = a
Base.zero(::Type{_Code}) = _Code(0.0)
Base.zero(::_Code) = _Code(0.0)
Base.one(::Type{_Code}) = _Code(1.0)
Base.convert(::Type{_Code}, x::Real) = _Code(x isa Union{AbstractFloat,Integer} ? x : float(x))
Base.:!(a::_Code) = _Code(Expr(:call, :!, a.ex))
# Base's numbers only: a rule for every Real would overlap other packages' rules
Base.promote_rule(::Type{_Code}, ::Type{<:Union{AbstractFloat,Integer,Rational,AbstractIrrational}}) = _Code

"""
    write_mtk(model, folder; name = "model") -> String

Write `model` as ModelingToolkit code: `folder/<name>.jl`, in the layout of
Python PySD's ModelingToolkit backend (`translate_to_julia(…; backend =
"mtk")`). It runs on its own (`julia <name>.jl` saves the results next to
it; `include("<name>.jl"); sol = run_model()` returns the solution), with
ModelingToolkit, OrdinaryDiffEq, OrdinaryDiffEqLowOrderRK, NCDatasets and
PySD in the environment. Returns the file's path.

The equations are the model's, but for what ModelingToolkit needs: arrays
element by element (comprehensions over their dimensions, `N_<DIM>` sizes),
the stateful operators (`smooth`, `delay`, `trend`, `x(t₀)`) as hidden
stocks, fixed delays and `sample_if_true` read from the ticks' records, `if`
as `ifelse`, the time switches seeing the model's ticks (`pysd_tick_time`).
The inverse of a matrix that changes with time is computed at every step by
LinearAlgebra (`_inv`, registered as one symbolic function): the matrix must
be a variable of its own (`ia ~ I - m; inverse ~ inv(ia)`). Parameters keep their values (`@parameters`, so a run can
change them); constants are equations of them, or their values when they
can't be written so; the stocks' initial values are
the model's own start. Units, descriptions and limits are written as the
comments that backend writes.

Not written yet (an error says which): random draws, `previous`, the
`vector_` and `allocate_` functions, the inverse of an expression that isn't
a variable, time settings that are variables, functions of the code around
the equations.

```julia
m = Model(teacup; time = 0:0.125:30, time_unit = u"minute")
write_mtk(m, "teacup_mtk"; name = "teacup")      # teacup_mtk/teacup.jl
```
"""
function write_mtk(m::Model, folder::AbstractString; name::AbstractString = "model")
    Base.isidentifier(name) || throw(ArgumentError("name must be a Julia identifier, not $(repr(name))"))
    isempty(m.changing) || _mtk_unsupported("time settings that are variables ($(join(keys(m.changing), ", ")))")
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
# a dimension's size in the code, named as that backend names it (`N_` and its name)
_mtk_size(n::Symbol) = Symbol("N_" * uppercase(replace(lowercase(String(n)), r"[^a-z0-9]" => "_")))

_mtk_unsupported(what) = throw(ArgumentError("write_mtk: $what isn't written as ModelingToolkit code yet"))

# the functions the time a switch sees goes through, as in the model's code (codegen.jl)
const _MTK_TICKED = Set([:<, :<=, :>, :>=, :(==), :!=, :≤, :≥, :≠, :floor, :ceil, :round, :trunc, :rem, :mod,
                         :pysd_quantum])
const _MTK_NOT_YET = Set([:previous, :vector_sort_order, :vector_rank, :vector_reorder, :vector_select,
                          :allocate_by_priority, :allocate_available, :allocate_land, :constant, :lookup, :data])
const _MTK_REDUCE = Dict{Any,Symbol}(sum_over => :sum, prod_over => :prod, maximum_over => :maximum,
                                     minimum_over => :minimum)

mutable struct _MtkW
    m::Model
    p::Any
    L::Lowering                        # what the lowering knows: the dimensions of every expression
    lookups::Dict{Symbol,Any}          # name → its function (written as a registered function)
    maps::Vector{String}               # positions of one dimension's labels in another's (`const _pos<k> = […]`)
    fresh::Int                         # inner indices (`_k<n>`): sums, products
    records::Vector{Tuple{Int,Symbol,Any}}   # what the ticks record: (key, the code's name, its dimensions)
    inv::Bool                          # an inverse of a matrix is written (`_inv`, defined in the file)
end

# an element of the equation being written: each dimension's index (a name of the loop, or a number) and labels
const _MtkEnv = Dict{Symbol,Tuple{Any,Vector{Any}}}

function _mtk_fresh!(w)
    w.fresh += 1
    Symbol("_k", w.fresh)
end

# the index into a dimension `d` of an array, at the element: the element's own index when the labels are
# the same, else the position of its label among `d`'s (a table of positions when the index is a loop's)
function _mtk_ix(w, env::_MtkEnv, @nospecialize(d))
    n = _dname(d)
    haskey(env, n) || error("write_mtk: an array of dimension `$n` where the equation has none (`$n` is summed or selected?)")
    ix, labels = env[n]
    own = _labels(d)
    own == labels && return ix
    pos = [findfirst(isequal(l), own) for l in labels]
    any(isnothing, pos) && error("write_mtk: dimension `$n` with labels the array `$(own)` hasn't")
    ix isa Integer && return pos[ix]
    push!(w.maps, "const _pos$(length(w.maps) + 1) = $(repr(Int.(pos)))")
    return :($(Symbol("_pos", length(w.maps)))[$ix])
end
_mtk_at(w, env, name::Symbol, @nospecialize(dims)) =
    isempty(dims) ? name : Expr(:ref, name, (_mtk_ix(w, env, d) for d in _dimvec(dims))...)

# a resolved expression of the model, at the element `env` → the code's
_mtk_ex(w, x, env::_MtkEnv = _MtkEnv(), ticked = false) = x
function _mtk_ex(w, r::VarRef, env::_MtkEnv = _MtkEnv(), ticked = false)
    v = w.m.byname[r.name]
    _mtk_at(w, env, _mtk_name(v.name), v.dims)
end
_mtk_ex(w, r::OpRef, env::_MtkEnv = _MtkEnv(), ticked = false) = _mtk_at(w, env, Symbol("_op", r.k), w.m.operators[r.k].dims)
function _mtk_ex(w, r::EnvRef, env::_MtkEnv = _MtkEnv(), ticked = false)
    x = getfield(w.m.env, r.key)
    x isa Real ? x : _mtk_unsupported("a value of the code around the equations that isn't a number (`$(r.key)`)")
end
_mtk_ex(w, ::InputRef, env::_MtkEnv = _MtkEnv(), ticked = false) = _mtk_unsupported("an input sheet in an equation that changes with time")
_mtk_ex(w, s::Symbol, env::_MtkEnv = _MtkEnv(), ticked = false) = s === :t && ticked ? :(pysd_tick_time(_ticks, t)) : s
_mtk_ex(w, q::QuoteNode, env::_MtkEnv = _MtkEnv(), ticked = false) = q.value isa Function ? nameof(q.value) : q.value

function _mtk_ex(w, ex::Expr, env::_MtkEnv = _MtkEnv(), ticked = false)
    h = ex.head
    el(a, t = ticked, e = env) = _mtk_ex(w, a, e, t)
    if h === :call
        f = _fn(ex.args[1])
        args = ex.args[2:end]
        if f isa VarRef                                        # a lookup
            v = w.m.byname[f.name]
            haskey(w.lookups, v.name) || _mtk_unsupported("a call of `$(v.name)`, which isn't a lookup")
            isempty(v.dims) || _mtk_unsupported("a lookup with dimensions (`$(v.name)`)")
            return Expr(:call, _mtk_name(v.name), (el(a) for a in args)...)
        end
        f === _bc && return _mtk_call(w, _fn(args[1]), args[2:end], env, ticked)
        if haskey(_MTK_REDUCE, f)                              # sum_over(x, d): a sum over d's labels
            dims = _static_eval(args[2], w.L)
            return _mtk_reduce(w, _MTK_REDUCE[f], args[1], dims isa Tuple ? dims : (dims,), env, ticked)
        end
        if f isa Symbol && haskey(_BASE_REDUCE, f) && length(args) == 1 && !isempty(_shape(args[1], w.L))
            return _mtk_reduce(w, f, args[1], Tuple(_dimvec(_shape(args[1], w.L))), env, ticked)
        end
        if f === DimensionalData.set                           # set(x, :a => :b): x's `a` read at `b`'s index
            inner = copy(env)
            for pr in (_static_eval(a, w.L) for a in args[2:end])
                a, b = Symbol(first(pr)), last(pr)
                bn = b isa Symbol ? b : _dname(b)
                haskey(env, bn) || error("write_mtk: set(… $a => $bn) where the equation has no dimension `$bn`")
                ix, labels = env[bn]
                src = only(d for d in _dimvec(_shape(args[1], w.L)) if _dname(d) === a)
                inner[a] = b isa Symbol ? (ix, labels) : (ix isa Integer ? ix : ix, _labels(src))
            end
            return el(args[1], ticked, inner)
        end
        if f === LinearAlgebra.inv                             # the element of the inverse of a matrix variable
            x = only(args)
            v = x isa VarRef ? w.m.byname[x.name] : nothing
            (v !== nothing && length(_dimvec(v.dims)) == 2) ||
                _mtk_unsupported("the inverse of an expression that isn't a variable (name the matrix: `ia ~ I - m; inverse ~ inv(ia)`)")
            w.inv = true
            # inv of a matrix of dimensions (a, b) has dimensions (b, a)
            return Expr(:ref, :(_inv($(_mtk_name(v.name)))), (_mtk_ix(w, env, d) for d in reverse(_dimvec(v.dims)))...)
        end
        if f in (:+, :-) && length(args) == 2 && (_isI(args[1]) || _isI(args[2]))
            # I ± m: the identity at the element, 1 where its two indices are the same label
            other = _isI(args[1]) ? args[2] : args[1]
            ds = _dimvec(_shape(other, w.L))
            length(ds) == 2 || error("write_mtk: I with an array of $(length(ds)) dimensions")
            i, j = _mtk_ix(w, env, ds[1]), _mtk_ix(w, env, ds[2])
            id = :(ifelse($i == $j, 1.0, 0.0))
            return _isI(args[1]) ? Expr(:call, f, id, el(other)) : Expr(:call, f, el(other), id)
        end
        if f === :* && length(args) == 2
            a, b = _shape(args[1], w.L), _shape(args[2], w.L)
            if !isempty(a) && !isempty(b)                      # a matrix product: a sum over the shared dimension
                c = last(_dimvec(a))
                k = _mtk_fresh!(w)
                inner = copy(env)
                inner[_dname(c)] = (k, _labels(c))
                body = Expr(:call, :*, el(args[1], ticked, inner), el(args[2], ticked, inner))
                return :(sum($body for $k in 1:$(length(_labels(c)))))
            end
        end
        return _mtk_call(w, f, args, env, ticked)
    elseif h === :ref                                          # x[d = sel, …]
        return _mtk_select(w, ex, env, ticked)
    elseif h === :comparison                                   # a < b < c → (a < b) & (b < c)
        parts = Any[]
        for i in 1:2:length(ex.args)-2
            push!(parts, Expr(:call, ex.args[i+1], el(ex.args[i], true), el(ex.args[i+2], true)))
        end
        return foldl((a, b) -> Expr(:call, :&, a, b), parts)
    elseif h === :if || h === :elseif
        length(ex.args) > 2 || _mtk_unsupported("an `if` without `else`")
        return Expr(:call, :ifelse, el(ex.args[1]), el(_mtk_block(ex.args[2])), el(_mtk_block(ex.args[3])))
    elseif h === :&&
        return Expr(:call, :&, el(ex.args[1]), el(ex.args[2]))
    elseif h === :||
        return Expr(:call, :|, el(ex.args[1]), el(ex.args[2]))
    elseif h === :block
        return el(_mtk_block(ex))
    elseif h === :. && ex.args[1] === :p && ex.args[2] isa QuoteNode
        k = ex.args[2].value                                   # Δt, t₀ in the generated code
        k === :dt && return :time_step
        k === :t0 && return :initial_time
    end
    _mtk_unsupported("`$(h)` in an equation")
end

# a function called on the element's values
function _mtk_call(w, f, args, env, ticked)
    fname = f isa Symbol ? f : f isa Function ? nameof(f) : nothing
    fname === nothing && _mtk_unsupported("a call of $(repr(f))")
    fname in _MTK_NOT_YET && _mtk_unsupported("`$fname`")
    f isa EnvRef && _mtk_unsupported("a call of a function of the code around the equations (`$(f.key)`)")
    t2 = ticked || fname in _MTK_TICKED
    # floor(Int, x) and the like: the code's numbers are symbolic, floor(x)
    if fname in (:floor, :ceil, :round, :trunc) && length(args) == 2 && (args[1] === :Int || args[1] === Int)
        args = args[2:end]
    end
    xs = Any[_mtk_ex(w, a, env, t2) for a in args]
    f isa Function && parentmodule(f) === PySD && !Base.isexported(PySD, fname) &&
        return Expr(:call, Expr(:., :PySD, QuoteNode(fname)), xs...)
    return Expr(:call, fname, xs...)
end
_mtk_call(w, f::EnvRef, args, env, ticked) =
    _mtk_unsupported("a call of a function of the code around the equations (`$(f.key)`)")

# sum_over and the like: the reduction of the expression over the labels of `dims`
function _mtk_reduce(w, red, x, dims, env, ticked)
    inner = copy(env)
    loops = Any[]
    s = _dimvec(_shape(x, w.L))
    for e in dims
        n = _dname(e)
        k = _findname(n, s)
        k === nothing && error("write_mtk: a reduction over `$n`, which the expression hasn't")
        i = _mtk_fresh!(w)
        inner[n] = (i, _labels(s[k]))
        push!(loops, :($i = 1:$(length(_labels(s[k])))))
    end
    body = _mtk_ex(w, x, inner, ticked)
    Expr(:call, red, Expr(:generator, body, loops...))
end

# a selection x[d = sel, …]: labels → fixed indices, a subset read by label, a value known only when the model
# runs (At(year)) → a choice among the labels
function _mtk_select(w, ex, env, ticked)
    base = ex.args[1]
    (base isa VarRef || base isa OpRef) || _mtk_unsupported("a selection from an expression")
    name = base isa VarRef ? _mtk_name(w.m.byname[base.name].name) : Symbol("_op", base.k)
    s = _dimvec(_shape(base, w.L))
    idx, _ = _selection(ex, w.L)
    out = Any[]
    dynamic = Tuple{Int,Vector{Any},Any}[]
    for (k, d) in enumerate(s)
        i = idx[k]
        if i isa Colon
            push!(out, _mtk_ix(w, env, d))
        elseif i isa Integer
            push!(out, i)
        elseif i isa AbstractVector                            # a subset: the element's label, among `d`'s
            push!(out, _mtk_ix(w, env, d))
        else                                                   # (:dynamic, labels, value)
            push!(out, nothing)
            push!(dynamic, (k, collect(i[2]), _mtk_ex(w, i[3], env, true)))
        end
    end
    isempty(dynamic) && return Expr(:ref, name, out...)
    length(dynamic) == 1 || _mtk_unsupported("a selection by two values known only when the model runs")
    k, labels, val = only(dynamic)
    ref(j) = Expr(:ref, name, (q == k ? j : out[q] for q in eachindex(out))...)
    # Vensim and the model's code: the last label when the value is none of them
    acc = ref(length(labels))
    for j in length(labels)-1:-1:1
        acc = :(ifelse($val == $(labels[j]), $(ref(j)), $acc))
    end
    return acc
end

function _mtk_block(ex)
    ex isa Expr && ex.head === :block || return ex
    xs = [a for a in ex.args if !(a isa LineNumberNode)]
    length(xs) == 1 || _mtk_unsupported("a block of several expressions")
    xs[1]
end

_mtk_str(ex) = replace(string(Base.remove_linenums!(deepcopy(ex))), r"#=[^=]*=#\s*" => "")
_mtk_num(x::Real) = repr(float(x))
_mtk_num(x::AbstractArray) = repr(float.(collect(x)))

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

# the loops of an equation over a variable's dimensions, a part's selection kept: (env, lhs indices, loops)
function _mtk_loops(w, @nospecialize(dims), sels)
    env = _MtkEnv()
    lhs = Any[]
    loops = Any[]
    for (k, d) in enumerate(_dimvec(dims))
        n = _dname(d)
        labels = _labels(d)
        sel = nothing
        for (a, s) in sels
            a === n && (sel = s)
        end
        i = sel === nothing ? (1:length(labels)) : _select_indices(labels, sel, w.L)
        if i isa Integer
            env[n] = (i, labels)
            push!(lhs, i)
        else
            x = Symbol("_i", k - 1)
            env[n] = (x, labels)
            push!(lhs, x)
            push!(loops, i == 1:length(labels) ? :($x = 1:$(_mtk_size(n))) : :($x = $(collect(i))))
        end
    end
    env, lhs, loops
end

# an equation of the code, over its loops: `lhs ~ rhs,` or `[lhs ~ rhs for …]...,`
function _mtk_eq_line(lhs, rhs, loops, tail = "")
    eq = Expr(:call, :~, lhs, rhs)
    isempty(loops) && return _mtk_str(eq) * "," * tail
    _mtk_str(Expr(:comprehension, Expr(:generator, eq, loops...))) * "...," * tail
end

# the dimensions the model's arrays use, by name: their labels (one set of labels per name)
function _mtk_dims(m::Model)
    out = Dict{Symbol,Vector{Any}}()
    seen(d) = begin
        n = _dname(d)
        l = _labels(d)
        haskey(out, n) && out[n] != l && error("write_mtk: dimension `$n` with two sets of labels")
        out[n] = l
    end
    for v in m.vars, d in _dimvec(v.dims)
        seen(d)
    end
    for o in m.operators, d in _dimvec(o.dims)
        seen(d)
    end
    out
end

function _mtk_text(m::Model, p, u0, name)
    io = IOBuffer()
    lookups = Dict{Symbol,Any}()
    for v in m.vars
        v.kind === :parameter || continue
        x = getfield(p.par, v.id)
        x isa Real || x isa AbstractArray{<:Real} || (lookups[v.name] = x)
    end
    L = Lowering(m.byname, m.env)
    append!(L.opdims, [o.dims for o in m.operators])
    w = _MtkW(m, p, L, lookups, String[], 0, Tuple{Int,Symbol,Any}[], false)
    for o in m.operators
        o.op isa RandomDraw && _mtk_unsupported("`$(o.call.kind)` (random draws)")
    end
    dims = _mtk_dims(m)

    # the equations first (they find the tables of positions they need), the file after
    eqio = IOBuffer()
    consts = Var[]
    for v in m.vars
        v.kind in (:stock, :aux, :constant) || continue
        lines = try
            _mtk_var_lines(w, v)
        catch e
            (v.kind === :constant && e isa ArgumentError) || rethrow()
            push!(consts, v)                                   # a constant written as its value
            continue
        end
        c = _mtk_comment(v)
        c === nothing || println(eqio, "    ", c)
        for l in lines
            println(eqio, "    ", l)
        end
    end
    for (k, o) in enumerate(m.operators)
        _mtk_operator(eqio, w, k, o)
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
    if !isempty(dims)
        println(io, "# Dimensions")
        for n in sort!(collect(keys(dims)))
            println(io, "const ", _mtk_size(n), " = ", length(dims[n]))
        end
        foreach(l -> println(io, l), w.maps)
        println(io)
    end
    if w.inv
        println(io, "# The inverse of a matrix: LinearAlgebra's, one symbolic function for ModelingToolkit")
        println(io, "import LinearAlgebra")
        println(io, "_inv(A::AbstractMatrix) = LinearAlgebra.inv(A)")
        println(io, "@register_array_symbolic _inv(A::AbstractMatrix) begin")
        println(io, "    size = reverse(size(A))")
        println(io, "    eltype = eltype(A)")
        println(io, "    ndims = 2")
        println(io, "end")
        println(io)
    end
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

    println(io, "# State and auxiliary variables")
    decl(v) = isempty(v.dims) ? "" : "[" * join(("1:$(_mtk_size(_dname(d)))" for d in _dimvec(v.dims)), ", ") * "]"
    for v in m.vars
        (v.kind in (:stock, :aux) || (v.kind === :constant && !(v in consts))) || continue
        println(io, "@variables ", _mtk_name(v.name), "(t)", decl(v), v.kind === :stock ? " [irreducible = true]" : "")
    end
    for (k, o) in enumerate(m.operators)
        n = nstates(o.op)
        es = join(("1:$(_mtk_size(_dname(d)))" for d in _dimvec(o.dims)), ", ")
        at = isempty(o.dims) ? "" : "[$es]"
        if n > 0
            println(io, "@variables _op$(k)_s(t)", isempty(o.dims) ? (n == 1 ? "" : "[1:$n]") : "[1:$n, $es]", " [irreducible = true]")
        end
        o.op isa FixedDelay && println(io, "@variables _op$(k)_in(t)", at)
        println(io, "@variables _op$(k)(t)", at)
    end
    params = [v for v in m.vars if (v.kind === :parameter && !haskey(lookups, v.name)) || v in consts]
    if !isempty(params)
        println(io)
        println(io, "# Parameters")
        for v in params
            c = _mtk_comment(v)
            c === nothing || println(io, c)
            v in consts && println(io, "# (computed once, from the model's parameters: its value)")
            println(io, "@parameters ", _mtk_name(v.name), decl(v), " = ", _mtk_num(getfield(p.par, v.id)), _mtk_limits(v))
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
    println(io, "eqs = Equation[")
    print(io, String(take!(eqio)))
    println(io, "]")
    println(io)

    # initial values: the model's own start
    println(io, "u0 = [")
    for v in m.vars
        v.kind === :stock || continue
        r = _state_range(m, v)
        if isempty(v.dims)
            println(io, "    ", _mtk_name(v.name), " => ", _mtk_num(u0[only(r)]), ",")
        else
            for (j, I) in enumerate(CartesianIndices(_size(v.dims)))
                println(io, "    ", _mtk_name(v.name), "[", join(Tuple(I), ", "), "] => ", _mtk_num(u0[r[j]]), ",")
            end
        end
    end
    for (k, o) in enumerate(m.operators)
        n = nstates(o.op)
        n == 0 && continue
        cells = isempty(o.dims) ? [()] : collect(Tuple.(CartesianIndices(_size(o.dims))))
        j = 0
        for c in cells, i in 1:n
            j += 1
            at = isempty(o.dims) ? (n == 1 ? "" : "[$i]") : "[" * join((i, c...), ", ") * "]"
            println(io, "    _op$(k)_s", at, " => ", _mtk_num(u0[o.range[j]]), ",")
        end
    end
    println(io, "]")
    println(io)
    labels = join(("\"$(n)\" => $(repr(string.(dims[n])))" for n in sort!(collect(keys(dims)))), ",\n    ")
    print(io, """
        @named sys = System(eqs, t)
        sys = mtkcompile(sys)

        u0_map = Dict(Symbolics.unwrap(k) => v for (k, v) in u0)
        u0_full = isempty(unknowns(sys)) ? u0 :
            [x => get(u0_map, x, 0.0) for x in unknowns(sys)]
        prob = ODEProblem(sys, u0_full, tspan; build_initializeprob = false)

        $(_mtk_record_code(w))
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
        const _dim_labels = Dict{String,Vector{String}}($(isempty(labels) ? "" : "\n    " * labels * ",\n"))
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

# a variable's equations: one per part (a stock's rate parts), over its loops
function _mtk_var_lines(w, v::Var)
    x = _mtk_name(v.name)
    lines = String[]
    stock = v.kind === :stock
    parts = stock ? v.rate : v.parts
    if stock && isempty(parts)
        env, lhs, loops = _mtk_loops(w, v.dims, Pair{Symbol,Any}[])
        push!(lines, _mtk_eq_line(isempty(lhs) ? :(D($x)) : :(D($(Expr(:ref, x, lhs...)))), 0.0, loops))
        return lines
    end
    nonneg = stock && get(v.decl.metadata, :nonnegative, false)
    for (k, part) in enumerate(parts)
        env, lhs, loops = _mtk_loops(w, v.dims, part.sels)
        target = isempty(lhs) ? x : Expr(:ref, x, lhs...)
        rhs = _mtk_ex(w, part.rhs, env)
        nonneg && (rhs = :(max($rhs, -$target / time_step)))        # a stock kept non-negative, as the model's code
        push!(lines, _mtk_eq_line(stock ? :(D($target)) : target, rhs, loops, k == length(parts) ? _mtk_limits(v) : ""))
    end
    lines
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

# what the ticks record at each step of time_step: the fixed delays' inputs, the samples' values
function _mtk_record_code(w)
    isempty(w.records) &&
        return "# the model's ticks, recorded at each step of time_step (nothing to record: switches on the time only)\n" *
               "_record_ticks!(u, t, p = prob.p) = nothing"
    io = IOBuffer()
    println(io, "# the model's ticks, recorded at each step of time_step: the fixed delays' inputs, the samples' values")
    items = String[]
    for (key, x, dims) in w.records
        push!(items, isempty(dims) ? string(x) : "vec(collect($x))...")
    end
    println(io, "const _ticked = ModelingToolkit.SymbolicIndexingInterface.observed(sys, [", join(items, ", "), "])")
    println(io, "function _record_ticks!(u, t, p = prob.p)")
    println(io, "    v = _ticked(u, p, t)")
    j = 0
    for (key, x, dims) in w.records
        if isempty(dims)
            j += 1
            println(io, "    pysd_record!(_ticks, $key, v[$j])")
        else
            sz = _size(dims)
            n = prod(sz)
            println(io, "    pysd_record!(_ticks, $key, reshape(v[$(j + 1):$(j + n)], $(join(sz, ", "))))")
            j += n
        end
    end
    println(io, "    return nothing")
    print(io, "end")
    String(take!(io))
end

# a fixed delay or a sample: read from the ticks' records (PySD.jl's PySDTicks), as PySD's MTK backend writes them
function _mtk_history(io, w, k, o::Operator)
    key = length(w.records) + 1
    env, at, loops = _mtk_loops(w, o.dims, Pair{Symbol,Any}[])
    el(a) = _mtk_ex(w, a, env)
    out = isempty(o.dims) ? Symbol("_op$k") : Expr(:ref, Symbol("_op$k"), at...)
    now = :(pysd_tick_time(_ticks, t))
    if o.op isa FixedDelay
        x = o.call.args[1]
        init = get(o.call.kwargs, :init, x)
        input = isempty(o.dims) ? Symbol("_op$(k)_in") : Expr(:ref, Symbol("_op$(k)_in"), at...)
        println(io, "    ", _mtk_eq_line(input, el(x), loops))
        rec = Expr(:call, :PySDRecord, :_ticks, key, o.op.n, at...)
        println(io, "    ", _mtk_eq_line(out, Expr(:call, :pysd_fixed_delay, rec, el(init), now), loops))
        push!(w.records, (key, Symbol("_op$(k)_in"), o.dims))
    else                                                       # SampleIfTrue
        c, x = o.call.args[1], o.call.args[2]
        init = get(o.call.kwargs, :init, x)
        rec = Expr(:call, :PySDRecord, :_ticks, key, 0, at...)
        println(io, "    ", _mtk_eq_line(out, Expr(:call, :pysd_sampled, rec, el(c), el(x), el(init), now), loops))
        push!(w.records, (key, Symbol("_op$k"), o.dims))
    end
end

# an operator: its hidden stocks' rates and its value, from its own rates! and output on expressions
function _mtk_operator(io, w, k, o::Operator)
    o.op isa HistoryOperator && return _mtk_history(io, w, k, o)
    n = nstates(o.op)
    env, at, loops = _mtk_loops(w, o.dims, Pair{Symbol,Any}[])
    S = Symbol("_op$(k)_s")
    s = [_Code(isempty(o.dims) ? (n == 1 ? S : :($S[$i])) : Expr(:ref, S, i, at...)) for i in 1:n]
    args = [_Code(_mtk_ex(w, a, env)) for a in o.call.args]
    out = isempty(o.dims) ? Symbol("_op$k") : Expr(:ref, Symbol("_op$k"), at...)
    op = o.op
    if op isa Initial
        # the value at t₀: a hidden stock that doesn't move
        println(io, "    ", _mtk_eq_line(:(D($(_code(s[1])))), 0.0, loops))
        println(io, "    ", _mtk_eq_line(out, _code(s[1]), loops))
        return
    end
    d = Vector{_Code}(undef, n)
    rates!(d, op, s, args...)
    for i in 1:n
        println(io, "    ", _mtk_eq_line(:(D($(_code(s[i])))), _code(d[i]), loops))
    end
    println(io, "    ", _mtk_eq_line(out, _code(output(op, s, args...)), loops))
end
