# The generated code.  Names become local variables (v1, v2, …), operator
# values o1, o2, …, their hidden stocks s1, s2, …; captured Julia values are
# fields of `env`, input sheets fields of `inputs`.  Parameters and constants
# are computed once, with DimArrays (params); the code that runs at every step
# works on plain arrays (lower.jl), with buffers in `p.work`.

# Each model keeps its code in a module of its own, inside the module its
# equations are written in: the functions the model compiles (their cache, for
# RuntimeGeneratedFunctions), its equations, and the code it runs once.  A
# package that builds a model when it's precompiled then keeps all of it, and
# loads it ready to run.  (Julia keeps only what a package defines in itself.)
# Model builds a model inside `_within(M) do … end`.
const _MODEL_MODULE = :pysd_model_module
const _MODELS = Threads.Atomic{Int}(0)

function _model_module(home::Module)
    name = Symbol("#PySD model ", Threads.atomic_add!(_MODELS, 1) + 1)
    code = :(module $name
        import PySD
        # The code at every step calls an equation after another, thousands
        # for a large model: LLVM's optimizations would take long over such a
        # function and gain nothing (the equations, PySD's, are optimized).
        Base.Experimental.@compiler_options optimize=0
        const _EQUATIONS = Dict{UInt64,Tuple{Tuple,Expr}}()
        __init__() = PySD._register!(_EQUATIONS)        # when a package loads the model
        # Parameters and constants are computed once per run: compiling their
        # code (a statement per name, thousands for a large model) costs much
        # more than running it, so it runs with as little compiling as Julia
        # allows, in a module of its own (the option is a module's).
        module Once
        Base.Experimental.@compiler_options compile=min optimize=0 infer=false
        end
    end)
    M = Core.eval(home, code)
    # (init calls the module's own eval, newer than this call: Julia 1.10 needs
    # the newest world for it)
    Base.invokelatest(RuntimeGeneratedFunctions.init, M)
    return M
end

_within(f, M::Module) = task_local_storage(f, _MODEL_MODULE, M)
_current() = get(task_local_storage(), _MODEL_MODULE, @__MODULE__)

# (the model's module is also where names are looked up: RuntimeGeneratedFunctions
# compiles there, and Julia 1.12 can't see a module made after the one it
# compiles in; the code's names are PySD's, as GlobalRefs)
_compile(ex) = (M = _current(); Compiled(RuntimeGeneratedFunction(M, M, _globalrefs(ex))))

# A model's functions are defined while it is built, and Julia calls a function
# only from code that started after it was defined: from the code that built
# the model (a test, a script in one block) they would be too new.  So, called
# directly, each goes through invokelatest; run_model goes through it once and
# calls the functions themselves at every step.
struct Compiled{F} <: Function
    f::F
end
(c::Compiled)(args...) = Base.invokelatest(c.f, args...)

# outside a model (a test of the generated code): PySD's own
module Once
Base.Experimental.@compiler_options compile=min optimize=0 infer=false
end

_in_once(ex) = Core.eval(_current().Once, _globalrefs(ex))

# the names in `ex` that are PySD's (all but its local variables), as GlobalRefs
function _globalrefs(ex)
    locals = Set{Symbol}()
    function bound!(x)                       # assigned, function arguments, loop variables
        x isa Expr || return
        if x.head in (:(=), :kw) || (x.head === :in && length(x.args) == 2)
            foreach(_lhs!, x.args[1:1])
        elseif x.head === :function || x.head === :->
            _lhs!(x.args[1])
        end
        foreach(bound!, x.args)
    end
    _lhs!(x) = x isa Symbol ? push!(locals, x) :
               x isa Expr && x.head in (:tuple, :parameters, :call, :(::), :kw) ? foreach(_lhs!, x.args) : nothing
    bound!(ex)
    # (the arguments collected as Any: `map` would widen its result type at the
    # first value of another type, and compile that again for each type met,
    # such as the Val of every equation)
    function ref(@nospecialize(x))
        x isa Symbol && !(x in locals) && isdefined(@__MODULE__, x) && return GlobalRef(@__MODULE__, x)
        x isa Expr || return x
        x.head === :quote && return x
        y = Expr(x.head)
        if x.head === :.
            push!(y.args, ref(x.args[1]))
            for a in x.args[2:end]
                push!(y.args, a isa QuoteNode ? a : ref(a))
            end
        else
            for a in x.args
                push!(y.args, ref(a))
            end
        end
        return y
    end
    return ref(ex)
