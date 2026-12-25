# Spatial models: design

This page explains how spatial support is built and why. For how to use it,
see [Spatial models](@ref).

## Principles

1. **A place is an ordinary dimension.** Regions and raster cells are
   `DimensionalData.Dim`s, the same kind of dimension PySD.jl already
   compiles. Equations, operators (`sum_over`, `allocate_by_priority`,
   matrix products), units, `Results` and the SciML path all work on them
   unchanged. The Python translator did not change, and translated models
   behave exactly as before. The code generator changed in two small
   places only: a sparse matrix parameter stays sparse, and
   `allocate_land` is an operator of the equations, as
   `allocate_by_priority` is (see the decisions below).
2. **Wrap the standard libraries, don't reimplement them.** Every spatial
   operation is a call to one function of a widely used package: Rasters.jl
   for raster input and output, resampling, zonal statistics, rasterizing,
   coverage and cell areas; GeoDataFrames.jl (GDAL) for vector files;
   GeoInterface.jl for geometries and feature collections.
3. **Composable, standard types.** The functions take and return
   DimArrays and `Raster`s, Tables.jl tables and GeoInterface geometries,
   so data can come from, and go to, any package that speaks those
   interfaces (YAXArrays, Shapefile.jl, GeoJSON.jl, DataFrames). Each
   function does one thing and they chain. What `Model` and `run_model`
   receive stays plain values: a hand-built DimArray can replace any
   spatial helper.
4. **Light core.** The core holds only what needs DimensionalData and
   Tables, both already dependencies, and the standard library
   (SparseArrays, LinearAlgebra). The rest is in package extensions, split
   by backend, so that a model loads only what it uses.
5. **One way to save.** Spatial results are saved with the generic export
   pieces of [Saving results](saving.md) (`select_variables`, `select_times`,
   `DimArray(results, name)`, `results_table`, `PySD.write_table`): the
   spatial writers only add what is spatial (the grid, the geometries, the
   CRS).

## Layout

| File | Loaded with | Contents |
|:-----|:------------|:---------|
| `src/geo.jl` | always | `CellGrid`; `region_dim(labels, geometry; …)`, `region_geometry`, `region_crs`, `region_attribute`; `grid_cells` for any DimArray over X/Y; `cell_values`, `grid_array`, `cell_centres`, `time_series`; `aggregation_matrix`, `disaggregation_matrix`; `region_table`, `save_regions` and the vector formats of `save_results`; `check_area`, `AreaCheck`; the stubs and docstrings of the extensions' functions; the error hints when a package is missing |
| `src/geo_neighbours.jl` | always | `focal_matrix`, `cell_neighbours`, `shift_matrix`: sparse `[cell, cell_from]` matrices (SparseArrays) |
| `src/geo_allocation.jl` | always | `allocate_land`, a pure function and an operator of the equations |
| `ext/PySDGeoInterfaceExt.jl` | GeoInterface.jl (loaded by GeoDataFrames, Shapefile.jl, GeoJSON.jl, Rasters) | `region_dim(table_or_feature_collection, column)`, chosen by the GeoInterface/Tables traits (`Tables.istable`, `GI.geometrycolumns`, `GI.isfeaturecollection`, `GI.crs`) |
| `ext/PySDRastersExt.jl` | Rasters.jl | `grid_cells(::Raster)` (`boolmask`), `on_grid` (`resample`), `cell_area` (`cellarea`), `zonal_values` (`zonal`), `region_membership` (`rasterize`), `region_coverage` (`coverage`), `result_raster` (`Raster` of `DimArray(results, name)`), `save_rasters` (`write` of a `RasterStack`) |
| `ext/PySDGeoDataFramesExt.jl` | GeoDataFrames.jl | `region_dim(path, column)` (`GeoDataFrames.read`), `PySD.write_table` for `.gpkg`, `.geojson`, `.shp` (`GeoDataFrames.write`) |
| `ext/PySDGeometryOpsExt.jl` | GeometryOps.jl and GeoInterface.jl (GeoDataFrames loads both) | `region_adjacency` (`touches`, `relate`), `distance_to(cell, geometries)` (`distance`) |
| `ext/PySDNearestNeighborsExt.jl` | NearestNeighbors.jl | `distance_to(cell, mask)` (`KDTree`, `nn`) |

The extensions only add methods to functions defined and documented in the
core. A call made before the package is loaded is a `MethodError`, and a
registered error hint names the package to load.

## The API and what each function wraps

