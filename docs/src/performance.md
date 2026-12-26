# Performance

A model runs as compiled Julia code: once compiled, a run of a large model
takes about a second, and running it again with other parameters or inputs
compiles nothing.  The cost is the first run in each Julia session, when
Julia compiles the model's equations.  This page says where the time goes,
what PySD.jl does to keep it short, and what you can do.

## Where the time goes

```julia
using PySD
m = include("mymodel.jl")          # build: read @equations, resolve, lower, generate the code
r = run_model(m)                   # first run: compile the equations, then run
r = run_model(m; params = (; k = 0.2))   # later runs: run only
```

| | build | first run | later run |
|:--|--:|--:|--:|
| the teacup (`test/dsl/teacup.jl`) | 2.2 s (19.9 s) | 0.6 s (1.7 s) | < 1 ms |
| synthetic model, 50 names | 3.4 s (28.7 s) | 1.6 s (4.6 s) | < 1 ms |
| synthetic model, 500 names | 1.2 s (23.8 s) | 13.0 s (22.2 s) | 2 ms (6 ms) |
| synthetic model, 2,000 names | 3.5 s (102 s) | 54 s (105 s) | 20 ms (160 ms) |

Times in a fresh session on a laptop (4 cores, Julia 1.12), in brackets
those of PySD.jl 0.14.1 (`benchmark/latency.jl`); the synthetic models come
from `benchmark/synthetic.jl`, one after the other in one session.  The first
model of a session also compiles what every model needs and PySD.jl's
precompiled code doesn't have.  A later run of the 2,000-name model
allocates 4 MB (416 MB before), the saved results.

- **Build** reads the equations, works out the dimensions of every
  expression, computes the parameters (the values of constants and the data
  read from Excel) and generates the code.  For a large model most of it is
  Julia compiling the code that computes the parameters, for each
  combination of dimensions, and reading the Excel sheets.
- **First run** compiles each equation (a function of its own) and the code
  that calls them in order, at the start, at every step and for the saved
  results.  Later runs compile nothing.
- **Later runs** take the time of the steps: no memory is allocated at a
  step, only for the saved results.

## What PySD.jl does

- **One small function per equation**, so that Julia compiles each one
  quickly, and **equations that read alike are one function**: their names
  are renamed in order first (`v5 = v4 * v3` and `v7 = v6 * v3` are the same
  code), so Julia compiles the shape once for all of them.
- **The code that calls the equations is compiled without LLVM's
  optimizations**: it is thousands of calls long in a large model, and
  optimizing it would only take time.  The equations themselves are
  optimized.
- **The parameters' code runs with as little compiling as Julia allows**,
  and the helpers it calls are compiled once for any dimensions, not again
  for each combination of them (each a type of its own in
  DimensionalData).  Arrays of parameters are broadcast as plain arrays.
- **A precompile workload**: a small model, with arrays, operators, lookups
  and an Excel sheet, is built and run while Julia precompiles PySD.jl, so
  what every model needs is compiled once, when the package is installed.

## What you can do

- **Build once, run many times.**  Keep the `Model` and call `run_model`
  with other `params` or `inputs`: nothing is compiled again (see
  [Running a model](@ref)).
- **Keep a large model in a package** with [`@precompile_model`](@ref):
  Julia then saves the compiled model, and later sessions load it ready to
  run, in seconds (see [Models as packages](@ref)).
- **Measure** with the scripts of `benchmark/`:

  ```sh
  julia --project=<an environment with PySD and DimensionalData> benchmark/latency.jl          # the synthetic models
  julia --project=<…> benchmark/latency.jl mymodel.jl                                         # your model
  ```

  Each prints the build, the first run and a later run, with the time spent
  compiling and the memory allocated.

```julia
include("benchmark/synthetic.jl")
code = synthetic_model(500)                    # a model of about 500 names, as a String
m = include_string(Module(), "using PySD, DimensionalData\n" * code)
@time run_model(m)                             # the first run: mostly compiling
@time run_model(m)                             # a later run
```
