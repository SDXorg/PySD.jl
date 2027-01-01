# Writing a model as ModelingToolkit code

`write_mtk` writes a model as [ModelingToolkit](https://docs.sciml.ai/ModelingToolkit/stable/)
code: a `.jl` file that builds the model as a ModelingToolkit `System`
and runs it. The file has the layout Python PySD's ModelingToolkit backend
writes (`translate_to_julia(…; backend = "mtk")`), so the tools that read
those models read it too, and it runs on its own.

```julia
using PySD, Unitful

m = Model(teacup; time = 0:0.125:30, time_unit = u"minute")
write_mtk(m, "teacup_mtk"; name = "teacup")      # writes teacup_mtk/teacup.jl
```

The file needs ModelingToolkit, OrdinaryDiffEq, OrdinaryDiffEqLowOrderRK,
NCDatasets and PySD in the environment it runs in:

```julia
using Pkg
Pkg.add(["ModelingToolkit", "OrdinaryDiffEq", "OrdinaryDiffEqLowOrderRK", "NCDatasets"])
```

Then run it on its own (`julia teacup_mtk/teacup.jl` saves the results to
`teacup_results.nc` next to it), or load it and call its `run_model`:

```julia
include("teacup_mtk/teacup.jl")
sol = run_model()                         # a SciML solution
sol[teacup_temperature]                   # a variable's values
sol = run_model(p = [characteristic_time => 5.0])   # another value of a parameter
```

## What the file holds

- **Parameters** keep their values, as `@parameters`: a run can change them
  (`run_model(p = …)`). Constants (computed once, from parameters) are
  equations of the parameters, or their values when they can't be written
  so (the inverse of a matrix).
- **Variables and stocks** are `@variables`; each equation is the model's,
  written for ModelingToolkit: `if` as `ifelse`, `floor(Int, x)` as
  `floor(x)`, `Δt` as `time_step`. The stocks' initial values (`u0`) are the
  model's own start.
- **Arrays** are written element by element: an array's equation is a
  comprehension over its dimensions (`[x[_i0, _i1] ~ … for _i0 = 1:N_REGION,
  _i1 = 1:N_SECTOR]...`), and a selection, a `sum_over`, a matrix product or a
  renamed dimension reads each array at the element's indices. The
  dimensions' sizes are `N_<DIMENSION>`, their labels `_dim_labels`.
- **Smooths, delays, trends and `x(t₀)`** are hidden stocks (`_op<k>_s`) with
  their value (`_op<k>`): the same equations as the model's own run.
- **Fixed delays and `sample_if_true`** read the records of the model's
  ticks (`PySDTicks`), which a callback fills at every step of `time_step`.
- **Switches on the time** (`t ≥ 2015`, steps, pulses) see the model's ticks
  (`pysd_tick_time(_ticks, t)`), as the model's own run (see
  [Solvers and the model's ticks](solvers.md)).
- **The inverse of a matrix that changes with time** is computed by
  LinearAlgebra at every step: the file defines `_inv` and registers it as
  one symbolic function (`@register_array_symbolic`), so ModelingToolkit
  doesn't expand the inverse into formulas of the elements. The matrix must
  be a variable of its own:

  ```julia
  ia ~ I - m .* s        # the matrix, at every step
  inverse ~ inv(ia)      # written as _inv(ia)[i, j]
  ```

  `inverse ~ inv(I - m .* s)` isn't written: an error asks to name the
  matrix.
- **Lookups** are functions of their points, registered for ModelingToolkit.
- **Units, descriptions and limits** are comments: `# units: U | description`
  above an equation, `#= limits: [a, b] =#` after it.

The written model gives the model's results: the test models of PySD.jl
are checked so, to 10⁻¹².

## Not written yet

An error says which, when the model has one of these: random draws, the
inverse of an expression that isn't a variable, `previous`, the `vector_` and
`allocate_` functions, data series and lookups with dimensions, time
settings that are variables, and functions of the code around the equations
(the file can't hold their code).
