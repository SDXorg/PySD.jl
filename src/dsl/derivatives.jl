# ∂t(y) in an equation: the rate of change of any variable now.
#
# For a stock it is its rate; for an auxiliary, the derivative of its
# equation, by the chain rule, down to the stocks (their rates), the time
# (1) and the parameters (0), as ModelingToolkit's expand_derivatives.  Each
# ∂t(y) becomes a hidden auxiliary, `∂t(y)`, with y's dimensions and one part
# per part of y, so the model sorts, checks and computes it as any other.

"`∂t(y)` in an equation, until the model is built: the rate of change of `y`."
struct DerivRef
    name::Symbol
end
Base.show(io::IO, r::DerivRef) = print(io, "∂t(", r.name, ")")

_refs!(out, x::DerivRef) = push!(out, _deriv_name(x.name))
_deriv_name(n::Symbol) = Symbol("∂t(", n, ")")

# the model's variables with a hidden auxiliary for each ∂t(y) in its
# equations (and in those of the auxiliaries made, until there are no more)
function _expand_derivatives!(vars::Vector{Var}, byname::Dict{Symbol,Var}, operators, time_unit)
    pending = Symbol[]
    for v in vars, p in [v.rate; v.parts; something(v.init, Part[])]
        _derivrefs!(pending, p.rhs)
    end
    _check_deriv_loops(pending, byname)
    while !isempty(pending)
        n = popfirst!(pending)
        dn = _deriv_name(n)
        haskey(byname, dn) && continue
        # a derivative of a derivative: the first one first
        if !haskey(byname, n) && startswith(string(n), "∂t(")
            push!(pending, n)
            pushfirst!(pending, Symbol(chop(string(n); head = 3, tail = 1)))
            continue
        end
        haskey(byname, n) || error("∂t(`$n`): `$n` is not a variable of the model")
        y = byname[n]
        y.kind in (:stock, :aux) ||
            error("$(_where(y.decl.source)): ∂t(`$n`): `$n` doesn't change with time, its rate is zero; write 0")
        parts = y.kind === :stock ? [Part(p.sels, p.rhs, p.source) for p in y.rate] :
                [Part(p.sels, _d(p.rhs, byname, operators, p.source), p.source) for p in y.parts]
        meta = Dict{Symbol,Any}(:unit => _deriv_unit(get(y.decl.metadata, :unit, NoUnits), time_unit),
                                :description => "the rate of change of $n", :derivative_of => n)
        decl = Declaration(dn, :variable, true, collect(Any, y.dims), nothing, meta, y.decl.source)
        v = Var(dn, decl, y.set, y.dims, :aux, Part[], nothing, parts, Symbol("v", length(vars) + 1))
        push!(vars, v)
        byname[dn] = v
        for p in parts
            _derivrefs!(pending, p.rhs)
        end
    end
    # the equations refer to the hidden auxiliaries by name, as to any other
    for v in vars
        v.rate = [Part(p.sels, _undrv(p.rhs), p.source) for p in v.rate]
        v.parts = [Part(p.sels, _undrv(p.rhs), p.source) for p in v.parts]
        v.init === nothing || (v.init = Part(v.init.sels, _undrv(v.init.rhs), v.init.source))
    end
    return vars
end

# ∂t(∂t(y)), by name: y and the order, 2
function _deriv_split(n::Symbol)
    s, k = string(n), 0
    while startswith(s, "∂t(") && endswith(s, ")")
        s, k = chop(s; head = 3, tail = 1), k + 1
    end
    return Symbol(s), k
end

# A loop through ∂t: a variable whose derivative needs, along what each
# derivative needs, a higher derivative of itself (it depends on its own rate
# of change), which would need ever higher ones.  Followed as the expansion
# follows it, by (variable, order): an auxiliary's derivative of order k needs
# order k of what it reads, and k + 1 of what it reads ∂t of; a stock's needs
# order k - 1 of what its rate reads; order 0 is the value.  A variable back
# on its own path at a higher order is the loop, named in full.
function _check_deriv_loops(roots, byname)
    done = Set{Tuple{Symbol,Int}}()
    path = Tuple{Symbol,Int}[]
    function visit(v, k)
        (k >= 1 && haskey(byname, v)) || return
        y = byname[v]
        y.kind in (:stock, :aux) || return
        i = findfirst(s -> s[1] === v, path)
        if i !== nothing && path[i][2] < k
            names = join(("`$(s[1])`" for s in path[i:end]), " → ")
            error("$(_where(y.decl.source)): ∂t(`$v`) needs a higher derivative of `$v` itself " *
                  "($names → `$v`): a loop through ∂t, a variable that depends on its own rate of change")
        end
        (v, k) in done && return
        (i === nothing || path[i][2] != k) || return          # the same derivative: the sort names that loop
        push!(path, (v, k))
        shift = y.kind === :stock ? -1 : 0
        for p in (y.kind === :stock ? y.rate : y.parts), (w, e) in _orders(p.rhs)
            visit(w, k + shift + e)
        end
        pop!(path)
        push!(done, (v, k))
    end
    for r in roots
        visit(_deriv_split(r)[1], _deriv_split(r)[2] + 1)
    end
