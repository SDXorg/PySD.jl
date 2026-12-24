# A run step by step (src/dsl/stepping.jl): CommonSolve's init, step!, solve!
# and solve; reading and setting names between steps.

# the same values: the times, and every stock and auxiliary at each
_changing_names(m) = [v.name for v in PySD._shown(m.vars)]
_same(a::Results, b::Results; skip = ()) =
    a.time == b.time && all(k -> k in skip || isequal(a[k], b[k]), _changing_names(a.model))

# stepped one step at a time to the end
function _stepped(m; kw...)
    sim = init(m; kw...)
    for _ in sim end
    return results(sim)
end

# a stock drained at a rate k (as in the docstrings)
const _DRAIN = """@parameters begin
                      k = 0.5, [unit = u"1/s"]
                  end
                  @variables begin
                      x(t), [unit = u"m"]
                      outflow(t), [unit = u"m/s"]
                  end
                  outflow ~ k * x
                  ∂t(x) ~ -outflow
                  x(t₀) ~ 100"""

@testset "Stepping: init, step!, solve!, solve" begin
    m = _build(_DRAIN; time = "time = 0:0.5:4")
    sim = init(m)
    @test sim isa Simulation
    @test sim.t == 0.0 && sim.dt == 0.5 && sim.model === m
    @test sim.u == [100.0] && sim.p.par isa NamedTuple
    @test :t in propertynames(sim) && :steps in propertynames(sim, true)
    @test occursin("0 steps taken of 8", sprint(show, sim))
    @test sim[:x] == 100 && sim[:outflow] == 50 && sim["k"] == 0.5
    @test haskey(sim, :x) && haskey(sim, "outflow") && !haskey(sim, :nothing_here)
    @test Set(keys(sim)) == Set([:k, :x, :outflow])
    @test_throws KeyError sim[:nothing_here]
    # one step of Δt, as run_model's
    @test step!(sim) === sim
    @test sim.t == 0.5 && sim[:x] == 100 - 0.5 * 50
    # by a time: to t + dt or beyond, or exactly there
    step!(sim, 0.7)
    @test sim.t == 1.5
    step!(sim, 1.0, true)
    @test sim.t == 2.5
    step!(sim, 0.0)
    @test sim.t == 2.5
    @test_throws "not a whole number of steps" step!(sim, 0.7, true)
    @test_throws "past the run's end" step!(sim, 2.0)
    @test sim.t == 2.5                                   # nothing stepped
    @test_throws "dt is a time to advance" step!(sim, -1.0)
    @test_throws "dt is a time to advance" step!(sim, Inf)
    step!(sim, 1.5, true)
    @test sim.t == 4.0
    @test_throws "the run has ended at t = 4.0" step!(sim)
    @test iterate(sim) === nothing
    # what was saved: the same as run_model's
    full = run_model(m)
    @test _same(results(sim), full)
    @test _same(solve!(sim), full)                        # already at the end
    @test _same(solve(m), full)
    @test _same(solve!(init(m)), full)
    @test solve(m; params = (; k = 0.2))[:x] == run_model(m; params = (; k = 0.2))[:x]
    # results so far: a copy, which later steps don't change
    sim = init(m)
    r0 = results(sim)
    @test r0.time == [0.0] && r0[:x] == [100.0]
    step!(sim, 1.0)
    r1 = results(sim)
    @test r1.time == [0.0, 0.5, 1.0] && r1[:x] == full[:x][1:3]
    @test r0.time == [0.0]
    @test r1[:k] == 0.5
    # iterating steps to the end, one step at a time
    sim = init(m)
    @test count(_ -> true, sim) == 8
    @test Base.IteratorSize(typeof(sim)) == Base.SizeUnknown() && eltype(typeof(sim)) == typeof(sim)
    # check_units as run_model's
    bad = _dsl("units")
    @test_throws ErrorException init(bad; check_units = true)
    @test (@test_logs (:warn,) match_mode = :any init(bad; check_units = :warn)) isa Simulation
end

