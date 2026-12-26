# Step by step, and coupling with other models

[`run_model`](@ref) runs a model from start to end in one go.  Sometimes you
need to stop it along the way: to look at it, to change something, or to
exchange values with another model that runs at the same time, such as an
agent-based model.  For that, a run can be advanced **step by step**.

PySD.jl does this with the standard Julia interface for things that advance
in steps, [CommonSolve.jl](https://github.com/SciML/CommonSolve.jl), the one
SciML's solvers and [Agents.jl](https://juliadynamics.github.io/Agents.jl/)
use too.  Four functions:

| Function | What it does |
|:--|:--|
| [`init(model; params, inputs)`](@ref init(::Model)) | starts a run, at t₀, and gives a [`Simulation`](@ref) |
| [`step!(sim)`](@ref step!(::Simulation)) | advances it by one step of Δt |
| [`step!(sim, dt, true)`](@ref step!(::Simulation)) | advances it by a time `dt` |
| [`solve!(sim)`](@ref solve!(::Simulation)) | runs it to the end, and gives the results |

and, between two steps:

| | |
|:--|:--|
| `sim[:name]` | the value of a name now |
| `sim[:name] = x` | sets a parameter, an input or a stock from now on |
| `sim.t` | the time now |
| [`results(sim)`](@ref) | what was saved so far, as `run_model`'s [`Results`](@ref) |

## From zero: a run, step by step

Here is a model of a population that grows towards the carrying capacity of
its land:

```@example stepping
using PySD

growth = @equations begin
    @parameters begin
        capacity = 1000, [unit = NoUnits, description = "how many the land can feed"]
        growth_rate = 0.3, [unit = u"1/yr"]
    end
    @variables begin
        population(t), [unit = NoUnits]
        births(t), [unit = u"1/yr"]
    end
    births ~ growth_rate * population * (1 - population / capacity)
    ∂t(population) ~ births
    population(t₀) ~ 10
end

model = Model(growth; time = 0:0.25:40, time_unit = u"yr")
```

`init` starts a run.  Nothing has been computed yet beyond the initial values:

```@example stepping
sim = init(model)
sim.t, sim[:population], sim[:births]
```

`step!` advances it by one step of Δt (here a quarter of a year):

```@example stepping
step!(sim)
sim.t, sim[:population]
```

or by a time, in the model's time unit.  The third argument, `true`, means
"stop exactly there" (as in SciML's `step!`):

```@example stepping
step!(sim, 10.0, true)
sim.t, sim[:population]
```

Between two steps you can **change** what the model doesn't compute itself:
a parameter, from now on, or a stock, now.  Say a drought halves the land's
capacity at year 10.25, and a disease kills a hundred:

```@example stepping
sim[:capacity] = 500
sim[:population] = sim[:population] - 100
step!(sim, 5.0, true)
sim.t, sim[:population]
```

`solve!` runs the rest, to t_final, and gives the results, as `run_model`
gives them: every name at every saved time, from t₀.  They work with
everything that takes results (tables, saving, plots):

```@example stepping
res = solve!(sim)
res[:population][end]
```

`results(sim)` gives the same at any moment: what was saved so far.

Stepping changes nothing in the values: a run stepped to its end without
changes gives **exactly** what `run_model` gives, to the last digit.
`solve(model)` is `solve!(init(model))`:

```@example stepping
solve(model)[:population] == run_model(model)[:population]
```

## What you can read and set

`sim[:name]` reads any name of the model at the current time: a stock, a flow
or an auxiliary (computed from the state now), a parameter or a constant (its
value in this run), or an input sheet given to the run.  Arrays come as
`DimArray`s, with their dimensions.

`sim[:name] = x` sets, from now on:

- a **parameter**: the constants computed from it are computed again.  What
  the run fixed when it started stays: the stocks' initial values, a smooth's
  initial value, `x(t₀)`.  A data series (`data(…)`) takes a function of
  time, or a number to hold from now on.
- an **input** given to the run with `inputs` (an Excel sheet, the sources of
  data series): what is read from it is read again.
- a **stock**: its value now; the next step goes on from there.

Auxiliaries, flows and constants are computed by their equations, so they
can't be set.  The error says what they are computed from:

```@example stepping
try
    sim[:births] = 0
catch e
    println(sprint(showerror, e))
end
```

Parameters that fix the structure of the model when it is built (a delay's
order, a fixed delay's time, a random seed) can't change during a run either.

An array takes a whole value: a `DimArray` with the variable's dimensions
(in any order), a plain array of its size, or one number for all its
elements.  To change one element, read the array, change it and set it back:

```julia
x = sim[:stock_by_region]          # a copy
x[region = At(:north)] = 0
sim[:stock_by_region] = x
```

## Coupling with an agent-based model

The usual way to couple two models that run side by side is to advance them
in turns, and exchange values at each turn.  A `Simulation` is a plain Julia
value: it can be kept anywhere (in an agent-based model's properties, in an
agent) and stepped from any code.  No callbacks are needed.

The examples use [Agents.jl](https://juliadynamics.github.io/Agents.jl/),
which PySD.jl doesn't depend on: install it in your own environment.  Its
`step!` and PySD.jl's are the same function (both come from CommonSolve), so
there is no clash between the two packages.

```@example agents
using PySD, Agents, Random
```

Two patterns follow, kept short.  For a complete model, with its design
explained, figures and scenarios, see [A hybrid model: system dynamics and
agents](@ref).

### One SD model and one agent-based model

An epidemic among people (agents) who meet each other.  How many people each
one meets depends on how risky they perceive the situation to be, and that
perception is a system dynamics model: a smooth of the share of infected
people, which the agents report every day.

```@example agents
risk = Model(@equations(begin
                 @parameters begin
                     infected_share = 0.0, [unit = NoUnits, description = "set by the agents every day"]
                     perception_time = 2.0, [unit = u"d"]
                     base_contacts = 8.0, [unit = u"1/d"]
                     caution = 6.0, [unit = NoUnits]
                 end
                 @variables begin
                     perceived_risk(t), [unit = NoUnits]
                     contacts(t), [unit = u"1/d"]
                 end
                 perceived_risk ~ smooth(infected_share, perception_time)
                 contacts ~ base_contacts * exp(-caution * perceived_risk)
             end); time = 0:0.25:60, time_unit = u"d")
nothing # hide
```

The agents: susceptible (`:S`), infected (`:I`) or recovered (`:R`).

```@example agents
@agent struct Person(NoSpaceAgent)
    status::Symbol
    days_ill::Int
end

function person_step!(person, abm)
    person.status === :I || return
    person.days_ill += 1
    person.days_ill >= abm.illness_days && (person.status = :R)
end
nothing # hide
```

Each day, the agent-based model reads how many people each one meets from
the SD model, the infected meet them, and then the SD model gets the new share
of infected people and advances one day (four steps of its Δt, 0.25 days):

```@example agents
function day!(abm)
    sim, rng = abm.sim, abmrng(abm)
    people = collect(allagents(abm))
    for person in people
        person.status === :I || continue
        for _ in 1:round(Int, sim[:contacts])        # read from the SD model
            other = rand(rng, people)
            other.status === :S && rand(rng) < abm.transmission && (other.status = :I)
        end
    end
    sim[:infected_share] = count(p -> p.status === :I, people) / length(people)   # set in it
    step!(sim, 1.0, true)                            # one day of the SD model
end

abm = StandardABM(Person; agent_step! = person_step!, model_step! = day!,
                  properties = Dict(:sim => init(risk), :transmission => 0.03, :illness_days => 7),
                  rng = Xoshiro(42))
for i in 1:500
    add_agent!(abm, i <= 5 ? :I : :S, 0)
end
step!(abm, 60)                                       # 60 days
```

The SD model's results, as usual, saved at its own times:

```@example agents
r = results(abm.sim)
maximum(r[:perceived_risk]), minimum(r[:contacts])
```

### A small SD model inside each agent

Each household of an agent-based model has its savings, a small SD model of
its own: an income, which its agent sets from whether it has a job, and its
spending.

```@example agents
budget = Model(@equations(begin
                   @parameters begin
                       income = 2000.0, [unit = u"dollar/month"]
                       spending_time = 4.0, [unit = u"month"]
                       needs = 900.0, [unit = u"dollar/month"]
                   end
                   @variables begin
                       savings(t), [unit = u"dollar"]
                       spending(t), [unit = u"dollar/month"]
                   end
                   spending ~ needs + savings / spending_time
                   ∂t(savings) ~ income - spending
                   savings(t₀) ~ 1000
               end); time = 0:0.25:120, time_unit = u"month")

@agent struct Household(NoSpaceAgent)
    employed::Bool
    budget::Simulation                               # its own run of `budget`
end

function household_step!(h, abm)
    rng = abmrng(abm)
    h.employed = h.employed ? rand(rng) > abm.job_loss : rand(rng) < abm.job_finding
    h.budget[:income] = h.employed ? abm.wage : abm.benefit
    step!(h.budget, 1.0, true)                       # one month
end

households = StandardABM(Household; agent_step! = household_step!,
                         properties = Dict(:job_loss => 0.02, :job_finding => 0.2,
                                           :wage => 2000.0, :benefit => 1000.0),
                         rng = Xoshiro(7))
for _ in 1:200
    add_agent!(households, true, init(budget))
end
step!(households, 120)                               # ten years
extrema(h.budget[:savings] for h in allagents(households))
```

The model is built, and its code compiled, once, by `Model`; each `init` only
computes the parameters and the initial values of one run, which takes
microseconds for a small model.  So a model per agent is cheap, even for many
agents: each agent owns its state, and nothing is shared between them but the
compiled code.

## Time steps

The SD model moves by its own Δt.  An agent-based model's tick is usually
longer (a day, a month): `step!(sim, tick, true)` advances the SD model by one
tick, as many steps of Δt as it takes, and fails if the tick isn't a whole
number of steps.  Choose Δt so that it divides the tick.

`step!(sim, dt)` without `true` steps until `sim.t + dt` is reached *or
passed*, as SciML's integrators do.

The second argument is a **time**, not a number of steps: `step!(sim, 2)`
advances two time units.  (Agents.jl's `step!(abm, 2)` makes two ticks: the
same function, but each model decides what its arguments mean.)

A run ends at t_final: a step past it is an error, and `step!(sim, dt)` with
`sim.t + dt` past t_final steps nothing and fails.  To loop to the end, iterate
over the simulation (`for _ in sim … end`, one step per iteration), or call
`solve!(sim)`.

Models whose Δt, t_final or saving period are variables of the model (time
settings that change during the run) can be stepped too; the end is then
known only when the run gets there.

## Random numbers and reproducibility

The model's random functions (`random_uniform` and the others) don't use a
random stream: each draw is a function of the call's `seed`, the element and
the step.  So the SD model gives the same draws whatever else runs alongside,
however it is stepped.

The agent-based model has its own random generator (`rng = Xoshiro(42)` above,
`abmrng(abm)` inside it).  Two coupled runs with the same seeds and the same
coupling code are identical, value for value.

## What is saved, and when

The results have the values at the saving times (every `saveat`, and at the
end).  The values at a time are saved when the next step starts from it, so
a value set between two steps is saved as the step used it.  `results(sim)`
adds the current time, if it is a time to save.

## Pitfalls

- **`sim[:x]` gives a copy of an array.**  `sim[:x][At(:a)] = 1` changes the
  copy, not the run.  Read it, change it, and set it back with `sim[:x] = x`.
- **Parameters in the results.**  A parameter's value in `results(sim)` is the
  one set last, not a series: if you need its values over time, record them
  yourself, or make the model read it through an auxiliary.
- **Initial values are fixed at t₀.**  Setting a parameter that a stock's
  initial value, a smooth's `init` or an `x(t₀)` used doesn't change them: the
  run already started.  To start with other values, give them to `init`
  (`init(model; params = (; capacity = 500))`).
- **The time step must divide the coupling tick.**  `step!(sim, 1.0, true)`
  with Δt = 0.3 is an error; with Δt = 0.25 it is four steps.
- **`step!(sim, n)` is a time.**  Two steps of Δt are `step!(sim, 2 * sim.dt)`,
  or two calls of `step!(sim)`.
- **Don't loop with `while sim.t < model.tf`.**  t_final may not be exactly a
  sum of steps of Δt; iterate (`for _ in sim … end`) or use `solve!(sim)`.
- **Values from an earlier time.**  Results are copies: they don't change when
  the run goes on.  Take `results(sim)` again for the latest.
- **Several simulations of one model are independent**, each with its own
  state: a `Simulation` is not shared between threads, but different
  simulations can run on different threads.
