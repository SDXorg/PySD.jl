# Spatial models (src/geo.jl and the extensions for GeoInterface, Rasters and
# GeoDataFrames), on a tiny raster and two polygons made here.
using Rasters, ArchGDAL, GeoDataFrames, GeoJSON
import GeoInterface as GI
using Statistics: mean
using DimensionalData: Dim, X, Y, Ti, DimArray, dims, At
using DimensionalData.Lookups: Intervals, Start
import NCDatasets

const GEO_CRS = EPSG(3035)
geo_xs() = X(Projected(0.0:100.0:500.0; sampling = Intervals(Start()), crs = GEO_CRS))
geo_ys() = Y(Projected(0.0:100.0:300.0; sampling = Intervals(Start()), crs = GEO_CRS))
geo_square(x0, x1) = GI.Polygon([[(x0, 0.0), (x1, 0.0), (x1, 400.0), (x0, 400.0), (x0, 0.0)]])

# land cover: forest (1) west of x = 300, farmland (2) east, no data (0) in one corner
function geo_landcover()
    a = Int32[i <= 3 ? 1 : 2 for i in 1:6, j in 1:4]
    a[6, 4] = 0
    return Raster(a, (geo_xs(), geo_ys()); missingval = Int32(0))
end

PySDRastersExt_wkt(x) = Base.get_extension(PySD, :PySDRastersExt)._wkt(x)

@testset "spatial models" begin
dir = mktempdir()
tif = joinpath(dir, "landcover.tif")
write(tif, geo_landcover(); force = true)
land = Raster(tif; lazy = false)                  # as read from a file: no data is `missing`
gpkg = joinpath(dir, "regions.gpkg")
GeoDataFrames.write(gpkg, (; geometry = [geo_square(0.0, 300.0), geo_square(300.0, 600.0)],
                             name = ["west", "east"], rate = [0.05, 0.10]); crs = GEO_CRS)

@testset "regions from a file, a GeoJSON.jl collection, a NamedTuple table" begin
    region = region_dim(gpkg, :name)
    @test collect(region) == [:west, :east]
    @test PySD._dname(region) === :region
    @test length(region_geometry(region)) == 2
    @test GI.isgeometry(region_geometry(region)[1])
    @test region_crs(region) !== nothing
    @test parent(region_attribute(region, :rate)) == [0.05, 0.10]
    @test parent(region_attribute(region, "rate")) == [0.05, 0.10]
    @test collect(region_dim(gpkg, "name"; name = :zone, layer = 0)) == [:west, :east]

    json = """{"type": "FeatureCollection", "features": [
        {"type": "Feature", "properties": {"name": "west", "rate": 0.05},
         "geometry": {"type": "Polygon", "coordinates": [[[0,0],[300,0],[300,400],[0,400],[0,0]]]}},
        {"type": "Feature", "properties": {"name": "east", "rate": 0.1},
         "geometry": {"type": "Polygon", "coordinates": [[[300,0],[600,0],[600,400],[300,400],[300,0]]]}}]}"""
    fc = GeoJSON.read(json)
    r2 = region_dim(fc, :name; name = :zone)
    @test collect(r2) == [:west, :east]
    @test parent(region_attribute(r2, :rate)) == [0.05, 0.1]
    # a feature collection that isn't a table
    features = GI.FeatureCollection([GI.Feature(geo_square(0.0, 300.0); properties = (; name = "w", k = 1)),
                                     GI.Feature(geo_square(300.0, 600.0); properties = (; name = "e", k = 2))])
    r3 = region_dim(features, :name)
    @test collect(r3) == [:w, :e]
    @test parent(region_attribute(r3, :k)) == [1, 2]
    @test_throws "no property `nope`" region_dim(features, :nope)

    nt = (; geometry = [geo_square(0.0, 300.0), geo_square(300.0, 600.0)], id = [1, 2])
    r4 = region_dim(nt, :id)
    @test collect(r4) == [1, 2]
    @test region_crs(r4) === nothing

    @test_throws "no column `nope`" region_dim(nt, :nope)
    @test_throws "no geometry column" region_dim((; shape = [1, 2], id = [1, 2]), :id)
    @test_throws "missing values" region_dim((; geometry = nt.geometry, id = [1, missing]), :id)
    @test_throws "not a Int64" region_dim(3, :id)
    @test_throws "no file" region_dim(joinpath(dir, "none.gpkg"), :name)
    @test_throws "must be unique" region_dim([:a, :a], [nothing, nothing])
    @test_throws "1 geometries for 2" region_dim([:a, :b], [nothing])
    @test_throws "Tables.jl table" region_dim([:a], [nothing]; attributes = 3)
    @test_throws "of 2 rows for 1" region_dim([:a], [nothing]; attributes = (; x = [1, 2]))
    @test_throws "no column `pop`" region_attribute(region, :pop)
    @test_throws "has no attribute table" region_attribute(region_dim([:a], [nothing]), :x)
    @test_throws "has no geometries" region_geometry(Dim{:region}([:a]))
    @test_throws "has no geometries" region_crs(Dim{:region}([:a]))
