# Spatial models: design

This page explains how spatial support is built and why. For how to use it,
see [Spatial models](@ref).

## Principles

1. **A place is an ordinary dimension.** Regions and raster cells are
   `DimensionalData.Dim`s, the same kind of dimension PySD.jl already
   compiles. Equations, operators (`sum_over`, `allocate_by_priority`,
   matrix products), units, `Results` and the SciML path all work on them
   unchanged. The DSL, the code generator and the Python translator did not
   change; translated models behave exactly as before.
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
   Tables, both already dependencies. The rest is in package extensions,
   split by backend, so that a model loads only what it uses.

## Layout

| File | Loaded with | Contents |
|:-----|:------------|:---------|
| `src/geo.jl` | always | `CellGrid`; `region_dim(labels, geometry; …)`, `region_geometry`, `region_crs`, `region_attribute`; `grid_cells` for any DimArray over X/Y; `cell_values`, `grid_array`, `time_series`; `aggregation_matrix`, `disaggregation_matrix`; `region_table`; `check_area`, `AreaCheck`; the stubs and docstrings of the extensions' functions; the error hints when a package is missing |
| `ext/PySDGeoInterfaceExt.jl` | GeoInterface.jl (loaded by GeoDataFrames, Shapefile.jl, GeoJSON.jl, Rasters) | `region_dim(table_or_feature_collection, column)`, chosen by the GeoInterface/Tables traits (`Tables.istable`, `GI.geometrycolumns`, `GI.isfeaturecollection`, `GI.crs`) |
| `ext/PySDRastersExt.jl` | Rasters.jl | `grid_cells(::Raster)` (`boolmask`), `on_grid` (`resample`), `cell_area` (`cellarea`), `zonal_values` (`zonal`), `region_membership` (`rasterize`), `region_coverage` (`coverage`), `result_raster` (`Raster`), `save_rasters` (`write` of a `RasterStack`) |
| `ext/PySDGeoDataFramesExt.jl` | GeoDataFrames.jl | `region_dim(path, column)` (`GeoDataFrames.read`), `save_regions` (`GeoDataFrames.write`) |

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
| `time_series(x)` | an array with a time dimension as data series | PySD's own data interpolation |
| `on_grid(raster, cell_or_raster; method)` | resample or reproject onto the model grid | `Rasters.resample` (GDAL warp) |
| `cell_area(cell; unit, method)` | cell areas in a unit | `Rasters.cellarea`, Unitful |
| `zonal_values(f, raster, region)` | a statistic per region | `Rasters.zonal` |
| `region_membership(cell, region)` | `[region, cell]` 0/1 by cell centre | `Rasters.rasterize` |
| `region_coverage(cell, region)` | `[region, cell]` covered fractions | `Rasters.coverage` |
| `aggregation_matrix`, `disaggregation_matrix` | regional means; sharing by weights | array arithmetic |
| `region_table(res, names…)` | a long table of regional results with geometries | Tables.jl (`NamedTuple` of columns) |
| `result_raster(res, name)` | a variable over cells as a `Raster` with `Ti` | `Rasters.Raster` |
| `save_rasters(path, res, names…)` | rasters with time to NetCDF (Zarr) | `Rasters.write` (NCDatasets, ZarrDatasets) |
| `save_regions(path, res, names…)` | regional results to GeoPackage, GeoJSON, … | `GeoDataFrames.write` |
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
membership. The matrices are dense. A grid with a million cells and fifty
regions would need about 400 MB; sparse matrices are planned for later.

### CRS

Inputs are not reprojected without being asked. `on_grid` reprojects a
raster explicitly. The functions that combine regions with the grid check
that the CRSs agree when that can be determined, using GeoFormatTypes
conversion with ArchGDAL or Proj loaded, and otherwise raise an error that
says how to reproject. A missing CRS is taken to be the grid's.

## Deferred to later phases

- **Multi-class land-use allocation:** competition between land uses with
  demand, suitability and conversion rules (CLUE-type). Phase 1 shows
  single-class allocation by priority within regions.
- **Sparse membership matrices** for large grids, and threaded zonal
  statistics.
- **Neighbourhood operations** (focal statistics, diffusion, distance to
  nearest), for example with Stencils.jl or Rasters' `focal`.
- **Zarr:** `save_rasters` writes Zarr through Rasters.jl's ZarrDatasets
  backend when ZarrDatasets.jl is loaded. The ZarrDatasets.jl stack is young
  (0.1.x), so PySD.jl neither tests it nor depends on it yet.
- **Raster time series per region:** zonal statistics of each time slice
  as series. For cells, `time_series(cell_values(…))` already works.
- **Writing during the run** (every N steps, streaming to disk) rather than
  from the saved `Results`. `every` currently thins the saved times.
- **Precompiled spatial models:** `@precompile_model` of a model whose
  dimensions hold GDAL geometries. These are pointers that can't be
  serialized; convert them first, for example with `GeometryOps.tuples`.