@testset "Stepping: exactly run_model's values" begin
    for name in ("teacup", "arrays", "clock", "delay_fixed", "random", "sample_if_true", "scaled",
                 "stepwise", "smooth", "subscripted_delays", "subscripted_trend", "subscripted_smooth",
                 "switches", "units", "subscript_2d_arrays", "subscript_transposition")
        m = _dsl(name)
        full = run_model(m)
        @test _same(solve(m), full)
        @test _same(_stepped(m), full)
        # by times of several steps, and by times that aren't steps
        sim = init(m)
        if m.tf - m.t0 >= 5 * m.dt
            step!(sim, 3 * m.dt, true)
            step!(sim, 1.5 * m.dt)
            @test sim.t ≈ m.t0 + 5 * m.dt
        end
        solve!(sim)
        @test _same(results(sim), full)
    end
    # components and connections, and Python's numerics
    mod = _module()
    Base.include(mod, joinpath(@__DIR__, "dsl", "beer_game.jl"))
    beer = mod.beer_game()
    @test _same(_stepped(beer), run_model(beer))
    Base.include(mod, joinpath(@__DIR__, "dsl", "numerics.jl"))
    for numerics in (:julia, :python)
        nm = Model(mod.numerics_example; time = 0:0.5:1, time_unit = u"s", numerics)
        @test _same(_stepped(nm), run_model(nm))
    end
    # parameters given to init, as to run_model
    sm = _dsl("smooth")
    @test _same(_stepped(sm; params = (; adjustment_time = 3)), run_model(sm; params = (; adjustment_time = 3)))
    # Excel inputs
    if HAS_TEST_MODELS
        for (model, folder) in [("get_xls_cellrange", "get_xls_cellrange"),
                                ("get_lookups_subscripted_args", "get_lookups_subscripted_args"),
                                ("vector_order", "vector_order")]
            mod = _module()
            Core.eval(mod, :(const INPUTS = $(joinpath(TEST_MODELS, folder))))
            m = Base.include(mod, joinpath(@__DIR__, "dsl", model * ".jl"))
            @test _same(_stepped(m), run_model(m))
        end
    end
    # saveat not a multiple of Δt, t₀ that isn't 0, Δt that isn't exact in binary
    for time in ("time = 0:0.25:3, saveat = 0.6", "time = 2:0.5:7, saveat = 2", "time = 0:0.1:1",
                 "time = 0:0.3:1", "time = 0:1:0", "time = 0:0.5:2, saveat = 5")
        m = _build(_DRAIN; time)
        full = run_model(m)
        @test _same(_stepped(m), full)
        @test _same(solve(m), full)
    end
    # a run of no steps: at its end from the start
    m0 = _build(_DRAIN; time = "time = 0:1:0")
    sim = init(m0)
    @test_throws "has ended" step!(sim)
    @test results(sim).time == [0.0]
    # Δt that isn't exact: t₀ + n·Δt, not added up, so the end is t_final's
    m = _build(_DRAIN; time = "time = 0:0.1:1")
    sim = init(m)
    step!(sim, 1.0, true)
    @test sim.t == 0.1 * 10 && results(sim).time == run_model(m).time
end

@testset "Stepping: time settings that change during the run" begin
    src = """@variables begin
                 x(t), [unit = u"s"]
                 stop(t), [unit = u"s"]
                 step(t), [unit = u"s"]
                 every(t), [unit = u"s"]
             end
             ∂t(x) ~ 1
             x(t₀) ~ 0
             stop ~ ifelse(x >= 3, t, 100)
             step ~ ifelse(t >= 1.5, 0.25, 0.5)
             every ~ ifelse(t >= 2, 0.5, 1)"""
    m = _build(src; time = "time = (0, :stop), dt = :step, saveat = :every")
    @test !isempty(m.changing)
    full = run_model(m)
    @test _same(solve(m), full)
    @test _same(_stepped(m), full)
    sim = init(m)
    @test sim.dt == 0.5
    @test occursin("0 steps taken)", sprint(show, sim))
    step!(sim, 1.5)
    @test sim.t == 1.5 && sim.dt == 0.25
    step!(sim, 0.5, true)
    @test sim.t == 2.0
    @test_throws "goes past t + dt" step!(sim, 0.1, true)
    @test sim.t == 2.0
    @test_throws "past the run's end" step!(sim, 50.0)
    @test sim.t == 3.0                         # stepped to the end, where it learned of it
    @test_throws "has ended at t = 3.0 (t_final = 3.0)" step!(sim)
    @test _same(results(sim), full)
    # a parameter that gives t_final: set during the run, the run ends there
    pm = _build("""@parameters begin
                       horizon = 10, [unit = u"s"]
                   end
                   @variables begin
                       x(t), [unit = u"s"]
                   end
                   ∂t(x) ~ 1
                   x(t₀) ~ 0"""; time = "time = (0, :horizon), dt = 1")
    sim = init(pm)
    step!(sim, 2.0)
    sim[:horizon] = 4
    @test solve!(sim).time == 0:4
    @test results(sim)[:horizon] == 4
end

