<h1>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/src/assets/logo-dark.svg">
    <img alt="PySD.jl" src="docs/src/assets/logo.svg" height="110">
  </picture>
</h1>

[![CI](https://github.com/SDXorg/PySD.jl/actions/workflows/CI.yml/badge.svg?branch=main)](https://github.com/SDXorg/PySD.jl/actions/workflows/CI.yml)
[![Coverage](https://coveralls.io/repos/github/SDXorg/PySD.jl/badge.svg?branch=main)](https://coveralls.io/github/SDXorg/PySD.jl?branch=main)
[![Docs](https://img.shields.io/badge/docs-stable-blue.svg)](https://sdxorg.github.io/PySD.jl/stable/)
[![Docs](https://img.shields.io/badge/docs-dev-blue.svg)](https://sdxorg.github.io/PySD.jl/dev/)

System dynamics models in Julia: Vensim models translated by
[PySD](https://github.com/SDXorg/pysd), or models written directly in Julia.
They run with Vensim's Euler steps, with the same results as Vensim and
Python PySD, or with any of [SciML](https://docs.sciml.ai/DiffEqDocs/stable/)'s
ODE solvers; and again with other parameters without compiling anything, for
sensitivity analyses, derivatives and uncertainties.

**[Documentation](https://sdxorg.github.io/PySD.jl/stable/)**

## Installation

PySD.jl isn't in Julia's General registry yet.  Install it from GitHub:

```julia
using Pkg
Pkg.add(url = "https://github.com/SDXorg/PySD.jl")
Pkg.add(["Unitful", "DimensionalData"])     # units, and named dimensions for arrays
```

Models load Unitful (`u"…"`), and DimensionalData when they have arrays
(`Dim`): they must be in your environment too.

## A first model

```julia
using PySD, Unitful

growth = @equations begin
    @parameters begin
        k = 0.1, [unit = u"1/yr", description = "growth rate"]
    end
    @variables begin
        x(t), [unit = u"kg"]
        g(t), [unit = u"kg/yr"]
    end
    g ~ k * x
    ∂t(x) ~ g              # a stock: its rate of change
    x(t₀) ~ 1              # and its initial value
end

m = Model(growth; time = 0:0.25:100, time_unit = u"yr")
r = run_model(m)
r[:x]                                   # x at each saved time
run_model(m; params = (; k = 0.2))      # again, with another rate: nothing compiled
```

## In the documentation

- [Translating a Vensim model](https://sdxorg.github.io/PySD.jl/stable/translating/)
- [Writing models](https://sdxorg.github.io/PySD.jl/stable/writing/): units, arrays, components
- [Running a model](https://sdxorg.github.io/PySD.jl/stable/running/): other values, input sheets, data from other models, tables
- [Solvers and the model's ticks](https://sdxorg.github.io/PySD.jl/stable/solvers/): Euler as Vensim, or any SciML solver
- [Sensitivity and derivatives](https://sdxorg.github.io/PySD.jl/stable/sensitivity/): sweeps on several threads, ForwardDiff, Measurements
- [Models as packages](https://sdxorg.github.io/PySD.jl/stable/packages/): load a large model in seconds
- [Writing a model as ModelingToolkit code](https://sdxorg.github.io/PySD.jl/stable/modelingtoolkit/): `write_mtk`, a file that runs on its own with ModelingToolkit
- [Exploring a model in the browser](https://sdxorg.github.io/PySD.jl/stable/explorer/): plots, runs and sensitivity in a web page, on your computer or on a server for several people (`explorer/`)
- [Vensim functions](https://sdxorg.github.io/PySD.jl/stable/functions/), and the [reference](https://sdxorg.github.io/PySD.jl/stable/api/)
- [News](NEWS.md)

To draw and edit models as stock-and-flow diagrams, see
[PySDStudio](https://github.com/rogersamso/PySDStudio.jl), an editor in the
browser that saves them as PySD.jl code and runs them with PySD.jl.  It also
opens models PySD translated to Python (read-only) or to ModelingToolkit
(edited in their own code).

## Running the tests

```sh
julia --project -e 'using Pkg; Pkg.test()'
```

The first run downloads the reference models of
[SDXorg/test-models](https://github.com/SDXorg/test-models), at the commit
`Artifacts.toml` pins.

The written ModelingToolkit models are also run and compared with the models'
own runs, in an environment with ModelingToolkit (the CI job
"ModelingToolkit (write_mtk)").

More in [Development](https://sdxorg.github.io/PySD.jl/stable/development/).

## License

PySD.jl is released under the [MIT License](LICENSE).