end

# the variables an expression reads, with how many ∂t of each (0: the value)
_orders(x) = _orders!(Tuple{Symbol,Int}[], x)
_orders!(out, x::VarRef) = push!(out, _deriv_split(x.name))
_orders!(out, x::DerivRef) = (push!(out, (first(_deriv_split(x.name)), last(_deriv_split(x.name)) + 1)); out)
_orders!(out, x::Expr) = (foreach(a -> _orders!(out, a), x.args); out)
_orders!(out, x) = out

_derivrefs!(out, x::DerivRef) = push!(out, x.name)
_derivrefs!(out, x::Expr) = (foreach(a -> _derivrefs!(out, a), x.args); out)
_derivrefs!(out, x) = out

_undrv(x::DerivRef) = VarRef(_deriv_name(x.name))
_undrv(x::Expr) = Expr(x.head, Any[_undrv(a) for a in x.args]...)
_undrv(x) = x

function _deriv_unit(u, time_unit)
    v = unit_value(u)
    (v isa Unitful.Units && time_unit isa Unitful.Units) || return NoUnits
    return v / time_unit
end

# --- the derivative of an expression ------------------------------------------
#
# Zero is the number 0 (simplified away in sums and products); the result has
# the dimensions of the expression or fewer, and an equation of fewer
# dimensions fills its variable's.

const _ZERO = 0
_iszero(x) = x isa Number && iszero(x)

_add(a, b) = _iszero(a) ? b : _iszero(b) ? a : Expr(:call, :+, a, b)
_addbc(a, b) = _iszero(a) ? b : _iszero(b) ? a : Expr(:call, _bc, :+, a, b)
_neg(a, bc) = _iszero(a) ? _ZERO : bc ? Expr(:call, _bc, :-, a) : Expr(:call, :-, a)
_mul(a, b, bc) = (_iszero(a) || _iszero(b)) ? _ZERO : bc ? Expr(:call, _bc, :*, a, b) : Expr(:call, :*, a, b)
_div(a, b, bc) = _iszero(a) ? _ZERO : bc ? Expr(:call, _bc, :/, a, b) : Expr(:call, :/, a, b)
_call1(f, a, bc) = bc ? Expr(:call, _bc, f, a) : Expr(:call, f, a)

_fname(f::Symbol) = f
_fname(f::QuoteNode) = _fname(f.value)
_fname(f::Function) = nameof(f)
_fname(f) = nothing

const _ZERO_DERIVATIVE = (:<, :>, :<=, :>=, :(==), :!=, :!, :&, :|, :sign, :floor, :ceil, :round, :trunc,
                          :isnan, :isinf, :isfinite, :length, :size)

