# Writing models

A model is one or more sets of equations, written with [`@equations`](@ref),
built into a [`Model`](@ref).

```@example writing
using PySD, Unitful

teacup = @equations begin
    @parameters begin
        room_temperature = 70, [unit = u"°F", description = "Room temperature"]
        characteristic_time = 10, [unit = u"minute"]
    end
    @variables begin
        teacup_temperature(t), [unit = u"°F"]
        heat_loss_to_room(t), [unit = u"°F/minute"]
    end

    ∂t(teacup_temperature) ~ -heat_loss_to_room          # Newton's law of cooling
    teacup_temperature(t₀) ~ 180
    heat_loss_to_room ~ (teacup_temperature - room_temperature) / characteristic_time
end

m = Model(teacup; time = 0:0.125:30, time_unit = u"minute")
```

## Declarations

Every name is declared before it is used, with its unit (`NoUnits` for a
name without one):

- `@parameters`: what is known before the run, with its value
  (`k = 0.1, [unit = u"1/yr"]`).  A run can give it another
  (`run_model(m; params = (; k = 0.2))`).
- `@variables`: what an equation computes; `x(t)` when it changes with time,
  `x` alone when it is computed once, at the start.

After the unit, optionally:

- `description = "…"`, kept with the results and in the LaTeX export;
- `nonnegative = true`, for a stock that can't go below zero: its outflow is
  cut to what empties it in one step of Δt;
- `input = true`, `output = true`, for the variables a component takes from
  and gives to the rest of the model ([Components](@ref));
