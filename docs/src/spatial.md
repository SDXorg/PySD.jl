# Spatial models

A spatial model in PySD.jl is an ordinary model whose arrays have a
dimension of places. The places can be **regions** (municipalities,
watersheds, countries) or the **cells** of a raster. Equations, operators
and units work on that dimension as they do on any other, so a deforestation
rate per region, or a stock per cell, is written exactly like a stock per
age group.

PySD.jl provides the functions that turn geodata into dimensions and
parameters, link cells to regions, and write results back out as rasters and
vector layers. These functions don't do the spatial computing themselves:
each one is a thin wrapper around a well-known Julia geospatial package and
takes and returns standard types. Rasters are DimensionalData arrays or
Rasters.jl `Raster`s, tables are Tables.jl tables, and geometries are
GeoInterface.jl geometries. You can bring data loaded with your own tools,
and pass results straight on to them.

## Before you start

Install PySD.jl and the geospatial packages your model needs, once:

```julia
using Pkg
Pkg.add(["PySD", "Rasters", "ArchGDAL", "GeoDataFrames", "GeometryOps", "NearestNeighbors"])
```

Then load them at the top of your script. A model that only uses regions
needs GeoDataFrames; one on a raster grid needs Rasters (and ArchGDAL for
GeoTIFF files). This page loads all of them:

```julia
using PySD, DimensionalData, Rasters, ArchGDAL, GeoDataFrames, GeometryOps, NearestNeighbors
```

The ideas you need from the rest of the documentation are few: a model is
written with [`@equations`](@ref) (see [Writing models](writing.md)), its arrays
have dimensions (`stock(t)[region]`), and [`run_model`](@ref) gives results
you can save ([Saving results](saving.md)).

## Which library does what