| Function | Purpose | Wraps |
|:---------|:--------|:------|
| `region_dim(labels, geometry; crs, attributes)` | a region dimension with geometries, CRS, attributes in its metadata | DimensionalData `Categorical` lookup metadata |
| `region_dim(table, column)` | the same from any geometry table or feature collection | GeoInterface traits, Tables.jl |
| `region_dim(path, column; layer)` | the same from a vector file | `GeoDataFrames.read` |
| `region_geometry`, `region_crs`, `region_attribute` | the metadata back, an attribute as a parameter | Tables.jl |
| `grid_cells(raster)` | the valid cells as a flattened `cell` dimension | `Rasters.boolmask` (for a `Raster`) |
| `cell_values(x, cell)` | an array over X/Y at the cells | DimensionalData `permutedims`, indexing |
| `grid_array(x)` | an array over `cell` back on X/Y | DimensionalData |
| `cell_centres(cell)` | the cells' centres as GeoInterface points | DimensionalData `intervalbounds` |
| `time_series(x)` | an array with a time dimension as data series | PySD's own data interpolation |
| `on_grid(raster, cell_or_raster; method)` | resample or reproject onto the model grid | `Rasters.resample` (GDAL warp) |
| `cell_area(cell; unit, method)` | cell areas in a unit | `Rasters.cellarea`, Unitful |
| `zonal_values(f, raster, region)` | a statistic per region | `Rasters.zonal` |
| `region_membership(cell, region; sparse)` | `[region, cell]` 0/1 by cell centre | `Rasters.rasterize`, `SparseArrays.sparse` |
| `region_coverage(cell, region; sparse)` | `[region, cell]` covered fractions | `Rasters.coverage` |
| `aggregation_matrix`, `disaggregation_matrix` | regional means; sharing by weights; row-standardised weights | `LinearAlgebra.Diagonal` products (sparse stays sparse) |
| `cell_neighbours(cell; connectivity)` | 4 or 8 neighbours, `[cell, cell_from]` | `focal_matrix` |
| `focal_matrix(cell, kernel)`, `focal_matrix(f, cell; radius)` | focal (moving window) weights, by kernel or distance decay | `SparseArrays.sparse` |
| `shift_matrix(cell; dx, dy)` | values moved along X/Y | `focal_matrix` |
| `distance_to(cell, mask)` | distance to the nearest cell of a class | `NearestNeighbors.KDTree`, `nn` |
| `distance_to(cell, geometries)` | distance to vector features | `GeometryOps.distance` |
| `region_adjacency(region; rule)` | queen/rook spatial weights between regions | `GeometryOps.touches`, `GeometryOps.relate` |
| `allocate_land(suitability, demand, membership, area)` | several classes competing for cells (CLUE-type) | its own iteration (no Julia implementation exists) |
| `region_table(res)` | the long results table with the regions' geometries | `select_variables`, `results_table` |
| `save_regions(path, res)`, `save_results(res, "x.gpkg")` | regional results to GeoPackage, GeoJSON, shapefile | `region_table`, `PySD.write_table` → `GeoDataFrames.write` |
| `result_raster(res, name)` | a name over cells as a `Raster` with `Ti` | `DimArray(results, name)`, `grid_array`, `Rasters.Raster` |
| `save_rasters(path, res)` | rasters with time to NetCDF (Zarr) | `select_times`, `result_raster`, `Rasters.write` |
| `check_area(res, classes, area)` | area conservation | array arithmetic |

Reclassifying land cover (`Rasters.classify`), masking (`Rasters.mask`),
cropping and reprojecting vector layers (`GeoDataFrames.reproject`,
GeometryOps) are not wrapped: users call those packages directly in the
chain.

## Decisions

### Geometries and CRS in the dimension's metadata

A region dimension is `Dim{:region}(Categorical(labels; metadata))`.
DimensionalData compares dimensions by name and labels and ignores
metadata. So a parameter computed elsewhere over a plain
`Dim{:region}([:north, :south])` lines up with the model's dimension, and
the metadata travels into `Results` (each saved DimArray has the declared
dimension), where `save_regions` and `region_table` find the geometries.
No new type is needed in the model, and any GeoInterface tool can use the
geometries.

### A flattened `cell` dimension rather than a 2-D grid

Both work. A model can declare `x(t)[X, Y]` with a raster's own `X` and `Y`
(tested), and `result_raster` and `save_rasters` write those too. The
flattened `cell` dimension of valid cells, with its position on the raster
kept as a `CellGrid` in the metadata, is the one documented for land
models, for four reasons:

- **Masks:** study areas and no-data cells aren't rectangular. On a 2-D
  grid every equation would also run on invalid cells, and their NaNs would
  spread into sums.
- **Linking scales:** a regional sum over cells is a matrix product
  `in_region[region, cell] * x[cell]`, which the code generator already
  compiles to `mul!`. On a 2-D grid it would need a reduction over two
  dimensions with a three-dimensional membership array.