end

# --- parameters and constants: computed once ------------------------------------

function _lower_once(x, byname)
    x isa VarRef && return byname[x.name].id
    x isa EnvRef && return :(env.$(x.key))
    x isa InputRef && return :(inputs.$(x.name))
    x isa Expr && return Expr(x.head, (_lower_once(a, byname) for a in x.args)...)
    return x
end

# A product computed once (DimArrays): a vector times a matrix takes the vector as a row, as
# the code run at every step does (Julia's `*` would take it as a column)
_matmul(a, b) = a * b
_matmul(a::AbstractVector, b::AbstractMatrix) = transpose(b) * a

_matmul_calls(x) = x
function _matmul_calls(x::Expr)
    args = Any[_matmul_calls(a) for a in x.args]
    x.head === :call && length(args) == 3 && args[1] === :* && return Expr(:call, _matmul, args[2], args[3])
    return Expr(x.head, args...)
end

function _assign_once(v::Var, byname, numerics)
    fix(x) = _matmul_calls(numerics === :python ? _python_once(x) : x)
    if length(v.parts) == 1 && isempty(v.parts[1].sels)
        rhs = fix(_lower_once(v.parts[1].rhs, byname))
        return :($(v.id) = try
                               $_with_dims($rhs, $(QuoteNode(v.dims)))
                           catch e
                               $_named_error($(QuoteNode(v.name)), e)
                           end)
    end
    code = Any[:($(v.id) = $_blank($(QuoteNode(v.dims))))]
    for p in v.parts
        push!(code, :($(v.id) = $_setpart!($(v.id), $(fix(_lower_once(p.rhs, byname))), $(QuoteNode((; p.sels...))))))
    end
    return Expr(:block, code...)
end

function _params_code(order, env, numerics)
    body = Any[:(p = (; t0, dt))]
    byname = Dict(v.name => v for v in order)
    for v in order
        if v.kind === :parameter
            key = QuoteNode(v.name)
            push!(body, :(if haskey(overrides, $key)
                              $(v.id) = $_with_dims(overrides[$key], $(QuoteNode(v.dims)))
                          else
                              $(_assign_once(v, byname, numerics))
                          end))
        else
            push!(body, _assign_once(v, byname, numerics))
        end
    end
    # what the code at every step reads: plain arrays in the declared order
    plain = [Expr(:(=), v.id, :($_plain($(v.id), $(QuoteNode(v.dims))))) for v in order]
    push!(body, Expr(:tuple, Expr(:parameters, plain...)))
    return :(function (inputs, overrides, env, t0, dt)
                 $(body...)
             end)
end

# errors while computing a parameter or a constant name it.  (A try block,
# not a closure per name: Julia lowers a function with thousands of closures
# in time that grows with the square of their number, minutes for a large
# model.)
_named_error(name, @nospecialize(e)) = e isa ErrorException ? error("`$name`: " * e.msg) : rethrow()

_plain(@nospecialize(x), ::Tuple{}) = x
_plain(@nospecialize(x::AbstractDimArray), @nospecialize(dims)) = _plain_array(parent(_align(x, dims)))
# (a sparse matrix stays sparse: products with it are sparse ones)
_plain_array(a::SparseArrays.AbstractSparseArray) = a
_plain_array(a) = Array(a)
_plain(@nospecialize(x::AbstractDimArray), ::Tuple{}) = ndims(x) == 0 ? x[] : x
_plain(@nospecialize(x), @nospecialize(dims)) = x

# --- the code at every step ---------------------------------------------------------

function _block!(L::Lowering, src, build)
    L.pre = Any[]
    L.src = src
    code = build()
    return Expr(:block, L.pre..., code)
end

_size(@nospecialize(dims)) = Tuple(Int[length(_labels(d)) for d in _dimvec(dims)])

