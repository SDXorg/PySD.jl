# A synthetic model of about `n` names in the DSL, written as a translated
# model is: two dimensions, parameters (numbers, arrays, lookups), stocks with
# their flows, chains of auxiliaries with arithmetic, `ifelse`, `min` and
# `max`, selections (`At`), sums over a dimension, smooths and delays.  The
# same `n` gives the same model, so that timings can be compared.
#
#     include("synthetic.jl")
#     code = synthetic_model(2000)        # the code, a String
#     m = include_string(Module(), "using PySD, DimensionalData\n" * code)

function synthetic_model(n::Integer)
    np = max(12, n ÷ 5)                 # parameters
    ns = max(2, n ÷ 10)                 # stocks
    na = max(2, n - np - ns)            # auxiliaries
    # dimensions of each auxiliary (0: none, 1: region, 2: region × sector) and stock
    adims(i) = i % 6 == 0 ? 1 : i % 17 == 0 ? 2 : 0
    sdims(i) = i % 6 == 0 ? 1 : 0
    # a number, or an array over region, from a name of those dimensions
    number(x, d) = d == 0 ? x : d == 1 ? "$x[region = At(:north)]" : "sum_over(sum_over($x, sector), region)"
    byregion(x, d) = d == 2 ? "sum_over($x, sector)" : x
    # parameters: every 7th an array over region, every 11th a lookup, the others numbers
    isarray(k) = k % 7 == 0 && k % 11 != 0
    islookup(k) = k % 11 == 0
    number_p(i) = (k = i % np + 1; isarray(k) || islookup(k) ? 1 : k)
    array_p(i) = (k = 7 * (i % (np ÷ 7) + 1); k % 11 == 0 ? 7 : k)
    lookup_p(i) = 11 * (i % (np ÷ 11) + 1)

    io = IOBuffer()
    println(io, "const region = Dim{:region}([:north, :south, :east, :west])")
    println(io, "const sector = Dim{:sector}([:farms, :mines, :mills])")
    println(io, "synthetic = @equations begin")
    println(io, "    @parameters begin")
    println(io, "        by_sector[sector] = [1.0, 0.5, 0.25], [unit = NoUnits]")
    for k in 1:np
        value = isarray(k) ? "[$(k % 3 + 1).0, 2.0, 3.0, $(k % 5 + 1).0]" :
                islookup(k) ? "piecewise_linear(0 => 1.0, 1 => 0.$(k % 9 + 1), 2 => 0.5)" : string(1 + (k % 13) / 10)
        println(io, "        p$k", isarray(k) ? "[region]" : "", " = ", value, ", [unit = NoUnits]")
    end
    println(io, "    end")
    println(io, "    @variables begin")
    for i in 1:ns
        println(io, "        s$i(t)", sdims(i) == 1 ? "[region]" : "", ", [unit = NoUnits]")
    end
    for i in 1:na
        println(io, "        a$i(t)", ("", "[region]", "[region, sector]")[adims(i) + 1], ", [unit = NoUnits]")
    end
    println(io, "    end")
    for i in 1:na
        # reads the auxiliary before it and a stock
        x, dx = i > 1 ? ("a$(i - 1)", adims(i - 1)) : ("s1", sdims(1))
        j = i % ns + 1
        y, dy = "s$j", sdims(j)
        p = "p$(number_p(i))"
        rhs = if adims(i) == 1
            "p$(array_p(i)) .* $(byregion(x, dx)) .+ $(number(y, dy)) ./ $p"
        elseif adims(i) == 2
            "$(byregion(x, dx)) .* by_sector .* $p"
        else
            xs, ys = number(x, dx), number(y, dy)
            k = i % 8
            k == 0 ? "ifelse(t < 5, $xs, $ys) * $p" :
            k == 1 ? "max(0, $xs - $ys / $p)" :
            k == 2 ? "min($xs, $p) + $ys" :
            k == 3 ? "p$(lookup_p(i))($xs / (abs($ys) + 1))" :
            k == 4 ? "smooth($xs, $p)" :
            k == 5 ? "delay($ys, $p + 1; order = 3)" :
            "($xs + $ys) * $p / 10"
        end
        println(io, "    a$i ~ ", rhs)
    end
    for i in 1:ns
        j = (7i) % na + 1
        f, df = "a$j", adims(j)
        flow = sdims(i) == 1 ? byregion(f, df) : number(f, df)
        println(io, "    ∂t(s$i) ~ ($flow - s$i) / 10")
        println(io, "    s$i(t₀) ~ ", i % 3 + 1)
    end
    println(io, "end")
    println(io, "Model(synthetic; time = 0:0.25:20, saveat = 1, time_unit = u\"s\")")
    return String(take!(io))
end
