# PySD.jl news

What changes in each version, newest first.  Each version's
[release](https://github.com/SDXorg/PySD.jl/releases) has the full notes
and the tests run before it.

## 0.14.13 (2027-01-01)

### Added

- `run_model(model; progress = true)` reports the run's progress as SciML's
  solvers do: log records with the fraction of the time span done, which
  VS Code, TerminalLoggers and ProgressLogging show as a bar. `progress =
  (fraction, t) -> …` calls a function instead, which can stop the run by
  throwing. With a SciML solver, `progress = true` goes to `solve`, named
  "PySD" too. See
  [Progress of a run](https://sdxorg.github.io/PySD.jl/dev/running/#Progress-of-a-run).

## 0.14.12 (2027-01-01)

### Added

- `write_mtk` writes the inverse of a matrix that changes with time
  (`inverse ~ inv(ia)`): LinearAlgebra computes it at every step, as one
  symbolic function for ModelingToolkit (`_inv`, defined in the file). The
  matrix must be a variable of its own.

## 0.14.11 (2027-01-01)

### Added

- `write_mtk(model, folder; name)` writes a model as ModelingToolkit code, in
  the layout of Python PySD's ModelingToolkit backend: a `.jl` file that
  builds the model as a `System` and runs on its own (`run_model()`). Arrays
  element by element, smooths, delays, trends, fixed delays and
  `sample_if_true`, lookups, the time switches on the model's ticks. The
  written model gives the model's results. See
  [Writing a model as ModelingToolkit code](https://sdxorg.github.io/PySD.jl/dev/modelingtoolkit/).

### Fixed

- A model with an operator that reads none of its arguments at the start (a
  `smooth`) failed to build once BlockArrays was loaded (ModelingToolkit
  loads it): its arguments were indexed with an empty `Vector{Union{}}`.

## 0.14.10 (2026-12-31)

### Fixed

- A ModelingToolkit model that switches on the time (its equations read
  `pysd_tick_time(_ticks, t)`) builds when an equation reads the derivative
  of a variable that isn't a stock (`D(x)`): ModelingToolkit differentiates
  that variable's equation, and Symbolics had no derivative for
  `pysd_tick_time`.  It is 1, as the time's.

## 0.14.9 (2026-12-30)

### Fixed

- `check_units` gives an array's `sum`, `minimum` and `maximum` the array's
  unit.  It knew `sum_over`, `minimum_over` and `maximum_over`, but took the
  plain functions for a function of the model's own: their unit unknown, so
  the equations that use them, and the variables computed from those, went
  unchecked.

## 0.14.8 (2026-12-30)

### Fixed

- A ModelingToolkit model with PySD's ticks or records (fixed delays,
  samples, switches on the time) builds with ModelingToolkit 11.38, the newest
  that PySD.jl's dependencies allow: its SymbolicUtils (4.45) compared the
  types of a sum's arguments with `<`, and `mtkcompile` stopped with "no
  method matching isless(::Type{PySDTicks}, ::Type{Float64})".  PySD's ticks
  and records now sort by their types' names, as later SymbolicUtils do.

## 0.14.7 (2026-12-30)

### Fixed

- A named range defined both for the whole workbook and for one sheet (as a
  sheet copied from another workbook leaves it) is read, on that sheet, from
  the sheet's own definition, as Excel, Vensim and Python PySD read it; the
  workbook's was read, so a model could read other cells than intended (for
  example a range of 7 years for 6 columns) or not build.

## 0.14.6 (2026-12-29)

### Fixed

- A vector times a matrix (`v * A`, with `v` over A's first dimension) is the
  vector as a row, `vᵀA`, over A's second dimension. It passed the check of
  dimensions but didn't run: in an equation of every step it stopped with a
  `MethodError` (`mul!`), and in a value computed once it took the vector as a
  column.

## 0.14.5 (2026-12-28)

### Changed

- Every name is declared with its unit again, `[unit = NoUnits]` for one
  without: 0.14.3 made a missing unit `NoUnits`, and a model written since
  without units now says which name has none ("has no unit", "has no
  metadata"), as up to 0.14.2.

### Fixed

- In a model with switches on the time (`t ≥ 2015`, STEP, PULSE, …), a
  Runge-Kutta step ending at a tick evaluated the whole model at a time up to
  1e-5 before the tick, so that the switches there wouldn't turn on early;
  now only the switches see that time, and the rest of the equations the time
  itself. Smooth functions of the time had an error of that order per step
  (RK4 integrating `∂t(x) ~ t` was off by 1.7e-5 over 10 steps; now exact).
- A switch broadcast over an array (`t .>= start`) turns on ticks, as a scalar
  one does: with RK4 it turned on a sixth of a step early.
- A loop through ∂t (a variable that depends on its own rate of change) is
  found from what each derivative needs, and the error names it
  (`a` → `s` → `b` → `a`); there is no limit on a derivative's order (it was 8).

## 0.14.4 (2026-12-28)

### Added

- `∂t(y)` through any Julia function: the functions PySD.jl has no rule for
  are differentiated with ForwardDiff (the chain rule over their arguments;
  ForwardDiff is now a direct dependency, already installed with
  DataInterpolations); a method of `PySD.partial_derivative` gives a
  function's derivative by hand.

### Changed

- The test models (SDXorg/test-models) are no longer a git submodule: a lazy
  artifact pins their commit (`Artifacts.toml`), downloaded by the first test
  run, so `Pkg.add(url = "https://github.com/SDXorg/PySD.jl")` installs PySD.jl
  (it couldn't clone the submodule). `test/update_test_models.jl` moves the
  pin; Development in the docs explains.

## 0.14.3 (2026-12-28)

Models translated for 0.14.0 to 0.14.2 run unchanged: the spatial functions and ∂t(y) are new, nothing is removed or renamed.

### Added

- **Spatial models** (phase 1): regions from vector files or any
  GeoInterface table (`region_dim`), raster cells as a model dimension
  (`grid_cells`), inputs on the grid (`on_grid`, `cell_values`,
  `cell_area`, `zonal_values`, `time_series`), cells linked to regions by
  matrices (`region_membership`, `region_coverage`, `aggregation_matrix`,
  `disaggregation_matrix`), results to NetCDF and GeoPackage
  (`result_raster`, `save_rasters`, `region_table`, `save_regions`) and an
  area-conservation check (`check_area`).  The readers and writers are
  package extensions, loaded with Rasters.jl, GeoDataFrames.jl or
  GeoInterface.jl; see the "Spatial models" guide.  Translated models are
  unchanged.
- **Spatial models** (phase 2): neighbourhoods on the grid as sparse
  matrices used in equations (`cell_neighbours`, `focal_matrix` with a
  kernel or a distance decay, `shift_matrix`), distances from cells to the
  cells of a class (with NearestNeighbors.jl) or to roads, rivers and towns
  (with GeometryOps.jl) (`distance_to`, `cell_centres`), regions that share
  a border (`region_adjacency`, queen or rook; the spatial lag is a matrix
  product), flows between regions as origin-destination matrices
  (documented), sparse membership matrices for large grids
  (`region_membership(…; sparse = true)`, `region_coverage(…; sparse = true)`),
  and several land uses competing for cells (`allocate_land`, CLUE-type,
  also an operator of the equations).  A sparse matrix parameter stays
  sparse in a model.
- The spatial writers build on the generic export: `region_table` is the
  long `results_table` with the regions' geometries, `save_results(r,
  "x.gpkg")` (and `.geojson`, `.shp`, with GeoDataFrames loaded) writes it,
  `save_regions` is that call, and `result_raster` and `save_rasters` take
  `DimArray(results, name)` and `select_times`; `save_rasters(path,
  results)` writes the chosen names and times.
- **`∂t(y)` on the right of an equation**: the rate of change of any
  variable now: a stock's rate, or the derivative of an auxiliary's equation,
  by the chain rule when the model is built (as ModelingToolkit's
  `expand_derivatives`), exact.  It is a variable of its own in the results,
  `∂t(y)`, with `y`'s unit per time unit.
- **Julia's `sum(x)`, `prod(x)`, `maximum(x)` and `minimum(x)` in equations**:
  of a whole array, or an expression with dimensions (`sum(x .* w)`), a
  number, as `sum_over` over all its dimensions.
- **`piecewise_linear`, `sum_over`, `prod_over`, `maximum_over` and
  `minimum_over` are exported**, for code outside `@equations` (a lookup
  built from data by a function, sums of results).

### Changed

- **A name declared without a unit has none (`NoUnits`)**, as the guide
  said: `x(t)` and `x(t), [description = "…"]` no longer stop `@equations`.

### Documentation

- Solvers: most SciML methods choose their own steps (`RK4()` too), so `dt`
  is then their first step only and their accuracy is their tolerance's;
  `adaptive = false` for steps of `dt`.

## 0.14.2 (2026-12-27)

Models translated for 0.14.0 and 0.14.1 run unchanged: nothing is removed or renamed, and results are the same to the last digit.

### Added

- **A run step by step**, with CommonSolve's interface (the one SciML's
  solvers and Agents.jl use): `sim = init(model; params, inputs)` starts a
  run, `step!(sim)` advances it one step of Δt, `step!(sim, dt, true)` by a
  time, `solve!(sim)` to the end; `solve(model)` gives exactly what
  `run_model(model)` gives.  Between steps, `sim[name]` reads any name now and
  `sim[name] = x` sets a parameter, an input or a stock from now on (the
  constants are computed again; delays, smooths, trends, samples, fixed
  delays and random draws go on correctly); `results(sim)` gives what was
  saved so far, as `run_model`'s `Results`.  So a model can be coupled with
  other models, such as agent-based models: the guide's new pages "Step by
  step, and coupling with other models" and "A hybrid model: system dynamics
  and agents" show it with Agents.jl.  CommonSolve is a new (small)
  dependency; Agents.jl is not one.

- **Saving results** ([Saving results](https://sdxorg.github.io/PySD.jl/dev/saving/)):
  `save_results(r, "run.nc")`, `"run.parquet"` (with Parquet2 loaded) or
  `"run.csv"` (with CSV loaded), the format from the file's extension.  It
  chains small functions that each work on their own:
  `select_variables` and `select_times` (results in, results out, the values
  shared), `results_table` (a long Tables.jl table, a row per name, element
  and time, with a column per dimension; or the wide one), `DimArray(r, name)`
  and `dimarrays(r)` (a name's values over time and its dimensions, with its
  unit and description), and the writers `PySD.write_table` (any Tables.jl
  table) and `PySD.write_netcdf` (any DimArrays, CF conventions).
- Parquet and CSV are package extensions (`PySDParquet2Ext`, `PySDCSVExt`):
  PySD.jl loads neither package itself.
### Changed

- **Faster to build and to run the first time.**  A model of 2,000 names
  builds in 3.5 s instead of 102 s and runs the first time in 54 s instead of
  105 s; the teacup builds in 2 s instead of 20 s.  Equations that read alike
  are compiled once; the code that calls the equations is compiled without
  LLVM's optimizations; the parameters' code has no closure per name and
  broadcasts its arrays as plain arrays; a precompile workload (a small model
  with arrays, operators, lookups and an Excel sheet) compiles what every
  model needs when PySD.jl is installed.  See the new *Performance* page.
- **Later runs allocate only for the saved results**: the saved values of a
  step no longer allocate in proportion to the square of their number (a
  later run of the 2,000-name model: 4 MB instead of 416 MB, 20 ms instead of
  160 ms).
- Results as tables (`Tables.columns`, `DimStack`) no longer compile a
  DimArray constructor for each combination of dimensions.

Same results to the last digit.

## 0.14.1 (2026-12-02)

### Changed

- **PySD.jl lives at [SDXorg/PySD.jl](https://github.com/SDXorg/PySD.jl)**,
  next to PySD.  The old address redirects for git and the web, but the
  documentation moved to https://sdxorg.github.io/PySD.jl/.  Clones made
  before the move can point at the new address with
  `git remote set-url origin https://github.com/SDXorg/PySD.jl.git`.
- Coverage is reported to Coveralls, as PySD's is.

No code changes: models translated for 0.14.0 run unchanged.

## 0.14.0 (2026-11-14)

### Changed

- **ModelingToolkit 11 and Symbolics 7**: models translated by PySD's
  ModelingToolkit backend run with ModelingToolkit 9, 10 and 11, and
  Symbolics 6 and 7.  (PySD's translator now writes `System` and
  `mtkcompile`, so the models it translates need ModelingToolkit 10 or 11.)
- **Symbolics is no longer loaded by PySD.jl itself**.  It is a weak
  dependency: what translated ModelingToolkit models need from it (the
  helpers registered as black boxes, the `VECTOR` functions with symbolic
  values) is in an extension, `PySDSymbolicsExt`, that loads with
  ModelingToolkit or Symbolics.  Models written with `@equations` or
  translated with `backend="dsl"` load PySD.jl without it, and PySD.jl
  installs and precompiles much faster.  Code that reached Symbolics
  through `PySD.Symbolics` loads it itself now (`using Symbolics`).

### Fixed

- `VECTOR SELECT` whose action changes during the run: the actions the model
  doesn't take no longer throw (`expr ^ sel` with a negative value and a
  fractional selection gives NaN, as numpy).
- The ticks callbacks of SciML solvers use `derivative_discontinuity!` on
  SciMLBase 3 (`u_modified!` on SciMLBase 2).

## 0.13.0 (2026-11-14)

### Added

- PySDExplorer: a run's scenario as Excel files (**Excel** in the Runs tab,
  `GET /api/runs/{id}/excel`): copies of the workbooks it read, with its
  values and tables in the cells the model reads them from, and
  `changes.csv`, what went where and what is written in the model's code
  instead.  They run the same scenario in the explorer (uploaded), in
  Python PySD or in Vensim.
- PySDExplorer: a run's scenario as a file to keep and load again
  (**Scenario** in the Runs tab, `GET /api/runs/{id}/scenario`): a zip with
  `scenario.json` (the values and tables it changed, the input sheets it
  read, the model's files' SHA-256 and the PySD.jl version that ran it) and
  the uploaded workbooks it read.  **Load a scenario** (`POST /api/scenario`)
  fills the New run form with one, uploads its workbooks (or finds them among
  yours) and says what differs: another version of the model, values that
  are no longer parameters.  The Excel download carries it too.

### Changed

- PySDExplorer: each run keeps a record of the model that ran it (its files'
  SHA-256, the PySD.jl version), and an uploaded file can't be deleted while
  a run that read it is kept.
- `explorer/deploy/`: browser security headers in the Caddyfile (HSTS, a
  Content-Security-Policy, no framing); `caddy:2`, so a pull brings Caddy's
  fixes; the README says how to update the containers.
- PySD.jl: the Excel reader's cell lookups are shared with the explorer's
  export (no change in what is read).

## 0.12.0 (2026-11-11)

### Added

- **PySDExplorer for several people**: `serve(model; users = :password)`
  with the explorer's own logins (salted PBKDF2-SHA256 password hashes,
  session cookies, failed logins blocked for a while); administrators
  manage users and limits in an **Admin** tab.  Runs, analyses and uploads
  are private until shared.  `users = :header` takes the user from a proxy.