# an operator's hidden stocks: a vector, or (stages × elements) for arrays;
# a history operator's history in the run
_opstates(o::Operator, u) = o.op isa HistoryOperator ? :(p.$(_histories_of(o.op))[$(o.slot)]) :
    isempty(o.dims) ? :(view($u, $(o.range))) :
    :(reshape(view($u, $(o.range)), $((nstates(o.op), _size(o.dims)...))))
_histories_of(::FixedDelay) = :delays
_histories_of(::SampleIfTrue) = :samples
_histories_of(::RandomDraw) = :randoms

# the target of an equation for a part: an element or a view
function _part_target(target, v::Var, p::Part, L::Lowering)
    isempty(p.sels) && return target, v.dims
    vdims = _dimvec(v.dims)
    idx = Any[Colon() for _ in vdims]
    dims = copy(vdims)
    for (name, sel) in p.sels
        k = _findname(name, vdims)
        k === nothing && error("$(_where(p.source)): `$(v.name)` has no dimension `$name`")
        labels = _labels(vdims[k])
        i = _select_indices(labels, sel, L)
        idx[k] = i
        dims[k] = i isa Integer ? nothing : Dim{name}(labels[i])
    end
    dims = Tuple(d for d in dims if d !== nothing)
    return (isempty(dims) ? :($target[$(idx...)]) : :(view($target, $(map(QuoteNode, idx)...)))), dims
end

# a variable from its equations: a number, or its buffer filled in place
function _assign(v::Var, parts, L::Lowering; target = v.id, fresh = true)
    code = Any[]
    !isempty(v.dims) && fresh && push!(code, :($(v.id) = p.work.$(v.id)))
    for p in parts
        push!(code, _block!(L, p.source, () -> begin
            t, dims = _part_target(target, v, p, L)
            _store(t, p.rhs, dims, L)
        end))
    end
    return Expr(:block, code...)
end

# the arguments: numbers, or arrays laid out in the operator's dimensions
_oparg(a, o::Operator, L::Lowering) = isempty(_shape(a, L)) ? _emit(a, (), L) : _materialize_as(a, o.dims, L)
_opargs(o::Operator, L::Lowering) = [_oparg(a, o, L) for a in o.call.args]

_needed(o::Operator) = (n = output_args(o.op); n === :all ? eachindex(o.call.args) : n)

# the arguments its initial hidden stocks need: with `init`, those it says; without, also the input
function _needed_init(o::Operator)
    haskey(o.call.kwargs, :init) || return eachindex(o.call.args)
    n = init_args(o.op)
    return n === :all ? eachindex(o.call.args) : n
end
_needed_refs(o::Operator) = reduce(vcat, (_refs(o.call.args[i]) for i in _needed(o)); init = Symbol[])

# the operator's value, from its hidden stocks and the arguments it needs
function _opout_code(k, o::Operator, L::Lowering)
    _block!(L, o.call.source, () -> begin
        all = _opargs(o, L)
        args = [i in _needed(o) ? a : nothing for (i, a) in enumerate(all)]
        ok, OP, sk = Symbol("o", k), QuoteNode(o.op), Symbol("s", k)
        if o.op isa HistoryOperator
            isempty(o.dims) ? :($ok = $_hvalue($sk, $OP, t, $(args...))) :
                :($ok = $_hvalue!(p.work.$ok, $sk, $OP, t, $(args...)))
        else
            isempty(o.dims) ? :($ok = $output($OP, $sk, $(args...))) :
                :($ok = $_op_output!(p.work.$ok, $OP, $sk, $(args...)))
        end
    end)
end

_shown(vars) = [v for v in vars if v.kind in (:stock, :aux)]

# lowered once: the same code, and so the same compiled function, for the three
_lowered_aux(v::Var, L::Lowering) = get!(() -> _assign(v, v.parts, L), L.lowered, v.name)
_lowered_opout(k, o::Operator, L::Lowering) = get!(() -> _opout_code(k, o, L), L.lowered, k)

function _dynamic_order(vars, byname, ops)
    nodes = Any[v for v in vars if v.kind === :aux]
    append!(nodes, 1:length(ops))
    function deps(n)
        refs = n isa Var ? reduce(vcat, (_refs(p.rhs) for p in n.parts); init = Symbol[]) : _needed_refs(ops[n])
        out = Any[]
        for s in unique(refs)
            if startswith(string(s), "#op")
                push!(out, parse(Int, string(s)[4:end]))
            elseif byname[s].kind === :aux
                push!(out, byname[s])
            end
        end
        return out
    end
    return _toposort(nodes, deps)
