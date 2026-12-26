# A small model built and run while Julia precompiles PySD: what every model
# needs (reading @equations, resolving, lowering, generating the code, reading
# Excel sheets, the runs' machinery, the operators, reading results, checking
# units) is then compiled once and saved with the package, not compiled again
# in each session.  What is the model's own (its equations, for the types of
# its values) is compiled for each model, when it first runs.
# (in a `let`: at the top level, Julia 1.10 would make its names globals of
# PySD's, clashing with the names PySD imports, as `path`)
PrecompileTools.@setup_workload let
    region = Dim{:region}([:north, :south])
    sector = Dim{:sector}([:farms, :mills, :mines])
    dir = mktempdir()
    path = joinpath(dir, "inputs.xlsx")
    XLSX.openxlsx(path; mode = "w") do xf
        s = xf[1]                                             # "Sheet1"
        s["B2"] = 2.5                                         # a constant
        for (j, col) in enumerate(("C", "D", "E"))
            s["$(col)4"] = j - 1.0                            # x, or the time
            s["$(col)5"] = 1.0 / j                            # a series per row
            s["$(col)6"] = 2.0 / j
        end
    end
    # (the sheet itself: excel() would make the file a dependency of PySD)
    sheet = ExcelSheet(path, "Sheet1")
    PrecompileTools.@compile_workload begin
        set = @equations begin
            @parameters begin
                τ = 2, [unit = u"yr", description = "a time"]
                share[region] = [0.4, 0.6], [unit = NoUnits]
                weight[sector] = [1.0, 2.0, 3.0], [unit = NoUnits]
                effect = piecewise_linear(0 => 1.0, 1 => 0.5, 2 => 0.25), [unit = NoUnits]
                scale = constant(sheet, "B2"), [unit = NoUnits]
                response = lookup(sheet, "4", "C5"), [unit = NoUnits]
                responses[region] = lookup(sheet, "4", "C5"), [unit = NoUnits]
                demand = data(sheet, "4", "C5"), [unit = u"yr^-1"]
            end
            @variables begin
                stock(t), [unit = NoUnits, nonnegative = true]
                level(t)[region], [unit = NoUnits]
                flow(t), [unit = u"yr^-1"]
                inflow(t)[region], [unit = u"yr^-1"]
                grid(t)[region, sector], [unit = NoUnits]
                total(t), [unit = NoUnits]
                north(t), [unit = NoUnits]
                smoothed(t), [unit = NoUnits]
                delayed(t)[region], [unit = u"yr^-1"]
                ratio(t), [unit = NoUnits]
                past(t), [unit = NoUnits]
                read(t)[region], [unit = NoUnits]
            end
            ∂t(stock) ~ flow
            stock(t₀) ~ 10
            ∂t(level) ~ inflow .- delayed
            level(t₀) ~ 1
            flow ~ ifelse(t < 5, 1 / τ, -stock / τ) * effect(min(2, max(0, stock / 10))) + demand(t) / 100
            inflow ~ share .* flow
            grid ~ level .* weight
            total ~ sum_over(sum_over(grid, sector), region)
            north ~ level[region = At(:north)]
            smoothed ~ smooth(total, τ; order = 3)
            delayed ~ delay(inflow, τ)
            ratio ~ zidz(north, total) + xidz(smoothed, total, 1.0)
            past ~ stock(t - 1; init = 0)
            read ~ responses(level) .* response(1.5) .* scale
        end
        for numerics in (:julia, :python)
            m = Model(set; time = 0:0.25:10, saveat = 1, time_unit = u"yr", numerics, inputs = (; sheet))
            r = run_model(m; params = (; τ = 3.0))
            r[:stock], r[:level], r[:share], keys(r)
            check_units(m)
        end
    end
    # (nothing of the sheet kept with the package, and its models not counted)
    _MODELS[] = 0
    lock(_CACHE_LOCK) do
        empty!(_XLSX_CACHE)
        empty!(_SHEET_CACHE)
    end
    rm(dir; recursive = true, force = true)
end
