# Builds the documentation: julia --project=docs docs/make.jl
# (CI deploys it to GitHub Pages: the latest from main as "dev", each release
# tag as its version and "stable".)
using Documenter, PySD
using DimensionalData                           # for the docstring of DimArray(::Results, name)
using OrdinaryDiffEqLowOrderRK, SciMLBase       # loads PySD's SciML extension, for its docstrings
using Rasters, ArchGDAL, GeoDataFrames           # the spatial extensions, for the spatial guide
using GeometryOps, NearestNeighbors             # distances and adjacent regions, for the spatial guide

# NEWS.md is the changelog page, as it is in the repository
cp(joinpath(@__DIR__, "..", "NEWS.md"), joinpath(@__DIR__, "src", "news.md"); force = true)

# what the docstrings' examples use (one setup per module: a second call would replace the first):
# `m`, a stock drained at a rate k (running, stepping); `r`, a run with a dimension (saving results)
DocMeta.setdocmeta!(PySD, :DocTestSetup, quote
    using PySD, DimensionalData, Unitful
    m = Model(@equations(begin
                  @parameters begin
                      k = 0.5, [unit = u"1/s"]
                  end
                  @variables begin
                      x(t), [unit = u"m"]
                      outflow(t), [unit = u"m/s"]
                  end
                  outflow ~ k * x
                  ∂t(x) ~ -outflow
                  x(t₀) ~ 100
              end); time = 0:0.5:4, time_unit = u"s")
    region = Dim{:region}([:north, :south])
    population_model = @equations begin
        @parameters begin
            growth[region] = [0.1, 0.2], [unit = u"1/yr"]
        end
        @variables begin
            population(t)[region], [unit = NoUnits, description = "people"]
            total(t), [unit = NoUnits]
        end
        ∂t(population) ~ growth .* population
        population(t₀) ~ 100
        total ~ sum_over(population, region)
    end
    r = run_model(Model(population_model; time = 0:1:4, time_unit = u"yr"))
end; recursive = true)

makedocs(;
    sitename = "PySD.jl",
    authors = "PySD.jl contributors",
    modules = [PySD, Base.get_extension(PySD, :PySDSciMLBaseExt)],
    format = Documenter.HTML(;
        prettyurls = get(ENV, "CI", nothing) == "true",
        canonical = "https://sdxorg.github.io/PySD.jl/stable",
        edit_link = "main",
        size_threshold_ignore = ["functions.md", "api.md", "spatial.md"],
    ),
    pages = [
        "Home" => "index.md",
        "Guide" => [
            "Translating a Vensim model" => "translating.md",
            "Writing models" => "writing.md",
            "Running a model" => "running.md",
            "Saving results" => "saving.md",
            "Solvers and the model's ticks" => "solvers.md",
            "Sensitivity and derivatives" => "sensitivity.md",
            "Step by step, and coupling with other models" => "stepping.md",
            "A hybrid model: system dynamics and agents" => "hybrid_example.md",
            "Models as packages" => "packages.md",
            "Writing a model as ModelingToolkit code" => "modelingtoolkit.md",
            "Performance" => "performance.md",
            "Exploring a model in the browser" => "explorer.md",
            "Spatial models" => "spatial.md",
        ],
        "Vensim functions" => "functions.md",
        "Reference" => "api.md",
        "Development" => ["development.md", "Spatial models: design" => "spatial_design.md"],
        "News" => "news.md",
    ],
    checkdocs = :exports,
    # the helpers that translated ODE and MTK models call are not all documented yet
    warnonly = [:missing_docs],
)

deploydocs(; repo = "github.com/SDXorg/PySD.jl", devbranch = "main", push_preview = false)