end

# In the rates, the switches on the time (comparisons, floor, mod, …, STEP,
# PULSE, PULSE TRAIN) read it through _switch_time: just before the next tick
# when the solver evaluates there before the tick (Runge-Kutta's last stage;
# LeftOfTicks in PySDSciMLBaseExt), so a switch at a tick turns on at it.  The
# rest of the equations, the smooth functions of the time, read the time itself.
const _SWITCH_FNS = (:<, :>, :<=, :>=, :≤, :≥, :(==), :(!=), :≠, :isequal,
                     :floor, :ceil, :round, :trunc, :rem, :mod, :pysd_quantum,
                     :pysd_pulse, :pysd_pulse_train, :pysd_step)
_switch_name(f::Symbol) = (s = string(f); length(s) > 1 && s[1] == '.' ? Symbol(s[2:end]) : f)
_switch_name(f::Function) = nameof(f)
_switch_name(f::GlobalRef) = f.name
_switch_name(f::QuoteNode) = _switch_name(f.value)
_switch_name(@nospecialize(f)) = nothing
_is_switch(@nospecialize(f)) = _switch_name(f) in _SWITCH_FNS
# the broadcasts the equations are lowered with: _bc(f, args…) (by dimension
# name), or Base's broadcast(f, args…) and broadcasted(f, args…)
_is_broadcast(@nospecialize(g)) = g === _bc || _switch_name(g) in (:_bc, :broadcast, :broadcasted)
_left_t(@nospecialize(x)) = x === :t ? Expr(:call, _switch_time, :(p.clock), :t) :
                            x isa Expr ? Expr(x.head, map(_left_t, x.args)...) : x
function _left_switches(@nospecialize(x))
    x isa Expr || return x
    # f(…) a switch, a broadcast of one, or a chained comparison; a switch only
    # passed to another function (g(round, t)) is that function's business
    if (x.head === :call && (_is_switch(x.args[1]) ||
                             (length(x.args) > 1 && _is_broadcast(x.args[1]) && _is_switch(x.args[2])))) ||
       (x.head === :. && length(x.args) == 2 && _is_switch(x.args[1])) ||        # f.(args…)
       x.head === :comparison
        return _left_t(x)
    end
    return Expr(x.head, map(_left_switches, x.args)...)
end

function _rhs_code(vars, ops, statevec, L::Lowering, mode)
    units = Any[]
    for n in _dynamic_order(vars, L.byname, ops)
        push!(units, n isa Var ? _lowered_aux(n, L) : _lowered_opout(n, ops[n], L))
    end
    if mode === :observe
        # saved results: copies, in the order of _shown; their dimensions are
        # added when they are read (a DimArray of each type here would compile
        # the constructor again for every combination of dimensions).  Filled
        # one by one: Any[v1, v2, …] with thousands of values allocates in
        # proportion to the square of their number.
        vals = [isempty(v.dims) ? v.id : :(copy($(v.id))) for v in _shown(vars)]
        last = Expr(:block, :(saved = Vector{Any}(undef, $(length(vals)))),
                    (:(saved[$i] = $x) for (i, x) in enumerate(vals))..., :(return saved))
        return _split(units, last, (:u, :p, :t), vars, ops, statevec, :u)
    end
    for v in vars
        v.kind === :stock || continue
        r = statevec[v.name]
        nonneg = get(v.decl.metadata, :nonnegative, false)
        if isempty(v.dims)
            i = first(r)
            push!(units, Expr(:block, _block!(L, v.rate[1].source, () -> _store(:(du[$i]), v.rate[1].rhs, (), L)),
                              nonneg ? :(du[$i] = max(du[$i], -$(v.id) / p.dt)) : nothing))
        else
            dv = Symbol("d", v.id)
            push!(units, Expr(:block, :($dv = reshape(view(du, $r), $(_size(v.dims)))),
                              _assign(v, v.rate, L; target = dv, fresh = false),
                              nonneg ? :($dv .= max.($dv, .-$(v.id) ./ p.dt)) : nothing))
        end
    end
    for (k, o) in enumerate(ops)
        if o.op isa HistoryOperator              # its inputs, which the history keeps after the step
            push!(units, _block!(L, o.call.source, () ->
                :($_hinput!($(Symbol("s", k)), $(QuoteNode(o.op)), $(_opargs(o, L)...)))))
            continue
        end
        push!(units, _block!(L, o.call.source, () -> isempty(o.dims) ?
            :($rates!(view(du, $(o.range)), $(QuoteNode(o.op)), $(Symbol("s", k)), $(_opargs(o, L)...))) :
            :($_op_rates!($(_opstates(o, :du)), $(QuoteNode(o.op)), $(Symbol("s", k)), $(_opargs(o, L)...)))))
    end
    units = map(_left_switches, units)
    return _split(units, :(return nothing), (:du, :u, :p, :t), vars, ops, statevec, :u)
