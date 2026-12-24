# Saving results (src/dsl/export.jl, ext/PySDParquet2Ext.jl, ext/PySDCSVExt.jl):
# each step on its own (choose names, choose times, a table, DimArrays, a
# writer) and chained, and every format read back.
using DimensionalData: Dim, At, DimArray, DimStack, Ti, dims, metadata, lookup
import Tables
using NCDatasets
using Parquet2: Parquet2
using CSV: CSV
using ForwardDiff: Dual

_export_dsl(name) = Base.include(_module(), joinpath(@__DIR__, "dsl", name * ".jl"))
# a long table's columns, as vectors
_cols(t) = Tables.columntable(t)

@testset "Saving results" begin
    m = _export_dsl("arrays")
    r = run_model(m)
    n = length(r.time)

    @testset "select_variables: results in, results out" begin
        r2 = select_variables(r, [:s, "total", :m])
        @test r2 isa Results
        @test keys(r2) == [:m, :s, :total]                    # in the model's order
        @test r2[:s] == r[:s] && r2.time === r.time            # the same values, not a copy
        @test haskey(r2, :s) && !haskey(r2, :flow) && !haskey(r2, :nothing_like_it)
        @test_throws KeyError r2[:flow]
        @test keys(select_variables(r, :total)) == [:total]   # one name
        @test select_variables(r, nothing) === r
        @test keys((r |> select_variables([:total]))) == [:total]   # curried, to chain
        @test isempty(keys(select_variables(r, Symbol[])))
        @test_throws ArgumentError select_variables(r, [:no_such_name])
        @test_throws ArgumentError select_variables(r2, [:flow])   # dropped by the first selection
        @test keys(select_variables(r2, [:s])) == [:s]
        # the run, its own results untouched
        @test :flow in keys(r)
        # lookups are functions, not values: not to be chosen, never in a table
        if HAS_TEST_MODELS
            mod = _module()
            Core.eval(mod, :(const INPUTS = $(joinpath(TEST_MODELS, "get_lookups_subscripted_args"))))
            lk = run_model(Base.include(mod, joinpath(@__DIR__, "dsl", "get_lookups_subscripted_args.jl")))
            @test_throws ArgumentError select_variables(lk, [:lookup_1d])
            vs = Set(_cols(results_table(lk)).variable)
            @test "r1d" in vs && !("lookup_1d" in vs)
        end
    end

    @testset "select_times" begin
        r2 = select_times(r; every = 2)
        @test r2 isa Results
        @test r2.time == r.time[1:2:end]
        @test r2[:total] == r[:total][1:2:end]
        @test select_times(r; saveat = 1).time == [0.0, 1.0, 2.0]
        @test select_times(r; every = 2, saveat = 1).time == [0.0, 1.0, 2.0]
        @test (r |> select_times(every = 4)).time == [0.0, 2.0]
        @test_throws ArgumentError select_times(r; every = 0)
        @test_throws ArgumentError select_times(r; saveat = -1)
        @test_throws ArgumentError select_times(r; saveat = :x)
        # in either order, the same results
        a = r |> select_variables([:s]) |> select_times(every = 2)
        b = r |> select_times(every = 2) |> select_variables([:s])
        @test keys(a) == keys(b) && a.time == b.time && a[:s] == b[:s]
        @test isequal(_cols(results_table(a)), _cols(results_table(b)))
    end

    @testset "DimArray per name, dimarrays" begin
        s = DimArray(r, :s)
        @test collect(lookup(dims(s, Ti))) == r.time
        @test size(s) == (n, 3, 2)
        @test s[Ti = At(r.time[end])] == r[:s][end]
        @test metadata(s)["description"] == "a stock with two dimensions"
        @test metadata(s)["units"] == "1" && metadata(s)["kind"] == "stock"
        @test metadata(DimArray(r, :flow))["units"] == "s^-1"
        @test metadata(lookup(dims(s, Ti)))["units"] == "s"
        @test DimArray(r, :rate)[] == 0.1 && ndims(DimArray(r, :rate)) == 0
        @test parent(DimArray(r, :m)) == parent(r[:m])
        @test DimArray(r, "total") == r[:total]
        @test_throws KeyError DimArray(select_variables(r, [:s]), :total)
        pairs_ = collect(dimarrays(select_variables(r, [:s, :rate])))
        @test first.(pairs_) == [:rate, :s]
        @test last(pairs_[2]) == s
        # the DimStack is made of them
        @test DimStack(r)[:s] == s
    end

    @testset "the long table" begin
        t = results_table(r)
        @test Tables.istable(t) && Tables.columnaccess(t)
        @test Tables.columns(t) === t
        names = Tables.columnnames(t)
        @test names[1:2] == [:variable, :element] && names[end-1:end] == [:time, :value]
        @test Set(names[3:end-2]) == Set([:years, :a, :b, :a1])
        sch = Tables.schema(t)
        @test sch.types[1] == String && sch.types[end] == Float64 && sch.types[3] == Union{Missing,String}
        c = _cols(t)
        # rows: every element of every name with values, at every time
        isparam(name) = m.byname[name].kind in (:parameter, :constant)
        nrows = sum(name -> length(DimArray(r, name)) * (isparam(name) ? n : 1), PySD._tabular_names(r))
        @test length(c.value) == nrows
        # a 2-D stock: its element (y, q) at each time, with its labels
        rows = findall(i -> c.variable[i] == "s" && c.element[i] == "y,q", eachindex(c.value))
        @test c.time[rows] == r.time
        @test c.value[rows] == [x[a = At(:y), b = At(:q)] for x in r[:s]]
        @test all(==("y"), c.a[rows]) && all(==("q"), c.b[rows]) && all(ismissing, c.years[rows])
        # the first dimension slowest, as the wide table's columns
        @test unique(c.element[c.variable .== "s"]) == ["x,p", "x,q", "y,p", "y,q", "z,p", "z,q"]
        # a scalar: element "", no labels
        tot = c.variable .== "total"
        @test all(==(""), c.element[tot]) && c.value[tot] == r[:total] && all(ismissing, c.a[tot])
        # a parameter, at every time; numeric labels as strings
        @test count(c.variable .== "rate") == n
        @test "2000" in c.years
        # the lazy columns read what the parts hold
        parts = collect(Tables.partitions(results_table(r; partition_rows = 7)))
        @test length(parts) > 1
        for name in names
            @test isequal(reduce(vcat, [Tables.getcolumn(p, name) for p in parts]), getproperty(c, name))
        end
        # the parts' labels: references to their distinct values (DataAPI)
        pv = Tables.getcolumn(parts[1], :variable)
        @test pv isa PySD.PooledLabels && PySD.DataAPI.refpool(pv)[PySD.DataAPI.refarray(pv)] == collect(pv)
        pa = Tables.getcolumn(parts[1], :a)
        @test isequal(PySD.DataAPI.refpool(pa)[PySD.DataAPI.refarray(pa)], collect(pa))
        @test_throws BoundsError Tables.getcolumn(t, :value)[nrows + 1]
        @test_throws BoundsError Tables.getcolumn(t, length(names) + 1)
        @test_throws ArgumentError Tables.getcolumn(t, :nope)
        @test occursin("rows", sprint(show, t))
        # options
        c1 = _cols(results_table(r; constants = :first))
        @test count(c1.variable .== "rate") == 1 && c1.time[findfirst(==("rate"), c1.variable)] == r.time[1]
        @test count(c1.variable .== "m") == 9
        c0 = _cols(results_table(r; constants = :none))
        @test !("rate" in c0.variable) && "s" in c0.variable
        @test Tables.columnnames(results_table(r; element = false)) == [:variable; names[3:end]]
        @test Tables.columnnames(results_table(r; dimensions = false)) == [:variable, :element, :time, :value]
        @test Tables.columnnames(results_table(r; element = false, dimensions = false)) == [:variable, :time, :value]
        @test isequal(_cols(results_table(r; element = false)).a, c.a)
        @test isequal(_cols(r |> results_table(constants = :none)), c0)   # curried
        @test_throws ArgumentError results_table(r; layout = :tall)
        @test_throws ArgumentError results_table(r; constants = :some)
        @test_throws ArgumentError results_table(r; layout = :wide, constants = :first)
        # nothing chosen: the columns, no rows
        e = results_table(select_variables(r, Symbol[]))
        @test Tables.columnnames(e) == [:variable, :element, :time, :value]
        @test length(_cols(e).value) == 0
        @test length(collect(Tables.partitions(e))) == 1
    end

    @testset "the wide table" begin
        w = results_table(r; layout = :wide)
        @test Tables.columnnames(w) == Tables.columnnames(Tables.columns(r))
        w2 = r |> select_variables([:s, :rate]) |> select_times(every = 2) |> results_table(layout = :wide)
        @test Tables.columnnames(w2) == [:time; :rate; Symbol.("s[" .* ["x,p", "x,q", "y,p", "y,q", "z,p", "z,q"] .* "]")]
        @test Tables.getcolumn(w2, :time) == r.time[1:2:end]
        @test Tables.getcolumn(w2, Symbol("s[z,q]")) == [x[a = At(:z), b = At(:q)] for x in r[:s][1:2:end]]
        @test :rate ∉ Tables.columnnames(results_table(r; layout = :wide, constants = :none))
    end

    @testset "formats: from the extension, helpful errors" begin
        @test PySD.file_format("a/b.PARQUET") === :parquet
        @test PySD.file_format("x.pq") === :parquet
        @test PySD.file_format("x.nc") === :netcdf && PySD.file_format("x.nc4") === :netcdf
        @test PySD.file_format("x.csv") === :csv && PySD.file_format("x.feather") === :arrow
        @test_throws ArgumentError PySD.file_format("x.xlsx")
        @test_throws ArgumentError save_results(r, "run.xlsx")
        err(f) = try f(); "" catch e; sprint(showerror, e) end
        @test occursin("Arrow.write", err(() -> save_results(r, joinpath(mktempdir(), "r.arrow"))))
        @test occursin("can't write", err(() -> PySD.write_table(PySD.FileFormat(:xlsx), "x", results_table(r))))
        # without the package, which one to load (a fresh session: here they are loaded)
        code = """using PySD
            mod = Module(); Core.eval(mod, :(using PySD, DimensionalData))
            r = run_model(Base.include(mod, $(repr(joinpath(@__DIR__, "dsl", "teacup.jl")))))
            for (f, pkg) in (("r.parquet", "Parquet2"), ("r.csv", "CSV"))
                msg = try save_results(r, joinpath(mktempdir(), f)); "" catch e; sprint(showerror, e) end
                occursin("load \$pkg", msg) || exit(1)
            end"""
        @test success(`$(Base.julia_cmd()) --startup-file=no --project=$(Base.active_project()) -e $code`)
    end

    @testset "NetCDF" begin
        dir = mktempdir()
        path = joinpath(dir, "r.nc")
        @test save_results(r, path) == path
        NCDataset(path) do ds
            @test ds.attrib["Conventions"] == "CF-1.8"
            @test startswith(ds.attrib["source"], "PySD.jl")
            @test ds["time"][:] == r.time
            @test ds["time"].attrib["units"] == "s" && ds["time"].attrib["axis"] == "T"
            @test ds["a"][:] == ["x", "y", "z"] && ds["b"][:] == ["p", "q"]
            @test ds["years"][:] == [2000, 2001, 2002]               # numeric labels as numbers
            # (time, a, b) in the file: NCDatasets lists them reversed
            @test dimnames(ds["s"]) == ("b", "a", "time")
            @test permutedims(Array(ds["s"]), (3, 2, 1)) == parent(DimArray(r, :s))
            @test ds["s"].attrib["description"] == "a stock with two dimensions"
            @test ds["s"].attrib["units"] == "1" && ds["s"].attrib["kind"] == "stock"
            @test ds["flow"].attrib["units"] == "s^-1"
            @test dimnames(ds["flow"]) == ("a", "b", "time")         # declared (b, a)
            @test ds["total"][:] == r[:total]
            @test ds["rate"][] == 0.1 && dimnames(ds["rate"]) == ()  # a parameter: no time
            @test dimnames(ds["m"]) == ("a1", "a")
            @test !haskey(ds, "lookup")
        end
        # choosing names and times; global attributes; compression off
        p2 = save_results(r, joinpath(dir, "r2.nc"); variables = [:s], every = 2,
                          deflatelevel = 0, attrib = ["title" => "base"])
        NCDataset(p2) do ds
            @test ds["time"][:] == r.time[1:2:end]
            @test !haskey(ds, "total") && haskey(ds, "s")
            @test ds.attrib["title"] == "base"
        end
        # chained, and the DimStack: the same file
        p3 = r |> select_variables([:s, :rate]) |> save_results(joinpath(dir, "r3.nc"))
        p4 = PySD.write_netcdf(joinpath(dir, "r4.nc"), DimStack(select_variables(r, [:s, :rate])))
        NCDataset(p3) do d3; NCDataset(p4) do d4
            @test Array(d3["s"]) == Array(d4["s"]) && d3["rate"][] == d4["rate"][]
            @test d3["s"].attrib["units"] == d4["s"].attrib["units"]
        end; end
    end

    @testset "NetCDF: any DimArrays" begin
        dir = mktempdir()
        region = Dim{:region}(["north", "south"])
        sub = Dim{:region}(["north"])                                # a subrange, the same name
        x = DimArray([1.0 2.0; 3.0 4.0], (region, Dim{:k}(1:2)); metadata = Dict("units" => "kg", "flag" => true))
        y = DimArray([5.0], (sub,))
        z = DimArray(Float32[1, 2], (region,))
        PySD.write_netcdf(joinpath(dir, "nt.nc"), (; x, y, z))
        NCDataset(joinpath(dir, "nt.nc")) do ds
            @test Array(ds["x"]) == permutedims(parent(x))
            @test ds["x"].attrib["units"] == "kg" && !haskey(ds["x"].attrib, "flag")
            @test dimnames(ds["y"]) == ("region_2",) && ds["region_2"][:] == ["north"]
            @test eltype(ds["z"]) == Float32
            @test ds["k"][:] == [1, 2]
        end
        PySD.write_netcdf(joinpath(dir, "d.nc"), Dict("x" => x))
        PySD.write_netcdf(joinpath(dir, "p.nc"), ["x" => x, "y/2" => y])
        NCDataset(joinpath(dir, "p.nc")) do ds
            @test haskey(ds, "x") && haskey(ds, "y_2")                # no / in NetCDF names
        end
        PySD.write_netcdf(joinpath(dir, "one.nc"), DimArray([1.0, 2.0], (region,)))
        NCDataset(ds -> (@test haskey(ds, "data")), joinpath(dir, "one.nc"))
        PySD.write_netcdf(joinpath(dir, "named.nc"), DimArray([1.0, 2.0], (region,); name = :w))
        NCDataset(ds -> (@test haskey(ds, "w")), joinpath(dir, "named.nc"))
        # a variable named as a dimension, Int values, more variables by later calls
        NCDataset(joinpath(dir, "open.nc"), "c") do ds
            coords = PySD.NetCDFCoordinates()
            PySD.write_netcdf!(ds, ["region" => DimArray([1, 2], (region,))]; coords)
            PySD.write_netcdf!(ds, ["other" => z]; coords)
            @test PySD.netcdf_variable!(ds, "other", z; coords) == "other_2"
        end
        NCDataset(joinpath(dir, "open.nc")) do ds
            @test ds["region"][:] == ["north", "south"]               # the coordinate
            @test ds["region_2"][:] == [1, 2] && eltype(ds["region_2"]) == Int
            @test dimnames(ds["other"]) == ("region",)
        end
        # numbers NetCDF can't hold
        @test_throws ArgumentError PySD.write_netcdf(joinpath(dir, "s.nc"), ["s" => DimArray(["a", "b"], (region,))])
        PySD.write_netcdf(joinpath(dir, "r.nc"), ["q" => DimArray([1 // 2, 1 // 4], (region,))])
        NCDataset(ds -> (@test ds["q"][:] == [0.5, 0.25]), joinpath(dir, "r.nc"))
        @test_throws ArgumentError PySD.write_netcdf(joinpath(dir, "dual.nc"),
                                                     ["d" => DimArray([Dual(1.0, 1.0)], (sub,))])
    end

    @testset "Parquet (Parquet2)" begin
        dir = mktempdir()
        c = _cols(results_table(r))
        path = save_results(r, joinpath(dir, "r.parquet"))
        back = Tables.columntable(Parquet2.Dataset(path))
        @test keys(back) == keys(c)
        for k in keys(c)
            @test isequal(collect(getproperty(back, k)), getproperty(c, k))
        end
        # the 2-D stock, with its dimensions
        rows = findall(i -> back.variable[i] == "s" && back.a[i] == "z" && back.b[i] == "p", eachindex(back.value))
        @test back.value[rows] == [x[a = At(:z), b = At(:p)] for x in r[:s]]
        # choosing, table options and the writer's options; written in parts
        p2 = save_results(r, joinpath(dir, "r2.parquet"); variables = [:s, :total], saveat = 1,
                          element = false, compression_codec = :zstd, partition_rows = 5)
        ds2 = Parquet2.Dataset(p2)
        b2 = Tables.columntable(ds2)
        @test :element ∉ keys(b2) && Set(b2.variable) == Set(["s", "total"])
        @test Set(b2.time) == Set([0.0, 1.0, 2.0])
        @test length(collect(Tables.partitions(ds2))) > 1
        # any table goes through the same writer
        PySD.write_table(joinpath(dir, "w.parquet"), results_table(r; layout = :wide))
        bw = Tables.columntable(Parquet2.Dataset(joinpath(dir, "w.parquet")))
        @test collect(getproperty(bw, Symbol("s[y,q]"))) == Tables.getcolumn(Tables.columns(r), Symbol("s[y,q]"))
        PySD.write_table(joinpath(dir, "own.parquet"), (a = [1, 2], b = ["x", "y"]))
        @test collect(Tables.columntable(Parquet2.Dataset(joinpath(dir, "own.parquet"))).b) == ["x", "y"]
    end

    @testset "CSV" begin
        dir = mktempdir()
        c = _cols(results_table(r))
        path = save_results(r, joinpath(dir, "r.csv"); partition_rows = 50)   # in parts, appended
        back = CSV.File(path; types = Dict(:element => String, :years => String))
        @test length(back) == length(c.value)
        @test back.value == c.value && back.time == c.time && collect(back.variable) == c.variable
        @test isequal(collect(back.a), c.a)
        # chained, with the writer's options
        p2 = r |> select_variables([:s]) |> save_results(joinpath(dir, "s.tsv"); format = :csv, delim = '\t')
        b2 = CSV.File(p2; delim = '\t')
        @test length(b2) == 6n && all(==("s"), b2.variable)
        # an empty selection: the header
        p3 = save_results(r, joinpath(dir, "e.csv"); variables = Symbol[])
        @test readline(p3) == "variable,element,time,value"
        # the wide layout
        p4 = save_results(r, joinpath(dir, "w.csv"); layout = :wide, variables = [:total])
        @test CSV.File(p4).total == r[:total]
    end
end