- **Allocation:** `allocate_by_priority` works along one dimension, so it
  shares a region's demand among its cells only if they form one dimension.
- **No change to code generation:** the `cell` dimension is an ordinary
  dimension with integer labels.

Converting is cheap and explicit: `cell_values` (X/Y → cells) and
`grid_array` (cells → X/Y).

### Matrices for linking cells and regions

Aggregation and disaggregation are matrices given as parameters
(`region_membership`, `aggregation_matrix`, `disaggregation_matrix`), and
equations use the existing matrix product. Nothing is added to the DSL,
and fractional membership (`region_coverage`) works the same way as 0/1
membership. They are dense by default and sparse on request
(`sparse = true`): a grid with a million cells and fifty regions needs
about 380 MB dense and 23 MB sparse.

### CRS

Inputs are not reprojected without being asked. `on_grid` reprojects a
raster explicitly. The functions that combine regions with the grid check
that the CRSs agree when that can be determined, using GeoFormatTypes
conversion with ArchGDAL or Proj loaded, and otherwise raise an error that
says how to reproject. A missing CRS is taken to be the grid's.

### Neighbourhoods as sparse matrices

A neighbourhood operation must run inside the equations at every step,
because the values it reads (the stocks) change. The code generator
compiles element-wise expressions, reductions, the operators it knows, and
matrix products (`mul!`); it doesn't call arbitrary functions on arrays.
So a neighbourhood is a **precomputed sparse matrix** over
`[cell, cell_from]`, and the equation is a matrix product. This needed no
change to the code generator beyond keeping sparse parameters sparse.

The libraries for moving windows were evaluated:

- **ImageFiltering.jl** (`imfilter`, `mapwindow`; the most used filtering
  package, part of JuliaImages) works on a 2-D array. Inside a model each
  step would scatter the cells onto the grid, filter, and gather them back,
  with no-data cells filled with a value that then leaks into their
  neighbours' sums. It is also a large dependency (FFTW).
- **Stencils.jl** (DimensionalData-native, from the Rasters author) is
  fast for 2-D grids, but young (0.x, few dependents) and also 2-D only.

Both would need a new operator in the code generator, and neither handles
the masked, flattened `cell` dimension. A sparse matrix does: masked cells
simply have no entries, borders have fewer neighbours, and any kernel,
distance decay or shift is the same structure. The benchmarks
(below) show the matrix product is as fast as the filters themselves.

### Distances

Distances to cells of a class use a k-d tree (NearestNeighbors.jl, one of
the most used Julia packages, small and pure Julia): exact Euclidean
distances between cell centres in the CRS's units, for any subset of the
masked cells. A distance transform on the 2-D grid (ImageMorphology.jl's
`feature_transform`) would work on pixels, need scaling by the cell size,
and bring the JuliaImages stack. Distances to vector features use
GeometryOps.jl's `distance`, pure Julia on any GeoInterface geometry, and
already loaded by GeoDataFrames. Distances are static (parameters); a
distance to a class that changes during the run is modelled with a
neighbourhood instead, which is what such models usually mean (the edge of
the class).

### Adjacent regions