# A model with every operator that remembers, fed by `xin`, an expression
# given as text: the same run, with `xin` switching at t = ts in the equations
# (run_model), or with a parameter set between two steps, must give the same
# values to the last digit.
function _memory_model(; xin, tau = "τ")
    _build("""@parameters begin
                  a1 = 1.0, [unit = NoUnits]
                  a2 = 4.0, [unit = NoUnits]
                  ts = 5.0, [unit = NoUnits]
                  τ = 2.0, [unit = NoUnits]
                  w[d] = [1.0, 2.0, 3.0], [unit = NoUnits]
              end
              @variables begin
                  c1, [unit = NoUnits]
                  xin(t), [unit = NoUnits]
                  tau_now(t), [unit = NoUnits]
                  sm(t), [unit = NoUnits]
                  smi(t), [unit = NoUnits]
                  sm3(t), [unit = NoUnits]
                  dl(t), [unit = NoUnits]
                  dl3(t), [unit = NoUnits]
                  dll(t), [unit = NoUnits]
                  tr(t), [unit = NoUnits]
                  sit(t), [unit = NoUnits]
                  fd(t), [unit = NoUnits]
                  fdp(t), [unit = NoUnits]
                  ini(t), [unit = NoUnits]
                  rnd(t), [unit = NoUnits]
                  s(t), [unit = NoUnits]
                  xarr(t)[d], [unit = NoUnits]
                  fdarr(t)[d], [unit = NoUnits]
                  smarr(t)[d], [unit = NoUnits]
                  sitarr(t)[d], [unit = NoUnits]
              end
              c1 ~ a1 * 1
              xin ~ $xin
              tau_now ~ $tau
              sm ~ smooth(xin, tau_now)
              smi ~ smooth(xin, tau_now; init = 0)
              sm3 ~ smooth(xin, tau_now; order = 3)
              dl ~ delay(xin, tau_now)
              dl3 ~ delay(xin, tau_now; order = 3)
              dll ~ delay(xin, tau_now; order = 3, lagged_times = true)
              tr ~ trend(xin, tau_now; init = 0)
              sit ~ sample_if_true(sin(t) > 0, xin; init = 0)
              fd ~ xin(t - 1.5; init = 0)
              fdp ~ a1(t - 2; init = 0)
              ini ~ xin(t₀)
              rnd ~ random_uniform(0, xin; seed = 3)
              ∂t(s) ~ xin
              s(t₀) ~ 0
              xarr ~ xin .* w
              fdarr ~ xarr(t - 1; init = 0)
              smarr ~ smooth(xarr, tau_now)
              sitarr ~ sample_if_true(sin(t) .> 0, xarr; init = w)"""; time = "time = 0:0.25:12")
end

@testset "Stepping: operators that remember, with values set during the run" begin
    never = (; ts = 1e9)
    # a parameter set at t = 5 (only it changes), against xin switching at t = 5
    m = _memory_model(; xin = "ifelse(t >= ts, a2, a1)")
    ref = run_model(m)
    sim = init(m; params = never)
    step!(sim, 5.0, true)
    sim[:a1] = 4                                     # a2's value: an Int, as Float64
    @test sim[:a1] === 4.0
    r = solve!(sim)
    # (fdp delays a1 itself, which the reference doesn't change)
    @test _same(r, ref; skip = (:fdp,))
    # (the value at t = 5 is the one the step from t = 5 used: the new one)
    @test r[:fdp][findfirst(==(7.0), r.time)] == 4.0 && r[:fdp][findfirst(==(6.75), r.time)] == 1.0
    @test r[:ini][end] == 1.0                        # INITIAL keeps the value at t₀
    # a parameter that a constant is computed from: the constant computed again
    m = _memory_model(; xin = "ifelse(t >= ts, a2, c1)")
    ref = run_model(m)
    sim = init(m; params = never)
    step!(sim, 5.0, true)
    sim[:a1] = 4.0
    @test sim[:c1] == 4.0
    @test _same(solve!(sim), ref; skip = (:fdp,))
    # the delay time of smooths, delays and trends, set during the run
    m = _memory_model(; xin = "1 + t", tau = "ifelse(t >= ts, 3.0, τ)")
    ref = run_model(m)
    sim = init(m; params = never)
    step!(sim, 5.0, true)
    sim[:τ] = 3.0
    @test _same(solve!(sim), ref)
    # random draws are a function of the seed and the step alone: two runs
    # set the same way give the same draws, and the same as one not stepped
    m = _memory_model(; xin = "a1")
    runs = map(1:2) do _
        sim = init(m)
        step!(sim, 3.0)
        sim[:a1] = 2.0
        solve!(sim)
    end
    @test _same(runs[1], runs[2])
    @test runs[1][:rnd][1:12] == run_model(m)[:rnd][1:12]                # before t = 3
    @test runs[1][:rnd][13:end] == 2 .* run_model(m)[:rnd][13:end]       # from t = 3: the same draws, scaled