end

# --- one small function per variable -------------------------------------------------
#
# Julia compiles a function as a whole, and the time grows much faster than its
# length: one function with every equation of a large model takes hours.  So each
# equation (a variable, an operator's value, a stock's rate) is a function of its
# own, and the code at every step calls them in order.  Each gets only what it
# reads (parameters, stocks, buffers, numbers computed by others), never all of
# `p`, whose type, with a field per name, would be compiled again for each.
# Numbers are returned and passed on; arrays live in the buffers `p.work`.

# the names an expression reads or assigns
function _symbols!(out, @nospecialize(x))
    if x isa Symbol
        push!(out, x)
    elseif x isa Expr
        x.head === :. && x.args[2] isa QuoteNode && return _symbols!(out, x.args[1])   # p.work.v1: `p`
        x.head === :kw && return _symbols!(out, x.args[2])
        foreach(a -> _symbols!(out, a), x.args)
    end
    return out
end

function _assigned!(out, @nospecialize(x))
    x isa Expr || return out
    x.head === :(=) && x.args[1] isa Symbol && push!(out, x.args[1])
    foreach(a -> _assigned!(out, a), x.args)
    return out
end

# where a function finds each name of the generated code: `nothing` for numbers
# computed by other functions (passed as arguments)
function _loaders(vars, ops, statevec, u)
    load = Dict{Symbol,Any}()
    for v in vars
        if v.kind in (:parameter, :constant)
            load[v.id] = :(p.par.$(v.id))
        elseif v.kind === :stock
            r = statevec[v.name]
            load[v.id] = isempty(v.dims) ? :($u[$(first(r))]) : :(reshape(view($u, $r), $(_size(v.dims))))
        elseif v.kind === :aux
            load[v.id] = isempty(v.dims) ? nothing : :(p.work.$(v.id))
        end
    end
    for (k, o) in enumerate(ops)
        load[Symbol("s", k)] = _opstates(o, u)
        load[Symbol("o", k)] = isempty(o.dims) ? nothing : :(p.work.$(Symbol("o", k)))
    end
    return load
end

# The equations' functions: compiled when first called, like the step code that
# calls them (RuntimeGeneratedFunctions), but through a function of their own:
# Julia's compiler, seeing one generated function call itself with more and more
# arguments, would stop working out the types and allocate at every step.
const _EQUATIONS = Dict{UInt64,Tuple{Tuple,Expr}}()
const _EQUATIONS_LOCK = ReentrantLock()

function _equation!(args::Tuple, body::Expr)
    args, body = _canonical(args, body)
    id = hash((args, body))
    lock(_EQUATIONS_LOCK) do
        old = get!(_EQUATIONS, id, (args, body))
        # the same code: equal, or written the same (values in it, such as
        # dimensions, can hash by their contents but compare as objects)
        isequal(old, (args, body)) || repr(old) == repr((args, body)) ||
            error("two equations with the same hash")
    end
    M = _current()
    M === (@__MODULE__) || (M._EQUATIONS[id] = (args, body))   # kept with the model
    return id
end

# The same equation over other names (`v5 = v4 * v3` for one variable,
# `v7 = v6 * v3` for another) is one function: its arguments, then the names it
# assigns, are renamed in order (#1, #2, …), so that Julia compiles it once for
# all of them (for each combination of the types of their values).  The names
# of keywords and of the fields of named tuples stay.
function _canonical(args::Tuple, body::Expr)
    names = Dict{Symbol,Symbol}()
    for a in args
        names[a] = Symbol("#", length(names) + 1)
    end
    _locals!(names, body)
    return Tuple(Symbol[names[a] for a in args]), _rename(body, names)
