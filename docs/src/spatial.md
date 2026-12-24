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

## Which library does what

| Task | Package (load it with `using`) | PySD.jl functions |
|:-----|:-------------------------------|:------------------|
| Read vector files (shapefile, GeoPackage, GeoJSON) | [GeoDataFrames.jl](https://github.com/evetion/GeoDataFrames.jl) (GDAL) | `region_dim(path, column)`, `save_regions` |
| Regions from any table or feature collection | [GeoInterface.jl](https://github.com/JuliaGeo/GeoInterface.jl), loaded by GeoDataFrames, Shapefile.jl and GeoJSON.jl | `region_dim(table, column)` |
| Read and write rasters (GeoTIFF, NetCDF, Zarr) | [Rasters.jl](https://rafaqz.github.io/Rasters.jl), with [ArchGDAL.jl](https://github.com/yeesian/ArchGDAL.jl) for GeoTIFF; NetCDF comes with PySD.jl | `Raster(path)`, `save_rasters`, `result_raster` |
| Resample or reproject onto the model grid | Rasters.jl `resample` (GDAL warp) | `on_grid` |
| Reclassify land cover codes | Rasters.jl `classify` | (use it directly) |
| Cell areas | Rasters.jl `cellarea` | `cell_area` |
| Zonal statistics (raster → regions) | Rasters.jl `zonal` | `zonal_values` |
| Rasterize regions (regions → cells) | Rasters.jl `rasterize`, `coverage` | `region_membership`, `region_coverage` |
| Masks (study area, no data) | Rasters.jl `mask`, `boolmask` | `grid_cells` |
| Everything else (aggregating, checks) | DimensionalData.jl, already used by PySD.jl | `cell_values`, `grid_array`, `aggregation_matrix`, `disaggregation_matrix`, `time_series`, `region_table`, `check_area` |

These packages are optional. PySD.jl loads its spatial methods
(package extensions) only when you load the package they wrap. If you call
a function before loading its package, the error message tells you which one
to load.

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

Allocating several land uses at once (competition between classes, as in
CLUE-type models) is planned for a later version.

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
region and time:

```@example spatial
forest_map = result_raster(res, :forest; every = 5)        # a Raster: plot it, crop it, …
save_rasters(joinpath(dir, "forest.nc"), res, :forest, :farmland; every = 5)
save_regions(joinpath(dir, "regions_out.gpkg"), res, :forest_by_region, :clearing; every = 5)
GeoDataFrames.read(joinpath(dir, "regions_out.gpkg"))
```

`region_table(res, names...)` gives the same long table without writing it.
It is a Tables.jl table that `DataFrame` takes, or that you can write in
another format. To save a single time step, filter that table, or pass
`every` together with the run's `saveat`. To write to Zarr instead of
NetCDF, load ZarrDatasets.jl and give `save_rasters` a `.zarr` path. This
goes through Rasters.jl's Zarr backend, which PySD.jl does not test yet.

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
aggregation_matrix
disaggregation_matrix
region_table
result_raster
save_rasters
save_regions
check_area
AreaCheck
```