end

@testset "Stepping: stocks set during the run" begin
    m = _memory_model(; xin = "s")
    sim = init(m)
    step!(sim, 5.0, true)
    before = (sm = sim[:sm], s = sim[:s], ini = sim[:ini])
    sim[:s] = 100
    @test sim[:s] == 100 && sim[:xin] == 100 && sim[:xarr] == DimArray([100.0, 200.0, 300.0], (PySD.Dim{:d}([:a, :b, :c]),))
    # the operators' own states go on: a smooth from where it was
    @test sim[:sm] == before.sm && sim[:ini] == before.ini
    step!(sim)
    @test sim[:sm] > before.sm
    # a fixed delay gives the stock's old values until its delay has passed
    r = solve!(sim)
    i(t) = findfirst(==(t), r.time)
    # (6 steps of 0.25: at 6.5, the value at 5, set before the step from 5 used it)
    @test r[:xin][i(5.0)] == 100.0
    @test r[:fd][i(6.25)] == r[:xin][i(4.75)] != 100.0 && r[:fd][i(6.5)] == 100.0
    # arrays: a stock of an array with dimensions
    am = _build("""@parameters begin
                       w[d] = [1.0, 2.0, 3.0], [unit = NoUnits]
                   end
                   @variables begin
                       x(t)[d], [unit = NoUnits]
                       y(t)[d], [unit = NoUnits]
                   end
                   ∂t(x) ~ w
                   x(t₀) ~ 0
                   y ~ 2 .* x"""; time = "time = 0:1:4")
    d = PySD.Dim{:d}([:a, :b, :c])
    sim = init(am)
    step!(sim)
    @test sim[:x] == DimArray([1.0, 2.0, 3.0], (d,))
    sim[:x] = DimArray([10.0, 20.0, 30.0], (d,))
    @test sim[:y] == DimArray([20.0, 40.0, 60.0], (d,))
    @test_throws "the elements of `d`" sim[:x] = DimArray([3.0, 1.0, 2.0], (PySD.Dim{:d}([:c, :a, :b]),))
    sim[:x] = [7.0, 8.0, 9.0]
    @test parent(sim[:x]) == [7.0, 8.0, 9.0]
    sim[:x] = 0
    @test parent(sim[:x]) == zeros(3)
    # one element: read, change, set back (what sim[name] gives is a copy)
    x = sim[:x]
    x[d = At(:b)] = 5.0
    @test sim[:x][d = At(:b)] == 0.0
    sim[:x] = x
    @test sim[:x][d = At(:b)] == 5.0
    # wrong dimensions, elements or sizes
    @test_throws "has no dimension `e`" sim[:x] = DimArray([1.0, 2.0], (PySD.Dim{:e}([:p, :q]),))
    @test_throws "the elements of `d`" sim[:x] = DimArray([1.0, 2.0, 3.0], (PySD.Dim{:d}([:a, :b, :z]),))
    @test_throws "of size (3,), not (2,)" sim[:x] = [1.0, 2.0]
    @test_throws "of size (3,), not (3, 1)" sim[:x] = ones(3, 1)
    @test_throws "takes a number or an array" sim[:x] = "three"
    @test_throws KeyError sim[:x2] = 1.0
    @test parent(sim[:x]) == [0.0, 5.0, 0.0]                             # unchanged by the errors
    # a number that isn't the run's
    @test_throws "doesn't convert" (sim[:x] = 1 + 2im)
    tm = _build(_DRAIN)
    sim = init(tm)
    @test_throws "has no dimensions: give it a number" sim[:x] = [1.0, 2.0]
    @test_throws "has no dimensions: give it a number" sim[:x] = DimArray([1.0], (PySD.Dim{:d}([:a]),))
    @test_throws "doesn't convert" sim[:x] = 1 + 2im
end