end

@testset "cells of a raster" begin
    cell = grid_cells(land)
    @test length(cell) == 23
    g = cell_grid(cell)
    @test g isa CellGrid && length(g) == 23
    @test sprint(show, g) == "CellGrid(23 of 6×4 cells)"
    @test g == cell_grid(grid_cells(land)) && hash(g) == hash(cell_grid(grid_cells(land)))
    @test cell_grid(Dim{:a}(1:2)) === nothing
    # the same cells from a Raster with a sentinel missingval, and from a plain DimArray
    @test length(grid_cells(geo_landcover())) == 23
    plain = DimArray(Float64[1 NaN; 2 3], (X(1:2), Y(1:2)))
    @test length(grid_cells(plain; name = :c)) == 3
    @test length(grid_cells(DimArray([true false; true true], (X(1:2), Y(1:2))))) == 3

    forest = cell_values(land .== 1, cell)
    @test dims(forest) == (cell,)
    @test sum(forest) == 12
    @test parent(grid_array(forest))[1:3, :] == ones(3, 4)
    @test isnan(parent(grid_array(forest))[6, 4])
    @test parent(grid_array(forest; missingval = -1.0))[6, 4] == -1.0
    # other dimensions stay, both ways
    stacked = Raster(cat(parent(land), 2 .* parent(land); dims = 3), (dims(land)..., Dim{:k}([:a, :b])))
    both = cell_values(stacked, cell)
    @test size(both) == (23, 2)
    @test size(grid_array(both)) == (6, 4, 2)

    @test_throws "two dimensions" grid_cells(stacked)
    @test_throws "dimensions X and Y" grid_cells(DimArray(ones(2, 2), (Dim{:a}(1:2), Dim{:b}(1:2))))
    @test_throws "no cell with a value" grid_cells(DimArray([NaN NaN], (X(1:1), Y(1:2))))
    @test_throws "isn't a dimension of raster cells" cell_values(land, Dim{:cell}(1:3))
    @test_throws "isn't on the grid" cell_values(DimArray(ones(6), (Dim{:a}(1:6),)), cell)
    @test_throws "isn't the grid's" cell_values(DimArray(ones(6, 4), (X(1:6), Y(1:4))), cell)
    @test_throws "no dimension of raster cells" grid_array(DimArray(ones(2), (Dim{:a}(1:2),)))
    # arithmetic drops the grid from the dimension's metadata: give the cells
    doubled = forest .* 2
    @test_throws "grid_array(x, cell)" grid_array(doubled)
    @test isequal(parent(grid_array(doubled, cell)), 2 .* parent(grid_array(forest)))
    @test parent(grid_array(doubled, cell; missingval = -1.0))[6, 4] == -1.0
    @test size(grid_array(both .+ 0, cell)) == (6, 4, 2)
    @test_throws "isn't a dimension of raster cells" grid_array(doubled, Dim{:cell}(1:23))
    @test_throws "no dimension `c`" grid_array(doubled, grid_cells(land; name = :c))
    @test_throws "isn't the cells given" grid_array(DimArray(ones(3), (Dim{:cell}(1:3),)), cell)
