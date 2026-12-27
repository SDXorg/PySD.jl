# Spatial operations: neighbourhoods on cells (src/geo_neighbours.jl), sparse
# membership, distances (the GeometryOps and NearestNeighbors extensions),
# adjacent regions, flows between regions and land use allocation
# (src/geo_allocation.jl).  Small grids whose answers are computed by hand.
# (test_geo.jl, included before, has loaded the geodata packages and defines
# geo_xs, geo_ys, geo_square and geo_landcover.)
using GeometryOps, NearestNeighbors
using SparseArrays: SparseMatrixCSC, sparse, nnz, issparse
using LinearAlgebra: I
using DimensionalData: lookup, Dimension

# a grid of `values` over X and Y (NaN: no cell), its cells
geo_cells(values; x = 1:size(values, 1), y = 1:size(values, 2)) =
    grid_cells(DimArray(Float64.(values), (X(x), Y(y))))

# a focal sum computed the plain way, on the 2-D grid: for checking the matrices
function brute_focal(values, kernel)
    nx, ny = size(values)
    a, b = size(kernel) .÷ 2
    out = fill(NaN, nx, ny)
    for i in 1:nx, j in 1:ny
        isnan(values[i, j]) && continue
        s = 0.0
        for di in -a:a, dj in -b:b
            ii, jj = i + di, j + dj
            (1 <= ii <= nx && 1 <= jj <= ny) || continue
            isnan(values[ii, jj]) && continue
            s += kernel[di + a + 1, dj + b + 1] * values[ii, jj]
        end
        out[i, j] = s
    end
    return out
end

@testset "spatial operations" begin

@testset "neighbours on a 3×3 grid" begin
    cell = geo_cells(ones(3, 3))
    W8, W4 = cell_neighbours(cell), cell_neighbours(cell; connectivity = 4)
    @test issparse(parent(W8)) && issparse(parent(W4))
    @test dims(W8, 1) == cell && PySD._dname(dims(W8, 2)) === :cell_from
    @test parent(lookup(dims(W8, 2))) == parent(lookup(cell))
    # cells numbered along X first: 1 2 3 / 4 5 6 / 7 8 9 (rows are Y)
    @test vec(sum(parent(W8); dims = 2)) == [3, 5, 3, 5, 8, 5, 3, 5, 3]        # corners, sides, centre
    @test vec(sum(parent(W4); dims = 2)) == [2, 3, 2, 3, 4, 3, 2, 3, 2]
    @test parent(W8) == parent(W8)' && parent(W4) == parent(W4)'
    @test all(iszero, [parent(W8)[k, k] for k in 1:9])                         # not its own neighbour
    @test findall(!iszero, parent(W4)[1, :]) == [2, 4]
    @test findall(!iszero, parent(W8)[1, :]) == [2, 4, 5]
    # sums and means over the neighbours
    x = collect(1.0:9.0)
    @test parent(W4) * x == [6, 9, 8, 13, 20, 17, 12, 21, 14]
    mean8 = aggregation_matrix(W8)
    @test issparse(parent(mean8))
    @test parent(mean8) * x ≈ [(2 + 4 + 5) / 3, (1 + 3 + 4 + 5 + 6) / 5, (2 + 5 + 6) / 3, (1 + 2 + 5 + 7 + 8) / 5,
                               (sum(x) - 5) / 8, (2 + 3 + 5 + 8 + 9) / 5, (4 + 5 + 8) / 3, (4 + 5 + 6 + 7 + 9) / 5,
                               (5 + 6 + 8) / 3]
    # the sparse and the dense paths agree
    @test parent(aggregation_matrix(DimArray(Matrix(parent(W8)), dims(W8)))) ≈ Matrix(parent(mean8))
    @test cell_neighbours(cell; from = :near) |> W -> PySD._dname(dims(W, 2)) === :near
    @test_throws "connectivity is 4" cell_neighbours(cell; connectivity = 6)
    @test_throws "isn't a dimension of raster cells" cell_neighbours(Dim{:cell}(1:3))
    @test_throws "another name" cell_neighbours(cell; from = :cell)
