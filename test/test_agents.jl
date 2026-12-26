# Coupling with agent-based models (Agents.jl, a test dependency only): the
# two patterns of the guide's page "Step by step and coupling with other
# models", end to end.
# (the agents and the models in a module of their own: @agent's code needs
# Agents' names)
module AgentCoupling
using PySD, Agents
using Random: Xoshiro

# --- 1. one SD model and one ABM, each reading the other at every tick ----------------

# The SD side: how people perceive the risk (a smooth of the infected share the
# agents report) and how much they meet because of it.
const _RISK_SD = quote
    Model(@equations(begin
              @parameters begin
                  infected_share = 0.0, [unit = NoUnits, description = "set by the agents every day"]
                  perception_time = 2.0, [unit = u"d"]
                  base_contacts = 8.0, [unit = u"1/d"]
                  caution = 6.0, [unit = NoUnits]
              end
              @variables begin
                  perceived_risk(t), [unit = NoUnits]
                  contacts(t), [unit = u"1/d"]
                  alarm(t), [unit = NoUnits]
              end
              perceived_risk ~ smooth(infected_share, perception_time)
              contacts ~ base_contacts * exp(-caution * perceived_risk)
              ∂t(alarm) ~ (perceived_risk - alarm) / perception_time
              alarm(t₀) ~ 0
          end); time = 0:0.25:60, time_unit = u"d")
end

@agent struct _Person(NoSpaceAgent)
    status::Symbol           # :S, :I or :R
    days_ill::Int
end

function _person_step!(person, abm)
    person.status === :I || return
    person.days_ill += 1
    person.days_ill >= abm.illness_days && (person.status = :R)
end

# a day: the agents meet as many people as the SD model says, then the SD
# model is told the share of infected and steps one day (four steps of Δt)
function _epidemic_day!(abm)
    sim, rng = abm.sim, abmrng(abm)
    meetings = sim[:contacts]
    people = collect(allagents(abm))
    for person in people
        person.status === :I || continue
        for _ in 1:round(Int, meetings)
            other = rand(rng, people)
            other.status === :S && rand(rng) < abm.transmission && (other.status = :I)
        end
    end
    sim[:infected_share] = count(p -> p.status === :I, people) / length(people)
    push!(abm.shares, sim[:infected_share])
    step!(sim, 1.0, true)
end

function _epidemic(sd; seed = 42, n = 500, params = (;))
    abm = StandardABM(_Person; agent_step! = _person_step!, model_step! = _epidemic_day!,
                      properties = Dict(:sim => init(sd; params), :transmission => 0.03, :illness_days => 7,
                                        :shares => Float64[]),
                      rng = Xoshiro(seed))
    for i in 1:n
        add_agent!(abm, i <= 5 ? :I : :S, 0)
    end
    step!(abm, 60)
    return abm
end

# --- 2. a small SD model inside each agent --------------------------------------------

# Each household's savings: income (set by its agent, from its job) and spending.
const _BUDGET_SD = quote
    Model(@equations(begin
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
end

@agent struct _Household(NoSpaceAgent)
    employed::Bool
    budget::Simulation          # its own run of the budget model
end

function _household_step!(h, abm)
    rng = abmrng(abm)
    h.employed = h.employed ? rand(rng) > abm.job_loss : rand(rng) < abm.job_finding
    h.budget[:income] = h.employed ? abm.wage : abm.benefit
    step!(h.budget, 1.0, true)
end

function _households(sd; seed = 7, n = 200)
    abm = StandardABM(_Household; agent_step! = _household_step!,
                      properties = Dict(:job_loss => 0.02, :job_finding => 0.2, :wage => 2000.0,
                                        :benefit => 1000.0),
                      rng = Xoshiro(seed))
    for _ in 1:n
        add_agent!(abm, true, init(sd))
    end
    return abm
end

end  # module AgentCoupling

using .AgentCoupling: AgentCoupling, _RISK_SD, _BUDGET_SD, _epidemic, _households

@testset "Coupling with Agents.jl" begin
    mod = _module()
    risk = Core.eval(mod, _RISK_SD)

    @testset "an SD model and an ABM, read each other every day" begin
        abm = _epidemic(risk)
        sim = abm.sim
        @test sim.t == 60.0
        r = results(sim)
        @test r.time == 0:0.25:60
        @test maximum(r[:perceived_risk]) > 0.05             # the agents' epidemic reached the SD model
        @test minimum(r[:contacts]) < 0.8 * r[:base_contacts]   # and it changed how they meet
        @test r[:infected_share] == last(abm.shares)
        # the same seed, the same coupled run
        again = _epidemic(risk)
        @test again.shares == abm.shares && _same(results(again.sim), r)
        @test _epidemic(risk; seed = 1).shares != abm.shares
        # the SD side is the SD model given the agents' shares day by day: the
        # coupling adds nothing to it
        alone = init(risk)
        for s in abm.shares
            alone[:infected_share] = s
            step!(alone, 1.0, true)
        end
        @test _same(results(alone), r)
        # without the feedback (people meet as much whatever the risk) the
        # epidemic grows faster
        careless = _epidemic(risk; params = (; caution = 0.0))
        @test maximum(careless.shares) > maximum(abm.shares)
    end

    @testset "an SD model inside each agent" begin
        before = PySD._MODELS[]
        budget = Core.eval(mod, _BUDGET_SD)
        @test PySD._MODELS[] == before + 1                    # built (compiled) once
        abm = _households(budget)
        step!(abm, 120)
        @test PySD._MODELS[] == before + 1                    # 200 runs, no new model
        hs = collect(AgentCoupling.allagents(abm))
        @test all(h -> h.budget.t == 120.0, hs)
        @test length(unique(h.budget[:savings] for h in hs)) > 1   # each its own run
        # a household that always had its job: the budget model's own run
        steady = init(budget)
        for _ in 1:120
            steady[:income] = 2000.0
            step!(steady, 1.0, true)
        end
        @test _same(results(steady), run_model(budget))
        # each run alone: one household's results are its model given its incomes
        h = first(hs)
        @test results(h.budget).time == 0:0.25:120
        @test results(h.budget)[:savings][1] == 1000.0
    end
end