end

@testset "on the grid: resampling, areas" begin
    cell = grid_cells(land)
    @test on_grid(land, cell) === land || dims(on_grid(land, cell)) == dims(land)
    # a raster on a finer grid, brought to the model's
    fx = X(Projected(0.0:50.0:550.0; sampling = Intervals(Start()), crs = GEO_CRS))
    fy = Y(Projected(0.0:50.0:350.0; sampling = Intervals(Start()), crs = GEO_CRS))
    fine = Raster(Float64[x < 300 ? 1.0 : 0.0 for x in 0.0:50.0:550.0, y in 0.0:50.0:350.0], (fx, fy);
                  missingval = NaN)
    coarse = on_grid(fine, cell; method = :average)
    @test size(coarse) == (6, 4)
    @test parent(cell_values(coarse, cell))[1:3] ≈ ones(3)
    @test on_grid(DimArray(parent(fine), (fx, fy)), cell; method = :average) isa Raster
    @test cell_values(on_grid(fine, land; method = :average), cell) == cell_values(coarse, cell)

    area = cell_area(cell; unit = u"ha")
    @test all(≈(1.0), area)
    @test all(≈(0.01), cell_area(cell; unit = u"km^2"))
    @test all(≈(1e4), cell_area(cell))
end

@testset "zonal statistics, cells and regions" begin
    cell = grid_cells(land)
    region = region_dim(gpkg, :name)
    forest_m2 = zonal_values(sum, (land .== 1) .* cellarea(Planar(), land), region)
    @test dims(forest_m2) == (region,)
    @test parent(forest_m2) ≈ [12e4, 0.0]
    @test parent(zonal_values(mean, land .== 2, region)) ≈ [0.0, 1.0]
    @test parent(zonal_values(sum, DimArray(parent(land .== 1), dims(land)), region)) == [12, 0]

    M = region_membership(cell, region)
    @test dims(M) == (region, cell)
    @test vec(sum(parent(M); dims = 2)) == [12, 11]
    @test all(sum(parent(M); dims = 1) .== 1)
    C = region_coverage(cell, region)
    @test parent(C) ≈ parent(M)

    forest = cell_values(land .== 1, cell)
    @test parent(M) * parent(forest) == [12, 0]
    mean_of = aggregation_matrix(M)
    @test parent(mean_of) * parent(forest) ≈ [1.0, 0.0]
    D = disaggregation_matrix(M, 1.0)
    @test dims(D) == (cell, region)
    @test sum(parent(D) * [120.0, 110.0]) ≈ 230
    @test parent(disaggregation_matrix(M, forest)) * [12.0, 5.0] ≈ parent(forest)   # east has no forest: nothing
    @test parent(aggregation_matrix(M; weights = DimArray(ones(23), (cell,)))) ≈ parent(mean_of)
    @test_throws "weights for" aggregation_matrix(M; weights = ones(3))
    @test_throws "[region, cell]" aggregation_matrix(DimArray(ones(2), (region,)))

    # the regions in another CRS than the grid
    lonlat = region_dim([:a], [geo_square(0.0, 1.0)]; crs = EPSG(4326))
    @test_throws "same CRS" region_membership(cell, lonlat)
    @test_throws "same CRS" region_coverage(cell, lonlat)
    @test_throws "same CRS" zonal_values(sum, land, lonlat)
    unknown = region_dim([:west, :east], region_geometry(region))          # no CRS: taken as the grid's
    @test parent(region_membership(cell, unknown)) == parent(M)
    @test_throws "isn't a dimension of raster cells" region_membership(Dim{:cell}(1:2), region)
end