- A queue of simulations: runs and analyses wait for one of the slots the
  administrators set; the page shows their place and progress.
- Sensitivity analyses started from the page, around any run.
- Uploads: a user's own version of one of the model's Excel files, whose
  sheets can then replace the model's in a run.
- Tables: lookups and data series can be edited in a run, new values over
  the same x (typed, or a stretch changed by a percentage).
- Each run's complete results as CSV; arrays picked a dimension at a time
  in the plots; resizable columns.
- `explorer/deploy/`: a Docker image and a Docker Compose setup with Caddy
  (HTTPS) for a server.
- Docs: "Exploring a model in the browser" (on your computer, for several
  people, on a server), with the explorer's HTTP API.

### Changed

- PySDExplorer's `serve` defaults are unchanged (one person, on
  `127.0.0.1:8080`); its data folder gains `users.json`, `sessions.json`,
  `settings.json` and `inputs/` when those features are used.  Runs saved
  by 0.11.0 open as everyone's.

## 0.11.0 (2026-11-08)

### Added

- `variables(model)`: a model's names as a table (Tables.jl), read from their
  declarations: name, title, set, kind, unit, description, limits,
  dimensions and elements.  `helpers = true` also lists the names a
  translator adds (declared with `helper = true`).
- `@equations [name] [key = value …] begin … end`: metadata of the set
  itself, such as `title = "Climate: temperature"` (`EquationSet.metadata`).