end

function _locals!(names, @nospecialize(x))
    x isa Expr || return names
    if x.head === :(=) && x.args[1] isa Symbol
        haskey(names, x.args[1]) || (names[x.args[1]] = Symbol("#", length(names) + 1))
    end
    for a in x.args
        _locals!(names, _haskey(x, a) ? a.args[2] : a)
    end
    return names
end

# `a = …` naming a field: inside a tuple, (a = 1,), or after its semicolon
_haskey(x::Expr, @nospecialize(a)) = (x.head === :tuple || x.head === :parameters) && a isa Expr && a.head === :(=)

function _rename(@nospecialize(x), names)
    x isa Symbol && return get(names, x, x)
    x isa Expr || return x
    x.head === :quote && return x
    x.head === :kw && return Expr(:kw, x.args[1], _rename(x.args[2], names))
    y = Expr(x.head)
    for a in x.args
        push!(y.args, _haskey(x, a) ? Expr(:(=), a.args[1], _rename(a.args[2], names)) : _rename(a, names))
    end
    return y
end

_register!(eqs) = lock(() -> merge!(_EQUATIONS, eqs), _EQUATIONS_LOCK)

function _expand(id)
    args, body = lock(() -> _EQUATIONS[id], _EQUATIONS_LOCK)
    return quote
        $(Expr(:meta, :noinline))
        $((:($a = values[$i]) for (i, a) in enumerate(args))...)
        $body
    end
end
@generated _equation(::Val{id}, values...) where {id} = _expand(id)

# p.par.v1, p.work.w3, p.dt…: the fields of `p` an expression reads, each
# replaced by a name of its own (_p_work_w3)
function _pfields!(chains, @nospecialize(x))
    x isa Expr || return x
    if x.head === :. && x.args[2] isa QuoteNode
        root = x
        path = Symbol[]
        while root isa Expr && root.head === :. && root.args[2] isa QuoteNode
            pushfirst!(path, root.args[2].value)
            root = root.args[1]
        end
        if root === :p
            name = Symbol(join(["_p"; path], "_"))
            chains[name] = x
            return name
        end
    end
    return Expr(x.head, (_pfields!(chains, a) for a in x.args)...)
end

# A buffer for the step with state `u`: the run's own, or, for a state of
# another number type (a stiff solver's Jacobian, with ForwardDiff), a new one
# of that type.  Which one is known when the step is compiled: a run with
# matching types allocates nothing more.
_buf(b::AbstractArray{T}, ::AbstractArray{T}) where {T} = b
_buf(b::AbstractArray, u::AbstractArray) = zeros(promote_type(eltype(b), eltype(u)), size(b))

