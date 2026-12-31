# The write_mtk tests with ModelingToolkit: the written models run and give the
# model's results (test/test_write_mtk.jl). For an environment that has
# ModelingToolkit, OrdinaryDiffEq, OrdinaryDiffEqLowOrderRK and NCDatasets
# besides PySD (the CI job "ModelingToolkit"):
#
#     julia --project=<that environment> test/write_mtk_run.jl
ENV["PYSD_WRITE_MTK_RUN"] = "1"
include(joinpath(@__DIR__, "test_write_mtk.jl"))
have_mtk_run() || error("write_mtk_run.jl needs ModelingToolkit, OrdinaryDiffEq, OrdinaryDiffEqLowOrderRK and NCDatasets")
