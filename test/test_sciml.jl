# Models written with @equations, run with SciML's solvers (ext/PySDSciMLBaseExt.jl).
using OrdinaryDiffEqLowOrderRK: Euler, BS3, RK4
using SciMLBase: ODEProblem, solve

_close(a::Number, b::Number) = isapprox(a, b; rtol = 1e-10, atol = 1e-12)
_close(a::AbstractArray, b::AbstractArray) = size(a) == size(b) && all(_close(x, y) for (x, y) in zip(a, b))

@testset "DSL: SciML solvers" begin
    # Euler's steps of Δt are Vensim's: the same values as run_model's
    for name in ("teacup", "arrays", "subscripted_delays", "sample_if_true")
        m = _dsl(name)
        own, sciml = run_model(m), run_model(m, Euler())
        @test sciml.time ≈ own.time
        @test all(k -> _close(own[k], sciml[k]), keys(own))
    end
    # an adaptive solver solves the ODE itself: the teacup's exponential cooling
    m = _dsl("teacup")
    r = run_model(m, BS3(); abstol = 1e-10, reltol = 1e-10)
    @test r[:teacup_temperature] ≈ 70 .+ 110 .* exp.(-r.time ./ 10) rtol = 1e-7
    # parameters and inputs as run_model's; derivatives through the solver
    final(R) = run_model(m, Euler(); params = (; room_temperature = R))[:teacup_temperature][end]
    @test final(60.0) ≈ run_model(m; params = (; room_temperature = 60.0))[:teacup_temperature][end]
    @test derivative(final, 70.0) ≈ 1 - (1 - 0.125 / 10)^240 rtol = 1e-10
    # the problem itself, for what run_model doesn't do (callbacks, ensembles, …)
    prob = ODEProblem(m; params = (; characteristic_time = 5))
    sol = solve(prob, Euler(); dt = 0.125)
    res = Results(m, sol)
    @test res[:teacup_temperature][end] ≈ run_model(m; params = (; characteristic_time = 5))[:teacup_temperature][end]
    @test res[:characteristic_time] == 5
    # time settings that change during the run: only run_model steps through them
    changing = _build("""@variables begin
                             x(t), [unit = u"s"]
                             stop(t), [unit = u"s"]
                         end
                         ∂t(x) ~ 1
                         x(t₀) ~ 0
                         stop ~ ifelse(x >= 3, t, 100)"""; time = "time = (0, :stop), dt = 1")
    @test_throws "change during the run" ODEProblem(changing)
    @test_logs run_model(_dsl("sample_if_true"), Euler())
end

@testset "DSL: fixed delays and samples with SciML solvers" begin
    # Euler's steps of Δt: the same values as run_model's, to the last digit
    m = _dsl("delay_fixed")
    own = run_model(m)
    sciml = @test_logs run_model(m, Euler())
    @test all(k -> own[k] == sciml[k], keys(own))
    s = _dsl("sample_if_true")
    own = run_model(s)
    sciml = run_model(s, Euler())
    @test all(k -> own[k] == sciml[k], keys(own))
    # they move at the model's ticks, whatever the solver: inputs of time
    # alone give exactly run_model's values under any solver, at any step
    for (alg, kw) in ((BS3(), (;)), (RK4(), (;)), (Euler(), (; dt = m.dt / 2)))
        for model in (m, s)
            own, other = run_model(model), run_model(model, alg; kw...)
            @test other.time == own.time
            @test all(k -> other[k] == own[k], keys(own))
        end
    end
    # a solution read afterwards: at the ticks, run_model's values; between, the last tick's
    sol = solve(ODEProblem(m), BS3(); saveat = [3.0, 3.5, 4.0])
    @test Results(m, sol)[:df1] == [4.0, 4.0, 9.0]                # time_squared(t - 1)
end

@testset "DSL: stocks around fixed delays and samples, with any solver" begin
    # Δt = 0.5: a stock fed by a fixed delay, a capital that a sample spends from
    c = _dsl("clock")
    own = run_model(c)
    @test all(k -> run_model(c, Euler())[k] == own[k], keys(own))
    # finer or better steps converge on one answer (the model with ticks every Δt)
    exact = run_model(c, BS3(); reltol = 1e-11, abstol = 1e-13)
    @test exact[:arrivals] == own[:arrivals]                 # the delay: still whole ticks
    @test run_model(c, RK4(); reltol = 1e-11, abstol = 1e-13)[:capital] ≈ exact[:capital] rtol = 1e-8
    err(r) = maximum(abs, r[:stock] .- exact[:stock]) + maximum(abs, r[:capital] .- exact[:capital])
    errs = [err(run_model(c, Euler(); dt = c.dt / k)) for k in (1, 2, 4, 8)]
    @test issorted(errs; rev = true) && errs[end] < errs[1] / 4
    @test err(run_model(c, RK4(); adaptive = false)) < errs[end]
    # the stock at 3.5, a step after the delayed orders arrive
    @test exact[:stock][findfirst(==(3.5), exact.time)] ≈ 0.4424 atol = 1e-4
