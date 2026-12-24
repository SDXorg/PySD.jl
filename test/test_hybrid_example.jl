# The documentation's hybrid model (docs/src/hybrid_example.md): its code,
# taken from the page itself (all but the figures), run and checked, so that
# the example can't break unnoticed.

# the page's `@example hybrid` blocks, without those that draw figures
function _hybrid_code()
    page = read(joinpath(@__DIR__, "..", "docs", "src", "hybrid_example.md"), String)
    blocks = [m.captures[1] for m in eachmatch(r"```@example hybrid\n(.*?)```"s, page)]
    @assert length(blocks) > 5
    return join(filter(b -> !occursin("CairoMakie", b) && !occursin("Figure(", b), blocks), "\n")
end

@testset "Documentation: the hybrid SD and agents model" begin
    mod = Module()
    Base.include_string(mod, _hybrid_code(), "hybrid_example.md")
    town, runs, peaks = mod.town, mod.runs, mod.peaks
    DAYS = mod.DAYS
    r = results(town.sim)
    # the SD side ran the whole horizon, with every step saved
    @test town.sim.t == DAYS && r.time == 0:0.25:DAYS
    # agents are conserved: every day, as many as at the start, in some state
    @test length(town.counts) == DAYS
    @test all(c -> sum(values(c)) == 400, town.counts)
    @test mod.nagents(town) == 400
    # the epidemic happened, and filled the hospital
    @test maximum(c[:I] for c in town.counts) > 20
    @test maximum(r[:patients]) > 1
    # beds are never negative, and the policy and contact factor stay in range
    for x in values(runs), res in x
        @test all(>=(0), res[:patients])
        @test all(p -> 0 <= p <= 1, res[:policy])
        @test all(c -> 0.2 - 1e-12 <= c <= 1, res[:contact_factor])
    end
    # without a reaction the policy never moves
    @test all(res -> all(==(0), res[:policy]), runs[0.0])
    # the town's reaction lowers the hospital's peak, on average over the seeds
    @test sum(peaks[1.0]) < sum(peaks[0.0])
    # the same seed, the same run (the page shows it too)
    again = mod.run_town(; seed = 1)
    @test again.counts == town.counts && results(again.sim)[:patients] == r[:patients]
    @test mod.run_town(; seed = 2).counts != town.counts
    # the SD side is the SD model given the day's admissions: the coupling adds nothing
    @test length(town.admissions) == DAYS && sum(town.admissions) > 0
    alone = init(mod.sd)
    for a in town.admissions
        alone[:admissions_today] = a
        step!(alone, 1.0, true)
    end
    @test _same(results(alone), r)
end
