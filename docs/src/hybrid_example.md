# A hybrid model: system dynamics and agents

This page builds one complete model that is part system dynamics (SD) and part
agent-based (ABM), with the two parts feeding each other every day.  It uses
the step-by-step interface described in [Step by step, and coupling with other
models](@ref): `init`, `step!` and `sim[name]`.

## The idea

An epidemic spreads among people who move around a town.  Who meets whom, and
who infects whom, is a matter of individuals: where each person is, whether
they are ill, how long for.  That is what an **agent-based model** is good at:
each person is an agent on a grid, walking around and infecting the
neighbours they meet.

The hospital and the town's reaction are a matter of totals and delays: how
many patients are in hospital, how full it is, how alarmed people become
(slowly, as the news sinks in), and how a policy of keeping apart is adopted
and later relaxed.  That is what **system dynamics** is good at: stocks
(patients in hospital, the policy's adoption), flows (admissions, discharges),
and smooths (perception lags behind the facts).

Neither part makes sense alone.  The agents' infections fill the hospital;
the hospital's occupancy, through the perceived risk and the policy, changes
how much the agents meet, and so the infections.  That loop is the reason for
a hybrid model.

What is exchanged, once a day:

| From | To | What |
|:--|:--|:--|
| agents | SD | `admissions_today`: how many agents became severe cases and went to hospital that day |
| SD | agents | `contact_factor`: the fraction of their usual contacts people keep (1: no policy) |

**Time steps.**  The agent-based model moves by days (one tick is one day).
The SD model moves by Δt = 0.25 days, so that its smooths and stocks are
integrated finely enough.  Every day the agents act first, using the contact
factor the SD model gave the day before; then the SD model gets the day's
admissions and advances one day, four steps of Δt, with `step!(sim, 1.0,
true)`.

## The SD model: hospital, perception and policy

```@example hybrid
using PySD, Agents, Random, Statistics

hospital = @equations begin
    @parameters begin
        admissions_today = 0.0, [unit = u"1/d", description = "severe cases sent to hospital, set by the agents every day"]
        beds = 10.0, [unit = NoUnits, description = "hospital beds"]
        stay_time = 8.0, [unit = u"d", description = "average stay in hospital"]
        perception_time = 4.0, [unit = u"d", description = "how long the news takes to sink in"]
        alarm_level = 0.4, [unit = NoUnits, description = "occupancy that calls for keeping apart"]
        adoption_time = 3.0, [unit = u"d", description = "how fast the policy is adopted or relaxed"]
        max_reduction = 0.8, [unit = NoUnits, description = "contacts avoided under the full policy"]
        policy_on = 1.0, [unit = NoUnits, description = "1: the town reacts; 0: it doesn't"]
    end
    @variables begin
        patients(t), [unit = NoUnits, description = "patients in hospital"]
        discharges(t), [unit = u"1/d"]
        occupancy(t), [unit = NoUnits]
        perceived_risk(t), [unit = NoUnits]
        policy(t), [unit = NoUnits, description = "how much of the policy is followed, 0 to 1"]
        target_policy(t), [unit = NoUnits]
        contact_factor(t), [unit = NoUnits]
    end
    ∂t(patients) ~ admissions_today - discharges
    patients(t₀) ~ 0
    discharges ~ patients / stay_time
    occupancy ~ patients / beds
    perceived_risk ~ smooth(occupancy, perception_time)
    target_policy ~ policy_on * min(1, perceived_risk / alarm_level)
    ∂t(policy) ~ (target_policy - policy) / adoption_time
    policy(t₀) ~ 0
    contact_factor ~ 1 - max_reduction * policy
end

const DAYS = 100
sd = Model(hospital; time = 0:0.25:DAYS, time_unit = u"d")
```

## The agent-based model: people on a grid

Each person is susceptible (`:S`), infected (`:I`), in hospital (`:H`) or
recovered (`:R`).  Infected people infect the susceptible neighbours around
them (the eight cells around theirs), each with a probability reduced by the
contact factor.  Some infected people become severe cases: after a few days
they go to hospital, where they infect nobody and don't move.

```@example hybrid
@agent struct Person(GridAgent{2})
    status::Symbol           # :S, :I, :H or :R
    days::Int                # since infected
    severe::Bool
end

function person_step!(person, town)
    person.status in (:H,) || randomwalk!(person, town; ifempty = false)
    person.status in (:I, :H) || return
    person.days += 1
    if person.status === :I
        rng = abmrng(town)
        for other in nearby_agents(person, town)
            other.status === :S && rand(rng) < town.transmission * town.contact_factor || continue
            other.status, other.days, other.severe = :I, 0, rand(rng) < town.severe_share
        end
        if person.severe && person.days == town.days_to_hospital
            person.status = :H
            town.admitted += 1
        end
    end
    person.days >= town.illness_days && (person.status = :R)
end
nothing # hide
```

## The coupling: one day of the hybrid model

After the agents have acted, the model step tells the SD model the day's
admissions, advances it one day, and reads the contact factor the agents will
use the next day.  It also keeps a record of the admissions and of the agents'
states, day by day.

```@example hybrid
function day!(town)
    sim = town.sim
    sim[:admissions_today] = town.admitted          # agents → SD (per day)
    step!(sim, 1.0, true)                           # one day: four steps of Δt
    town.contact_factor = sim[:contact_factor]      # SD → agents
    push!(town.admissions, town.admitted)
    town.admitted = 0
    push!(town.counts, Dict(s => count(p -> p.status === s, allagents(town)) for s in (:S, :I, :H, :R)))
end
nothing # hide
```

A function builds the town (its SD model's run is one of its properties),
places the people and runs it:

```@example hybrid
function run_town(; seed = 1, policy_on = 1.0, people = 400, infected = 5)
    town = StandardABM(Person, GridSpace((25, 25)); agent_step! = person_step!, model_step! = day!,
                       properties = Dict(:sim => init(sd; params = (; policy_on)),
                                         :contact_factor => 1.0, :admitted => 0,
                                         :transmission => 0.07, :severe_share => 0.15,
                                         :days_to_hospital => 3, :illness_days => 10,
                                         :counts => Dict{Symbol,Int}[], :admissions => Int[]),
                       rng = Xoshiro(seed))
    for i in 1:people
        add_agent!(town, i <= infected ? :I : :S, 0, false)
    end
    step!(town, DAYS)
    return town
end
nothing # hide
```

## Running it

```@example hybrid
town = run_town(; seed = 1)
r = results(town.sim)
maximum(r[:patients]), minimum(r[:contact_factor])
```

`results(town.sim)` are the SD model's usual [`Results`](@ref), saved every
Δt: any name, over the time.  As a table (Tables.jl), a column per name:

```@example hybrid
import Tables
table = Tables.columntable(r)
keys(table)                                      # the columns
```

```@example hybrid
round.(table.patients[1:40:end]; digits = 1)     # patients every 10 days
```

The agents' side is in the record kept by `day!`:

```@example hybrid
infected = [c[:I] for c in town.counts]
argmax(infected), maximum(infected)              # the day of the peak, and how many
```

Both sides in one figure:

```@example hybrid
using CairoMakie
fig = Figure(size = (800, 520))
ax1 = Axis(fig[1, 1]; ylabel = "people", title = "Agents")
days = 1:DAYS
for (s, label, color) in ((:S, "susceptible", :steelblue), (:I, "infected", :firebrick),
                          (:H, "in hospital", :darkorange), (:R, "recovered", :seagreen))
    lines!(ax1, days, [c[s] for c in town.counts]; label, color)
end
axislegend(ax1; position = :rt)
ax2 = Axis(fig[2, 1]; xlabel = "day", ylabel = "SD model", title = "Hospital, perception and policy")
lines!(ax2, r.time, r[:occupancy]; label = "occupancy", color = :darkorange)
lines!(ax2, r.time, r[:perceived_risk]; label = "perceived risk", color = :purple)
lines!(ax2, r.time, r[:policy]; label = "policy", color = :black)
axislegend(ax2; position = :rt)
save("hybrid_one_run.png", fig)
nothing # hide
```

![One run: the agents' states, and the SD model's hospital, perception and policy](hybrid_one_run.png)

The hospital fills a few days after the infections rise; the perceived risk
follows, later still; the policy is adopted, the agents meet less, and the
epidemic slows down.  As the hospital empties, the policy is relaxed.

## Comparing scenarios

Does the town's reaction lower the hospital's peak?  One run is one roll of
the dice, so run several seeds of each scenario, and look at the spread:

```@example hybrid
seeds = 1:6
runs = Dict(on => [results(run_town(; seed, policy_on = on).sim) for seed in seeds] for on in (0.0, 1.0))
peaks = Dict(on => [maximum(x[:patients]) for x in runs[on]] for on in (0.0, 1.0))
mean(peaks[0.0]), mean(peaks[1.0])
```

```@example hybrid
fig = Figure(size = (800, 360))
ax = Axis(fig[1, 1]; xlabel = "day", ylabel = "patients in hospital",
          title = "Without and with the town's reaction ($(length(seeds)) seeds each)")
t = first(runs[1.0]).time
for (on, label, color) in ((0.0, "no reaction", :firebrick), (1.0, "reaction", :steelblue))
    p = reduce(hcat, [x[:patients] for x in runs[on]])
    band!(ax, t, vec(minimum(p; dims = 2)), vec(maximum(p; dims = 2)); color = (color, 0.25))
    lines!(ax, t, vec(mean(p; dims = 2)); color, label)
end
hlines!(ax, [10]; color = :gray, linestyle = :dash, label = "beds")
axislegend(ax; position = :rt)
save("hybrid_scenarios.png", fig)
nothing # hide
```

![Patients in hospital without and with the town's reaction, over several seeds](hybrid_scenarios.png)

With the reaction, the hospital's peak is lower on average, but the
epidemic lasts longer: relaxing the policy while many people are still
susceptible lets some runs start a second, smaller wave near the end.  That is
the kind of behaviour that needs both parts: the agents' chance encounters
and the SD model's slow perception and policy.

## Reproducibility

The agents draw their random numbers from the model's generator,
`Xoshiro(seed)`; the SD model has no random functions here (and its own, if it
had them, don't depend on how it is stepped).  So the same seed gives the same
run, value for value:

```@example hybrid
results(run_town(; seed = 3).sim)[:patients] == results(run_town(; seed = 3).sim)[:patients]
```

## What to take from it

- The SD model is written, built and checked as any other: it knows nothing of
  the agents.  Its inputs from them are plain parameters (`admissions_today`),
  set between steps with `sim[name] = x`; its outputs to them are any of its
  names, read with `sim[name]`.
- The agent-based model keeps the SD model's run among its properties and
  steps it from its own model step.  No callbacks: the SD run is a value.
- The coupling period is a day; Δt = 0.25 days divides it, as `step!(sim, 1.0,
  true)` requires.
- The same model is a test of PySD.jl's (`test/test_hybrid_example.jl`): this
  page's code is run there and its results checked (agents conserved, beds never
  negative, the same run for the same seed, the reaction lowering the peak).