| Task | Package (load it with `using`) | PySD.jl functions |
|:-----|:-------------------------------|:------------------|
| Read vector files (shapefile, GeoPackage, GeoJSON) | [GeoDataFrames.jl](https://github.com/evetion/GeoDataFrames.jl) (GDAL) | `region_dim(path, column)` |
| Regions from any table or feature collection | [GeoInterface.jl](https://github.com/JuliaGeo/GeoInterface.jl), loaded by GeoDataFrames, Shapefile.jl and GeoJSON.jl | `region_dim(table, column)` |
| Read and write rasters (GeoTIFF, NetCDF, Zarr) | [Rasters.jl](https://rafaqz.github.io/Rasters.jl), with [ArchGDAL.jl](https://github.com/yeesian/ArchGDAL.jl) for GeoTIFF; NetCDF comes with PySD.jl | `Raster(path)`, `save_rasters`, `result_raster` |
| Resample or reproject onto the model grid | Rasters.jl `resample` (GDAL warp) | `on_grid` |
| Reclassify land cover codes | Rasters.jl `classify` | (use it directly) |
| Cell areas | Rasters.jl `cellarea` | `cell_area` |
| Zonal statistics (raster → regions) | Rasters.jl `zonal` | `zonal_values` |
| Rasterize regions (regions → cells) | Rasters.jl `rasterize`, `coverage` | `region_membership`, `region_coverage` |
| Masks (study area, no data) | Rasters.jl `mask`, `boolmask` | `grid_cells` |
| Neighbourhoods, focal (moving window) sums, shifts | SparseArrays (Julia's standard library) | `cell_neighbours`, `focal_matrix`, `shift_matrix` |
| Distance to cells of a class | [NearestNeighbors.jl](https://github.com/KristofferC/NearestNeighbors.jl) (k-d tree) | `distance_to(cell, mask)` |
| Distance to roads, rivers, towns; regions that share a border | [GeometryOps.jl](https://github.com/JuliaGeo/GeometryOps.jl), loaded by GeoDataFrames | `distance_to(cell, geometries)`, `region_adjacency` |
| Writing regional results to vector files | GeoDataFrames.jl | `save_regions`, `save_results(r, "x.gpkg")` |
| Everything else (aggregating, allocating, checks) | DimensionalData.jl, already used by PySD.jl | `cell_values`, `grid_array`, `cell_centres`, `aggregation_matrix`, `disaggregation_matrix`, `allocate_land`, `time_series`, `region_table`, `check_area` |

## Spatial dimensions

### Regions

`region_dim` makes a dimension from a vector layer. Its elements are the
values of one attribute column, and it keeps the geometries, the CRS and
the attribute table in the dimension's metadata:

```julia
using PySD, GeoDataFrames
region = region_dim("municipalities.gpkg", :name)     # :name's values are the elements
```

Any table with a geometry column works the same way, whichever package read
it: a GeoDataFrames `DataFrame`, a Shapefile.jl `Table`, a GeoJSON.jl
`FeatureCollection`, or a `NamedTuple` of columns. Reproject or filter the
table with its own tools first, for example
`region_dim(GeoDataFrames.reproject(df, EPSG(3035)), :name)`. To build a
region dimension by hand, give the labels and the geometries:
`region_dim([:north, :south], geometries; crs, attributes)`.

`region_attribute(region, :population)` turns a column into a parameter per
region. `region_geometry` and `region_crs` give back the geometries and the
CRS for any other GeoInterface tool.

### Raster cells

`grid_cells` makes one dimension, `cell`, from the cells of a raster that
have a value. It keeps where each cell sits on the raster's X and Y, so
inputs can be brought onto the cells and results put back on the map:

```julia
using Rasters, ArchGDAL
landcover = Raster("landcover.tif")
cell = grid_cells(landcover)                                  # the cells with data
cell = grid_cells(mask(landcover; with = region_geometry(region)))   # only the study area
```

A model can also use the raster's own `X` and `Y` as two dimensions
(`stock(t)[X, Y]`). That works for a rectangular grid with no gaps. The
flattened `cell` dimension is usually better, for three reasons:

- no work is wasted on cells outside the study area;
- regional sums are matrix products (see below);
- `allocate_by_priority` can share demand among the cells of a region.

### Inputs on the grid

Inputs are built as chains of small steps. Each step takes and returns a
raster, until [`cell_values`](@ref) picks out the model's cells:

```julia
forest = Raster("corine.tif") |>
         r -> classify(r, 311 => 1.0, 312 => 1.0, 313 => 1.0; others = 0.0) |>   # Rasters
         r -> on_grid(r, cell; method = :average) |>                             # resample
         r -> cell_values(r, cell)                                               # → [cell]
```

- `on_grid(raster, cell; method)` resamples or reprojects onto the model's
  grid (`Rasters.resample`), and leaves a raster that is already on it as it
  is.
- `cell_area(cell; unit = u"ha")` gives the area of each cell as a number in
  `unit`. Declare the parameter with the same unit so that unit checks catch
  mistakes.
- `zonal_values(f, raster, region)` reduces a raster per region with
  `Rasters.zonal`. Compose the raster first to get what you need:
  `zonal_values(sum, (lc .== 1) .* cellarea(Planar(), lc), region)` is the
  forest area per region.
- `time_series(cell_values(rain, cell))` turns a raster with a time
  dimension (a NetCDF file) into one data series per cell. Equations call
  it with the time, `rain(t)`.

All of these give plain DimArrays. You can use them as a parameter
(`area[cell] = cell_area(cell; unit = u"ha")`), as an initial value, or pass
them as `params` to `run_model`. A raster can also be an input of the model,
replaceable for a run like an Excel sheet:
`Model(…; inputs = (; landcover))`, then
`run_model(m; inputs = (; landcover = other))`.

## Linking cells and regions

`region_membership(cell, region)` is a `[region, cell]` matrix with a 1 where
the region contains the cell's centre. `region_coverage` gives instead the
fraction of each cell that each region covers. With that matrix:

- the regional **sum** of a cell variable is a matrix product,
  `forest_by_region ~ in_region * forest`;
- the regional **mean** uses `aggregation_matrix(in_region; weights = area)`;
- a regional value is **shared among cells** by weights with
  `disaggregation_matrix(in_region, weights)` (`[cell, region]`):
  `demand_per_cell ~ share * demand`;
- **allocation by suitability**: `allocate_by_priority` along `cell`, with a
  `[region, cell]` request, shares each region's demand among its cells, most
  suitable first.

For a large grid, ask for a sparse matrix:
`region_membership(cell, region; sparse = true)` stores one number per
cell instead of one per cell and region (for a million cells and fifty
regions, 23 MB instead of 380 MB). Equations use it exactly as the dense
one, and `aggregation_matrix` and `disaggregation_matrix` keep it sparse.

## Neighbourhoods on the grid

Many land models need the neighbours of a cell: land is cleared next to
land already cleared, a fire or a species spreads to adjacent cells. In
PySD.jl a neighbourhood is a **matrix of weights** over `[cell, cell_from]`:
row `c` says how much each other cell counts for cell `c`. It is computed
once, as a parameter, and the equations multiply it with a variable at
every step. The product is a sparse matrix product, fast even for a hundred
thousand cells, and cells without data are simply not in it.

- `cell_neighbours(cell)` is 1 for the 8 cells around each cell
  (`connectivity = 4` for the 4 that share a side);
- `focal_matrix(cell, kernel)` uses any kernel, a small matrix over X and Y
  centred on the cell (a moving window, as in raster software);
- `focal_matrix(f, cell; radius)` weighs the cells within `radius` (in the
  CRS's units, metres for most grids) by `f(distance)`, for a distance
  decay: `focal_matrix(d -> exp(-d / 200), cell; radius = 600)`;
- `shift_matrix(cell; dx = 1)` moves values one cell along X;
- `aggregation_matrix(W)` divides each row by its sum: `W * x` is the sum
  over the neighbours, `aggregation_matrix(W) * x` their mean.

`cell_from` is the same cells under another name. A matrix product needs
the last dimension of the matrix to be the first of the vector, so rename
the variable's `cell` to `cell_from` with `set`:

```julia
near = aggregation_matrix(cell_neighbours(cell))
cell_from = dims(near, 2)                       # to declare the parameter
model = @equations begin
    @parameters begin
        neighbours[cell, cell_from] = near, [unit = NoUnits]
    end
    @variables begin
        cleared_near(t)[cell], [unit = NoUnits]
    end
    cleared_near ~ neighbours * set(cleared_share, :cell => :cell_from)
end
```

The [second worked example](@ref spread-example) uses this to spread
deforestation from the forest edge.

## Distances

`distance_to(cell, features)` gives, for each cell, the distance from its
centre ([`cell_centres`](@ref)) to the nearest feature, in the CRS's units:

- to **cells of a class** (the nearest forest cell, a town's cells), with
  NearestNeighbors.jl loaded: `distance_to(cell, cell_values(landcover .== 1, cell))`;
- to **vector features** (roads, rivers, towns), with GeometryOps.jl loaded:
  `distance_to(cell, GeoDataFrames.read("roads.gpkg").geometry)`.

Compute distances once, as parameters (`access[cell] = exp.(-distance_to(cell, roads) ./ 500)`).
A distance to a class that changes during the run (to the forest edge as
it moves) isn't recomputed in the equations: use a neighbourhood instead,
as the second worked example does.

## Neighbouring regions and the spatial lag

`region_adjacency(region)` says which regions share a border (with
GeometryOps.jl loaded): a sparse 0/1 matrix over `[region, region_from]`,
with `rule = :queen` (a shared point is enough, the default) or `:rook` (a
shared line). The spatial lag of a regional value, the mean of its
neighbours, is a matrix product, as for cells:

```@example adjacency
using PySD, DimensionalData, GeometryOps
import GeoInterface as GI
square(x0, y0) = GI.Polygon([[(x0, y0), (x0 + 1, y0), (x0 + 1, y0 + 1), (x0, y0 + 1), (x0, y0)]])
region = region_dim([:a, :b, :c], [square(0, 0), square(1, 0), square(5, 5)])   # c is an island
W = region_adjacency(region)
Matrix(parent(W))
```

```@example adjacency
price = [10.0, 20.0, 30.0]
parent(aggregation_matrix(W)) * price           # the neighbours' mean price; c has none
```

In equations: `neighbour_price ~ lag * set(price, :region => :region_from)`
with `lag[region, region_from] = aggregation_matrix(W)`.

## Flows between regions

People, goods or water moving between regions form an origin-destination
matrix over `[region, region_to]`, where `region_to` is the regions again
under another name. Each region's outflow is a sum over the destinations,
its inflow a sum over the origins, renamed back to `region`:

```@example flows
using PySD, DimensionalData
region = Dim{:region}([:a, :b, :c])
region_to = Dim{:region_to}(lookup(region))
shares = DimArray([0.0 0.1 0.2; 0.3 0.0 0.0; 0.0 0.5 0.0], (region, region_to))  # moving each year

migration = @equations begin
    @parameters begin
        moving[region, region_to] = shares, [unit = u"1/yr"]
    end
    @variables begin
        people(t)[region], [unit = NoUnits]
        flow(t)[region, region_to], [unit = u"1/yr"]
        outflow(t)[region], [unit = u"1/yr"]
        inflow(t)[region], [unit = u"1/yr"]
    end
    ∂t(people) ~ inflow .- outflow
    people(t₀) ~ [100.0, 200.0, 300.0]
    flow ~ moving .* people                                     # origin × destination
    outflow ~ sum_over(flow, region_to)                         # over the destinations
    inflow ~ set(sum_over(flow, region), :region_to => :region) # over the origins
end
res = run_model(Model(migration; time = 0:1:10, time_unit = u"yr"))
res[:people][end], sum(res[:people][end])                       # nobody is lost
```

## Several land uses competing for cells

`allocate_land(suitability, demand, membership, area)` decides which land
use class each cell gets when several classes compete, as CLUE-type models
do: each region needs some area of each class (`demand[region, class]`),
and each cell is more or less suitable for each class
(`suitability[cell, class]`). The result is 1 for each cell's class and 0
elsewhere, and each region gets as close to its demands as whole cells
allow:

```@example allocation
using PySD, DimensionalData
cell, class, region = Dim{:cell}(1:4), Dim{:class}([:forest, :crop]), Dim{:region}([:r])
suitability = DimArray([0.9 0.1; 0.8 0.7; 0.2 0.6; 0.1 0.9], (cell, class))
demand = DimArray([1.0 3.0], (region, class))          # 1 ha of forest, 3 of crops
in_region = DimArray(ones(1, 4), (region, cell))
allocate_land(suitability, demand, in_region, 1.0)     # every cell is 1 ha
```

It works in equations too, at every step, with the demands changing over
time; the land then follows the allocated map:

```julia
target ~ allocate_land(suitability, demand, in_region, area)    # [cell, class], 1 or 0
∂t(land) ~ (target .* area .- land) ./ Δt                        # the land takes the map in a step
```

Resistance to change and conversion rules are part of the suitability:
add a bonus for the class a cell already has
(`suitability .+ elasticity' .* current`), and use `-Inf` where a class is
not allowed. Because the map jumps when a cell changes class, run such a
model with fixed steps (the default Euler method). See
[`allocate_land`](@ref) for how the allocation is computed.

## A worked example: forest to farmland

Two regions lose forest at their own yearly rate. Each region's
deforestation is allocated to its forest cells, the most suitable first.
The land cover map gives the initial forest, and the forest and farmland in
each cell must always add up to the cell's area.

First, the data. A real model would read files (`Raster("landcover.tif")`,
`region_dim("regions.gpkg", :name)`); here a tiny land cover raster and two
regions are made in code and written to files, then read back in the same
way:

```@example spatial
using PySD, DimensionalData, Rasters, ArchGDAL, GeoDataFrames
import GeoInterface as GI
using DimensionalData.Lookups: Intervals, Start

dir = mktempdir()
crs = EPSG(3035)                                  # a projected CRS in metres
x = X(Projected(0.0:100.0:500.0; sampling = Intervals(Start()), crs))
y = Y(Projected(0.0:100.0:300.0; sampling = Intervals(Start()), crs))
codes = Int32[i <= 3 ? 1 : 2 for i in 1:6, j in 1:4]   # 1 forest (west), 2 farmland (east)
codes[6, 4] = 0                                   # no data
write(joinpath(dir, "landcover.tif"), Raster(codes, (x, y); missingval = Int32(0)); force = true)

square(x0, x1) = GI.Polygon([[(x0, 0.0), (x1, 0.0), (x1, 400.0), (x0, 400.0), (x0, 0.0)]])
GeoDataFrames.write(joinpath(dir, "regions.gpkg"),
                    (; geometry = [square(0.0, 300.0), square(300.0, 600.0)],
                       name = ["west", "east"], deforestation = [0.05, 0.10]); crs)
nothing # hide
```

Then the dimensions and the inputs, each from a small step:

```@example spatial
landcover = Raster(joinpath(dir, "landcover.tif"); lazy = false)
region = region_dim(joinpath(dir, "regions.gpkg"), :name)
cell = grid_cells(landcover)
suitability = DimArray([x for x in 0.0:100.0:500.0, _ in 1:4], dims(landcover)) |>
              s -> cell_values(s, cell)            # here: the farther east, the more suitable
collect(region), length(cell)
```

The initial forest per region, by zonal statistics on the map (in hectares):

```@example spatial
forest_ha = zonal_values(sum, (landcover .== 1) .* cellarea(Planar(), landcover), region) ./ 1e4
```

The model. Parameters are computed once from the inputs; the equations
are the same as for any dimension:

```@example spatial
forest_model = @equations begin
    @parameters begin
        area[cell] = cell_area(cell; unit = u"ha"), [unit = u"ha"]
        forest0[cell] = cell_values(landcover .== 1, cell) .* area, [unit = u"ha"]
        in_region[region, cell] = region_membership(cell, region), [unit = NoUnits]
        rate[region] = region_attribute(region, :deforestation), [unit = u"1/yr"]
        priority[cell] = suitability, [unit = NoUnits]
        max_clearing = 0.5, [unit = u"1/yr", description = "most of a cell's forest cleared in a year"]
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
    forest_by_region ~ in_region * forest                 # cells → regions: a matrix product
    clearing ~ rate .* forest_by_region
    request ~ in_region .* forest .* max_clearing        # each region asks its own cells
    allocated ~ allocate_by_priority(request, in_region .* priority, width, clearing, cell)
    deforestation ~ sum_over(allocated, region)
end

m = Model(forest_model; time = 0:1:20, time_unit = u"yr", inputs = (; landcover))
check_units(m)
```

`check_units` finds no issues: the hectares add up in every equation. Run
the model and check that the area is conserved:

```@example spatial
res = run_model(m)
check_area(res, [:forest, :farmland], :area)
```

```@example spatial
res[:forest_by_region][end]
```

The results go out as standard types and files: a `Raster` with a time
dimension, NetCDF (one layer per variable), and a GeoPackage with a row per
name, region and time:

```@example spatial
forest_map = result_raster(res, :forest; every = 5)        # a Raster: plot it, crop it, …
save_rasters(joinpath(dir, "forest.nc"), res, :forest, :farmland; every = 5)
save_regions(joinpath(dir, "regions_out.gpkg"), res, :forest_by_region, :clearing; every = 5)
first(GeoDataFrames.read(joinpath(dir, "regions_out.gpkg")), 6)      # the first rows
```

## [A second worked example: deforestation spreading from the edge](@id spread-example)

Forest is cleared next to land already cleared, and faster near a road.
Each cell's clearing rate depends on the share of its 8 neighbours that
is farmland (a neighbourhood, recomputed at every step as the clearing
spreads) and on its distance to a road (computed once).

The grid is 12 × 8 cells of 100 m, north up, with a clearing in the
north-west corner, a road running north-south near the east side, and
two regions:

```@example spread
using PySD, DimensionalData, Rasters, ArchGDAL, GeometryOps, NearestNeighbors
import GeoInterface as GI
using DimensionalData.Lookups: Intervals, Start

crs = EPSG(3035)
x = X(Projected(0.0:100.0:1100.0; sampling = Intervals(Start()), crs))
y = Y(Projected(700.0:-100.0:0.0; sampling = Intervals(Start()), crs))   # north up
codes = fill(Int32(1), 12, 8)                     # 1 forest
codes[1:2, 1:3] .= 2                              # 2 farmland: a clearing in the north-west
codes[12, 8] = 0                                  # no data
landcover = Raster(codes, (x, y); missingval = Int32(0))
road = GI.LineString([(850.0, 0.0), (850.0, 800.0)])
box(x0, x1) = GI.Polygon([[(x0, 0.0), (x1, 0.0), (x1, 800.0), (x0, 800.0), (x0, 0.0)]])
region = region_dim([:west, :east], [box(0.0, 600.0), box(600.0, 1200.0)]; crs)
cell = grid_cells(landcover)
length(cell)
```

The neighbourhood (the mean over the 8 neighbours) and the access to the
road (1 on the road, a third of that 100 m away) are computed
once, from the grid:

```@example spread
near = aggregation_matrix(cell_neighbours(cell))
cell_from = dims(near, 2)
road_access = exp.(-distance_to(cell, road) ./ 100)
nothing # hide
```

The model. `cleared_near` is the neighbours' mean farmland share, a matrix
product with the variable renamed to `cell_from`:

```@example spread
spread_model = @equations begin
    @parameters begin
        area[cell] = cell_area(cell; unit = u"ha"), [unit = u"ha"]
        forest0[cell] = cell_values(landcover .== 1, cell) .* area, [unit = u"ha"]
        neighbours[cell, cell_from] = near, [unit = NoUnits]
        access[cell] = road_access, [unit = NoUnits]
        in_region[region, cell] = region_membership(cell, region; sparse = true), [unit = NoUnits]
        edge_rate = 0.15, [unit = u"1/yr", description = "clearing next to cleared land"]
        road_rate = 0.03, [unit = u"1/yr", description = "clearing on the road"]
    end
    @variables begin
        forest(t)[cell], [unit = u"ha"]
        farmland(t)[cell], [unit = u"ha"]
        cleared_near(t)[cell], [unit = NoUnits, description = "share of the neighbours cleared"]
        clearing(t)[cell], [unit = u"ha/yr"]
        forest_by_region(t)[region], [unit = u"ha"]
    end
    ∂t(forest) ~ -clearing
    forest(t₀) ~ forest0
    ∂t(farmland) ~ clearing
    farmland(t₀) ~ area .- forest0
    cleared_near ~ neighbours * set(farmland ./ area, :cell => :cell_from)
    clearing ~ (edge_rate .* cleared_near .+ road_rate .* access) .* forest
    forest_by_region ~ in_region * forest
end
m = Model(spread_model; time = 0:1:20, time_unit = u"yr")
res = run_model(m)
check_area(res, [:forest, :farmland], :area)
```

The forest share of each cell (0 to 9, `-1` without data; rows north to
south), at the start, after 10 years and after 20. The clearing spreads
from the north-west corner and along the road:

```@example spread
forest_share(k) = round.(Int, 9 .* replace(parent(grid_array(res[:forest][k] ./ res[:area], cell)), NaN => -1 / 9))
permutedims(forest_share(1))
```

```@example spread
permutedims(forest_share(11))
```

```@example spread
permutedims(forest_share(21))
```

```@example spread
res[:forest_by_region][1], res[:forest_by_region][end]
```

## Saving spatial results

Spatial results are saved with the same steps as any results
([Saving results](saving.md)): choose the names and times with
[`select_variables`](@ref) and [`select_times`](@ref), then write.

- `save_rasters(path, res)` writes the names over the cells as rasters
  (NetCDF, with the grid's CRS and coordinates), `result_raster` gives one
  as a `Raster`. Both build on `DimArray(res, name)`, so the values, the
  time and the units are the same as in `save_results(res, "run.nc")`.
- `save_regions(path, res)` writes the names over a region dimension to a
  GeoPackage, GeoJSON or shapefile. It is `save_results` for those
  extensions, and writes [`region_table`](@ref): the long
  [`results_table`](@ref) with a column of the regions' geometries.

```julia
res |> select_variables([:forest_by_region]) |> select_times(every = 5) |> save_results("regions.gpkg")
save_regions("regions.gpkg", res, :forest_by_region; every = 5)          # the same file
res |> select_variables([:forest]) |> select_times(saveat = 10) |> r -> save_rasters("forest.nc", r)
```

The region table has a row per name, region and time. For a map with a
column per name, pivot it first, for example with DataFrames:
`unstack(DataFrame(region_table(res)), :variable, :value)`. Zarr files
don't work yet: Rasters.jl's Zarr writer (with ZarrDatasets.jl 0.1) fails
on the NaN of the cells without data, so write NetCDF.

## Checks

- `check_area(res, classes, area)` checks, at every saved time (`at = :end`
  for the last only), that the classes in each place add up to its area
  within `rtol` or `atol`. It returns where the gap is largest. If the
  classes are one variable with a class dimension, use
  `check_area(res, :land, :area; over = class)`.
- Area units go through the usual unit checks. Give area parameters a unit
  (`[unit = u"ha"]`), produce their values in that unit
  (`cell_area(cell; unit = u"ha")`), and `check_units` catches hectares added
  to square kilometres.

## Pitfalls

- **CRS.** Regions, rasters and features must be in the same coordinate
  reference system. PySD.jl never reprojects without being asked: the
  functions that combine regions with the grid stop with an error when the
  CRSs differ (and can tell, with ArchGDAL or Proj loaded). Reproject
  vectors with `GeoDataFrames.reproject` or `GeometryOps.reproject`, and
  rasters with `on_grid`. A region or feature without a CRS is taken to be
  in the grid's. Distances and focal radii are in the CRS's units: on a
  longitude/latitude grid they are degrees, so use a projected CRS
  (in metres) for distances.
- **Cell areas.** Cells of a longitude/latitude grid don't all have the same
  area. Use `cell_area(cell; method = Spherical())` there, and always give
  area parameters a unit (`[unit = u"ha"]`) so that `check_units` catches
  hectares added to square kilometres. `cell_area` gives numbers in the unit
  you ask for.
- **Memory at scale.** An array over `[region, cell]` holds a number for
  every region and cell. For a million cells and fifty regions that is
  380 MB per array. Use `region_membership(…; sparse = true)` for
  membership (23 MB), and avoid variables over `[region, cell]` on large
  grids: `allocate_land` takes the sparse membership directly. Neighbourhood
  matrices are always sparse (about 9 numbers per cell for 8 neighbours).
- **Renaming for matrix products.** A neighbourhood, adjacency or flow
  matrix is over two copies of the same places with different names
  (`cell`, `cell_from`). Rename the variable before the product,
  `W * set(x, :cell => :cell_from)`, or the result after a sum,
  `set(sum_over(flow, region), :region_to => :region)`. A matrix product
  only checks the dimensions' names, so make the second dimension from the
  same places: `dims(W, 2)` for a matrix PySD.jl made, or
  `Dim{:region_to}(lookup(region))`.
- **Arithmetic loses the grid.** The `cell` dimension keeps where its
  cells are in its metadata, and DimensionalData drops a dimension's
  metadata in arithmetic (`res[:forest][end] ./ res[:area]`). Give the
  cells to put such an array back on the map:
  `grid_array(res[:forest][end] ./ res[:area], cell)`.
- **Cells without data.** `grid_cells` leaves out cells that are `missing`,
  `NaN` or the raster's `missingval`. They have no neighbours, take no
  allocation and come back as `NaN` (or `missing` in files) on the map.
- **Jumps.** `allocate_land` changes a cell's class all at once. Run models
  that use it with fixed steps (Euler, the default), not with an adaptive
  solver.
- **Precompiled models.** `@precompile_model` can't save a model whose
  region dimension holds GDAL geometries (they are pointers). Convert them
  first, for example with `GeometryOps.tuples`.

## Reference

```@docs
region_dim
region_geometry
region_crs
region_attribute
grid_cells
cell_grid
CellGrid
cell_values
grid_array
time_series
on_grid
cell_area
zonal_values
region_membership
region_coverage
cell_neighbours
focal_matrix
shift_matrix
cell_centres
distance_to
region_adjacency
allocate_land
aggregation_matrix
disaggregation_matrix
region_table
result_raster
save_rasters
save_regions
check_area
AreaCheck
```
