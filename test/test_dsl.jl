# The DSL: @equations and Model, checked against Vensim's outputs
# (SDXorg/test-models) and on the mistakes Model must catch.
using DimensionalData: Dim, At, AbstractDimArray, DimArray, DimStack, Ti, dims, broadcast_dims
import Tables
using ForwardDiff: jacobian
using PySD: pysd_power, pysd_sum, pysd_sum_seq
using LinearAlgebra: I
include(joinpath(@__DIR__, "dsl", "check.jl"))

function _module()
    mod = Module()
    Core.eval(mod, :(using PySD, DimensionalData))
    return mod
end
_dsl(name) = Base.include(_module(), joinpath(@__DIR__, "dsl", name * ".jl"))

@testset "DSL: Vensim's results" begin
    # floor: relative errors at least to it, where Vensim's single-precision
    # arithmetic leaves about -4e-6 in a stock that should be zero
    for (model, ref, tol, floor) in [("teacup", "samples/teacup/output.csv", 1e-5, 1e-6),
                                     ("subscript_2d_arrays", "tests/subscript_2d_arrays/output.tab", 1e-5, 1e-6),
                                     ("subscript_transposition", "tests/subscript_transposition/output.tab", 1e-12, 1e-6),
                                     ("smooth", "tests/smooth/output.tab", 1e-5, 1e-6),
                                     ("subscripted_smooth", "tests/subscripted_smooth/output.tab", 1e-5, 1e-6),
                                     ("subscripted_trend", "tests/subscripted_trend/output.tab", 1e-4, 1e-6),
                                     ("subscripted_delays", "tests/subscripted_delays/output.tab", 1e-5, 1.0),
                                     ("delay_fixed", "tests/delay_fixed/output.tab", 1e-12, 1e-6),
                                     ("sample_if_true", "tests/sample_if_true/output.tab", 1e-5, 1e-6)]
        m = _dsl(model)
        res = run_model(m)
        if HAS_TEST_MODELS
            r = compare_reference(res, joinpath(TEST_MODELS, "..", ref); floor,
                                  renames = Dict(:delay => :delay_time))      # `delay` is the function
            @test r.compared > 0
            @test isempty(r.missing)
            @test r.worst < tol
        end
    end
end

@testset "DSL: Excel inputs, Vensim's results" begin
    # 1 + sin(11) and the like cancel to about 1e-5 in Vensim's arithmetic: relative
    # errors at least to 1e-3 there (absolute differences of 1e-8)
    for (model, folder, floor, tol) in [("get_xls_cellrange", "get_xls_cellrange", 1e-6, 1e-12),
                                        ("get_lookups_subscripted_args", "get_lookups_subscripted_args", 1e-3, 1e-4),
                                        ("vector_order", "vector_order", 1e-6, 1e-12)]
        HAS_TEST_MODELS || continue
        mod = _module()
        dir = joinpath(TEST_MODELS, folder)
        Core.eval(mod, :(const INPUTS = $dir))
        m = Base.include(mod, joinpath(@__DIR__, "dsl", model * ".jl"))
        ref = first(f for f in readdir(dir; join = true) if endswith(f, ".tab"))
        r = compare_reference(run_model(m), ref; floor)
        @test r.compared > 100
        @test isempty(r.missing)
        @test r.worst < tol
    end
    if HAS_TEST_MODELS
        # anything callable replaces a lookup between runs; a constant is a number
        mod = _module()
        Core.eval(mod, :(const INPUTS = $(joinpath(TEST_MODELS, "get_xls_cellrange"))))
        m = Base.include(mod, joinpath(@__DIR__, "dsl", "get_xls_cellrange.jl"))
        base = run_model(m)
        changed = run_model(m; params = (; lookup1 = x -> 0.0, data1 = t -> 1.0))
        @test changed[:final1][end] == base[:value1] .+ 10
        @test changed[:final2] == base[:final2]
    end
end

@testset "DSL: the names as a table (variables)" begin
    mod = _module()
    Core.eval(mod, :(const d = $(Dim{:d}([:a, :b]))))
    m = Core.eval(mod, quote
        Model(@equations(title = "SOCIETY-Rates", begin
            @parameters begin
                k = 0.5, [unit = u"1/s", description = "A rate.", title = "Rate (k)",
                          limits = (0, 1, 0.01)]
                w[d] = [1.0, 2.0], [unit = NoUnits]
                k_lookup = 2.0, [unit = NoUnits, description = "Added.", helper = true]
            end
            @variables begin
                x(t)[d], [unit = u"m", limits = (0, Inf)]
                flow(t)[d], [unit = u"m/s"]
            end
            ∂t(x) ~ flow
            x(t₀) ~ w
            flow ~ k * k_lookup * x
        end); time = 0:1:2, time_unit = u"s")
    end)
    t = variables(m)
    @test Tables.istable(t)
    @test t.name == [:flow, :k, :w, :x]                          # no helper
    i = findfirst(==(:k), t.name)
    @test (t.title[i], t.set[i], t.kind[i], t.unit[i], t.description[i], t.limits[i]) ==
          ("Rate (k)", "SOCIETY-Rates", :parameter, "1/s", "A rate.", (0.0, 1.0, 0.01))
    j = findfirst(==(:x), t.name)
    @test (t.title[j], t.set[j], t.kind[j], t.unit[j], t.description[j]) == ("x", "SOCIETY-Rates", :stock, "m", "")
    @test t.limits[j] == (0.0, Inf) && t.dims[j] == (:d,) && t.elements[j] == (["a", "b"],)
    @test t.unit[findfirst(==(:w), t.name)] == "" && t.dims[1] == (:d,)
    @test :k_lookup in variables(m; helpers = true).name
    # a component's names, and its name as the set's title
    bmod = _module()
    Base.include(bmod, joinpath(@__DIR__, "dsl", "beer_game.jl"))
    bt = variables(Base.invokelatest(bmod.beer_game))
    r = findfirst(==(Symbol("retailer.inventory")), bt.name)
    @test bt.set[r] == "retailer" && bt.kind[r] === :stock
    # a name and metadata together; anything but key = value after a name is a mistake
    named = Core.eval(mod, :(@equations :shop title = "The shop" begin
        @parameters begin
            p = 1, [unit = NoUnits]
        end
    end))
    @test named.name === :shop && named.metadata == Dict{Symbol,Any}(:title => "The shop")
    err = try
        Core.eval(mod, :(@equations :shop other begin end))
    catch e
        e isa LoadError ? e.error : e
    end
    @test err isa ArgumentError && occursin("not `other`", err.msg)
    # limits are checked
    bad = Core.eval(mod, quote
        Model(@equations(begin
            @parameters begin
                k = 1, [unit = NoUnits, limits = (0, "a")]
            end
        end); time = 0:1:2, time_unit = u"s")
    end)
    @test_throws ArgumentError variables(bad)
end

@testset "DSL: components, connections, dispatch" begin
    mod = _module()
    Base.include(mod, joinpath(@__DIR__, "dsl", "beer_game.jl"))
    anchoring = run_model(mod.beer_game())
    up_to = run_model(mod.beer_game(; rule = mod.OrderUpTo()))
    orders(r) = maximum(r[Symbol("factory.orders_placed")])
    @test orders(up_to) > orders(anchoring) > 8          # the bullwhip effect, stronger ordering the whole gap
    @test minimum(anchoring[Symbol("retailer.inventory")]) >= 0
    alone = run_model(Model(mod.stage(; name = :alone); time = 0:1:52, time_unit = u"wk"))
    @test all(==(12), alone[Symbol("alone.inventory")])  # inputs not connected: their defaults