function _d(x, byname, operators, src)
    d(y) = _d(y, byname, operators, src)
    x isa VarRef && return byname[x.name].kind in (:parameter, :constant) ? _ZERO : DerivRef(x.name)
    x isa DerivRef && return DerivRef(_deriv_name(x.name))                  # the next derivative
    x isa OpRef && operators[x.k].kind === :initial && return _ZERO          # x(t₀)
    x isa OpRef && error("$(_where(src)): ∂t of an expression with $(operators[x.k].kind)(…) in it: " *
                         "not supported yet")
    x === :t && return 1
    (x isa Number || x isa Symbol || x isa QuoteNode || x isa EnvRef || x isa InputRef ||
     x isa AbstractString || x === nothing) && return _ZERO
    x isa Expr || return _ZERO
    if x.head === :ref                       # a part of an array: the same part of its derivative
        dx = d(x.args[1])
        return _iszero(dx) ? _ZERO : Expr(:ref, dx, x.args[2:end]...)
    elseif x.head in (:&&, :||, :comparison)
        return _ZERO
    elseif x.head === :if || x.head === :elseif
        return Expr(:if, x.args[1], d(x.args[2]), length(x.args) > 2 ? d(x.args[3]) : _ZERO)
    end
    x.head === :call || error("$(_where(src)): ∂t of `$x`: not supported")
    f, args = x.args[1], x.args[2:end]
    bc = f === _bc || f == QuoteNode(_bc)
    if bc
        f, args = args[1], args[2:end]
    end
    n = _fname(f)
    if f isa VarRef
        error("$(_where(src)): ∂t through the lookup `$(f.name)`: not supported yet")
    elseif n in _ZERO_DERIVATIVE
        return _ZERO
    elseif n === :+
        return foldl((a, b) -> bc ? _addbc(a, b) : _add(a, b), (d(a) for a in args); init = _ZERO)
    elseif n === :-
        length(args) == 1 && return _neg(d(args[1]), bc)
        da, db = d(args[1]), d(args[2])
        _iszero(db) && return da
        return _iszero(da) ? _neg(db, bc) : (bc ? Expr(:call, _bc, :-, da, db) : Expr(:call, :-, da, db))
    elseif n === :*
        # the product rule, the factors kept in their order (a matrix product too)
        out = _ZERO
        for (k, a) in enumerate(args)
            dk = d(a)
            _iszero(dk) && continue
            term = Expr(:call, (bc ? Any[_bc, :*] : Any[:*])..., Any[i == k ? dk : args[i] for i in eachindex(args)]...)
            out = bc ? _addbc(out, term) : _add(out, term)
        end
        return out
    elseif n === :/
        a, b = args
        da, db = d(a), d(b)
        t1 = _div(da, b, bc)
        _iszero(db) && return t1
        t2 = _div(_mul(a, db, bc), _mul(b, b, bc), bc)
        return _iszero(t1) ? _neg(t2, bc) : (bc ? Expr(:call, _bc, :-, t1, t2) : Expr(:call, :-, t1, t2))
    elseif n === :^
        a, b = args
        da, db = d(a), d(b)
        out = _ZERO
        if !_iszero(da)                       # b a^(b-1) da
            bm1 = b isa Real ? b - 1 : (bc ? Expr(:call, _bc, :-, b, 1) : Expr(:call, :-, b, 1))
            pw = bc ? Expr(:call, _bc, :^, a, bm1) : Expr(:call, :^, a, bm1)
            out = _mul(_mul(b, pw, bc), da, bc)
        end
        if !_iszero(db)                       # a^b log(a) db
            out = (bc ? _addbc : _add)(out, _mul(_mul(x, _call1(:log, a, bc), bc), db, bc))
        end
        return out
    elseif n === :exp
        return _mul(x, d(args[1]), bc)
    elseif n === :log
        length(args) == 1 || error("$(_where(src)): ∂t of `$x`: log with a base: write log(x) / log(b)")
        return _div(d(args[1]), args[1], bc)
    elseif n === :log10
        return _div(d(args[1]), _mul(args[1], log(10), bc), bc)
    elseif n === :log2
        return _div(d(args[1]), _mul(args[1], log(2), bc), bc)
    elseif n === :sqrt
        return _div(d(args[1]), _mul(2, x, bc), bc)
    elseif n === :abs
        return _mul(_call1(:sign, args[1], bc), d(args[1]), bc)
    elseif n in (:sin, :cos)
        da = d(args[1])
        return n === :sin ? _mul(_call1(:cos, args[1], bc), da, bc) : _neg(_mul(_call1(:sin, args[1], bc), da, bc), bc)
    elseif n === :ifelse
        da, db = d(args[2]), d(args[3])
        (_iszero(da) && _iszero(db)) && return _ZERO
        return bc ? Expr(:call, _bc, :ifelse, args[1], da, db) : Expr(:call, :ifelse, args[1], da, db)
    elseif n in (:min, :max) && length(args) == 2
        da, db = d(args[1]), d(args[2])
        (_iszero(da) && _iszero(db)) && return _ZERO
        c = n === :min ? :<= : :>=
        cond = bc ? Expr(:call, _bc, c, args[1], args[2]) : Expr(:call, c, args[1], args[2])
        return bc ? Expr(:call, _bc, :ifelse, cond, da, db) : Expr(:call, :ifelse, cond, da, db)
    elseif n in (:sum_over, :sum, :previous, :set, :permutedims, :transpose, :adjoint)
        # linear: the same function of the derivative
        da = d(args[1])
        return _iszero(da) ? _ZERO : Expr(:call, x.args[1], da, args[2:end]...)
    elseif n === :inv
        A = args[1]
        dA = d(A)
        _iszero(dA) && return _ZERO
        return Expr(:call, :-, Expr(:call, :*, Expr(:call, :*, x, dA), x))
    elseif n === :identity
        return d(args[1])
    end
    # a constant function of constants
    das = map(d, args)
    all(_iszero, das) && return _ZERO
    # any other function: its partial derivatives times its arguments' rates
    out = _ZERO
    for (i, da) in enumerate(das)
        _iszero(da) && continue
        p = bc ? Expr(:call, _bc, partial_derivative, f, i, args...) : Expr(:call, partial_derivative, f, i, args...)
        out = (bc ? _addbc : _add)(out, _mul(p, da, bc))
    end
    return out
end

"""
    PySD.partial_derivative(f, i, args...)

The derivative of `f(args...)` by its `i`-th argument, at `args`: what
`∂t(y)` uses for a function it has no rule of its own for, by the chain rule
(the sum over the arguments of this times the argument's rate of change).

It is worked out by ForwardDiff (forward-mode automatic differentiation), for
any Julia function written for numbers. A method for a function of your own
gives its derivative by hand, and is the one used:

```julia
ramp(t, start, slope) = max(t - start, 0) * slope
PySD.partial_derivative(::typeof(ramp), i, t, start, slope) =
    i == 1 ? (t > start ? slope : 0.0) :
    i == 2 ? (t > start ? -slope : 0.0) : max(t - start, 0)
```
"""
function partial_derivative(f, i, args::Vararg{Any,N}) where {N}
    # untyped but for f: a method by hand, for one function, is the more specific
    return ForwardDiff.derivative(y -> f(ntuple(j -> j == i ? y : args[j], Val(N))...), float(args[i]))
end