- Declarations document `title = "…"` (the name to show) and
  `limits = (min, max)` or `(min, max, step)`.
- **PySDExplorer**, a package in `explorer/`: a web page to explore a model
  by set, plot and compare runs, run it with other parameter values or input
  sheets, show a sensitivity table and the model's code, and export figures,
  data or one HTML file that opens without a server.  See `explorer/README.md`.

### Changed

- `Tables.columns` of a run builds the columns of arrays behind a function
  barrier: much faster for large models (it took 12 s for 31,631 columns).

### Compatibility

- Models translated with PySD for PySD.jl 0.11.0 use `@equations title = …`
  and the `title`, `limits` and `helper` metadata; they need 0.11.0.  Older
  translations run unchanged.
- A component's variable named `metadata` can no longer be referred to as
  `component.metadata` (that is the set's metadata), as already for `name`,
  `equations` and the set's other fields.

## 0.10.0 (2026-11-05)

### Added

- `pysd_at_first_tick(f, T)` calls `f()` at the first tick only (tick 0, not
  held).  ModelingToolkit models translated by PySD use it to fix the
  initial value of a DELAY FIXED whose initial value is an expression, so
  the other delays are no longer computed at every tick.

### Changed

- **The maths functions with Python PySD's digits are `PythonMath`'s**, by
  Julia's names: `PythonMath.exp`, `log`, `sqrt`, `sin`, `cos`, `tan`, `asin`,
  `acos`, `atan`, `sinh` and `cosh` (the C maths library for `Float64` and
  `Int`, NaN out of the domain as numpy, Julia's functions for other types).
  One exported name, `PythonMath`, in place of twelve.  The DSL's
  `numerics = :python` uses them.

### Deprecated

- `pysd_exp`, `pysd_ln`, `pysd_sqrt`, `pysd_sin`, `pysd_cos`, `pysd_tan`,
  `pysd_asin`, `pysd_acos`, `pysd_atan`, `pysd_sinh`, `pysd_cosh` (use
  `PythonMath`'s) and `pysd_trunc` (use `trunc`; in ModelingToolkit
  equations `ifelse(x < 0, ceil(x), floor(x))`, as Symbolics has no symbolic
  `trunc`).  Models translated before still run, with a warning; they go in
  1.0.

### Compatibility

- Models translated with PySD for PySD.jl 0.10.0 call `PythonMath`; older
  translations run unchanged.
- PySD's translator now writes the DSL by default and drops its `"ode"`
  backend (`"mtk"` remains).  Models translated with the `"ode"` backend
  before still run: the helpers they call stay.

## 0.9.0 (2026-11-04)

### Added

- **Time settings that change during the run**: `Model(sets…; time = (t₀,
  :final_time), dt = :time_step, saveat = :saveper)` names a variable of the
  model for t_final, Δt or saveat, read at every step as Vensim's and Python
  PySD's `FINAL TIME`, `TIME STEP` and `SAVEPER`; t₀ can be a name too, its
  value at t = 0.  With it PySD's DSL backend translates all of PySD's test
  models that the Python pathway runs (186 match Vensim's output).

### Compatibility

- `time = t₀:Δt:t_final` and the models built with it run as before.
  `Model` now also takes `dt` (with `time = (t₀, t_final)`).

## 0.8.0 (2026-11-04)

### Added

- **What PySD's DSL backend translates with it**: macros (written in place),
  `:EXCEPT:` narrower at several positions, `INITIAL` of an expression,
  subscripts and elements as values, ranges defined with other ranges,
  `GET DIRECT SUBSCRIPT`, data in parts of any shape; 184 of the test models
  match Vensim's output (all but the two whose time settings change during
  the run).  Translated models use Julia's functions where there is one
  (`rem` for MODULO, `trunc` for QUANTUM, `mod` for PULSE TRAIN, `error` for
  a function not translated).
- **DELAY N as Python PySD runs it**: `delay(x, τ; order = n, lagged_times =
  true)` keeps the past delay times, so that when τ changes stage k uses the
  delay time of k - 1 steps before (PySD's DSL backend writes it for DELAY N
  with a delay time that changes).
- **`data(parents, name; method)`**: Vensim's keywords (`:hold_backward`,
  `:look_forward`, `:raw`) for data from other models' runs or files, as for
  Excel data.
- **Values that fill the other dimensions**: a variable over `[a, b]` defined
  as a value over `[a]` repeats it over `b`, as Vensim; a parameter in parts
  can give a number for each element of its first dimension; a vector of
  `piecewise_linear` lookups is a lookup by element.

### Changed

- **Lookups written in a model are DataInterpolations' `LinearInterpolation`**
  (with constant extrapolation), as the lookups and data read from files:
  `piecewise_linear(x => y, …)` builds one; PySD.jl's own `PiecewiseLinear` is
  gone.
- **Julia's functions instead of thin wrappers**: models translated with the ODE
  and MTK backends write `π` for PI and `pysd_ln(x) / pysd_ln(base)` for LOG.
  `pysd_pi`, `pysd_log_base` and `pysd_elmcount` are deprecated (they warn, and
  go in 1.0), so models translated before still run.

### Fixed

- **ALLOCATE AVAILABLE's normal profile with SpecialFunctions' `erfc`**, as
  Python PySD (`math.erfc`), instead of an approximation with errors up to
  1.5e-7.
- **Delays with a delay time shorter than order × Δt**: the order is lowered
  until it isn't, as Python PySD and the ODE backend (when the delay time is
  known as the model is built).