@testset "rasters over time: data series per cell" begin
    cell = grid_cells(land)
    rain = Raster(cat(fill(1.0, 6, 4), fill(3.0, 6, 4); dims = 3), (dims(land)..., Ti([2000.0, 2010.0])))
    s = time_series(cell_values(rain, cell))
    @test dims(s) == (cell,)
    @test s[1](2005.0) ≈ 2.0
    held = time_series(cell_values(rain, cell); method = :hold_backward, time = t -> t - 2000)
    @test held[1](5.0) ≈ 1.0
    @test_throws "no time dimension" time_series(cell_values(land, cell))
end

@testset "a model on cells and regions: forest to farmland" begin
    cell = grid_cells(land)
    region = region_dim(gpkg, :name)
    suitability = cell_values(DimArray([x for x in 0.0:100.0:500.0, y in 1:4], dims(land)), cell)
    eqs = @equations begin
        @parameters begin
            area[cell] = cell_area(cell; unit = u"ha"), [unit = u"ha"]
            forest0[cell] = cell_values(landcover .== 1, cell) .* area, [unit = u"ha"]
            in_region[region, cell] = region_membership(cell, region), [unit = NoUnits]
            rate[region] = region_attribute(region, :rate), [unit = u"1/yr"]
            priority[cell] = suitability, [unit = NoUnits]
            max_clearing = 0.5, [unit = u"1/yr"]
            width = 1.0, [unit = NoUnits]
        end
        @variables begin
            forest(t)[cell], [unit = u"ha"]
            farmland(t)[cell], [unit = u"ha"]
            forest_by_region(t)[region], [unit = u"ha"]
            clearing(t)[region], [unit = u"ha/yr"]
            request(t)[region, cell], [unit = u"ha/yr"]
            allocated(t)[region, cell], [unit = u"ha/yr"]
            deforestation(t)[cell], [unit = u"ha/yr"]
        end
        ∂t(forest) ~ -deforestation
        forest(t₀) ~ forest0
        ∂t(farmland) ~ deforestation
        farmland(t₀) ~ area .- forest0
        forest_by_region ~ in_region * forest
        clearing ~ rate .* forest_by_region
        request ~ in_region .* forest .* max_clearing
        allocated ~ allocate_by_priority(request, in_region .* priority, width, clearing, cell)
        deforestation ~ sum_over(allocated, region)
    end
    m = Model(eqs; time = 0:1:10, time_unit = u"yr", inputs = (; landcover = land))
    @test isempty(check_units(m))
    res = run_model(m)
    f = res[:forest]
    @test sum(f[1]) ≈ 12
    @test sum(f[end]) ≈ 12 * 0.95^10          # west loses 5 % a year; east has no forest
    @test f[2][1] ≈ 1.0 && f[2][3] < 1.0 && sum(f[2]) ≈ 12 - 0.6   # the most suitable cells go first
    ok = check_area(res, [:forest, :farmland], :area)
    @test ok isa AreaCheck && ok.ok
    @test occursin("area conserved", sprint(show, ok))
    @test check_area(res, [:forest, :farmland], res[:area]; at = :end).ok
    bad = check_area(res, [:forest], :area; rtol = 1e-3)
    @test !bad.ok && bad.time == 0.0 && bad.absolute ≈ 1.0
    @test occursin("NOT conserved", sprint(show, bad))
    @test_throws "at = :all or :end" check_area(res, [:forest], :area; at = :middle)
    @test_throws "no classes" check_area(res, Symbol[], :area)
    # another land cover for a run: an input, as an Excel sheet
    other = Raster(fill(Int32(1), 6, 4), dims(land); missingval = Int32(0))
    @test sum(run_model(m; inputs = (; landcover = other))[:forest][1]) ≈ 23

    # results as tables, rasters and files: the generic export's pieces
    t = region_table(res, :forest_by_region, :clearing; every = 5)
    @test keys(t) == (:variable, :element, :region, :time, :value, :geometry)
    @test sort(unique(t.variable)) == ["clearing", "forest_by_region"]
    fr = t.variable .== "forest_by_region"                             # its rows: west's times, east's
    @test t.region[fr] == ["west", "west", "west", "east", "east", "east"]
    @test t.time[fr] == [0.0, 5.0, 10.0, 0.0, 5.0, 10.0]
    @test t.value[fr][1] ≈ 12 && t.value[fr][4] == 0                  # west at 0, east at 0
    @test t.value[fr][3] ≈ 12 * 0.95^10
    @test t.geometry[fr][1] === region_geometry(region)[1] && t.geometry[fr][4] === region_geometry(region)[2]
    # the same as the long results table of the same names and times, with the geometries
    chosen = res |> select_variables([:forest_by_region, :clearing]) |> select_times(every = 5)
    long = PySD.Tables.columntable(results_table(chosen))
    @test region_table(chosen) == t
    @test t.value == long.value && t.variable == long.variable && t.time == long.time
    @test region_table(res, :forest_by_region; every = 5) == region_table(select_times(select_variables(res, :forest_by_region); every = 5))
    tr = region_table(res, :rate, :in_region)        # a parameter, and a name over [region, cell]
    rate_rows, member_rows = tr.variable .== "rate", tr.variable .== "in_region"
    @test count(rate_rows) == 22 && tr.value[rate_rows][1:11] == fill(0.05, 11)
    @test tr.element[member_rows][1] == "west,1" && tr.cell[member_rows][1] == "1" && all(ismissing, tr.cell[rate_rows])
    @test keys(region_table(chosen; element = false)) == (:variable, :region, :time, :value, :geometry)
    @test length(region_table(res; constants = :none).value) < length(region_table(res).value)
    @test Set(region_table(res).variable) == Set(["forest_by_region", "clearing", "rate", "request", "allocated", "in_region"])
    @test_throws "a long table" region_table(res; layout = :wide)
    @test_throws "no column of the regions" region_table(chosen; dimensions = false)
    @test_throws "every is a whole number" region_table(res, :clearing; every = 0)
    @test_throws "isn't over a region dimension" region_table(res, :forest)
    @test_throws KeyError region_table(res, :nope)
    @test_throws "none of the results' names" region_table(select_variables(res, [:forest]))

    r = result_raster(res, :forest; every = 5)
    @test r isa Raster && size(r) == (6, 4, 3)
    @test collect(dims(r, Ti)) == [0.0, 5.0, 10.0]
    @test parent(r)[:, :, 1] ≈ parent(grid_array(f[1])) nans = true
    @test Rasters.crs(r) !== nothing
    # its values, time and metadata are DimArray(results, name)'s
    da = DimArray(select_times(res; every = 5), :forest)
    @test parent(r)[:, :, 3] ≈ parent(grid_array(da[Ti = 3])) nans = true
    @test Rasters.metadata(r)["units"] == "ha" && Rasters.metadata(r)["long_name"] == "forest"
    @test isequal(parent(result_raster(select_times(res; every = 5), :forest)), parent(r))
    @test size(result_raster(res, :area)) == (6, 4)
    @test size(result_raster(res, :allocated)) == (6, 4, 2, 11)
    @test_throws "isn't over raster cells" result_raster(res, :clearing)
    @test_throws "every is a whole number" result_raster(res, :forest; every = 0)
    @test_throws KeyError result_raster(res, :nope)

    nc = joinpath(dir, "out.nc")
    @test save_rasters(nc, res, :forest, :farmland; every = 2) == nc
    back = RasterStack(nc; lazy = false)
    @test Set(keys(back)) == Set([:forest, :farmland])
    @test size(back.forest) == (6, 4, 6)
    @test collect(dims(back, Ti)) == [0.0, 2.0, 4.0, 6.0, 8.0, 10.0]
    @test isapprox(replace(Array(back.forest[Ti = At(10.0)]), missing => NaN), parent(grid_array(f[end])); nans = true)
    @test get(Rasters.metadata(back.forest), "units", nothing) == "ha"
    # the grid's CRS as a CF grid mapping, as GDAL, QGIS and xarray read it
    NCDatasets.NCDataset(nc) do ds
        @test haskey(ds, "crs") && ds["forest"].attrib["grid_mapping"] == "crs" &&
              ds["farmland"].attrib["grid_mapping"] == "crs"
        @test ds["crs"].attrib["crs_wkt"] == ds["crs"].attrib["spatial_ref"]
        @test occursin("3035", ds["crs"].attrib["crs_wkt"])
    end
    gdal_crs = ArchGDAL.read("NETCDF:\"$nc\":forest") do ds
        ArchGDAL.toPROJ4(ArchGDAL.importWKT(ArchGDAL.getproj(ds)))
    end
    @test occursin("+proj=laea", gdal_crs)                          # EPSG:3035 is a Lambert equal-area
    @test PySDRastersExt_wkt(nothing) === nothing && PySDRastersExt_wkt(42) === nothing
    @test PySDRastersExt_wkt(Rasters.GeoFormatTypes.WellKnownText("WKT")) == "WKT"
    # the same file from the chosen results
    nc2 = joinpath(dir, "out2.nc")
    save_rasters(nc2, res |> select_variables([:forest, :farmland]) |> select_times(every = 2))
    back2 = RasterStack(nc2; lazy = false)
    @test keys(back2) == keys(back)
    @test isequal(Array(back2.forest), Array(back.forest)) && isequal(Array(back2.farmland), Array(back.farmland))
    all_nc = joinpath(dir, "all.nc")
    save_rasters(all_nc, res)                         # every name on the grid; [region, cell] by region
    allback = RasterStack(all_nc; lazy = false)
    @test :allocated_west in keys(allback) && :area in keys(allback)
    @test_throws "isn't over raster cells" save_rasters(joinpath(dir, "x.nc"), res, :clearing)
    @test_throws KeyError save_rasters(joinpath(dir, "x.nc"), res, :nope)
    @test_throws "no variable of the run" save_rasters(joinpath(dir, "x.nc"),
                                                       run_model(Model(@equations(begin
        @variables begin
            x(t), [unit = NoUnits]
        end
        x ~ 1
    end); time = 0:1:1, time_unit = u"yr")))

    # vector files: save_regions, save_results and write_table give the same file
    out = joinpath(dir, "regions_out.gpkg")
    @test save_regions(out, res, :forest_by_region, :clearing; every = 5) == out
    df = GeoDataFrames.read(out)
    @test size(df, 1) == 12
    @test df.value ≈ t.value && df.variable == t.variable && df.region == t.region
    @test GeoDataFrames.metadata(df, "crs", nothing) !== nothing || GeoDataFrames.crs(df) !== nothing
    out2 = joinpath(dir, "regions_out2.gpkg")
    @test save_results(chosen, out2) == out2
    out3 = joinpath(dir, "regions_out3.gpkg")
    PySD.write_table(out3, region_table(chosen); crs = region_crs(region))
    for o in (out2, out3)
        d2 = GeoDataFrames.read(o)
        @test d2.value == df.value && d2.variable == df.variable && d2.time == df.time
        @test GI.coordinates(d2.geometry[1]) == GI.coordinates(df.geometry[1])
    end
    @test size(GeoDataFrames.read(save_results(res, joinpath(dir, "v.gpkg"); variables = [:clearing], every = 5)), 1) == 6
    geojson = joinpath(dir, "regions_out.geojson")
    save_regions(geojson, res, :clearing)
    @test size(GeoDataFrames.read(geojson), 1) == 22
    shp = joinpath(dir, "regions_out.shp")
    save_regions(shp, res, :clearing; every = 10, element = false)
    @test size(GeoDataFrames.read(shp), 1) == 4
    @test size(GeoDataFrames.read(save_regions(joinpath(dir, "all.gpkg"), res; constants = :none)), 1) ==
          length(region_table(res; constants = :none).value)
    @test PySD.file_format("a.gpkg") === :gpkg && PySD.file_format("a.geojson") === :geojson &&
          PySD.file_format("a.shp") === :shp
    @test_throws "writes vector files" save_regions(joinpath(dir, "r.nc"), res)
    @test_throws "isn't over a region dimension" save_regions(joinpath(dir, "r.gpkg"), res, :forest)
    @test_throws "none of the results' names" save_results(select_variables(res, [:forest]), joinpath(dir, "r.gpkg"))