- `title = "…"`, the name to show in tables and interfaces (a translated
  model's name as written in Vensim);
- `limits = (min, max)` or `(min, max, step)`, the values that make sense
  (`Inf` for no bound), for sliders and checks;
- any other `key = value`: kept, for whatever reads the model.

A set of equations can have metadata of its own, before its block:

```julia
climate = @equations title = "Climate: temperature" begin
    …
end
```

[`variables`](@ref) lists the names of a model as a table, read from their
declarations: title, set, kind, unit, description, limits and dimensions.

```julia
using DataFrames
DataFrame(variables(m))
```

Units are
[Unitful.jl](https://github.com/PainterQubits/Unitful.jl)'s (`u"kg/yr"`), and
a model can declare its own (`@unit case "case" Case 1 false` in a module,
registered with `Unitful.register`).

## Equations

Equations use `~`, and any Julia expression on the right:

| Equation | Meaning |
|---|---|
| `g ~ k * x` | `g` at every step |
| `∂t(x) ~ inflow - outflow` | a stock: its rate of change |
| `x(t₀) ~ 1` | the stock's initial value |
| `y ~ x(t₀)` | the value `x` had at the start (Vensim's `INITIAL`) |
| `y ~ x(t - 2; init = 0)` | the value `x` had 2 time units ago (`DELAY FIXED`) |
| `g ~ ∂t(y) / y` | `y`'s rate of change now, for any variable `y` (below) |

`t` is the time, `t₀` the initial time and `Δt` the time step.  `ifelse(c,
a, b)` is Vensim's `IF THEN ELSE`, and the usual Julia functions (`min`,
`max`, `exp`, `log`, …) are Vensim's.  [Vensim functions](@ref) lists them
all.

The order of the equations doesn't matter: `Model` sorts them, and stops with
an error that names the loop (`a → b → a`) when some depend on each other
with no stock in between.

`∂t(y)` on the right is `y`'s rate of change now (`∂t(y)[r = At(:a)]` or
`∂t(y[r = At(:a)])` for a part of an array): for a stock, its rate; for any
other variable, the derivative of its equation, worked out when the model is
built by the chain rule, down to the stocks' rates, the time and the
parameters (whose rate is zero), as ModelingToolkit does.  It is exact, not
a difference between steps: a growth rate `∂t(population) / population`, or an
exposure that follows how fast emissions change.  The derivative is a
variable of its own, `∂t(y)` in the results, with `y`'s unit per time unit.
PySD.jl differentiates `+`, `-`, `*` (a matrix product too), `/`, `^`, `exp`,
`log`, `log10`, `sqrt`, `abs`, `sin`, `cos`, `min`, `max`, `ifelse`,
`sum_over`, `sum`, `previous` and `inv`, element by element as well.  Any
other Julia function (one of your own, with `if`s and powers in it) is
differentiated with [ForwardDiff](https://juliadiff.org/ForwardDiff.jl/):

```julia
using PySD
ramp(t, start, slope) = max(t - start, 0) * slope
m = Model(@equations begin
    @parameters begin
        start = 2, [unit = NoUnits]
        slope = 0.5, [unit = NoUnits]
    end
    @variables begin
        r(t), [unit = NoUnits]
        dr(t), [unit = NoUnits]
    end
    r ~ ramp(t, start, slope)
    dr ~ ∂t(r)               # slope after the start, 0 before
end; time = 0:1:5, time_unit = u"yr")
```

[`PySD.partial_derivative`](@ref) is what it computes, the derivative by one
argument; a method of it for a function gives that function's by hand.
Through lookups and the operators with memory, write the derivative out.  A
variable whose derivative needs its own rate of change (`y ~ ∂t(x)` with
`x ~ t + y`) is an error that names the loop.

### Operators with memory

| Function | Vensim |
|---|---|
| `smooth(x, τ)`, `smooth(x, τ; init = x0)` | `SMOOTH`, `SMOOTHI` |
| `smooth(x, τ; order = 3)` (`; order = n, init = x0`) | `SMOOTH3`, `SMOOTH N` |
| `delay(x, τ)`, `delay(x, τ; init = x0)` | `DELAY1`, `DELAY1I` |
| `delay(x, τ; order = 3)` (`; order = n, init = x0`) | `DELAY3`, `DELAY N` |
| `delay(x, τ; order = n, lagged_times = true)` | `DELAY N` as Python PySD, with a τ that changes |
| `trend(x, τ; init = r0)` | `TREND` |
| `x(t - τ; init = x0)` | `DELAY FIXED` |
| `sample_if_true(c, x; init = x0)` | `SAMPLE IF TRUE` |
| `random_uniform(lo, hi; seed)`, `random_normal(lo, hi, mean, sd; seed)`, … | `RANDOM UNIFORM`, `RANDOM NORMAL`, … (one draw per step) |
| `x(t₀)` | `INITIAL` |

The smooths, delays and trends have hidden stocks of their own, which the
model integrates with the rest.  A delay's order is lowered while order × Δt
is longer than its delay time, as Python PySD (when the delay time is known as
the model is built).  With `lagged_times = true`, stage k uses the delay time of
k − 1 steps of Δt before, and the output the one of the step before: Python
PySD's DELAY N when τ changes.  The fixed delay and the sample move by
whole steps of Δt, as Vensim ([Solvers and the model's ticks](@ref)).  New
operators are new subtypes of [`StatefulOperator`](@ref).

### Lookups and data

```julia
@parameters begin
    effect = piecewise_linear(0 => 1.0, 1 => 0.8, 2 => 0.5), [unit = NoUnits]
    price_history = data(sheet, "year", "price"), [unit = u"USD"]
end
…
demand ~ base_demand * effect(price / reference_price)
price ~ price_history(t)
```

A lookup is called with its argument; it interpolates linearly between its
points and keeps the first or last value outside them.  A data series is a
lookup of the time.

### Excel

```julia
sheet = excel("inputs.xlsx", "Sheet1")
@parameters begin
    capacity[region] = constant(sheet, "B2:B5"), [unit = u"MW"]
    efficiency = lookup(sheet, "A10:A20", "B10:B20"), [unit = NoUnits]
    demand = data(sheet, "year", "demand"; method = :interpolate), [unit = u"MW"]
end
```

`constant`, `lookup` and `data` read cells or named ranges, as Vensim's `GET
XLS` and `GET DIRECT` functions.  A named range is the sheet's own when the
sheet defines one, else the workbook's, as in Excel.  A sheet given to `Model` by name (`Model(…;
inputs = (; scenario = sheet))`) can be replaced by another for a run
(`run_model(m; inputs = (; scenario = excel(…)))`).

## Arrays

Dimensions are [DimensionalData.jl](https://github.com/rafaqz/DimensionalData.jl)
dimensions, Vensim's subscript ranges:

```@example arrays
using PySD, DimensionalData

const region = Dim{:region}([:north, :south])

regions = @equations begin
    @parameters begin
        initial_population[region] = [10.0, 20.0], [unit = NoUnits]
        growth = 0.02, [unit = u"1/yr"]
    end
    @variables begin
        population(t)[region], [unit = NoUnits]
        births(t)[region], [unit = u"1/yr"]
        total(t), [unit = NoUnits]
    end
    ∂t(population) ~ births
    population(t₀) ~ initial_population
    births[region = At(:north)] ~ growth * population[region = At(:north)]
    births[region = Not(At(:north))] ~ 2 * growth .* population[region = Not(At(:north))]
    total ~ sum_over(population, region)
end

r = run_model(Model(regions; time = 0:1:10, time_unit = u"yr"))
r[:population][end]
```

- `x[region]` declares an array over `region`; its equation is for all of it,
  with Julia's broadcasting (`.*`).
- An equation can be for a part: `x[region = At(:south)] ~ …`, and
  `Not(At(…))` for the rest.  The parts can't overlap: `Model` says which
  equations do.
- `sum_over(x, d)`, `prod_over`, `maximum_over`, `minimum_over` reduce over
  a dimension (Vensim's `SUM(x[d!])`); Julia's `sum(x)`, `prod(x)`,
  `maximum(x)` and `minimum(x)` over all of them, to a number (`sum(x .* w)`
  too); `previous(x, d)` shifts along one;
  `vector_sort_order`, `vector_rank`, `vector_reorder` and `vector_select`
  are Vensim's VECTOR functions, `allocate_by_priority` and
  `allocate_available` its ALLOCATE functions ([Vensim functions](@ref)).
- Matrices are matrices: `inv(I - A)`, `A * v`, and `v * A` (the vector as a
  row, over A's second dimension).

## Components

A set with a name is a component.  Several of them, with an unnamed set
that connects them, make a model; each component's names are kept apart
(`retailer.inventory`, `wholesaler.inventory`):

```julia
function stage(; name, target = 12)
    @equations name begin
        @parameters begin
            target_inventory = target, [unit = u"case"]
        end
        @variables begin
            incoming_orders(t) = 4, [unit = u"case/wk", input = true]
            shipments(t), [unit = u"case/wk", output = true]
            inventory(t), [unit = u"case", nonnegative = true]
            …
        end
        …
    end
end

retailer, wholesaler = stage(; name = :retailer), stage(; name = :wholesaler)
connections = @equations begin
    retailer.incoming_orders ~ customer_orders
    wholesaler.incoming_orders ~ retailer.orders_placed
    …
end
m = Model(retailer, wholesaler, connections; time = 0:1:52, time_unit = u"wk")
```

An `input` variable's own equation (`= 4`) is the value it takes when the
model doesn't connect it.  The equations are Julia code: a component is a
function, and a choice in it (an ordering rule) can be a type, chosen by
dispatch.

## Building

```julia
Model(sets…; time = t₀:Δt:t_final, time_unit, saveat = step(time), inputs = (;),
      numerics = :julia)
```

checks the declarations and the dimensions, and sorts and compiles the
equations.  `saveat` is Vensim's `SAVEPER`.  [`check_units`](@ref) lists
the equations whose units don't add up, and `run_model(m; check_units =
true)` checks them before running (`:warn` to only print them).

### Time settings that change during the run

Vensim's `FINAL TIME`, `TIME STEP` and `SAVEPER` can be equations, read at
every step.  Give `time = (t₀, t_final)` and `dt`, and name a variable of the
model for each setting that changes:

```julia
Model(sets…; time = (0, :final_time), dt = :time_step, saveat = :saveper, time_unit = u"yr")
```

`run_model` then steps as Python PySD does: at every step it reads Δt,
t_final and saveat, steps while t + Δt·10⁻⁵ < t_final, and saves where t − t₀
is a multiple of saveat.  t₀ can be a name too: its value at t = 0, once, as
Vensim.  A setting can be any variable without dimensions, a stock's
included (stop when the stock reaches a value).

When Δt changes, the equations read the step through its variable, not `Δt`,
and the model can't have nonnegative stocks or operators that count whole
steps (fixed delays, `sample_if_true`, random draws, `lagged_times` delays):
`Model` says which.  SciML's solvers (`run_model(m, alg)`) need numbers.