end

@testset "neighbours next to masked cells, a single cell, a lone cell" begin
    # the centre has no value: 8 cells, each without it
    cell = geo_cells([1 1 1; 1 NaN 1; 1 1 1])
    @test length(cell) == 8
    W8 = cell_neighbours(cell)
    @test vec(sum(parent(W8); dims = 2)) == [2, 4, 2, 4, 4, 2, 4, 2]
    @test size(parent(W8)) == (8, 8)
    # a cell that only touches masked cells has no neighbours: its row is 0, its mean too
    lone = geo_cells([1 NaN NaN; NaN NaN NaN; NaN NaN 1])
    W = cell_neighbours(lone)
    @test nnz(parent(W)) == 0
    @test parent(aggregation_matrix(W)) * [5.0, 7.0] == [0.0, 0.0]
    # one cell
    one = geo_cells(fill(1.0, 1, 1))
    @test Matrix(parent(cell_neighbours(one))) == zeros(1, 1)
    @test Matrix(parent(focal_matrix(one, [1 1 1; 1 4 1; 1 1 1]))) == fill(4.0, 1, 1)
    @test Matrix(parent(focal_matrix(d -> 1.0, one; radius = 10))) == ones(1, 1)
end

@testset "focal matrices: kernels, against the plain 2-D computation" begin
    cell = geo_cells(ones(3, 1))
    @test Matrix(parent(focal_matrix(cell, [1 2 3]'))) == [2 3 0; 1 2 3; 0 1 2]
    # a random grid with holes and an asymmetric kernel: the matrix times the
    # cells' values is the focal sum on the grid
    values = [sin(3i + j) + 2 for i in 1:7, j in 1:5]
    values[2, 3] = values[6, 1] = values[7, 5] = NaN
    kernel = [0.5 1 0; 2 3 -1; 0 0.25 4; 1 1 1; 0 2 0]                       # 5 along X, 3 along Y
    grid = DimArray(values, (X(1:7), Y(1:5)))
    cell = grid_cells(grid)
    W = focal_matrix(cell, kernel)
    got = parent(grid_array(DimArray(parent(W) * parent(cell_values(grid, cell)), (cell,))))
    @test isequal(isnan.(got), isnan.(values))
    @test got ≈ brute_focal(values, kernel) nans = true
    @test nnz(parent(focal_matrix(cell, zeros(3, 3)))) == 0                    # zeros aren't stored
    @test_throws "odd sizes" focal_matrix(cell, ones(2, 3))
    @test_throws "finite numbers" focal_matrix(cell, [1 NaN 1])
end

@testset "focal matrices by distance" begin
    # X every 1, Y every 2: within a radius of 2 are the cells next along X
    # (1 away) and along Y (2 away), not the diagonal ones (√5 away)
    cell = geo_cells(ones(3, 3); x = 0.0:1.0:2.0, y = 0.0:2.0:4.0)
    W = focal_matrix(d -> d, cell; radius = 2)
    @test findall(!iszero, parent(W)[5, :]) == [2, 4, 6, 8]
    @test parent(W)[5, [2, 4, 6, 8]] == [2.0, 1.0, 1.0, 2.0]
    @test parent(W)[5, 5] == 0                                                 # f(0) = 0: not stored
    decay = focal_matrix(d -> exp(-d), cell; radius = 3)
    @test parent(decay)[5, 5] == 1 && parent(decay)[5, 1] ≈ exp(-sqrt(5))
    @test parent(decay)[1, 9] == 0                                              # √20 > 3
    # a decreasing Y (north up, as most rasters): the same distances
    flipped = geo_cells(ones(3, 3); x = 0.0:1.0:2.0, y = 4.0:-2.0:0.0)
    @test parent(focal_matrix(d -> d, flipped; radius = 2)) == parent(W)
    # a radius smaller than a cell: only the cell itself
    @test Matrix(parent(focal_matrix(d -> 1.0, cell; radius = 0.5))) == Matrix(1.0I, 9, 9)
    # coordinates not equally spaced: each pair's own distance
    uneven = geo_cells(ones(3, 1); x = [0.0, 1.0, 3.0])
    @test Matrix(parent(focal_matrix(d -> d, uneven; radius = 2))) == [0 1 0; 1 0 2; 0 2 0]
    @test_throws "radius is a distance" focal_matrix(d -> 1.0, cell; radius = -1)
    @test_throws "radius is a distance" focal_matrix(d -> 1.0, cell; radius = Inf)
    @test_throws "coordinates repeat" focal_matrix(d -> 1.0, geo_cells(ones(2, 1); x = [1.0, 1.0]); radius = 1)
    @test_throws "isn't a dimension of raster cells" focal_matrix(d -> 1.0, Dim{:cell}(1:2); radius = 1)
end

@testset "shifts along X and Y" begin
    cell = geo_cells(ones(3, 1))
    @test parent(shift_matrix(cell; dx = 1)) * [10.0, 20.0, 30.0] == [0, 10, 20]
    @test parent(shift_matrix(cell; dx = -1)) * [10.0, 20.0, 30.0] == [20, 30, 0]
    @test parent(shift_matrix(cell)) == Matrix(1.0I, 3, 3)
    # on a 3×3 grid with a hole: from the cell one before along X and one after along Y
    values = ones(3, 3)
    values[1, 2] = NaN
    grid = DimArray(values, (X(1:3), Y(1:3)))
    cell = grid_cells(grid)
    x = DimArray(collect(1.0:8.0), (cell,))
    shifted = parent(grid_array(DimArray(parent(shift_matrix(cell; dx = 1, dy = -1)) * parent(x), (cell,))))
    g = parent(grid_array(x))
    for i in 1:3, j in 1:3
        isnan(values[i, j]) && continue
        src = (i - 1, j + 1)
        expect = (1 <= src[1] <= 3 && 1 <= src[2] <= 3 && !isnan(values[src...])) ? g[src...] : 0.0
        @test shifted[i, j] == expect
    end
end

@testset "cell centres" begin
    cell = grid_cells(geo_landcover())
    c = cell_centres(cell)
    @test dims(c) == (cell,)
    @test parent(c)[1] == (50.0, 50.0) && parent(c)[2] == (150.0, 50.0)      # intervals from their start
    @test parent(c)[7] == (50.0, 150.0)
    points = geo_cells([1.0 NaN; 2.0 3.0]; x = 0.0:10.0:10.0, y = 0.0:10.0:10.0)
    @test parent(cell_centres(points)) == [(0.0, 0.0), (10.0, 0.0), (10.0, 10.0)]
    @test GI.isgeometry(parent(c)[1]) && GI.x(parent(c)[1]) == 50.0             # GeoInterface points
    @test_throws "isn't a dimension of raster cells" cell_centres(Dim{:cell}(1:2))
end

@testset "distance to the cells of a class (NearestNeighbors)" begin
    land = geo_landcover()                                  # forest west of x = 300, a hole at (6, 4)
    cell = grid_cells(land)
    forest = cell_values(land .== 1, cell)
    d = distance_to(cell, forest)
    @test dims(d) == (cell,)
    g = parent(grid_array(d))
    @test g[:, 1] == [0, 0, 0, 100, 200, 300] && g[1:5, 4] == [0, 0, 0, 100, 200]
    @test isnan(g[6, 4])
    # one cell of the class: the distance to its centre
    one = DimArray(zeros(length(cell)), (cell,))
    one[1] = 1
    @test parent(distance_to(cell, one)) ≈ [hypot(c[1] - 50, c[2] - 50) for c in parent(cell_centres(cell))]
    @test parent(distance_to(cell, DimArray(parent(forest) .> 0, (cell,)))) == parent(d)      # Bool
    withnan = DimArray(ifelse.(parent(forest) .> 0, 1.0, NaN), (cell,))                       # NaN: not the class
    @test parent(distance_to(cell, withnan)) == parent(d)
    @test_throws "no cell of `cell`" distance_to(cell, DimArray(zeros(length(cell)), (cell,)))
    @test_throws "isn't a dimension of raster cells" distance_to(Dim{:cell}(1:23), forest)
end

@testset "distance to vector features (GeometryOps)" begin
    cell = grid_cells(geo_landcover())
    centres = parent(cell_centres(cell))
    road = GI.LineString([(0.0, 50.0), (600.0, 50.0)])          # along the first row of centres
    d = distance_to(cell, road)
    @test parent(d) ≈ [c[2] - 50 for c in centres]
    town = GI.Point((550.0, 350.0))
    both = distance_to(cell, [road, town])
    @test parent(both) ≈ [min(c[2] - 50, hypot(c[1] - 550, c[2] - 350)) for c in centres]
    # inside a polygon: 0; outside: to its edge
    west = geo_square(0.0, 300.0)
    dp = parent(distance_to(cell, west))
    @test all(iszero, dp[[c[1] < 300 for c in centres]])
    @test dp[findfirst(c -> c == (450.0, 50.0), centres)] ≈ 150
    @test_throws "no features" distance_to(cell, [])
    @test_throws "GeoInterface geometries" distance_to(cell, ["a road"])
    # the GeometryOps method, given cells of a class, says what to load
    ext = Base.get_extension(PySD, :PySDGeometryOpsExt)
    @test ext !== nothing
    @test_throws "needs NearestNeighbors" invoke(distance_to, Tuple{Dimension,Any}, cell,
                                                 DimArray(ones(length(cell)), (cell,)))
end

@testset "adjacent regions (GeometryOps)" begin
    # four squares, 2 × 2, and an island far away
    sq(x0, y0) = GI.Polygon([[(x0, y0), (x0 + 1, y0), (x0 + 1, y0 + 1), (x0, y0 + 1), (x0, y0)]])
    region = region_dim([:sw, :se, :nw, :ne, :island], [sq(0.0, 0.0), sq(1.0, 0.0), sq(0.0, 1.0), sq(1.0, 1.0), sq(5.0, 5.0)])
    queen, rook = region_adjacency(region), region_adjacency(region; rule = :rook)
    @test issparse(parent(queen)) && dims(queen, 1) == region && PySD._dname(dims(queen, 2)) === :region_from
    @test Matrix(parent(queen)) == [0 1 1 1 0; 1 0 1 1 0; 1 1 0 1 0; 1 1 1 0 0; 0 0 0 0 0]   # corners count
    @test Matrix(parent(rook)) == [0 1 1 0 0; 1 0 0 1 0; 1 0 0 1 0; 0 1 1 0 0; 0 0 0 0 0]    # sides only
    # the spatial lag is a matrix product; row-standardised, the neighbours' mean
    x = [1.0, 2.0, 3.0, 4.0, 10.0]
    @test parent(rook) * x == [5, 5, 5, 5, 0]
    @test parent(aggregation_matrix(queen)) * x ≈ [3, 8 / 3, 7 / 3, 2, 0]
    # a region in two parts (a MultiPolygon): neighbours of both parts' neighbours
    two = GI.MultiPolygon([sq(-1.0, 0.0), sq(2.0, 1.0)])          # west of sw, east of ne
    r2 = region_dim([:sw, :se, :nw, :ne, :split], [sq(0.0, 0.0), sq(1.0, 0.0), sq(0.0, 1.0), sq(1.0, 1.0), two])
    @test findall(!iszero, parent(region_adjacency(r2; rule = :rook))[5, :]) == [1, 4]
    @test findall(!iszero, parent(region_adjacency(r2))[5, :]) == [1, 2, 3, 4]   # corners: nw (0,1), se (2,1)
    @test_throws "rule is :queen" region_adjacency(region; rule = :bishop)
    @test_throws "has no geometries" region_adjacency(Dim{:region}([:a, :b]))
    @test_throws "have no geometry" region_adjacency(region_dim([:a, :b], [sq(0.0, 0.0), nothing]))
end

@testset "the spatial lag and neighbourhoods in equations, sparse or dense" begin
    cell = geo_cells([1 1 1 1; 1 NaN 1 1; 1 1 1 1])
    near = cell_neighbours(cell)
    cell_from = dims(near, 2)
    spread = aggregation_matrix(near)
    start = collect(1.0:length(cell))
    eqs = @equations begin
        @parameters begin
            W[cell, cell_from] = spread, [unit = NoUnits]
            x0[cell] = start, [unit = u"ha"]
            k = 0.5, [unit = u"1/yr"]
        end
        @variables begin
            x(t)[cell], [unit = u"ha"]
            lag(t)[cell], [unit = u"ha"]
        end
        ∂t(x) ~ k .* (lag .- x)                        # diffusion towards the neighbours' mean
        x(t₀) ~ x0
        lag ~ W * set(x, :cell => :cell_from)
    end
    m = Model(eqs; time = 0:1:3, time_unit = u"yr")
    @test isempty(check_units(m))
    res = run_model(m)
    @test res.par isa NamedTuple && any(p -> p isa SparseMatrixCSC, values(res.par))   # stays sparse
    @test res[:lag][1] ≈ parent(spread) * start
    @test res[:x][2] ≈ start .+ 0.5 .* (parent(spread) * start .- start)                         # one Euler step
    dense = run_model(m; params = (; W = DimArray(Matrix(parent(spread)), dims(spread))))
    @test all(dense[:x] .≈ res[:x]) && all(dense[:lag] .≈ res[:lag])
    # results with a sparse parameter: tables, DimArray, NetCDF
    @test Matrix(parent(DimArray(res, :W))) == Matrix(parent(spread))
    @test length(PySD.Tables.getcolumn(results_table(select_variables(res, [:W])), :value)) == length(cell)^2 * 4
    nc = save_results(res, joinpath(mktempdir(), "lag.nc"))
    NCDatasets.NCDataset(nc) do ds
        @test permutedims(Array(ds["W"])) ≈ Matrix(parent(spread))     # (the file's order: reversed)
    end
end

@testset "sparse membership: the same as dense, in equations too" begin
    land = geo_landcover()
    cell = grid_cells(land)
    gpkg = joinpath(mktempdir(), "r.gpkg")
    GeoDataFrames.write(gpkg, (; geometry = [geo_square(0.0, 300.0), geo_square(300.0, 600.0)],
                                 name = ["west", "east"]); crs = GEO_CRS)
    region = region_dim(gpkg, :name)
    Ms, Md = region_membership(cell, region; sparse = true), region_membership(cell, region)
    @test issparse(parent(Ms)) && !issparse(parent(Md))
    @test Matrix(parent(Ms)) == parent(Md) && dims(Ms) == dims(Md)
    Cs, Cd = region_coverage(cell, region; sparse = true), region_coverage(cell, region)
    @test issparse(parent(Cs)) && Matrix(parent(Cs)) ≈ parent(Cd)
    @test nnz(parent(Ms)) == 23                                                 # a value per cell
    @test issparse(parent(disaggregation_matrix(Ms, 1.0)))
    @test Matrix(parent(disaggregation_matrix(Ms, 1.0))) ≈ parent(disaggregation_matrix(Md, 1.0))
    @test_throws "same CRS" region_membership(cell, region_dim([:a], [geo_square(0.0, 1.0)]; crs = EPSG(4326)); sparse = true)
    f0 = cell_values(land .== 1, cell)
    eqs = @equations begin
        @parameters begin
            in_region[region, cell] = Ms, [unit = NoUnits]
            forest0[cell] = f0, [unit = u"ha"]
            rate = 0.1, [unit = u"1/yr"]
        end
        @variables begin
            forest(t)[cell], [unit = u"ha"]
            by_region(t)[region], [unit = u"ha"]
            share(t)[region, cell], [unit = u"ha"]
            cells_in(t)[region], [unit = NoUnits]
        end
        ∂t(forest) ~ -rate .* forest
        forest(t₀) ~ forest0
        by_region ~ in_region * forest                      # a sparse matrix product
        share ~ in_region .* forest                          # broadcasting with it
        cells_in ~ sum_over(in_region, cell)
    end
    m = Model(eqs; time = 0:1:2, time_unit = u"yr")
    sp = run_model(m)
    de = run_model(m; params = (; in_region = Md))
    for n in (:forest, :by_region, :share, :cells_in)
        @test all(sp[n] .≈ de[n])
    end
    @test sp[:by_region][1] ≈ [12, 0] && sp[:cells_in][1] == [12, 11]
end

@testset "flows between regions: origin-destination matrices" begin
    region = Dim{:region}([:a, :b, :c])
    region_to = Dim{:region_to}(lookup(region))                # the destinations: the regions again
    od = DimArray([0.0 0.1 0.2; 0.3 0.0 0.0; 0.0 0.5 0.0], (region, region_to))   # yearly shares moving
    eqs = @equations begin
        @parameters begin
            moving[region, region_to] = od, [unit = u"1/yr"]
            people0[region] = [100.0, 200.0, 300.0], [unit = NoUnits]
        end
        @variables begin
            people(t)[region], [unit = NoUnits]
            flow(t)[region, region_to], [unit = u"1/yr"]
            outflow(t)[region], [unit = u"1/yr"]
            inflow(t)[region], [unit = u"1/yr"]
        end
        ∂t(people) ~ inflow .- outflow
        people(t₀) ~ people0
        flow ~ moving .* people                              # from each origin to each destination
        outflow ~ sum_over(flow, region_to)                  # over the destinations
        inflow ~ set(sum_over(flow, region), :region_to => :region)   # over the origins, back on region
    end
    m = Model(eqs; time = 0:1:5, time_unit = u"yr")
    @test isempty(check_units(m))
    res = run_model(m)
    @test res[:outflow][1] ≈ [30, 60, 150]                   # 100·0.3, 200·0.3, 300·0.5
    @test res[:inflow][1] ≈ [60, 10 + 150, 20]
    @test res[:people][2] ≈ [100 + 60 - 30, 200 + 160 - 60, 300 + 20 - 150]
    @test all(p -> sum(p) ≈ 600, res[:people])                # people move, none is lost
end

@testset "land use allocation by hand" begin
    cell, class, region = Dim{:cell}(1:4), Dim{:class}([:forest, :crop]), Dim{:region}([:r])
    everywhere = DimArray(ones(1, 4), (region, cell))
    s = DimArray([0.9 0.1; 0.8 0.7; 0.2 0.6; 0.1 0.9], (cell, class))
    a = allocate_land(s, DimArray([1.0 3.0], (region, class)), everywhere, 1.0)
    @test dims(a) == (cell, class)
    @test parent(a) == [1 0; 0 1; 0 1; 0 1]
    # 2 and 2: the two cells most suitable for forest relative to crop
    @test parent(allocate_land(s, DimArray([2.0 2.0], (region, class)), everywhere, 1.0)) == [1 0; 1 0; 0 1; 0 1]
    # all forest, all crop
    @test parent(allocate_land(s, DimArray([4.0 0.0], (region, class)), everywhere, 1.0)) == [1 0; 1 0; 1 0; 1 0]
    @test parent(allocate_land(s, DimArray([0.0 4.0], (region, class)), everywhere, 1.0)) == [0 1; 0 1; 0 1; 0 1]
    # every cell prefers forest, but only one is needed: the one that prefers it most
    # over crops (cell 4: 0.95 - 0.2, more than cell 2: 0.8 - 0.1)
    pref = DimArray([0.9 0.5; 0.8 0.1; 0.7 0.6; 0.95 0.2], (cell, class))
    @test parent(allocate_land(pref, DimArray([1.0 3.0], (region, class)), everywhere, 1.0)) == [0 1; 0 1; 0 1; 1 0]
    # areas: cell 1 is as big as the demand for forest
    @test parent(allocate_land(s, DimArray([2.0 2.0], (region, class)), everywhere, DimArray([2.0, 1.0, 0.5, 0.5], (cell,)))) ==
          [1 0; 0 1; 0 1; 0 1]
    # -Inf forbids: cell 1 can't be crop; crop takes the next best
    forbid = DimArray([0.1 -Inf; 0.8 0.7; 0.2 0.6; 0.1 0.9], (cell, class))
    @test parent(allocate_land(forbid, DimArray([2.0 2.0], (region, class)), everywhere, 1.0)) == [1 0; 1 0; 0 1; 0 1]
    # a cell where only one class is allowed gets it, whatever the demand
    only_forest = DimArray([0.1 -Inf; 0.8 0.7; 0.2 0.6; 0.1 0.9], (cell, class))
    @test parent(allocate_land(only_forest, DimArray([0.0 4.0], (region, class)), everywhere, 1.0))[1, :] == [1, 0]
    # ties (identical cells) go to the class furthest from its demand: one each
    tie = DimArray(fill(0.5, 4, 2), (cell, class))
    t = allocate_land(tie, DimArray([2.0 2.0], (region, class)), everywhere, 1.0)
    @test vec(sum(parent(t); dims = 1)) == [2, 2]
    # more demand than area: still a class per cell
    over = allocate_land(s, DimArray([3.0 3.0], (region, class)), everywhere, 1.0)
    @test all(==(1), sum(parent(over); dims = 2))
    # one cell, one class
    @test parent(allocate_land(DimArray(fill(0.3, 1, 1), (Dim{:cell}(1:1), Dim{:class}([:k]))),
                               DimArray(fill(1.0, 1, 1), (region, Dim{:class}([:k]))),
                               DimArray(ones(1, 1), (region, Dim{:cell}(1:1))), 1.0)) == ones(1, 1)
end

@testset "land use allocation: three classes, two regions, sparse or dense membership" begin
    cell, class, region = Dim{:cell}(1:6), Dim{:class}([:forest, :crop, :urban]), Dim{:region}([:n, :s])
    s = DimArray([0.9 0.2 0.1;     # n
                  0.3 0.8 0.2;     # n
                  0.1 0.3 0.9;     # n
                  0.5 0.4 0.3;     # s
                  0.6 0.7 0.1;     # s
                  0.2 0.2 0.2],    # in no region
                 (cell, class))
    M = DimArray([1.0 1.0 1.0 0.0 0.0 0.0; 0.0 0.0 0.0 1.0 1.0 0.0], (region, cell))
    D = DimArray([1.0 1.0 1.0; 1.0 1.0 0.0], (region, class))
    a = allocate_land(s, D, M, 1.0)
    @test parent(a) == [1 0 0; 0 1 0; 0 0 1; 1 0 0; 0 1 0; 0 0 0]
    @test parent(M) * parent(a) == parent(D)                                    # the demands, exactly
    @test parent(allocate_land(s, D, DimArray(sparse(parent(M)), dims(M)), 1.0)) == parent(a)
    # a cell shared by two regions goes to the one with the larger share
    shared = DimArray([1.0 1.0 1.0 0.4 0.0 0.0; 0.0 0.0 0.0 0.6 1.0 0.0], (region, cell))
    @test parent(allocate_land(s, D, shared, 1.0)) == parent(a)
    @test parent(allocate_land(s, D, DimArray(sparse(parent(shared)), dims(shared)), 1.0)) == parent(a)
    # the arguments in any order of dimensions
    @test parent(allocate_land(permutedims(s), permutedims(D), M, DimArray(ones(6), (cell,)))) == parent(a)
    @test_throws "over [region, cell]" allocate_land(s, D, DimArray(ones(6), (cell,)), 1.0)
    @test_throws "over [cell, class]" allocate_land(DimArray(ones(6), (cell,)), D, M, 1.0)
    @test_throws "sizes don't agree" PySD._allocate_land!(zeros(6, 3), parent(s), parent(D), ones(2, 5), ones(6))
end

@testset "land use allocation in equations" begin
    cell, class, region = Dim{:cell}(1:6), Dim{:class}([:forest, :crop]), Dim{:region}([:n, :s])
    M = DimArray(sparse([1.0 1.0 1.0 0.0 0.0 0.0; 0.0 0.0 0.0 1.0 1.0 1.0]), (region, cell))
    suit = DimArray([0.9 0.1; 0.7 0.5; 0.2 0.6; 0.8 0.3; 0.4 0.4; 0.1 0.9], (cell, class))
    eqs = @equations begin
        @parameters begin
            area[cell] = 2.0, [unit = u"ha"]
            suitability[cell, class] = suit, [unit = NoUnits]
            in_region[region, cell] = M, [unit = NoUnits]
            crop0[region] = [2.0, 2.0], [unit = u"ha"]
            growth = 2.0, [unit = u"ha/yr"]
            total = 6.0, [unit = u"ha"]
            land0[cell, class] = [2.0 0.0; 2.0 0.0; 0.0 2.0; 2.0 0.0; 2.0 0.0; 0.0 2.0], [unit = u"ha"]
        end
        @variables begin
            land(t)[cell, class], [unit = u"ha"]
            crop_demand(t)[region], [unit = u"ha"]
            demand(t)[region, class], [unit = u"ha"]
            target(t)[cell, class], [unit = NoUnits]
        end
        crop_demand ~ crop0 .+ growth .* t           # 2 ha more crops each year per region
        demand[class = At(:crop)] ~ crop_demand
        demand[class = At(:forest)] ~ total .- crop_demand
        target ~ allocate_land(suitability, demand, in_region, area)
        ∂t(land) ~ (target .* area .- land) ./ Δt   # the land takes the target map in a step
        land(t₀) ~ land0
    end
    m = Model(eqs; time = 0:1:2, time_unit = u"yr")
    @test isempty(check_units(m))
    res = run_model(m)
    @test res[:target][1] == [1 0; 1 0; 0 1; 1 0; 1 0; 0 1]                    # 2 ha of crops: a cell each
    @test res[:target][2] == [1 0; 0 1; 0 1; 1 0; 0 1; 0 1]                    # 4 ha: two cells each
    @test res[:target][3] == [0 1; 0 1; 0 1; 0 1; 0 1; 0 1]                    # 6 ha: all
    @test res[:land][2] ≈ 2 .* res[:target][1]                                  # a step later, the land
    @test res[:land][3] ≈ 2 .* res[:target][2]
    @test check_area(res, :land, :area; over = class).ok                        # each cell's area, always
    # a demand in other units than the area: check_units says so
    bad = @equations begin
        @parameters begin
            area[cell] = 2.0, [unit = u"ha"]
            suitability[cell, class] = suit, [unit = NoUnits]
            in_region[region, cell] = M, [unit = NoUnits]
            demand[region, class] = 6.0, [unit = u"km^2"]
        end
        @variables begin
            target(t)[cell, class], [unit = NoUnits]
        end
        target ~ allocate_land(suitability, demand, in_region, area)
    end
    @test !isempty(check_units(Model(bad; time = 0:1:1, time_unit = u"yr")))
    wrong = @equations begin
        @parameters begin
            suitability[cell, class] = suit, [unit = NoUnits]
            v[cell] = 1.0, [unit = NoUnits]
        end
        @variables begin
            target(t)[cell, class], [unit = NoUnits]
        end
        target ~ allocate_land(suitability, v, v, v)
    end
    @test_throws "membership is over [region, cell]" Model(wrong; time = 0:1:1, time_unit = u"yr")
    @test_throws "allocate_land(suitability, demand, membership, area)" Model(@equations(begin
        @parameters begin
            suitability[cell, class] = suit, [unit = NoUnits]
        end
        @variables begin
            target(t)[cell, class], [unit = NoUnits]
        end
        target ~ allocate_land(suitability, suitability)
    end); time = 0:1:1, time_unit = u"yr")
    @test_throws "suitability is over [cell, class]" Model(@equations(begin
        @parameters begin
            in_region[region, cell] = M, [unit = NoUnits]
            v[cell] = 1.0, [unit = NoUnits]
        end
        @variables begin
            target(t)[cell], [unit = NoUnits]
        end
        target ~ allocate_land(v, v, in_region, v)
    end); time = 0:1:1, time_unit = u"yr")
end

end