end

@testset "a 2-D grid of X and Y as dimensions" begin
    xs, ys = geo_xs(), geo_ys()
    eqs = @equations begin
        @parameters begin
            k[xs, ys] = 0.1, [unit = u"1/yr"]
        end
        @variables begin
            s(t)[xs, ys], [unit = NoUnits]
        end
        ∂t(s) ~ k .* s
        s(t₀) ~ 1
    end
    res = run_model(Model(eqs; time = 0:1:2, time_unit = u"yr"))
    r = result_raster(res, :s)
    @test size(r) == (6, 4, 3)
    @test parent(r)[1, 1, end] ≈ 1.21
end

@testset "check_area on arrays" begin
    cell = Dim{:cell}(1:2)
    @test check_area(DimArray([1.0, 2.0], (cell,)), DimArray([1.0, 2.0 + 1e-9], (cell,))).ok
    c = check_area(DimArray([1.0, 2.5], (cell,)), DimArray([1.0, 2.0], (cell,)))
    @test !c.ok && c.place == (2,) && c.worst ≈ 0.25
    @test check_area(DimArray([1.0, 2.5], (cell,)), 2.0; atol = 1.0).ok
    @test check_area(3.0, 3.0).ok
    @test check_area([1.0, 2.0], [1.0, 2.0]).ok
    @test check_area([1.0, 2.0], [1.0, 3.0]).place == (2,)
    @test_throws "of size" check_area(DimArray([1.0, 2.0], (cell,)), [1.0, 2.0, 3.0])
    # classes along a dimension
    class = Dim{:class}([:forest, :farm])
    eqs = @equations begin
        @parameters begin
            area[cell] = [3.0, 4.0], [unit = u"ha"]
            land0[cell, class] = [1.0 2.0; 2.0 2.0], [unit = u"ha"]
        end
        @variables begin
            land(t)[cell, class], [unit = u"ha"]
        end
        ∂t(land) ~ 0 .* land
        land(t₀) ~ land0
    end
    res = run_model(Model(eqs; time = 0:1:1, time_unit = u"yr"))
    @test check_area(res, :land, :area; over = class).ok
    @test check_area(res, :land, res[:area]; over = class, at = :end).ok
    @test !check_area(res, :land, 3.0; over = class).ok
    @test check_area(res, :land, :area; over = :class).ok
    @test_throws "no dimension `nope`" check_area(res, :land, :area; over = :nope)