@testset "Stepping: parameters, inputs and data set during the run" begin
    d = PySD.Dim{:d}([:a, :b, :c])
    m = _build("""@parameters begin
                      k = 0.5, [unit = NoUnits]
                      w[d] = [1.0, 2.0, 3.0], [unit = NoUnits]
                      n = 2, [unit = NoUnits]
                      seed = 3, [unit = NoUnits]
                  end
                  @variables begin
                      twice_w[d], [unit = NoUnits]
                      x(t)[d], [unit = NoUnits]
                      y(t), [unit = NoUnits]
                      sm(t), [unit = NoUnits]
                      r(t), [unit = NoUnits]
                  end
                  twice_w ~ 2 .* w
                  ∂t(x) ~ twice_w .* k
                  x(t₀) ~ 0
                  y ~ sum_over(x, d)
                  sm ~ smooth(y, 1; order = n)
                  r ~ random_0_1(; seed = seed)""")
    sim = init(m)
    step!(sim)
    # an array parameter: the constants from it computed again
    sim[:w] = DimArray([1.0, 1.0, 1.0], (d,))
    @test sim[:w] == DimArray([1.0, 1.0, 1.0], (d,)) && sim[:twice_w] == DimArray([2.0, 2.0, 2.0], (d,))
    sim[:w] = [3.0, 2.0, 1.0]
    @test parent(sim[:twice_w]) == [6.0, 4.0, 2.0]
    sim[:w] = 0                                      # a number for every element
    @test parent(sim[:twice_w]) == zeros(3)
    w = sim[:w]                                      # a copy
    w[d = At(:a)] = 9.0
    @test sim[:w][d = At(:a)] == 0.0
    @test_throws "has no dimension `e`" sim[:w] = DimArray([1.0, 2.0], (PySD.Dim{:e}([:p, :q]),))
    @test_throws "values of size (2,) for dimensions of size (3,)" sim[:w] = [1.0, 2.0]
    @test parent(sim[:w]) == zeros(3)
    # a scalar parameter only it reads: the same value as a parameter given to init
    sim[:k] = 2
    @test sim[:k] === 2.0
    @test_throws "doesn't convert" sim[:k] = 1 + 2im
    # parameters that fix an operator's structure can't change
    @test_throws "`n` can't change during a run" sim[:n] = 3
    @test_throws "`seed` can't change during a run" sim[:seed] = 4
    # computed names: an error that says what they are computed from
    @test_throws "`y` is computed at every step from its equation: set what it is computed from instead (stocks: x)" sim[:y] = 1
    @test_throws "`twice_w` is computed once, when the run starts, from its equation: set what it is computed from instead (parameters: w)" sim[:twice_w] = 1
    @test_throws "`r` is computed at every step from its equation: set what it is computed from instead (parameters: seed)" sim[:r] = 1
    sm_err = try sim[:sm] = 1; "" catch e; sprint(showerror, e) end
    @test occursin("`sm` is computed at every step", sm_err)
    @test_throws KeyError sim[:nothing_here] = 1
    @test results(sim)[:k] == 2.0                    # parameters: the value set last

    # data series and the inputs they are read from (another model's run)
    w_src = _build("""@variables begin
                          x(t), [unit = u"m"]
                      end
                      ∂t(x) ~ 1
                      x(t₀) ~ 0"""; time = "time = 0:1:10")
    mod = _module()
    reader = Core.eval(mod, :(Model(@equations(begin
        @parameters begin
            xw = data(parents, :x), [unit = u"m"]
        end
        @variables begin
            z(t), [unit = u"m"]
        end
        z ~ 2 * xw(t)
    end); time = 0:1:10, time_unit = u"s", inputs = (; parents = ($(run_model(w_src)),)))))
    sim = init(reader)
    step!(sim, 3.0)
    @test sim[:z] == 6.0
    @test sim[:parents] isa Tuple
    sim[:xw] = 100                                   # a number: held from now on
    @test sim[:z] == 200.0
    step!(sim)
    @test sim[:z] == 200.0
    sim[:xw] = t -> t^2                              # a function of time
    @test sim[:z] == 2 * 16.0
    # a new input: what is read from it is read again (the parameters set stay set)
    sim2 = init(reader)
    step!(sim2, 2.0)
    other = run_model(w_src; params = (;))
    sim2[:parents] = (other,)
    @test sim2[:z] == 4.0
    w2 = _build("""@variables begin
                       x(t), [unit = u"m"]
                   end
                   ∂t(x) ~ 3
                   x(t₀) ~ 0"""; time = "time = 0:1:10")
    sim2[:parents] = (run_model(w2),)
    @test sim2[:z] == 12.0
    @test solve!(sim2)[:z][end] == 60.0
    @test sim[:parents] !== sim2[:parents]
    sim[:parents] = (run_model(w2),)                 # xw was set: it stays the function
    @test sim[:z] == 2 * 16.0
end