## 0.7.0 (2026-11-04)

### Added

- **Vensim's VECTOR functions in models written with `@equations`**:
  `vector_sort_order(x, direction, d)`, `vector_rank(x, direction, d)`,
  `vector_reorder(x, order, d)` along a dimension, and
  `vector_select(selection, x, over, missing, action, error)` over some.
  PySD's DSL backend now translates VECTOR SELECT, SORT ORDER, RANK and
  REORDER to them, and GAME(x) to x.
- **Vensim's ALLOCATE functions in models written with `@equations`**:
  `allocate_by_priority(request, priority, width, supply, d)` and
  `allocate_available(request, profiles, supply, d, p)`, along a dimension,
  with Vensim's algorithms (the helpers of the ODE backend).  PySD's DSL
  backend translates ALLOCATE BY PRIORITY and ALLOCATE AVAILABLE to them.
- **Data and lookups in parts over several dimensions**: a parameter given as
  vectors of `data(…)` or `lookup(…)` nested one level per dimension (one part
  per element of each), as the translator writes for Vensim's
  `x[A, X, company]`, `x[A, Y, company]`, ….

### Fixed

- **VECTOR SELECT, SORT ORDER, RANK and REORDER in translated MTK models**:
  ModelingToolkit builds the equations with symbolic values, which can't be
  sorted; the helpers now give the same values with comparisons (`ifelse`).