end

@testset "hints when a package isn't loaded" begin
    @test occursin("using Rasters", PySD._geo_hint(on_grid, (), _ -> false))
    @test occursin("using GeometryOps", PySD._geo_hint(region_adjacency, (), _ -> false))
    @test occursin("NearestNeighbors", PySD._geo_hint(distance_to, (Dim{:cell}, DimArray), _ -> false))
    @test occursin("GeometryOps", PySD._geo_hint(distance_to, (Dim{:cell}, Vector{Any}), _ -> false))
    @test PySD._geo_hint(distance_to, (Dim{:cell}, Vector{Any}), _ -> true) === nothing
    @test PySD._geo_hint(distance_to, (Dim{:cell}, DimArray), _ -> true) === nothing
    @test PySD._geo_hint(on_grid, (), _ -> true) === nothing
    @test occursin("GeoDataFrames", PySD._geo_hint(region_dim, (String, Symbol), _ -> false))
    @test occursin("GeoInterface", PySD._geo_hint(region_dim, (Int, Symbol), _ -> false))
    @test PySD._geo_hint(region_dim, (Vector{Int}, Vector{Int}), _ -> false) === nothing
    @test PySD._geo_hint(sum, (), _ -> false) === nothing
    # the hint is shown with the error
    e = try
        cell_area(1, 2)
    catch err
        err
    end
    @test e isa MethodError
    @test !occursin("needs Rasters", sprint(showerror, e))      # Rasters is loaded here
end
end
