# write_mtk: models written as ModelingToolkit code (src/dsl/write_mtk.jl).
# The files are checked as text here. test/write_mtk_run.jl (the CI job
# "ModelingToolkit", in an environment of its own with ModelingToolkit and
# OrdinaryDiffEq) also runs each one and compares it with the model's own run.

using Test, PySD
using DimensionalData: DimensionalData

# the test models of test/dsl that write_mtk writes
const WRITE_MTK_MODELS = ["teacup", "smooth", "switches", "stepwise", "subscript_2d_arrays",
                          "subscript_transposition", "scaled", "subscripted_delays", "subscripted_smooth",
                          "subscripted_trend", "delay_fixed", "clock", "sample_if_true", "inverse"]

function _wmtk_module()
    mod = Module()
    Core.eval(mod, :(using PySD, DimensionalData))
    return mod
end
_wmtk_model(name) = Base.include(_wmtk_module(), joinpath(@__DIR__, "dsl", name * ".jl"))

# only when asked (write_mtk_run.jl): ModelingToolkit found through a stacked
# environment, with other versions of the packages, may compile for hours
want_mtk_run() = get(ENV, "PYSD_WRITE_MTK_RUN", "") == "1"
have_mtk_run() = all(p -> Base.find_package(p) !== nothing,
                     ("ModelingToolkit", "OrdinaryDiffEq", "OrdinaryDiffEqLowOrderRK", "NCDatasets"))

# a written file that parses: no error or incomplete expression
function _parses(text)
    ex = Meta.parseall(text)
    return !any(a -> a isa Expr && a.head in (:error, :incomplete), ex.args)
end

@testset "write_mtk: the code written" begin
    written = Dict{String,String}()
    for name in WRITE_MTK_MODELS
        m = _wmtk_model(name)
        f = write_mtk(m, mktempdir(); name)
        @test basename(f) == "$name.jl"
        text = read(f, String)
        written[name] = text
        @test _parses(text)
        # the layout of PySD's MTK backend: what reads those models finds it
        @test occursin("@named sys = System(eqs, t)", text) && occursin("sys = mtkcompile(sys)", text)
        @test occursin("\neqs = Equation[\n", text) && occursin("\nu0 = [\n", text)
        @test occursin("function run_model(", text) && occursin("const _dim_labels", text)
    end
    # units and descriptions as comments; parameters with their values; the switches see the ticks
    t = written["teacup"]
    @test occursin("# units: minute | Characteristic time\n@parameters characteristic_time = ", t)
    @test occursin("    # units: °F/minute | Heat loss to room\n", t)
    @test occursin("pysd_tick_time(_ticks, t)", written["switches"])
    # an operator: hidden stocks, rates from its own rates!
    s = written["smooth"]
    @test occursin("@variables _op3_s(t)[1:3] [irreducible = true]", s)
    @test occursin("D(_op3_s[2]) ~ (3 / adjustment_time) * (_op3_s[1] - _op3_s[2]),", s)
    @test occursin("@parameters initial_value = 5.0", s)
    # arrays: sizes, labels, comprehensions over the dimensions
    a = written["subscript_2d_arrays"]
    @test occursin(r"const N_ONE_DIMENSIONAL_SUBSCRIPT = 3", a)
    @test occursin(r"\[D\(stock_a\[_i0, _i1\]\) ~ inflow_a\[_i0, _i1\] for _i0 = 1:N_ONE_DIMENSIONAL_SUBSCRIPT, _i1 = 1:N_SECOND_DIMENSION_SUBSCRIPT\]\.\.\.,", a)
    @test occursin("\"one_dimensional_subscript\" => [", a)
    @test occursin("sum(", written["subscript_transposition"])
    # a stock kept non-negative, as the model's code
    @test occursin("D(level) ~ max(-1.0, -level / time_step),", written["stepwise"])
    # fixed delays and samples: read from the ticks' records, recorded at every tick
    d = written["delay_fixed"]
    @test occursin("pysd_fixed_delay(PySDRecord(_ticks, 1, ", d)
    @test occursin("const _ticked = ModelingToolkit.SymbolicIndexingInterface.observed(sys, [", d)
    @test occursin("pysd_record!(_ticks, 1, ", d)
    @test occursin("pysd_sampled(PySDRecord(_ticks, ", written["sample_if_true"])
    # the inverse of a matrix that changes with time: LinearAlgebra's, at every step
    i = written["inverse"]
    @test occursin("@register_array_symbolic _inv(A::AbstractMatrix) begin", i)
    @test occursin("[inv_ia[_i0, _i1] ~ (_inv(ia))[_i0, _i1] for _i0 = 1:N_A1, _i1 = 1:N_A]...,", i)
    @test !occursin("_inv", written["teacup"])

    # what isn't written yet: said so
    err(f) = (e = try f(); nothing catch e; e end; e isa ArgumentError ? e.msg : e)
    @test occursin("random draws", err(() -> write_mtk(_wmtk_model("random"), mktempdir())))
    @test occursin("`previous`", err(() -> write_mtk(_wmtk_model("arrays"), mktempdir())))
    unnamed = Core.eval(_wmtk_module(), quote
        const a = Dim{:a}([:x, :y]); const a1 = Dim{:a1}([:x, :y])
        Model(@equations(begin
            @parameters m[a, a1] = [0.1 0.2; 0.0 0.1], [unit = NoUnits]
            @variables begin
                s(t)[a], [unit = NoUnits]
                j(t)[a1, a], [unit = NoUnits]
            end
            ∂t(s) ~ sum_over(j, a1) .* 0.01u"s^-1"
            s(t₀) ~ 1
            j ~ inv(I - m .* s)
        end); time = 0:1:2, time_unit = u"s")
    end)
    @test occursin("name the matrix", err(() -> write_mtk(unnamed, mktempdir())))
    @test_throws ArgumentError write_mtk(_wmtk_model("teacup"), mktempdir(); name = "not a name")
end

if want_mtk_run() && have_mtk_run()
    @eval using ModelingToolkit, OrdinaryDiffEq, OrdinaryDiffEqLowOrderRK, NCDatasets
    @testset "write_mtk: the code runs as the model" begin
        for name in WRITE_MTK_MODELS
            m = _wmtk_model(name)
            r = run_model(m)
            f = write_mtk(m, mktempdir(); name)
            mod = Module()
            Core.eval(mod, :(include(f) = Base.include($mod, f)))
            Base.include(mod, f)
            sol = Base.invokelatest(() -> getglobal(mod, :run_model)())
            worst = 0.0
            for v in m.vars
                v.kind in (:stock, :aux) || continue
                x = Base.invokelatest(getglobal, mod, PySD._mtk_name(v.name))
                A, B = Base.invokelatest(getindex, sol, x), r[v.name]
                @test length(A) == length(B)
                for k in 1:min(length(A), length(B))
                    a, b = Float64.(collect(A[k])), Float64.(collect(B[k]))
                    worst = max(worst, maximum(abs.(a .- b) ./ max.(1.0, abs.(b))))
                end
            end
            @test worst < 1e-12
        end
    end
end