## 0.6.1 (2026-11-02)

Documentation only (#46): install the translator from PySD (not a fork), and
what isn't translated yet, as of 0.6.0.  The code is the same as 0.6.0.

## 0.6.0 (2026-11-01)

### Added

- **RANDOM in models written with `@equations`**: `random_0_1`,
  `random_uniform`, `random_normal` and `random_exponential`, drawn once per
  tick and held in between, from a generator seeded from the seed, the call,
  the element and the tick: every run draws the same, with any solver.
  `dims = d` draws per element of `d` where the arguments are numbers.
- **`pysd_not_implemented(name, args...)`**: what PySD's translator writes for
  a function it does not translate, as Python PySD: the model stops with an
  error naming it when it evaluates it (before, a placeholder 0.0 or an
  undefined name).

### Fixed

- **RANDOM NORMAL and RANDOM EXPONENTIAL as Python PySD's** in translated
  models: `pysd_tick_normal(record, a, b, t)` and `pysd_tick_exponential(record,
  b, t)` draw truncated (again while outside), where 0.5.0's translations cut
  the draws at the bounds, and took RANDOM EXPONENTIAL's third argument as its
  scale (it is the shift; the fourth, the stretch).

## 0.5.0 (2026-11-01)

### Added

- **RANDOM functions drawn once per tick, in translated models**:
  `pysd_tick_uniform`, `pysd_tick_normal` and `pysd_tick_exponential` give a
  standard draw for the tick, from a generator seeded from the call's stream,
  the element and the tick.  So a draw holds between ticks, the values read
  after a run are the ones the run used, and every run, with any solver,
  draws the same.  (`pysd_random_*` draw at every call, and ignore the seed.)
- **Switches on the time exact at the ticks, in translated models**
  (`pysd_tick_time`), as in models written with `@equations` since 0.4.0.

### Changed

- **The warning for equations written for Euler steps of Δt names fewer**:
  not an equation that depends on the time alone (parameters, data series,
  lookups, and fixed delays or samples of them), such as a finite difference
  of data, `(data(t + Δt) - data(t)) / Δt`, the same with any solver.

### Fixed

- **PySD compiles in 40 s again** (about 7 min with 0.4.0).  The functions
  0.4.0 registered with Symbolics for MTK models took up to nine arguments,
  and Symbolics adds a method for every combination of plain and symbolic
  arguments: 19,437 for `pysd_sampled`.  The record they read is now one
  argument, `PySDRecord(ticks, key, n, I...)` (163 methods).  The calls of
  0.4.0 still work in ODE models.
- **Runs on several threads at once** (a sweep, an ensemble): the input
  sheets the runs read are cached behind a lock.  Tested with two threads.

## 0.4.0 (2026-11-01)

### Added

- **Fixed delays and samples of models translated with PySD's ODE and MTK
  backends, with any solver** (`src/ticks.jl`).  `PySDTicks` keeps a record
  per fixed delay and sample, a value per tick of the model; the generated
  code reads them (`pysd_fixed_delay`, `pysd_sampled`, registered with
  Symbolics for MTK) and `pysd_ticks_callback` makes a solver stop at every
  tick to record them.  Before, the translator wrote them as stocks that are
  exact only with Euler steps of TIME STEP.

### Changed

- **Fixed delays and SAMPLE IF TRUE keep histories instead of hidden stocks**
  ([#33](https://github.com/SDXorg/PySD.jl/issues/33)).  With Euler steps
  of Δt (`run_model(m)`, or `Euler()` with `dt = Δt`) they give Vensim's values
  as before, now copied exactly (the stocks gave s + (x - s), off in the last
  digit at times), and the state vector no longer holds a stage per step of
  delay.
- **Fixed delays and SAMPLE IF TRUE run with any solver.**  They move at the
  model's ticks, every Δt, as Vensim: a solver now stops at each tick, where
  they record and move, and holds them between ticks.  Before, other solvers
  gave values that weren't Vensim's model (the delays acted as smooths of
  time Δt, and `sample_if_true(t == year, x)` never sampled).  `Euler()` with
  `dt = Δt` still gives Vensim's values; other solvers give more accurate
  stocks, never faster runs.
- **Switches on the time are exact at the ticks with any solver.**  A model
  with `t ≥ 2015`, STEP, PULSE or PULSE TRAIN stops at the ticks too, and a
  solver's step ending at a tick sees the time just before it (Runge-Kutta's
  last stage saw the switch already on, a sixth of a step early with RK4).
- **A warning names the equations written for Euler steps of Δt** (Δt as a
  value, the time tested for equality, non-negative stocks) when a model is
  solved with any other solver than `Euler()` with `dt = Δt`.
- **First runs compile faster** (#34): each equation reads the state itself,
  so the function that calls them is much quicker to compile.  On a large
  model (about 71,000 states), the initial values, a step and a saved row
  compile in 113, 38 and 36 s, from 143, 52 and 55 s.
- **Documentation** (#38), built with Documenter.jl and published at
  https://sdxorg.github.io/PySD.jl/: the guide, every Vensim function,
  the reference.

## 0.3.2 (2026-10-29)

### Fixed

- Stiff solvers that compute the Jacobian with ForwardDiff (`Rodas5P()` and
  the other Rosenbrock methods, by default) work on models with arrays: the
  step writes into buffers of its state's number type when it isn't the
  run's ([#31](https://github.com/SDXorg/PySD.jl/pull/31)).

## 0.3.1 (2026-10-29)

### New

- **Derivatives and uncertainties through a run**
  ([#26](https://github.com/SDXorg/PySD.jl/pull/26)).  A run computes in
  the number type of its parameters: with ForwardDiff.jl, the exact
  derivative of any result in a parameter (for calibration, or sensitivity),
  and with Measurements.jl, a parameter's uncertainty carried to every
  result, in one run.
- **SciML's ODE solvers** ([#27](https://github.com/SDXorg/PySD.jl/pull/27)).
  `run_model(m, solver)` runs a model with any of them and gives the same
  `Results`; `ODEProblem(m)` is the model as a SciML problem (callbacks,
  ensembles of runs, …), and `Results(m, sol)` the values from its solution.
  Euler with steps of Δt gives Vensim's values; with other solvers, fixed
  delays and `sample_if_true` aren't Vensim's, and `run_model` warns.
  Loaded with SciMLBase, which any SciML solver package loads.
- **Results as tables** ([#28](https://github.com/SDXorg/PySD.jl/pull/28)).
  `Results` is a Tables.jl table, a column per name and element named as in
  Vensim's outputs and Python PySD's DataFrame (`stock[north,a]`), so
  `DataFrame(r)` and `CSV.write(path, r)` work; `DimStack(r)` is a
  DimensionalData dataset, a layer per name over the time and its
  dimensions.

### Project

- MIT license ([#23](https://github.com/SDXorg/PySD.jl/pull/23)), a
  contributing guide ([#22](https://github.com/SDXorg/PySD.jl/pull/22)),
  and test coverage on Codecov
  ([#24](https://github.com/SDXorg/PySD.jl/pull/24)).

### Compatibility

Nothing changes for models translated for 0.3.0 or 0.2.x.  New dependency:
Tables.jl (already loaded through DimensionalData and XLSX).  New optional
one: SciMLBase (2.116 or later).

## 0.3.0 (2026-10-28)

### New

- **The DSL** ([#21](https://github.com/SDXorg/PySD.jl/pull/21)): models
  written in Julia with `@equations`, `Model` and `run_model`, every name
  declared with its unit and description; arrays with DimensionalData
  dimensions, smooths, delays, trends, sample-if-true, lookups, and inputs
  from Excel.
- Units checked with `check_units(m)`; other parameter values and input
  sheets without compiling again; data from other models' runs or files of
  series; models as packages (`@precompile_model`), loaded in seconds;
  Python's digits (`numerics = :python`); the equations as LaTeX.
- `benchmark/`: a translated model timed against Python PySD, and their
  results compared.

PySD's DSL backend (`translate_to_julia(model, backend = "dsl")`) writes
Vensim and XMILE models in this language.

### Compatibility

Models of the ODE and MTK backends translated for 0.2.x still load.  On
Julia 1.10 a model's step sometimes allocates a few hundred bytes; from
Julia 1.11 it allocates nothing.

## 0.2.7 (2026-10-24)

### Changed

- The same digits as numpy: `pysd_sum` adds in numpy's pairwise order and
  `pysd_sum_seq` one element after the other, `INVERT MATRIX` uses LAPACK's
  `gesv`, and `pysd_exp`, `pysd_ln`, `pysd_sin`, … and `pysd_power` call the
  platform's C maths library, as numpy does.  `SafeArray` reads elements
  outside its size as NaN, as Python PySD.

## 0.2.6 (2026-10-23)

### Fixed

- `LN`, `SQRT`, `ARCSIN`, `ARCCOS` and `LOG` out of their domain give NaN,
  as numpy, instead of a `DomainError` (a branch of `IF THEN ELSE` that
  isn't taken stopped the run)
  ([#15](https://github.com/SDXorg/PySD.jl/pull/15)).
- A named range local to several sheets is read from the requested sheet.

## 0.2.5 (2026-10-23)

### New

- Scenarios for generated ODE models: `params(; name = value, …)` builds the
  constants, lookups and data with other values, and what is computed from
  them follows; replacing a lookup doesn't compile the model again
  ([#14](https://github.com/SDXorg/PySD.jl/pull/14)).

### Fixed

- A series of one point has the same value everywhere, as in Python PySD.
- XLSX.jl 0.11 at least: with 0.10, named ranges failed.

## 0.2.4 (2026-10-22)

### Fixed

- `pysd_xidz` and `pysd_zidz` treat denominators below 1e-6 as zero, also
  in MTK models ([#12](https://github.com/SDXorg/PySD.jl/pull/12)).
- Excel numbers stored as text are read as numbers, and square blocks of
  Excel series take their direction from the x range
  ([#13](https://github.com/SDXorg/PySD.jl/pull/13)).

## 0.2.3 (2026-10-22)

### Changed

- `pysd_vector_select` takes Vensim's five arguments and its 11 numerical
  actions; `:raw` data give values at the data times only; Excel series with
  missing values are filled as Python PySD does
  ([#9](https://github.com/SDXorg/PySD.jl/pull/9)).

## 0.2.2 (2026-10-22)

### New

- `.xls` files and delimited text files (`.csv`, `.tab`, …) for GET XLS and
  GET DIRECT CONSTANTS, LOOKUPS and DATA, as Python PySD
  ([#7](https://github.com/SDXorg/PySD.jl/pull/7)).

### Fixed

- A defined name takes precedence over a cell reference that looks the same.

## 0.2.1 (2026-10-21)

### Fixed

- `pysd_power` with a negative base, `pysd_pulse` and `pysd_pulse_train`
  with Vensim's time tolerance, XMILE's `PULSE`, 0-based
  `pysd_vector_sort_order`, and `.tab` files with any line ending, as
  Vensim and Python PySD.

## 0.2.0 (2026-10-21)

### Changed

- `save_results` writes one NetCDF dimension per subscript range, as Python
  PySD's NetCDF output.

### New

- `ALLOCATE AVAILABLE` and `ALLOCATE BY PRIORITY`; data from `.tab` and
  `.csv` files; a test suite against SDXorg/test-models, and CI.

## 0.1.0 (2026-06-28)

The first version: the runtime functions for models generated by PySD's
Julia builder.
