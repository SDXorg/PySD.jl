# run_model(…; progress = true): the log records SciML's solvers write
using Base.CoreLogging: LogLevel, with_logger
using Test: TestLogger
using OrdinaryDiffEqLowOrderRK: Euler

# the progress records of a call, and its result
function progress_records(f)
    logger = TestLogger(min_level = LogLevel(-1))
    r = with_logger(f, logger)
    return filter(l -> haskey(l.kwargs, :progress), logger.logs), r
end
fractions(recs) = [l.kwargs[:progress] for l in recs if l.kwargs[:progress] != "done"]

@testset "DSL: progress of a run" begin
    m = _dsl("teacup")                          # 0:0.125:30, 240 steps
    recs, r = progress_records(() -> run_model(m; progress = true))
    @test r[:teacup_temperature] == run_model(m)[:teacup_temperature]
    @test all(l -> l.level == LogLevel(-1) && l.message == "PySD", recs)
    @test length(unique(l.id for l in recs)) == 1
    @test last(recs).kwargs[:progress] == "done"
    @test last(recs).kwargs[:message] == "t = 30.0"
    f = fractions(recs)
    @test first(f) == 0 && issorted(f) && all(x -> 0 <= x < 1, f)
    @test length(f) == 120                      # every 2 steps: about 1%
    @test recs[2].kwargs[:message] == "t = 0.25"
    # off by default; a name of one's own; another run, another id
    @test isempty(first(progress_records(() -> run_model(m))))
    named, _ = progress_records(() -> run_model(m; progress = true, progress_name = "teacup"))
    @test all(l -> l.message == "teacup", named)
    @test named[1].id != recs[1].id

    # time settings that change during the run: t_final read at every step
    vars = """@variables begin
                  final_time(t), [unit = u"s"]
                  time_step(t), [unit = u"s"]
                  x(t), [unit = u"s"]
              end
              final_time ~ ifelse(t < 5, 10, 50)
              time_step ~ ifelse(t < 4, 1, 0.5)"""
    m = _build(vars * "\n∂t(x) ~ 1\nx(t₀) ~ 0"; time = "time = (0, :final_time), dt = :time_step")
    recs, r = progress_records(() -> run_model(m; progress = true))
    @test r.time == run_model(m).time
    f = fractions(recs)
    @test length(f) == 4 + 92                   # steps of 1 to 4, then of 0.5 to 50
    @test f[1:4] == [0, 0.1, 0.2, 0.3]          # of 10
    @test f[5:7] == [0.4, 0.45, 0.1]            # t = 4 and 4.5 of 10, t = 5 of 50
    @test last(recs).kwargs[:message] == "t = 50.0"
    # t_final known only during the run: a record every step
    m = _build("""@variables begin
                      x(t), [unit = u"s"]
                      stop(t), [unit = u"s"]
                  end
                  ∂t(x) ~ 1
                  x(t₀) ~ 0
                  stop ~ ifelse(x >= 3, t, 100)"""; time = "time = (0, :stop), dt = 0.5")
    recs, r = progress_records(() -> run_model(m; progress = true))
    @test length(fractions(recs)) == length(r.time) - 1
    @test last(recs).kwargs[:progress] == "done"

    # a SciML solver's own records, named as run_model's
    m = _dsl("teacup")
    recs, r = progress_records(() -> run_model(m, Euler(); progress = true, progress_steps = 24))
    @test r[:teacup_temperature] ≈ run_model(m)[:teacup_temperature]
    @test all(l -> l.message == "PySD", recs)
    @test last(recs).kwargs[:progress] == "done"
    @test length(fractions(recs)) >= 10
    @test isempty(first(progress_records(() -> run_model(m, Euler()))))
end

@testset "DSL: progress of a run, as a function" begin
    m = _dsl("teacup")
    seen = Tuple{Float64,Float64}[]
    r = run_model(m; progress = (f, t) -> push!(seen, (f, t)))
    @test r[:teacup_temperature] == run_model(m)[:teacup_temperature]
    @test length(seen) == 121 && last(seen) == (1.0, 30.0) && seen[2] == (0.25 / 30, 0.25)
    @test issorted(first.(seen))
    # no log records then; what it throws stops the run
    recs, _ = progress_records(() -> run_model(m; progress = (f, t) -> nothing))
    @test isempty(recs)
    e = try run_model(m; progress = (f, t) -> t >= 10 && error("stop at $t")) catch e; e end
    @test e isa ErrorException && e.msg == "stop at 10.0"
    @test_throws ArgumentError run_model(m; progress = 1)
    @test_throws ArgumentError run_model(m, Euler(); progress = (f, t) -> nothing)
end