end

# the model in `body`, built, or the message of the error it gives
function _build(body; time = "time = 0:1:10")
    mod = Module()
    Core.eval(mod, :(using PySD))
    Core.eval(mod, :(const d = $(Dim{:d}([:a, :b, :c]))))
    try
        Core.eval(mod, Meta.parse("Model(@equations begin\n$body\nend; $time, time_unit = u\"s\")"))
    catch e
        e isa LoadError && (e = e.error)
        return sprint(showerror, e)
    end
end

@testset "DSL: mistakes Model catches" begin
    stock(eqs) = """@variables begin
                        x(t), [unit = u"m"]
                        y(t), [unit = u"m/s"]
                    end
                    $eqs"""
    @test _build(stock("∂t(x) ~ y\nx(t₀) ~ 1\ny ~ 2")) isa Model
    # every name is declared with its unit (NoUnits for none)
    @test occursin("has no unit", _build("""@variables begin
                                               x(t), [description = "no unit"]
                                           end
                                           x ~ 1"""))
    @test occursin("has no metadata", _build("""@variables begin
                                                   x(t)
                                               end
                                               x ~ 1"""))
    @test occursin("`z` is not declared", _build(stock("∂t(x) ~ y\nx(t₀) ~ 1\ny ~ z")))
    @test occursin("no initial value", _build(stock("∂t(x) ~ y\ny ~ 2")))
    @test occursin("has no equation", _build(stock("∂t(x) ~ y\nx(t₀) ~ 1")))
    @test occursin("algebraic loop: ", _build("""@variables begin
                                                   a(t), [unit = NoUnits]
                                                   b(t), [unit = NoUnits]
                                               end
                                               a ~ b + 1
                                               b ~ 2a"""))
    @test occursin("is a parameter", _build("""@parameters begin
                                                 k = 1, [unit = NoUnits]
                                             end
                                             k ~ 2"""))
    @test occursin("depends on time", _build("""@variables begin
                                                    c, [unit = NoUnits]
                                                end
                                                c ~ t"""))
    parts(eqs) = """@variables begin
                        x[d], [unit = NoUnits]
                    end
                    $eqs"""
    @test _build(parts("x[d = At(:a)] ~ 1\nx[d = Not(At(:a))] ~ 2")) isa Model
    @test occursin("overlap", _build(parts("x[d = At(:a)] ~ 1\nx ~ 2")))
    @test occursin("don't cover", _build(parts("x[d = At(:a)] ~ 1")))
    # a fixed delay's steps are counted when the model is built: its delay time,
    # or what it depends on, can't change between runs; other parameters can
    m = _build("""@parameters begin
                      k = 2, [unit = u"s"]
                      g = 1, [unit = NoUnits]
                  end
                  @variables begin
                      τ, [unit = u"s"]
                      x(t), [unit = u"s"]
                      y(t), [unit = u"s"]
                  end
                  τ ~ 2k
                  x ~ g * t
                  y ~ x(t - τ; init = 0)""")
    @test m isa Model
    @test occursin("`k` can't change between runs", try run_model(m; params = (; k = 3)); "" catch e; sprint(showerror, e) end)
    @test run_model(m; params = (; g = 2))[:x][end] == 20
end