function _split(units, last, args, vars, ops, statevec, u; pre = Any[], caller = args)
    load = _loaders(vars, ops, statevec, u)
    # p.work.w3, as the step passes it to the equations: for the state `u`,
    # taken once at the start (equations hand values to each other in them)
    buffers = Dict{Symbol,Symbol}()
    work(e) = e isa Expr && e.head === :. && e.args[1] == :(p.work) ?
              get!(() -> Symbol("_work_", e.args[2].value), buffers, e.args[2].value) : e
    loads(x, have) = [:($s = $(work(load[s]))) for s in sort!(collect(setdiff(_symbols!(Set{Symbol}(), x), have)))
                      if haskey(load, s) && load[s] !== nothing]
    body = Any[]
    numbers = Set{Symbol}()                     # numbers computed so far, locals of the caller
    for x in units
        x === nothing && continue
        chains = Dict{Symbol,Any}()
        x = _pfields!(chains, x)
        defined = _assigned!(Set{Symbol}(), x)
        free = setdiff(_symbols!(Set{Symbol}(), x), defined)
        outs = [s for s in defined if haskey(load, s) && load[s] === nothing]
        length(outs) <= 1 || error("one equation computing $(length(outs)) numbers: $outs")
        # what it gets: the step's own arguments it uses, then names, fields of p,
        # numbers.  A value read from the state (u[3], a view of it) is read in the
        # equation, from the state it gets: the step only passes what it has (each
        # value it computed itself would make the step, hundreds of equations long,
        # much slower to compile)
        reads = Any[]
        for s in sort!(collect(free))
            haskey(load, s) && load[s] !== nothing || continue
            ex = work(load[s])
            ex isa Expr && !(ex.head === :. && ex.args[2] isa QuoteNode) || continue
            push!(reads, :($s = $(_pfields!(chains, ex))))
            union!(free, _symbols!(Set{Symbol}(), reads[end].args[2]))
            delete!(free, s)
        end
        names = Any[a for a in args if a in free]
        vals = Any[a for a in args if a in free]
        for s in sort!(collect(free))
            if haskey(load, s) && load[s] !== nothing
                push!(names, s); push!(vals, work(load[s]))
            elseif haskey(chains, s)
                push!(names, s); push!(vals, work(chains[s]))
            elseif s in numbers
                push!(names, s); push!(vals, s)
            end
        end
        id = _equation!(Tuple(names), quote
                           $(reads...)
                           $x
                           return $(isempty(outs) ? nothing : only(outs))
                       end)
        call = :($_equation($(Val(id)), $(vals...)))
        push!(body, isempty(outs) ? call : :($(only(outs)) = $call))
        union!(numbers, outs)
    end
    tail = loads(last, numbers)
    take = [:($b = $_buf(p.work.$w, $u)) for (w, b) in sort!(collect(buffers))]
    return :(function ($(caller...),)
                 $(pre...)
                 $(take...)
                 $(body...)
                 $(tail...)
                 $last
             end)
end

function _init_code(vars, ops, statevec, n, L::Lowering)
    byname = L.byname
    node(s::Symbol) = startswith(string(s), "#op") ? (:opout, parse(Int, string(s)[4:end])) :
                      byname[s].kind === :stock ? (:stock, byname[s]) :
                      byname[s].kind === :aux ? (:aux, byname[s]) : nothing
    function deps(nd)
        kind, x = nd
        refs = kind === :stock ? _refs(x.init.rhs) :
               kind === :aux ? reduce(vcat, (_refs(p.rhs) for p in (x.init === nothing ? x.parts : [x.init])); init = Symbol[]) :
               kind === :opinit ? reduce(vcat, (_refs(a) for a in [ops[x].call.args[collect(Int, _needed_init(ops[x]))];
                                                                   collect(values(ops[x].call.kwargs))]); init = Symbol[]) :
               _needed_refs(ops[x])
        out = Any[]
        kind === :opout && push!(out, (:opinit, x))
        for s in unique(refs)
            m = node(s)
            m === nothing || push!(out, m)
        end
        return out
    end
    nodes = Any[(:stock, v) for v in vars if v.kind === :stock]
    append!(nodes, ((:aux, v) for v in vars if v.kind === :aux))
    append!(nodes, ((:opinit, k) for k in eachindex(ops)))
    append!(nodes, ((:opout, k) for k in eachindex(ops)))
    body = Any[]
    for (kind, x) in _toposort(nodes, deps)
        if kind === :stock
            r = statevec[x.name]
            if isempty(x.dims)
                push!(body, Expr(:block, _block!(L, x.init.source, () -> _store(x.id, x.init.rhs, (), L)),
                                 :(u0[$(first(r))] = $(x.id))))
            else
                push!(body, Expr(:block, :($(x.id) = reshape(view(u0, $r), $(_size(x.dims)))),
                                 _block!(L, x.init.source, () -> _store(x.id, x.init.rhs, x.dims, L))))
            end
        elseif kind === :aux
            push!(body, x.init === nothing ? _lowered_aux(x, L) : _assign(x, [x.init], L))
        elseif kind === :opinit
            o = ops[x]
            push!(body, _block!(L, o.call.source, () -> begin
                kws = [Expr(:kw, k, _oparg(v, o, L)) for (k, v) in o.call.kwargs if k === :init]
                s = Symbol("s", x)
                need = _needed_init(o)
                args = [i in need ? _oparg(a, o, L) : nothing for (i, a) in enumerate(o.call.args)]
                o.op isa HistoryOperator ? :($_start!($s, $(QuoteNode(o.op)), t, $(args...); $(kws...))) :
                isempty(o.dims) ? quote
                    $s = $initial_states($(QuoteNode(o.op)), $(args...); $(kws...))
                    u0[$(o.range)] .= $s
                end : quote
                    $s = $(_opstates(o, :u0))
                    $_op_init!($s, $(QuoteNode(o.op)), $(args...); $(kws...))
                end
            end))
        else
            push!(body, _lowered_opout(x, ops[x], L))
        end
    end
    return _split(body, :(return u0), (:u0, :p, :t), vars, ops, statevec, :u0;
                  pre = Any[:(t = p.t0), :(u0 = zeros(typeof(p.zero), $n))], caller = (:p,))