`region_adjacency` uses GeometryOps' predicates: `touches` for queen
contiguity and the DE-9IM pattern `F***1****` (`relate`: the interiors
don't meet, the boundaries share a line) for rook contiguity. Both are pure
Julia, so no GEOS binary is needed. Pairs whose bounding boxes don't meet
are skipped. The spatial lag needs no function: it is `W * x`, and the
row-standardised weights are `aggregation_matrix(W)`.

### Flows between regions

An origin-destination matrix is a `[region, region_to]` array whose second
dimension is the regions under another name
(`Dim{:region_to}(lookup(region))`). Outflows are `sum_over(flow, region_to)`
and inflows `set(sum_over(flow, region), :region_to => :region)`. No helper
was needed: DimensionalData and the DSL's `set` already do it.

### Land use allocation

No Julia implementation of CLUE-type allocation exists (it exists in R,
`lulcc`, and Lua, LuccME), so `allocate_land` is a small pure function.
Each cell gets the class with the largest `suitability + ν[class]`; `ν`
(CLUE's iteration variables, one per region and class) is found by
coordinate ascent: for one class at a time, the threshold that gives it its
demanded area, from the cells sorted by how much more suitable they are for
it than for the best other class. These are the dual variables of the
assignment problem, so a few sweeps give the allocation as close to the
demands as whole cells allow. Elasticity and conversion rules are part of
the suitability (a bonus for the current class, `-Inf` for a forbidden
one), so the function stays small.

It is an operator of the equations, as `allocate_by_priority` is (the code
generator calls it with the arguments laid out as `[cell, class]`,
`[region, class]`, `[region, cell]` and `[cell]`). The membership can be
sparse, and no array over `[region, cell]` is computed.

### Sparse matrices in the code generator

The code generator stored every array parameter as a dense `Array`. It now
keeps a sparse matrix sparse; `mul!`, broadcasting and reductions work on
it unchanged, and results, tables and NetCDF read it as any array. Dense
parameters are stored exactly as before.

### Composing with the generic export

`region_table` is `results_table` (long) of the names over a region
dimension, with a `geometry` column joined by region; the vector formats
are methods of `PySD.write_table`, so `save_results(r, "x.gpkg")` works
like any format and `save_regions` is that call. `result_raster` is
`DimArray(results, name)` on the grid, so the values, time and metadata are
those of `save_results(r, "x.nc")`; thinning is `select_times`. Rasters are
still written by `Rasters.write` rather than `PySD.write_netcdf`: it writes
the X/Y coordinates from the grid's lookups, no-data values as
`_FillValue`, and GeoTIFF and Zarr through the same call, all of which
`PySD.write_netcdf` would have to learn. Rasters' NetCDF writer (0.15)
doesn't write the CRS, though, so `save_rasters` adds it to a NetCDF file
afterwards as a CF grid mapping: a variable `crs` with the WKT
(`crs_wkt`, and `spatial_ref` as GDAL writes it), which each layer names
in its `grid_mapping` attribute. GDAL, QGIS and xarray (rioxarray) read it;
the tests read it back through GDAL.

Two phase-1 behaviours changed with this: `region_table` is long (a row
per name, region and time, as `results_table`) rather than a column per
name, and `every = 0` raises `select_times`' error.

## Benchmarks

Measured on a small machine (Intel i3-7100U, Julia 1.12), one evaluation
each, as at every step of a run; grids with one cell in seven masked.

| Operation | 8 571 cells | 85 590 cells |
|:----------|------------:|-------------:|
| 8-neighbour sum, `W * x` (sparse, 9.8 MB for the larger grid) | 86 µs | 1.1 ms |
| the same with `ImageFiltering.imfilter` on the 2-D grid, with the scatter and gather a step needs | 335 µs | 3.4 ms |
| `imfilter` alone | 157 µs | 1.5 ms |
| `Stencils.mapstencil` alone | 50 µs | 0.8 ms |
| building `cell_neighbours` | 0.44 s | 0.31 s |
| distance-decay `focal_matrix`, radius 5 cells (≈ 70 neighbours): build | 0.46 s | 1.2 s |
| the same, `W * x` | 0.75 ms | 7.8 ms |

The sparse product is within a factor of 1.5 of Stencils' 2-D filter and
three times faster than ImageFiltering once the cells go to and from the
grid, with no-data cells handled exactly.

Membership of 50 regions (vertical strips):

| Cells | sparse | dense | `M * x` sparse | `M * x` dense |
|------:|-------:|------:|---------------:|--------------:|
| 99 856 | 2.3 MB (built in 0.01 s) | 38 MB (0.22 s) | 0.43 ms | 3.6 ms |
| 1 000 000 | 23 MB (0.09 s) | 381 MB | 4.8 ms | — |

`allocate_land`, random suitabilities, demands adding up to each region's
area:

| Cells, classes, regions | time | worst gap to a demand |
|:------------------------|-----:|----------------------:|
| 10 000, 3, 5 | 0.012 s | 0.5 cells |
| 100 000, 5, 10 | 0.28 s | 1.5 cells |

## Deferred to later phases

- **Threaded zonal statistics** and **raster time series per region**
  (zonal statistics of each time slice as series; for cells,
  `time_series(cell_values(…))` already works).
- **Zarr:** tried with Rasters 0.15 and ZarrDatasets.jl 0.1.10: writing a
  raster whose no-data value is NaN fails ("-Inf not allowed to be written
  in JSON spec"), so Zarr isn't usable for model results yet, and PySD.jl
  neither tests nor depends on it.
- **Writing during the run** (every N steps, streaming to disk) rather than
  from the saved `Results`.
- **Dynamic distances** recomputed at every step, and neighbourhoods on a
  model that uses X and Y as two dimensions (use the `cell` dimension, or
  `previous(x, X)` for shifts).
- **Allocation with conversion matrices and transition demands**
  (trans-CLUE-S), beyond what the suitability can express.
- **Precompiled spatial models:** `@precompile_model` of a model whose
  dimensions hold GDAL geometries. These are pointers that can't be
  serialized; convert them first, for example with `GeometryOps.tuples`.