@testset "DSL: arrays on plain arrays" begin
    mod = _module()
    m = Base.include(mod, joinpath(@__DIR__, "dsl", "arrays.jl"))
    r = run_model(m)
    a, a1, b, years = mod.a, mod.a1, mod.b, mod.years
    M = DimArray([0.1 0.2 0.0; 0.0 0.1 0.3; 0.2 0.0 0.1], (a, a1))
    v = DimArray([1.0, 2.0, 3.0], a)
    w = DimArray([1.0, 2.0], b)
    flow = broadcast_dims(*, w, v) .* 0.1                      # (b, a)
    @test r[:flow][end] == flow
    # the stock grows by the flow, laid out in its own order (a, b)
    @test r[:s][end] ≈ 1 .+ 2 .* permutedims(flow, (a, b))
    @test parent(r[:leontief]) ≈ inv(I - parent(M))
    @test parent(r[:ia][1]) ≈ I - parent(M)
    @test parent(r[:inverse][1]) ≈ inv(I - parent(M))
    @test parent(r[:product][1]) ≈ inv(I - parent(M)) * parent(v)
    # a vector times a matrix: the vector as a row
    @test parent(r[:rowproduct][1]) ≈ vec(parent(v)' * inv(I - parent(M)))
    @test parent(r[:rowproduct0]) ≈ vec(parent(v)' * inv(I - parent(M)))
    @test dims(r[:rowproduct][1]) == (a,)
    @test parent(r[:shifted][1]) == [0.0, 1.0, 2.0]
    @test r[:pick] == [3.0, 3.0, 6.0, 6.0, 9.0]              # the year changes at t = 1 and t = 2
    @test parent(r[:part][1]) == [1.0, 4.0, 6.0]
    @test parent(r[:notx][1]) == [6.0, 0.0, 0.0]
    @test r[:total][end] ≈ sum(r[:s][end])
    @test parent(r[:swapped][1]) == parent(M)                 # renamed, not transposed
    # nothing allocated at each step, but by inv (LAPACK needs a copy and a factorization)
    src = read(joinpath(@__DIR__, "dsl", "arrays.jl"), String)
    src = replace(src, r"\n    inverse ~ [^\n]*" => "", r"\n        inverse\(t\)[^\n]*" => "")
    m2 = Base.include_string(_module(), src)
    p = PySD._runparams(m2)
    u = m2.init(p); du = similar(u)
    # (the step function itself, from the newest world: Julia's, after the model was built)
    allocs(f::F, du, u, p) where {F} = (f(du, u, p, 0.0); @allocated f(du, u, p, 0.0))
    # (on Julia 1.10 a step sometimes allocates a few hundred bytes, from one
    # run to another; why is not known yet)
    noalloc(n) = VERSION >= v"1.11" ? (@test n == 0) : (@test n <= 512)
    noalloc(Base.invokelatest(allocs, m2.rhs!.f, du, u, p))
    # operators of arrays: their hidden stocks element by element, nothing allocated either
    for name in ("subscripted_smooth", "subscripted_delays", "sample_if_true")
        m3 = _dsl(name)
        p = PySD._runparams(m3)
        u = m3.init(p); du = similar(u)
        noalloc(Base.invokelatest(allocs, m3.rhs!.f, du, u, p))
    end
end

@testset "DSL: results as tables" begin
    m = _dsl("arrays")
    r = run_model(m)
    # a DimStack: a layer per name, over the time and its dimensions
    st = DimStack(r)
    @test dims(st[:s]) == (Ti(r.time), dims(r[:s][1])...)
    @test st[:s][Ti = At(r.time[end])] == r[:s][end]
    @test st[:total] == r[:total]
    @test st[:rate][] == 0.1 && ndims(st[:rate]) == 0           # parameters: no time
    @test dims(st[:m]) == dims(r[:m])
    # Tables.jl: a column per name and element, Vensim's names, the first dimension slowest
    cols = Tables.columns(r)
    names = Tables.columnnames(cols)
    @test names[1] === :time && Tables.getcolumn(cols, :time) == r.time
    @test Tables.getcolumn(cols, :total) == r[:total]
    s_cols = filter(n -> startswith(string(n), "s["), names)
    @test s_cols == [Symbol("s[x,p]"), Symbol("s[x,q]"), Symbol("s[y,p]"), Symbol("s[y,q]"), Symbol("s[z,p]"), Symbol("s[z,q]")]
    @test Tables.getcolumn(cols, Symbol("s[y,q]")) == [x[a = At(:y), b = At(:q)] for x in r[:s]]
    @test Tables.getcolumn(cols, Symbol("m[x,y]")) == fill(0.2, length(r.time))   # a parameter, at every time
    @test Tables.schema(cols).types[1] == Float64
    @test length(Tables.rowtable(r)) == length(r.time)
    # lookups are functions, not values: no layer, no column
    if HAS_TEST_MODELS
        mod = _module()
        Core.eval(mod, :(const INPUTS = $(joinpath(TEST_MODELS, "get_lookups_subscripted_args"))))
        lk = run_model(Base.include(mod, joinpath(@__DIR__, "dsl", "get_lookups_subscripted_args.jl")))
        @test !haskey(DimStack(lk), :lookup_1d) && haskey(DimStack(lk), :r1d)
        lnames = Tables.columnnames(Tables.columns(lk))
        @test !(:lookup_1d in lnames) && !any(n -> startswith(string(n), "lookup_2d["), lnames)
        @test :lookup_1d_time in lnames && Symbol("r1d[row1]") in lnames
    end
end

@testset "DSL: a run in the parameters' number type (Dual, Measurement)" begin
    m = _dsl("teacup")
    # Euler steps: T(t_N) - R = (T₀ - R)(1 - Δt/τ)^N, so ∂T(t_N)/∂R = 1 - (1 - Δt/τ)^N
    exact = 1 - (1 - 0.125 / 10)^240
    final(R) = run_model(m; params = (; room_temperature = R))[:teacup_temperature][end]
    @test derivative(final, 70.0) ≈ exact rtol = 1e-12
    @test value(final(Dual(70.0, 1.0))) == final(70.0)          # the same digits
    r = run_model(m; params = (; room_temperature = 70 ± 2))
    @test uncertainty(r[:teacup_temperature][end]) ≈ 2 * exact rtol = 1e-12
    @test uncertainty(r[:heat_loss_to_room][1]) ≈ 0.2           # (180 - R) / τ
    # operators' hidden stocks: initial values and delay times from the parameters
    sm = _dsl("smooth")
    smooth3i(x) = run_model(sm; params = (; initial_value = x))[:smooth3i_output][5]   # t = 1
    h = 1e-6
    @test derivative(smooth3i, 5.0) ≈ (smooth3i(5.0 + h) - smooth3i(5.0 - h)) / 2h rtol = 1e-6
    dl = _dsl("subscripted_delays")
    delayed(s) = sum(run_model(dl; params = (; delay_time = s .* [10, 3, 2, 4]))[:stock_delay3][end])
    @test derivative(delayed, 1.0) ≈ (delayed(1.0 + h) - delayed(1.0 - h)) / 2h rtol = 1e-6
    # a constant array written part by part from a parameter
    parts = Base.include_string(_module(), """
        const region = Dim{:region}([:north, :south])
        growth = @equations begin
            @parameters begin
                k = 0.1, [unit = u"1/yr"]
            end
            @variables begin
                rate[region], [unit = u"1/yr"]
                x(t)[region], [unit = u"kg"]
            end
            rate[region = At(:north)] ~ k
            rate[region = At(:south)] ~ 2k
            ∂t(x) ~ rate .* x
            x(t₀) ~ 1
        end
        Model(growth; time = 0:0.5:2, time_unit = u"yr")
        """)
    # x(t_N) = (1 + rate Δt)^N
    @test derivative(k -> sum(run_model(parts; params = (; k))[:x][end]), 0.1) ≈
          4 * 0.5 * 1.05^3 + 4 * 0.5 * 2 * 1.1^3 rtol = 1e-12
end

@testset "DSL: the step with a state of another number type (a Jacobian)" begin
    # stiff solvers differentiate the rates in the state with ForwardDiff: the
    # step writes into buffers of the state's number type, not the run's
    for name in ("arrays", "subscripted_delays", "subscripted_smooth")
        m = _dsl(name)
        p = PySD._runparams(m)
        u = m.init(p)
        rates(u) = (du = similar(u); Base.invokelatest(m.rhs!.f, du, u, p, 1.0); du)
        J = jacobian(rates, u)
        h = 1e-6
        fd = reduce(hcat, ((rates(u .+ h .* e) .- rates(u .- h .* e)) ./ 2h
                           for e in eachcol(Matrix{Float64}(I, length(u), length(u)))))
        @test J ≈ fd rtol = 1e-6 atol = 1e-8
    end
end

@testset "DSL: Python's digits or Julia's" begin
    mod = _module()
    Base.include(mod, joinpath(@__DIR__, "dsl", "numerics.jl"))
    py = run_model(Model(mod.numerics_example; time = 0:0.5:1, time_unit = u"s", numerics = :python))
    jl = run_model(Model(mod.numerics_example; time = 0:0.5:1, time_unit = u"s"))
    x0 = collect(range(0.1, 3.0; length = 200))
    x = x0 .+ 1.0                                                  # x .+ t at t = 1
    @test parent(py[:e][end]) == PythonMath.exp.(x)                      # the C maths library
    @test parent(jl[:e][end]) == exp.(x)                           # Julia's
    @test parent(py[:e][end]) != parent(jl[:e][end])               # they differ in the last digit, sometimes
    @test parent(py[:l][end]) == PythonMath.log.(x)
    @test parent(py[:p][end]) == pysd_power.(x, 1.7)
    @test parent(py[:s][end]) == PythonMath.sin.(x0 .* 3 .+ 1)
    # numpy's order of additions: pairwise along the last dimension, one after the other along others
    M = [PythonMath.sin(a * b) for a in 1:3, b in 1:200] .* 2
    @test parent(py[:sum_last][end]) == [pysd_sum(M[i, :]) for i in 1:3]
    @test parent(py[:sum_first][end]) == [pysd_sum_seq(M[:, c]) for c in 1:200]
    @test py[:total][end] == pysd_sum(x0 .* 2)
    @test parent(py[:inverse_once]) == PySD._numpy_inv([2.0 0.3 0.1; 0.2 3.0 0.4; 0.1 0.5 4.0])
end

@testset "DSL: check_units" begin
    m = _dsl("units")
    issues = check_units(m)
    wrong = sort(unique(i.name for i in issues))
    @test wrong == [:wrong_choice, :wrong_energy, :wrong_growth, :wrong_smoothed, :wrong_total]
    msg(name) = only(i.message for i in issues if i.name === name)
    @test occursin("needs a conversion factor", msg(:wrong_total))
    @test occursin("∂t(wrong_energy) is in EJ", msg(:wrong_energy))
    @test occursin("exp of a value in yr", msg(:wrong_growth))
    @test occursin("not a time", msg(:wrong_smoothed))
    @test occursin("branches of ifelse", msg(:wrong_choice))
    @test check_units(m) === issues                                  # kept per built model
    @test_throws ErrorException run_model(m; check_units = true)
    @test (@test_logs (:warn,) match_mode = :any run_model(m; check_units = :warn)) isa Results
    # the test models: units that add up
    @test isempty(check_units(_dsl("teacup")))
    @test isempty(check_units(_dsl("arrays")))
    mod = _module()
    Base.include(mod, joinpath(@__DIR__, "dsl", "beer_game.jl"))
    @test isempty(check_units(mod.beer_game()))
    # a unit written as 1 over another: a unit, not the number 1/s
    growth = _build("""@parameters begin
                           k = 0.1, [unit = u"1/s"]
                       end
                       @variables begin
                           x(t), [unit = u"kg"]
                       end
                       ∂t(x) ~ k * x
                       x(t₀) ~ 1""")
    @test isempty(check_units(growth))
    # an array's sum, least and largest element: the array's unit (checked: not any unit)
    reduced = _build("""@parameters begin
                            w[d] = [1.0, 2.0, 3.0], [unit = u"kg"]
                        end
                        @variables begin
                            total(t), [unit = u"kg"]
                            least(t), [unit = u"kg"]
                            largest(t), [unit = u"kg"]
                            wrong(t), [unit = u"s"]
                        end
                        total ~ sum(w)
                        least ~ minimum(w)
                        largest ~ maximum(w)
                        wrong ~ sum(w)""")
    issues = check_units(reduced)
    @test [i.name for i in issues] == [:wrong]
    @test occursin("wrong is in kg, should be s", only(issues).message)
end

@testset "DSL: sums over several dimensions at once" begin
    mod = _module()
    Core.eval(mod, :(const a = $(Dim{:a}([:x, :y, :z])); const b = $(Dim{:b}(1:40))))
    # values whose last digits depend on the order of the additions
    Core.eval(mod, :(vals = [1 / (i + 7j) + 1e-3 * sin(i * j) for i in 1:3, j in 1:40]))
    build(numerics) = Core.eval(mod, :(Model(@equations begin
        @parameters begin
            v[a, b] = vals, [unit = NoUnits]
        end
        @variables begin
            s(t), [unit = NoUnits]
            r(t)[a], [unit = NoUnits]
            c, [unit = NoUnits]
            w(t)[a, b], [unit = NoUnits]
            q(t), [unit = NoUnits]
        end
        w ~ v .+ 0t
        q ~ sum_over(smooth(w, 2), (a, b))     # over an operator's value
        s ~ sum_over(v, (a, b)) + 0t          # changes with time: the code at every step
        r ~ sum_over(v, (b,)) .+ 0t
        c ~ sum_over(v, (a, b))                # a constant: computed once
    end; time = 0:1:2, time_unit = u"s", numerics = $(QuoteNode(numerics)))))
    vals = Core.eval(mod, :vals)
    for numerics in (:julia, :python)
        res = run_model(build(numerics))
        @test res[:s][1] ≈ sum(vals) && res[:c] ≈ sum(vals)
        @test res[:r][1] ≈ vec(sum(vals; dims = 2))
        @test res[:q][1] ≈ sum(vals)                       # the smooth starts at its input
    end
    # with Python's digits, as numpy adds them: in memory order, the last dimension fastest
    res = run_model(build(:python))
    @test res[:s][1] === res[:c] === PySD.pysd_sum(permutedims(vals))
end

@testset "DSL: Vensim's VECTOR functions" begin
    mod = _module()
    Core.eval(mod, :(const r = $(Dim{:r}([:A, :B])); const c = $(Dim{:c}([:w, :x, :y, :z]))))
    Core.eval(mod, :(vals = [3.0 1.0 2.0 1.0; 0.5 4.0 4.0 -1.0]))
    Core.eval(mod, :(picks = [1.0 0.0 2.0 0.0; 0.0 0.0 0.0 0.0]))
    m = Core.eval(mod, :(Model(@equations begin
        @parameters begin
            v[r, c] = vals, [unit = u"m"]
            sel[r, c] = picks, [unit = NoUnits]
            n[r, c] = vals, [unit = NoUnits]
        end
        @variables begin
            vt(t)[r, c], [unit = u"m"]
            order(t)[r, c], [unit = NoUnits]
            down(t)[r, c], [unit = NoUnits]
            rank(t)[r, c], [unit = NoUnits]
            sorted(t)[r, c], [unit = u"m"]
            picked(t)[r], [unit = NoUnits]
            mean_picked(t)[r], [unit = NoUnits]
            all_picked(t), [unit = NoUnits]
            order0[r, c], [unit = NoUnits]
        end
        vt ~ v .* (1 + 0t)                      # changes with time: computed at every step
        order ~ vector_sort_order(vt, 1, c)
        down ~ vector_sort_order(vt, 0, c)
        rank ~ vector_rank(vt, 1, c)
        sorted ~ vector_reorder(vt, order, c)
        picked ~ vector_select(sel, n .* (1 + 0t), c, -1, 0, 0)       # sum of sel·v
        mean_picked ~ vector_select(sel, n .* (1 + 0t), c, -1, 10, 0)  # mean of the selected v
        all_picked ~ vector_select(sel, n .* (1 + 0t), (r, c), -1, 9, 0)
        order0 ~ vector_sort_order(v, 1, c)    # a constant: computed once
    end; time = 0:1:1, time_unit = u"s")))
    res = run_model(m)
    vals = Core.eval(mod, :vals)
    for i in 1:2
        row = vals[i, :]
        @test parent(res[:order][1])[i, :] == sortperm(row) .- 1
        @test parent(res[:order0])[i, :] == sortperm(row) .- 1
        @test parent(res[:down][1])[i, :] == sortperm(row; rev = true) .- 1
        @test parent(res[:rank][1])[i, :] == invperm(sortperm(row))
        @test parent(res[:sorted][1])[i, :] == sort(row)
    end
    @test parent(res[:picked][1]) == [3.0 * 1 + 2.0 * 2, -1]       # B: nothing selected
    @test parent(res[:mean_picked][1]) == [(3.0 + 2.0) / 2, -1]
    @test res[:all_picked][1] == 3.0
    # outside @equations, on DimArrays
    x = DimArray(vals, (Core.eval(mod, :r), Core.eval(mod, :c)))
    @test parent(PySD.vector_rank(x, 1, :c)) == parent(res[:rank][1])
    @test PySD.vector_select(x .* 0 .+ 1, x, (Core.eval(mod, :r), :c), 0, 6, 0) == sum(vals)
    # the units: positions have none, a reordered array keeps its own (vt's
    # own equation adds a time to a number, to change with time)
    @test all(i -> i.name === :vt, check_units(m))
end

@testset "DSL: Vensim's ALLOCATE functions" begin
    mod = _module()
    Core.eval(mod, :(const r = $(Dim{:r}([:A, :B])); const c = $(Dim{:c}([:w, :x, :y]));
                     const pprofile = $(Dim{:pprofile}([:ptype, :ppriority, :pwidth, :pextra]))))
    Core.eval(mod, :(demand = [5.0 3.0 2.0; 1.0 4.0 6.0]))
    Core.eval(mod, :(prio = [3.0 1.0 2.0; 1.0 2.0 3.0]))
    Core.eval(mod, :(profs = [1 3 1 0; 1 1 1 0; 1 2 1 0]))       # per c: rectangular, priority, width
    m = Core.eval(mod, :(Model(@equations begin
        @parameters begin
            request[r, c] = demand, [unit = u"kg"]
            priority[r, c] = prio, [unit = NoUnits]
            supply[r] = [6.0, 20.0], [unit = u"kg"]
            profiles[c, pprofile] = profs, [unit = NoUnits]
        end
        @variables begin
            shipped(t)[r, c], [unit = u"kg"]
            available(t)[r, c], [unit = u"kg"]
        end
        shipped ~ allocate_by_priority(request .* (1 + 0t), priority, 1, supply, c)
        available ~ allocate_available(request .* (1 + 0t), profiles, 6, c, pprofile)
    end; time = 0:1:1, time_unit = u"s")))
    res = run_model(m)
    demand, prio, profs = (Core.eval(mod, x) for x in (:demand, :prio, :profs))
    for (i, s) in enumerate((6.0, 20.0))
        @test parent(res[:shipped][1])[i, :] ≈ PySD.pysd_allocate_by_priority(demand[i, :], prio[i, :], 1, s)
        @test parent(res[:available][1])[i, :] ≈ PySD.pysd_allocate_available(demand[i, :], Float64.(profs), 6)
    end
    @test sum(parent(res[:shipped][1])[1, :]) ≈ 6           # all the supply, the request is larger
    @test parent(res[:shipped][1])[2, :] == demand[2, :]     # the supply is larger: all the request
    # outside @equations, on DimArrays
    x = DimArray(demand, (Core.eval(mod, :r), Core.eval(mod, :c)))
    @test parent(PySD.allocate_by_priority(x, DimArray(prio, dims(x)), 1, 6.0, :c))[1, :] ≈ parent(res[:shipped][1])[1, :]
end

@testset "DSL: values over fewer dimensions, values by element, lookups by element" begin
    mod = _module()
    Core.eval(mod, :(const a = $(Dim{:a}([:x, :y])); const b = $(Dim{:b}([:p, :q, :r]))))
    m = Core.eval(mod, :(Model(@equations begin
        @parameters begin
            one[a] = [1, 2], [unit = NoUnits]
            byrow[a, b] = [10, 20], [unit = NoUnits]         # a number for each element of a
            f[a] = [piecewise_linear(0 => 0, 2 => 2), piecewise_linear(0 => 0, 2 => 4)], [unit = NoUnits]
        end
        @variables begin
            two[a, b], [unit = NoUnits]
            g(t)[a], [unit = NoUnits]
        end
        two ~ one                                              # repeated over b, as Vensim
        g ~ f(t)
    end; time = 0:1:2, time_unit = u"s")))
    res = run_model(m)
    @test parent(res[:two]) == [1.0 1.0 1.0; 2.0 2.0 2.0]
    @test parent(res[:byrow]) == [10.0 10.0 10.0; 20.0 20.0 20.0]
    @test parent(res[:g][2]) ≈ [1.0, 2.0]
end

@testset "DSL: delays as Python PySD (order lowered, DELAY N's past delay times)" begin
    mod = _module()
    m = Core.eval(mod, :(Model(@equations begin
        @variables begin
            x(t), [unit = NoUnits]
            τ(t), [unit = NoUnits]
            short3(t), [unit = NoUnits]
            short2(t), [unit = NoUnits]
            n_lagged(t), [unit = NoUnits]
            n_constant(t), [unit = NoUnits]
            plain(t), [unit = NoUnits]
        end
        x ~ ifelse(t ≥ 3, 5.0, 1.0)
        τ ~ ifelse(t ≥ 6, 8.0, 4.0)
        # 3 Δt > 2.5 Δt: the order lowered to 2, as Python PySD
        short3 ~ delay(x, 2.5; order = 3)
        short2 ~ delay(x, 2.5; order = 2)
        n_lagged ~ delay(x, τ; order = 3, lagged_times = true)
        n_constant ~ delay(x, 4; order = 3, lagged_times = true)
        plain ~ delay(x, 4; order = 3)
    end; time = 0:1:20, time_unit = u"s")))
    res = run_model(m)
    @test res[:short3] ≈ res[:short2]
    @test res[:n_constant] ≈ res[:plain]               # a delay time that doesn't change
    # Python PySD's DelayN, Euler steps of 1: stage k uses τ of k - 1 steps before
    xs(t) = t ≥ 3 ? 5.0 : 1.0
    τs(t) = t ≥ 6 ? 8.0 : 4.0
    n = 3
    state = fill(xs(0) * τs(0), n)
    times = fill(τs(0), n)
    out = Float64[]
    for t in 0:20
        push!(out, state[end] / times[1])
        times = [τs(t); times[1:end-1]]
        outflows = state ./ times
        inflows = [xs(t); outflows[1:end-1]]
        state = state .+ (inflows .- outflows) .* n
    end
    @test res[:n_lagged] ≈ out
    @test !(res[:n_lagged] ≈ res[:plain])
end

@testset "DSL: constants of arrays and numbers in other dimensions" begin
    mod = _module()
    Core.eval(mod, :(const a = $(Dim{:a}([:x, :y])); const b = $(Dim{:b}([:p, :q, :r]))))
    m = Core.eval(mod, :(Model(@equations begin
        @parameters begin
            u[a] = [1, -1], [unit = NoUnits]
            w[b] = [1, 2, 3], [unit = NoUnits]
        end
        @variables begin
            c[a, b], [unit = NoUnits]
            z[a, b], [unit = NoUnits]
        end
        c ~ ifelse.(u .> 0, w, 0)             # a number among arrays of other dimensions
        z ~ zidz.(w, u)
    end; time = 0:1:1, time_unit = u"s")))
    r = run_model(m)
    @test parent(r[:c]) == [1 2 3; 0 0 0]
    @test parent(r[:z]) == [1 2 3; -1 -2 -3]
end

@testset "DSL: time settings that change during the run" begin
    # Vensim's test model control_vars: Δt, t_final and saveat as variables
    vars = """@variables begin
                  final_time(t), [unit = u"s"]
                  time_step(t), [unit = u"s"]
                  saveper(t), [unit = u"s"]
                  x(t), [unit = u"s"]
              end
              final_time ~ ifelse(t < 5, 10, 50)
              time_step ~ ifelse(t < 4, 1, 0.5)
              saveper ~ ifelse(t < 10, time_step, 5)"""
    m = _build(vars * "\n∂t(x) ~ 1\nx(t₀) ~ 0";
               time = "time = (0, :final_time), dt = :time_step, saveat = :saveper")
    r = run_model(m)
    @test r.time == [0:4; 4.5:0.5:10; 15:5:50]
    @test r[:x] == r.time
    @test (m.t0, m.dt, m.tf, m.saveat) == (0, 1, 10, 1)        # as they start
    # t_final from the state; t₀ a parameter; saveat by default Δt
    m = _build("""@parameters begin
                      start = 2, [unit = u"s"]
                  end
                  @variables begin
                      x(t), [unit = u"s"]
                      stop(t), [unit = u"s"]
                  end
                  ∂t(x) ~ 1
                  x(t₀) ~ 0
                  stop ~ ifelse(x >= 3, t, 100)"""; time = "time = (:start, :stop), dt = 0.5")
    r = run_model(m)
    @test r.time == 2:0.5:5
    @test isnan(m.tf)
    # a number for a setting is the same as a range
    @test run_model(_build(vars * "\n∂t(x) ~ 1\nx(t₀) ~ 0"; time = "time = (0, 3), dt = 1")).time == 0:3
    # Δt that changes: the equations read it by its variable, no step counting
    err(body) = _build(vars * "\n" * body; time = "time = (0, 10), dt = :time_step")
    @test occursin("use `time_step` instead of Δt", err("∂t(x) ~ Δt\nx(t₀) ~ 0"))
    @test occursin("counts whole steps", err("∂t(x) ~ 1\nx(t₀) ~ 0\n@variables y(t), [unit = u\"s\"]\ny ~ x(t - 2; init = 0)"))
    @test occursin("has no variable `nope`", _build(vars * "\n∂t(x) ~ 1\nx(t₀) ~ 0"; time = "time = (0, :nope), dt = 1"))
    @test occursin("needs dt", _build(vars * "\n∂t(x) ~ 1\nx(t₀) ~ 0"; time = "time = (0, 10)"))
    @test occursin("give Δt once", _build(vars * "\n∂t(x) ~ 1\nx(t₀) ~ 0"; time = "time = 0:1:10, dt = 1"))
end

@testset "DSL: a fixed delay of a parameter" begin
    # Vensim's DELAY FIXED of a constant: the initial value, then the constant
    m = _build("""@parameters begin
                      c = 5, [unit = u"m"]
                  end
                  @variables begin
                      y(t), [unit = u"m"]
                  end
                  y ~ c(t - 2; init = 1)""")
    @test run_model(m)[:y][1:4] == [1, 1, 5, 5]
end

@testset "DSL: data from a parent model's run" begin
    mod = _module()
    Core.eval(mod, :(const d = $(Dim{:d}([:a, :b]))))
    m = Core.eval(mod, quote
        world = @equations begin
            @parameters begin
                k = 0.1, [unit = u"1/s"]
            end
            @variables begin
                x(t), [unit = u"m"]
                y(t)[d], [unit = u"m"]
            end
            ∂t(x) ~ k * x
            x(t₀) ~ 1
            y[d = At(:a)] ~ 2x
            y[d = At(:b)] ~ 3x
        end
        region = @equations begin
            @parameters begin
                xw = data(parents, :x), [unit = u"m"]
                yw[d] = data(parents, :y), [unit = u"m"]
                kw = data(parents, :k), [unit = u"1/s"]          # a constant: the same at every time
            end
            @variables begin
                z(t), [unit = u"m"]
                g(t), [unit = u"1/s"]
            end
            z ~ xw(t) + sum_over(yw(t), d)
            g ~ kw(t)
        end
        (Model(world; time = 0:0.25:10, time_unit = u"s"),
         Model(region; time = 0:0.25:10, time_unit = u"s", inputs = (; parents = ())))
    end)
    w, r = m
    rw = run_model(w)
    rr = run_model(r; inputs = (; parents = (rw,)))
    @test rr[:z] ≈ 6 .* rw[:x]
    @test all(==(0.1), rr[:g])
    # without the parent's run: built, and the run says what it needs
    @test_throws "comes from outside the model" run_model(r)
    # the same series from a file, as Vensim names them (other capitals and spaces)
    dir = mktempdir()
    tab = joinpath(dir, "world.tab")
    open(tab, "w") do io
        println(io, "Time\tX\t\"Y[A]\"\tY[ B]\tK")
        for (i, t) in enumerate(rw.time)
            println(io, t, "\t", repr(rw[:x][i]), "\t", repr(rw[:y][i][1]), "\t", repr(rw[:y][i][2]), "\t", 0.1)
        end
    end
    rf = run_model(r; inputs = (; parents = (series_file(tab),)))
    @test rf[:z] == rr[:z]
    @test all(==(0.1), rf[:g])
    # a row per series, a .csv
    csv = joinpath(dir, "world.csv")
    open(csv, "w") do io
        println(io, "Time,", join(rw.time, ","))
        println(io, "x,", join(repr.(rw[:x]), ","))
        println(io, "y[a],", join(repr.(first.(rw[:y])), ","))
        println(io, "y[b],", join(repr.(last.(rw[:y])), ","))
        println(io, "k,", join(fill(0.1, length(rw.time)), ","))
    end
    @test run_model(r; inputs = (; parents = (series_file(csv),)))[:z] == rr[:z]
    # an array whose columns list its elements in another order of the dimensions
    Core.eval(mod, :(const e = $(Dim{:e}([:p, :q]))))
    r2 = Core.eval(mod, :(Model(@equations begin
        @parameters begin
            w[d, e] = data(parents, :w), [unit = NoUnits]
        end
        @variables begin
            s(t), [unit = NoUnits]
        end
        s ~ sum_over(w(t), (d, e))
    end; time = 0:1:2, time_unit = u"s", inputs = (; parents = ()))))
    wtab = joinpath(dir, "w.tab")
    open(wtab, "w") do io
        println(io, "Time\tw[P,a]\tw[Q,a]\tw[P,b]\tw[Q,b]")
        for t in 0:2
            println(io, t, "\t1\t2\t", 3 + t, "\t4")
        end
    end
    @test run_model(r2; inputs = (; parents = (series_file(wtab),)))[:s] == [10.0, 11.0, 12.0]
    # Vensim's keywords: the value held from the time before, or taken from the next
    r3 = Core.eval(mod, :(Model(@equations begin
        @parameters begin
            held = data(parents, :v; method = :hold_backward), [unit = NoUnits]
            next = data(parents, :v; method = :look_forward), [unit = NoUnits]
        end
        @variables begin
            h(t), [unit = NoUnits]
            n(t), [unit = NoUnits]
        end
        h ~ held(t)
        n ~ next(t)
    end; time = 0:0.5:2, time_unit = u"s", inputs = (; parents = ()))))
    vtab = joinpath(dir, "v.tab")
    open(vtab, "w") do io
        println(io, "Time\tv")
        foreach(t -> println(io, t, "\t", 10t), 0:2)
    end
    r3r = run_model(r3; inputs = (; parents = (series_file(vtab),)))
    @test r3r[:h] == [0.0, 0.0, 10.0, 10.0, 20.0]
    @test r3r[:n] == [0.0, 10.0, 10.0, 20.0, 20.0]
end

@testset "DSL: a model precompiled in a package" begin
    # a package that builds the teacup model when it's precompiled; a second
    # Julia session loads it built and compiled: no Model call in that session
    dir = mktempdir()
    pkg = joinpath(dir, "Cup")
    mkpath(joinpath(pkg, "src"))
    cp(joinpath(@__DIR__, "dsl", "teacup.jl"), joinpath(pkg, "teacup.jl"))
    write(joinpath(pkg, "Project.toml"), """
        name = "Cup"
        uuid = "8c0c3e3a-6a64-4e0e-9a51-3f2c1b0d9e7f"
        [deps]
        PySD = "$(Base.PkgId(PySD).uuid)"
        """)
    write(joinpath(pkg, "src", "Cup.jl"), """
        module Cup
        using PySD
        @precompile_model model = include("../teacup.jl")
        end
        """)
    env = joinpath(dir, "env")
    # (Julia sessions of their own, with Julia's usual load path, not the tests')
    function julia(code)
        cmd = addenv(`$(Base.julia_cmd()) --startup-file=no --project=$env -e $code`,
                     "JULIA_LOAD_PATH" => "@:@stdlib", "JULIA_PROJECT" => nothing)
        out = IOBuffer()
        ok = success(pipeline(cmd; stdout = out, stderr = out))
        text = String(take!(out))
        ok || error("julia -e $code failed:\n$text")
        return last(split(chomp(text), '\n'))
    end
    julia("using Pkg; Pkg.develop([PackageSpec(path = $(repr(pkgdir(PySD)))), PackageSpec(path = $(repr(pkg)))])")
    check = "using Cup, PySD; print(PySD._MODELS[], \" \", run_model(Cup.model)[:teacup_temperature][end])"
    built = julia(check)                  # precompiles Cup: builds the model there
    loaded = julia(check)                 # loads it
    expected = run_model(_dsl("teacup"))[:teacup_temperature][end]
    @test loaded == "0 $expected"
    @test endswith(built, " $expected")
end

@testset "DSL: LaTeX of the equations" begin
    @eval using Latexify
    m = _dsl("teacup")
    tex = Base.invokelatest(pysd_export_latex, m)
    @test occursin("\\section*{teacup}", tex)                       # the set's file
    @test occursin("\\frac{d\\,\\mathit{teacup\\_temperature}}{dt}", tex)
    @test occursin("\\mathit{teacup\\_temperature}(t_0)", tex)
    @test occursin("Name & Unit & Description", tex) && occursin("Teacup temperature", tex)
    arrays = _dsl("arrays")
    tex = Base.invokelatest(pysd_export_latex, arrays)
    @test occursin("\\sum_{", tex)
    file = joinpath(mktempdir(), "arrays.tex")
    Base.invokelatest(pysd_export_latex, arrays; filename = file)
    @test startswith(read(file, String), "\\documentclass")
end

@testset "DSL: compiling less (guards of what keeps large models fast to build and run)" begin
    # broadcasting DimArrays in the parameters' code: as plain arrays, the same
    # values as DimensionalData's broadcast_dims, in its order of dimensions
    a, b, c = Dim{:a}([:x, :y]), Dim{:b}([:p, :q, :r]), Dim{:c}([:u])
    A = DimArray([1.0 2.0 3.0; 4.0 5.0 6.0], (a, b))
    B = DimArray([10.0, 20.0, 30.0], b)
    C = DimArray(reshape([0.5, 1.5], 1, 2), (c, a))
    for args in ((A, B), (B, A), (A, C), (C, B, A))
        expected = broadcast_dims(+, args...)
        got = PySD._bc(+, args...)
        @test got == expected && dims(got) == dims(expected)
    end
    @test PySD._bc(*, A, 2) == A .* 2 && PySD._bc(-, 1, B) == 1 .- B          # numbers among them
    @test PySD._bc(*, A, A) == A .* A                                          # the same dimensions
    @test PySD._bc(+, 1, 2) == 3                                               # no arrays at all
    zero_d = DimArray(fill(2.0), ())
    @test PySD._bc(+, zero_d, zero_d) == 4.0
    @test_throws DimensionMismatch PySD._bc(+, A, DimArray([1.0, 2.0], Dim{:a}([:x, :z])))
    @test_throws DimensionMismatch PySD._laid_out(A, Any[b])
    # repeated over the dimensions it hasn't, in the order given
    @test PySD._align(B, (a, b)) == DimArray([10.0 20.0 30.0; 10.0 20.0 30.0], (a, b))
    @test PySD._align(A, (b, a)) == permutedims(A, (b, a))

    # the same equation over other names is one function: arguments and locals
    # renamed in order, keywords and fields of named tuples as they are
    e1 = PySD._canonical((:u, :v3), Base.remove_linenums!(:(begin v5 = f(v3; init = v3); return (v5 = v5,) end)))
    e2 = PySD._canonical((:u, :v4), Base.remove_linenums!(:(begin v7 = f(v4; init = v4); return (v5 = v7,) end)))
    @test e1 == e2
    args, body = e1
    @test args == (Symbol("#1"), Symbol("#2"))
    @test occursin("init = ", string(body)) && occursin("(v5 = ", string(body))

    # the parameters' code: a try block per name, no closures (Julia lowers a
    # function with thousands of closures in minutes)
    m = _dsl("arrays")
    order = filter(v -> v.kind in (:parameter, :constant), m.vars)
    code = PySD._params_code(order, m.env, :julia)
    closures(x) = x isa Expr ? (x.head === :-> ? 1 : 0) + sum(closures, x.args; init = 0) : 0
    @test closures(code) == 0
    # a parameter's error names it
    msg = _build("""@parameters begin
                        p1[d] = [1.0, 2.0], [unit = NoUnits]
                    end
                    @variables begin
                        x(t)[d], [unit = NoUnits]
                    end
                    x ~ p1 .* t""")
    @test occursin("`p1`: values of size (2,)", msg)
end

@testset "DSL: Julia's sum, prod, maximum and minimum of a whole array" begin
    mod = Module()
    Core.eval(mod, :(using PySD, DimensionalData))
    Core.eval(mod, quote
        const a = Dim{:a}([:a1, :a2, :a3])
        const b = Dim{:b}([:b1, :b2])
        reductions = @equations begin
            @parameters begin
                x[a, b] = [1.0 2.0; 3.0 4.0; 5.0 6.0], [unit = NoUnits]
                w[a] = [1.0, 0.0, 2.0], [unit = NoUnits]
            end
            @variables begin
                s(t), [unit = NoUnits]
                s_over(t), [unit = NoUnits]
                p(t), [unit = NoUnits]
                hi(t), [unit = NoUnits]
                lo(t), [unit = NoUnits]
                weighted(t), [unit = NoUnits]
                scalar(t), [unit = NoUnits]
                grown(t)[a, b], [unit = NoUnits]
            end
            s ~ sum(x)
            s_over ~ sum_over(sum_over(x, a), b)
            p ~ prod(x)
            hi ~ maximum(x .* w)
            lo ~ minimum(x .* w)
            weighted ~ sum(x .* w) / sum(w)       # of an expression, with dimensions of its own
            scalar ~ sum(2.0)                     # a number: Julia's sum, as before
            ∂t(grown) ~ x ./ sum(x)
            grown(t₀) ~ zeros(3, 2)
        end
    end)
    for numerics in (:julia, :python)
        m = Core.eval(mod, :(Model(reductions; time = 0:1:2, time_unit = u"s", numerics = $(QuoteNode(numerics)))))
        r = run_model(m)
        @test r[:s][end] == 21.0 == r[:s_over][end]
        @test r[:p][end] == 720.0
        @test r[:hi][end] == 12.0 && r[:lo][end] == 0.0
        @test r[:weighted][end] ≈ (1 + 2 + 0 + 0 + 10 + 12) / 3
        @test r[:scalar][end] == 2.0
        @test parent(r[:grown][end]) ≈ 2 .* [1.0 2.0; 3.0 4.0; 5.0 6.0] ./ 21
    end
end

@testset "DSL: the functions for equations with names of their own are exported" begin
    for f in (:piecewise_linear, :sum_over, :prod_over, :maximum_over, :minimum_over)
        @test f in names(PySD)
    end
    # usable outside @equations: a lookup built by code, then given to a parameter
    points = [0.0 => 1.0, 10.0 => 3.0]
    lk = piecewise_linear(points...)
    @test lk(5.0) == 2.0
    @test sum_over(DimArray([1.0 2.0; 3.0 4.0], (Dim{:a}([:x, :y]), Dim{:b}([:u, :v]))), Dim{:a}) == DimArray([4.0, 6.0], Dim{:b}([:u, :v]))
end

@testset "DSL: ∂t(y) of an auxiliary, by the chain rule" begin
    mod = Module()
    Core.eval(mod, :(using PySD, DimensionalData))
    Core.eval(mod, quote
        const r = Dim{:r}([:north, :south])
        rates = @equations begin
            @parameters begin
                k = 0.1, [unit = NoUnits]
                a[r] = [1.0, 2.0], [unit = NoUnits]
                M[r, r] = [0.0 0.5; 0.25 0.0], [unit = NoUnits]
            end
            @variables begin
                x(t), [unit = u"m"]
                y(t), [unit = u"m^2"]
                z(t)[r], [unit = NoUnits]
                w(t)[r], [unit = NoUnits]
                total(t), [unit = NoUnits]
                q(t), [unit = NoUnits]
                dx(t), [unit = u"m/s"]
                dy(t), [unit = u"m^2/s"]
                dz(t)[r], [unit = NoUnits]
                dw(t)[r], [unit = NoUnits]
                dtotal(t), [unit = NoUnits]
                dq(t), [unit = NoUnits]
                dpart(t), [unit = NoUnits]
                grow(t), [unit = NoUnits]
            end
            ∂t(x) ~ k * x
            x(t₀) ~ 1
            y ~ x^2 + 3t              # ∂t(y) = 2 x ∂t(x) + 3
            z ~ a .* exp.(x) ./ (1 + t)
            w ~ M * z                 # a matrix product
            total ~ sum_over(z, r)
            q ~ max(x, 1.5) + ifelse(t > 2, log(x), 0.0) + sqrt(x) * x(t₀)
            dx ~ ∂t(x)                # of a stock: its rate
            dy ~ ∂t(y)
            dz ~ ∂t(z)
            dw ~ ∂t(w)
            dtotal ~ ∂t(total)
            dq ~ ∂t(q)
            dpart ~ ∂t(z)[r = At(:south)]
            ∂t(grow) ~ grow * ∂t(y) / y   # a rate from a rate: grows as y
            grow(t₀) ~ 1
        end
    end)
    m = Core.eval(mod, :(Model(rates; time = 0:0.01:4, time_unit = u"s")))
    res = run_model(m)
    for (i, t) in enumerate(res.time)
        x = res[:x][i]
        dx = 0.1x
        @test res[:dx][i] ≈ dx
        @test res[:dy][i] ≈ 2x * dx + 3
        z = [1.0, 2.0] .* exp(x) ./ (1 + t)
        dz = [1.0, 2.0] .* (exp(x) * dx ./ (1 + t) .- exp(x) ./ (1 + t)^2)
        @test parent(res[:dz][i]) ≈ dz
        @test parent(res[:dw][i]) ≈ [0.0 0.5; 0.25 0.0] * dz
        @test res[:dtotal][i] ≈ sum(dz)
        @test res[:dpart][i] ≈ dz[2]
        @test res[:dq][i] ≈ (x >= 1.5 ? dx : 0.0) + (t > 2 ? dx / x : 0.0) + dx / (2sqrt(x))
    end
    # the hidden auxiliary is in the results
    @test res[Symbol("∂t(y)")] == res[:dy]
    # Euler: grow follows y up to the steps' error (∂t(grow) / grow = ∂t(y) / y)
    @test res[:grow][end] ≈ res[:y][end] / res[:y][1] rtol = 0.01

    # its unit: the variable's per time unit, and the units add up
    units = _build("""@parameters begin
                          k = 0.1, [unit = u"s^-1"]
                      end
                      @variables begin
                          x(t), [unit = u"m"]
                          a(t), [unit = u"m^2"]
                          v(t), [unit = u"m^2/s"]
                      end
                      ∂t(x) ~ k * x
                      x(t₀) ~ 1
                      a ~ x^2
                      v ~ ∂t(a)""")
    vs = variables(units)
    @test vs.unit[findfirst(==(Symbol("∂t(a)")), vs.name)] == "m^2 s^-1"
    @test isempty(check_units(units))
    # a second derivative: of the stock's rate
    acc = _build("""@variables begin
                        x(t), [unit = NoUnits]
                        a(t), [unit = NoUnits]
                    end
                    ∂t(x) ~ t^2
                    x(t₀) ~ 0
                    a ~ ∂t(∂t(x))""")
    @test run_model(acc)[:a] ≈ 2 .* (0:1:10)

    # what it can't differentiate, it says
    err(body) = (e = _build(body); e isa Model ? "" : e)
    @test occursin("doesn't change with time", err("""@parameters begin
                                                          k = 1, [unit = NoUnits]
                                                      end
                                                      @variables begin
                                                          y(t), [unit = NoUnits]
                                                      end
                                                      y ~ ∂t(k)"""))
    @test occursin("not supported yet", err("""@variables begin
                                                   x(t), [unit = NoUnits]
                                                   s(t), [unit = NoUnits]
                                                   y(t), [unit = NoUnits]
                                               end
                                               x ~ t
                                               s ~ smooth(x, 2)
                                               y ~ ∂t(s)"""))
    @test occursin("a loop through ∂t", err("""@variables begin
                                                   x(t), [unit = NoUnits]
                                                   y(t), [unit = NoUnits]
                                               end
                                               x ~ t + y
                                               y ~ ∂t(x)"""))
    # the loop named, through an auxiliary and a stock's rate
    msg = err("""@variables begin
                     s(t), [unit = NoUnits]
                     a(t), [unit = NoUnits]
                     b(t), [unit = NoUnits]
                 end
                 ∂t(s) ~ b
                 s(t₀) ~ 0
                 a ~ s + t
                 b ~ ∂t(∂t(a))""")
    @test occursin("a loop through ∂t", msg) && occursin("`a` → `s` → `b` → `a`", msg)
    # high derivatives without a loop: no limit on the order (∂t(x) = t^9)
    ninth = _build("""@variables begin
                          x(t), [unit = NoUnits]
                          d9(t), [unit = NoUnits]
                      end
                      ∂t(x) ~ t^9
                      x(t₀) ~ 0
                      d9 ~ ∂t(∂t(∂t(∂t(∂t(∂t(∂t(∂t(∂t(x)))))))))""")
    @test run_model(ninth)[:d9] ≈ 362880 .* (0:1:10)
end

# functions with no rule of their own: ForwardDiff, or a method by hand
ramp_up(t, start, slope) = max(t - start, 0.0) * slope
const _HAND_CALLS = Ref(0)
hand(t, k) = k * t^3
function PySD.partial_derivative(::typeof(hand), i, t, k)
    _HAND_CALLS[] += 1
    return i == 1 ? 3k * t^2 : t^3
end

@testset "DSL: ∂t(y) through any function: by ForwardDiff, or a method by hand" begin
    mod = Module()
    Core.eval(mod, :(using PySD, DimensionalData))
    Core.eval(mod, :(ramp_up = $ramp_up; hand = $hand))
    Core.eval(mod, quote
        const r = Dim{:r}([:a, :b])
        fns = @equations begin
            @parameters begin
                k = 0.5, [unit = NoUnits]
                start = 1.1, [unit = NoUnits]                   # not on a time step: no tie in max
                slopes[r] = [2.0, 3.0], [unit = NoUnits]
            end
            @variables begin
                x(t), [unit = NoUnits]
                y(t), [unit = NoUnits]
                z(t)[r], [unit = NoUnits]
                h(t), [unit = NoUnits]
                th(t), [unit = NoUnits]
                dy(t), [unit = NoUnits]
                dz(t)[r], [unit = NoUnits]
                dh(t), [unit = NoUnits]
                dth(t), [unit = NoUnits]
            end
            ∂t(x) ~ k * x
            x(t₀) ~ 1
            y ~ ramp_up(t, start, x)          # a function of time and of a stock
            z ~ ramp_up.(t, start, slopes)    # element by element
            h ~ hand(t, x)
            th ~ tanh(x)
            dy ~ ∂t(y)
            dz ~ ∂t(z)
            dh ~ ∂t(h)
            dth ~ ∂t(th)
        end
    end)
    m = Core.eval(mod, :(Model(fns; time = 0:0.25:3, time_unit = u"s")))
    _HAND_CALLS[] = 0
    res = run_model(m)
    @test _HAND_CALLS[] > 0               # the method by hand is the one used
    for (i, t) in enumerate(res.time)
        x = res[:x][i]
        dx = 0.5x
        @test res[:dy][i] ≈ (t > 1.1 ? x + (t - 1.1) * dx : 0.0)
        @test parent(res[:dz][i]) ≈ (t > 1.1 ? [2.0, 3.0] : [0.0, 0.0])
        @test res[:dh][i] ≈ 3x * t^2 + t^3 * dx
        @test res[:dth][i] ≈ (1 - tanh(x)^2) * dx
    end
end