end

# --- helpers -----------------------------------------------------------------------

_with_dims(@nospecialize(x), ::Tuple{}) = x isa Integer ? float(x) : x
_with_dims(@nospecialize(x), @nospecialize(dims::Tuple)) = _over(x, dims)

# a parameter's value over its dimensions, by what it is (the inputs read from
# files have _with_dims methods of their own, src/dsl/inputs.jl).  These, and
# the helpers after, run once per run (unspecialized: Julia compiles them once,
# not again for each combination of dimensions, a type of its own)
_over(@nospecialize(x::AbstractDimArray), @nospecialize(dims)) = _align(x, dims)
_over(@nospecialize(x::Number), @nospecialize(dims)) = DimArray(fill(float(x), map(length, dims)), dims)
function _over(@nospecialize(x::AbstractArray), @nospecialize(dims))
    _by_first(x, dims) && return _stack_first([_with_dims(v, Base.tail(dims)) for v in x], dims)
    sz = map(length, dims)
    size(x) == sz || (x isa AbstractVector && length(x) == prod(sz)) ||
        error("values of size $(size(x)) for dimensions of size $sz")
    return _values(reshape(x, sz), dims)
end
_over(@nospecialize(x), @nospecialize(dims)) = _over(collect(x), dims)

# one value per element of the first dimension (a number for all the others,
# an array, or nested vectors again), not the values one after the other
_by_first(@nospecialize(x::AbstractVector), @nospecialize(dims)) =
    length(dims) > 1 && length(x) == length(first(dims)) &&
    !(eltype(x) <: Number && length(x) == prod(map(length, dims)))
_by_first(@nospecialize(x), @nospecialize(dims)) = false

# lookups written in the model
_stack_first(@nospecialize(parts::AbstractVector{<:LookupArray}), @nospecialize(dims)) =
    LookupArray(DimArray(stack([parent(p.series) for p in parts]; dims = 1), dims))
_stack_first(@nospecialize(parts), @nospecialize(dims)) = DimArray(stack(parent.(parts); dims = 1), dims)

# one lookup written in the model per element: as the lookups read from files
_values(@nospecialize(a::AbstractArray{<:DataInterpolations.AbstractInterpolation}), @nospecialize(dims)) = LookupArray(DimArray(collect(a), dims))
_values(@nospecialize(a), @nospecialize(dims)) = DimArray(float.(a), dims)

# in the order of `dims`, repeated over the dimensions of `dims` it hasn't
# (a value over [dim1] for a variable over [dim1, dim2], as Vensim does); as
# plain arrays, for the reason of _bc_dims
function _align(@nospecialize(x::AbstractDimArray), @nospecialize(dims))
    DimensionalData.dims(x) == dims && return x
    out = similar(parent(x), map(length, dims))
    out .= _laid_out(x, _dimvec(dims))
    return DimArray(out, dims)
end

_blank(@nospecialize(dims)) = DimArray(zeros(map(length, dims)), dims)

function _setpart!(@nospecialize(x::AbstractDimArray), @nospecialize(val), @nospecialize(sels::NamedTuple))
    # a part of another number type (a Dual parameter's): the array takes it
    T = promote_type(eltype(x), _numtype(val))
    T === eltype(x) || (x = DimArray(Array{T}(parent(x)), DimensionalData.dims(x)))
    target = view(x; sels...)
    target .= val isa AbstractDimArray && ndims(target) > 0 ? parent(_align(val, DimensionalData.dims(target))) : val
    return x
end