end

@testset "DSL: switches on the time, and equations written for steps of Δt" begin
    # a step and a pulse at ticks: the solver stops there, and a step ending at
    # a tick sees the time before it, so their stocks are exact
    w = _dsl("switches")
    for (alg, kw) in ((RK4(), (; adaptive = false)), (BS3(), (;)), (Euler(), (; dt = w.dt / 2)))
        r = @test_logs run_model(w, alg; kw...)
        @test r[:stepped][end] ≈ 2.0 atol = 1e-12
        @test r[:pulsed][end] ≈ 1.0 atol = 1e-12
    end
    # only the switches see the time before the tick: the rest of the
    # equations the time itself, so RK4 integrates t exactly (x = t^2 / 2), and
    # the step at t = 4 turns on at the tick
    both = Model(@equations begin
        @variables begin
            x(t), [unit = NoUnits]
            y(t), [unit = NoUnits]
        end
        ∂t(x) ~ t
        x(t₀) ~ 0
        ∂t(y) ~ ifelse(t >= 4, 1.0, 0.0)
        y(t₀) ~ 0
    end; time = 0:1:10, time_unit = u"s")
    r = run_model(both, RK4(); adaptive = false)
    @test r[:x] ≈ r.time .^ 2 ./ 2 rtol = 1e-14
    @test r[:y] ≈ max.(r.time .- 4, 0) atol = 1e-14
    # which uses of the time are switches: calls, broadcasts, chained
    # comparisons; not a function passed to another one
    sw = Expr(:call, PySD._switch_time, :(p.clock), :t)
    @test PySD._left_switches(:(t >= 4)) == Expr(:call, :>=, sw, 4)
    @test PySD._left_switches(:(t .>= x)) == Expr(:call, :.>=, sw, :x)
    @test PySD._left_switches(Expr(:call, PySD._bc, >=, :t, :x)) == Expr(:call, PySD._bc, >=, sw, :x)
    @test PySD._left_switches(:(1 < t <= 5)) == Expr(:comparison, 1, :<, sw, :<=, 5)
    @test PySD._left_switches(:(floor(t) + t)) == Expr(:call, :+, Expr(:call, :floor, sw), :t)
    @test PySD._left_switches(:(apply(round, t))) == :(apply(round, t))
    @test PySD._left_switches(:((>=).(t, x))) == Expr(:., :>=, Expr(:tuple, sw, :x))
    @test PySD._left_switches(:(pysd_step(t, 1, 4) * t)) == Expr(:call, :*, Expr(:call, :pysd_step, sw, 1, 4), :t)
    # a switch on an array of start times, at ticks: exact too
    r = Dim{:r}([:a, :b])
    starts = Model(@equations begin
        @parameters begin
            start[r] = [2.0, 3.0], [unit = NoUnits]
        end
        @variables begin
            y(t)[r], [unit = NoUnits]
        end
        ∂t(y) ~ (t .>= start) .* 1.0
        y(t₀) ~ 0.0
    end; time = 0:1:10, time_unit = u"s")
    ys = run_model(starts, RK4(); adaptive = false)[:y]
    @test parent(ys[end]) ≈ [8.0, 7.0] atol = 1e-14
    c = PySD.Clock(0.0, 1.0)
    @test PySD._switch_time(c, 2.5) == 2.5
    c.left = 2.99999
    @test PySD._switch_time(c, 3.0) == 2.99999

    # what can't be made exact is named in a warning, but not for Vensim's Euler steps
    s = _dsl("stepwise")
    @test_logs run_model(s, Euler())
    @test_logs (:warn, r"Δt as a value") match_mode = :any run_model(s, RK4())
    names = Base.get_extension(PySD, :PySDSciMLBaseExt)._stepwise(s).names
    @test Set(names.dt) == Set([:year_met, :drained])        # not slope: of the time alone
    @test names.equals == [:year_met] && names.nonnegative == [:level]
end

@testset "DSL: RANDOM, one draw per tick, the same with any solver" begin
    m = _dsl("random")
    r = run_model(m)
    @test run_model(m)[:u] == r[:u]                                   # the same in every run
    @test all(2 .<= r[:u] .< 3) && length(unique(r[:u])) == length(r[:u])
    @test all(-1 .<= r[:z] .<= 1) && all(1 .<= r[:waits] .<= 5) && all(0 .<= r[:fraction] .< 1)
    @test all(n[1] != n[2] for n in r[:noise])                        # a draw per element
    @test r[:noise][1][1] != r[:u][1] - 2                             # each call draws on its own
    # held between ticks, so a stock of a draw is the same with any solver
    for (alg, kw) in ((Euler(), (; dt = m.dt / 2)), (RK4(), (;)), (BS3(), (;)))
        other = run_model(m, alg; kw...)
        @test other[:u] == r[:u] && other[:noise] == r[:noise]
        @test other[:stock] ≈ r[:stock] rtol = 1e-12
    end
end
