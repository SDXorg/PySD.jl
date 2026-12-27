# Spatial models.  The place is an ordinary dimension:
#
# - regions: one element per region, the geometries, CRS and attribute table
#   kept in the dimension's metadata (`region_dim`);
# - raster cells: the valid cells of a raster flattened into one `cell`
#   dimension, their positions on the raster's X/Y kept in its metadata
#   (`grid_cells`).
#
# The equations are the same as for any dimension, and what a model receives
# stays plain values: these functions make DimArrays (and tables) that a
# hand-built DimArray could replace.  Everything here needs only
# DimensionalData and Tables; the extensions add methods for other types:
# ext/PySDGeoInterfaceExt.jl (any GeoInterface table or feature collection),
# ext/PySDRastersExt.jl (Rasters: resampling, areas, zonal statistics,
# rasterizing, writing rasters) and ext/PySDGeoDataFramesExt.jl (vector files).

# ---------------------------------------------------------------------------
# the dimensions and their metadata

"""
    CellGrid

Where the elements of a `cell` dimension are on a raster: `dims`, the raster's
X and Y dimensions (with their lookups, and so their CRS), and `index`, each
cell's position in them.  [`grid_cells`](@ref) makes it; [`cell_grid`](@ref)
gets it back from the dimension.
"""
struct CellGrid{D<:Tuple}
    dims::D
    index::Vector{CartesianIndex{2}}
end
Base.length(g::CellGrid) = length(g.index)
Base.show(io::IO, g::CellGrid) =
    print(io, "CellGrid(", length(g.index), " of ", join(map(length, g.dims), "×"), " cells)")
Base.:(==)(a::CellGrid, b::CellGrid) =
    a.index == b.index && length(a.dims) == length(b.dims) && all(map(_samedim, a.dims, b.dims))
Base.hash(g::CellGrid, h::UInt) = hash(g.index, hash(map(_labels, g.dims), h))

# the keys of a spatial dimension's metadata
const _GRID_KEY = :cellgrid
const _GEOMETRY_KEY = :geometry
const _CRS_KEY = :crs
const _ATTRIBUTES_KEY = :attributes

function _metaget(@nospecialize(d), key::Symbol)
    m = DimensionalData.metadata(d)
    return m isa AbstractDict && haskey(m, key) ? m[key] : nothing
end

function _spatial_dim(name::Symbol, labels::AbstractVector, meta::Dict{Symbol,Any})
    order = labels isa AbstractRange ? DimensionalData.Lookups.ForwardOrdered() : DimensionalData.Lookups.Unordered()
    return Dim{name}(DimensionalData.Lookups.Categorical(labels; order, metadata = meta))
end

"""
    cell_grid(cell) -> CellGrid

The raster cells behind a `cell` dimension made by [`grid_cells`](@ref);
`nothing` for any other dimension.

```jldoctest
julia> using PySD, DimensionalData

julia> cell = grid_cells(DimArray([1.0 NaN; 2.0 3.0], (X(1:2), Y(1:2))));

julia> cell_grid(cell)
CellGrid(3 of 2×2 cells)
```
"""
cell_grid(@nospecialize(d::DimensionalData.Dimension)) = _metaget(d, _GRID_KEY)

"""
    cell_centres(cell)

The centre of each cell of a `cell` dimension ([`grid_cells`](@ref)), in the
coordinates of the grid's CRS: an array over `cell` of `(x, y)` tuples,
which GeoInterface.jl takes as points (`GeometryOps.distance(p, road)`).
For lookups of intervals (a `Raster`'s), the middle of each interval; for
points, the labels.

```jldoctest
julia> using PySD, DimensionalData

julia> cell = grid_cells(DimArray([1.0 NaN; 2.0 3.0], (X(0.0:10.0:10.0), Y(0.0:10.0:10.0))));

julia> parent(cell_centres(cell))
3-element Vector{Tuple{Float64, Float64}}:
 (0.0, 0.0)
 (10.0, 0.0)
 (10.0, 10.0)
```
"""
function cell_centres(@nospecialize(cell::DimensionalData.Dimension))
    g = cell_grid(cell)
    g === nothing && error("`$(_dname(cell))` isn't a dimension of raster cells: make it with grid_cells")
    xs, ys = map(_centre_coordinates, g.dims)
    return DimArray([(xs[I[1]], ys[I[2]]) for I in g.index], (cell,))
end

function _centre_coordinates(@nospecialize(d))
    l = DimensionalData.lookup(d)
    if l isa DimensionalData.Lookups.AbstractSampled && DimensionalData.Lookups.sampling(l) isa DimensionalData.Lookups.Intervals
        return [(Float64(a) + Float64(b)) / 2 for (a, b) in DimensionalData.Lookups.intervalbounds(l)]
    end
    return Float64.(collect(l))
end

"""
    region_dim(labels, geometry; name = :region, crs = nothing, attributes = nothing)
    region_dim(table, column; name = :region)
    region_dim(path, column; name = :region, layer = nothing)

A dimension of regions: its elements are `labels`, and it keeps the
regions' `geometry` (GeoInterface.jl geometries), their `crs` and an
attribute table (any Tables.jl table, a row per region) in its metadata, for
[`region_geometry`](@ref), [`region_crs`](@ref), [`region_attribute`](@ref),
zonal statistics and writing results.  String labels become `Symbol`s, as
any dimension's elements in equations (`At(:north)`).

The second form takes the labels from a `column` of a table with a geometry
column (a GeoDataFrames `DataFrame`, a Shapefile.jl or GeoJSON.jl table, any
GeoInterface.jl feature collection; needs GeoInterface.jl, which they load),
the CRS from the table and the rest of the columns as the attributes.  The
third reads a vector file first (shapefile, GeoPackage, GeoJSON, any that
GDAL reads; needs GeoDataFrames.jl): `region_dim(GeoDataFrames.read(path), column)`.

```jldoctest
julia> using PySD, DimensionalData

julia> region = region_dim(["north", "south"], [nothing, nothing]; attributes = (; pop = [10, 20]));

julia> parent(lookup(region))
2-element Vector{Symbol}:
 :north
 :south

julia> parent(region_attribute(region, :pop))
2-element Vector{Int64}:
 10
 20
```
"""
function region_dim(labels::AbstractVector, geometry::AbstractVector; name::Symbol = :region, crs = nothing,
                    attributes = nothing)
    labs = _region_label.(labels)
    allunique(labs) || error("region labels must be unique; repeated: " *
                             join(unique(l for l in labs if count(==(l), labs) > 1), ", "))
    length(geometry) == length(labs) || error("$(length(geometry)) geometries for $(length(labs)) regions")
    if attributes !== nothing
        Tables.istable(attributes) || error("the attributes must be a Tables.jl table")
        attributes = Tables.columntable(attributes)
        n = isempty(attributes) ? length(labs) : length(first(attributes))
        n == length(labs) || error("an attribute table of $n rows for $(length(labs)) regions")
    end
    meta = Dict{Symbol,Any}(_GEOMETRY_KEY => collect(geometry), _CRS_KEY => crs, _ATTRIBUTES_KEY => attributes)
    return _spatial_dim(name, labs, meta)
end
_region_label(x::AbstractString) = Symbol(x)
_region_label(x) = x

"""
    region_geometry(region)

The geometries of the regions of a dimension made by [`region_dim`](@ref), in
the order of its elements: pass them to any GeoInterface.jl tool.

```jldoctest
julia> using PySD

julia> region_geometry(region_dim([:a, :b], ["geometry of a", "geometry of b"]))
2-element Vector{String}:
 "geometry of a"
 "geometry of b"
```
"""
region_geometry(@nospecialize(d::DimensionalData.Dimension)) = _need(d, _GEOMETRY_KEY, "geometries")

"""
    region_crs(region)

The coordinate reference system of the regions' geometries (a
GeoFormatTypes.jl value), or `nothing` when it isn't known.

```jldoctest
julia> using PySD

julia> region_crs(region_dim([:a], [nothing]; crs = "EPSG:3035"))
"EPSG:3035"
```
"""
region_crs(@nospecialize(d::DimensionalData.Dimension)) = (_need(d, _GEOMETRY_KEY, "geometries"); _metaget(d, _CRS_KEY))

function _need(@nospecialize(d), key, what)
    x = _metaget(d, key)
    x === nothing && error("dimension `$(_dname(d))` has no $what: make it with region_dim")
    return x
end

"""
    region_attribute(region, column)

A column of the regions' attribute table as an array over `region`: a
parameter per region, `population[region] = region_attribute(region, :pop)`.

```jldoctest
julia> using PySD

julia> region = region_dim([:a, :b], [nothing, nothing]; attributes = (; area_ha = [5.0, 7.5]));

julia> parent(region_attribute(region, :area_ha))
2-element Vector{Float64}:
 5.0
 7.5
```
"""
function region_attribute(@nospecialize(d::DimensionalData.Dimension), column::Union{Symbol,AbstractString})
    table = _need(d, _ATTRIBUTES_KEY, "attribute table")
    col = Symbol(column)
    col in Tables.columnnames(table) ||
        error("no column `$col` among the regions' attributes: $(join(Tables.columnnames(table), ", "))")
    return DimArray(collect(Tables.getcolumn(table, col)), (d,))
end

# ---------------------------------------------------------------------------
# raster cells

"""
    grid_cells(raster; name = :cell)

The cells of a raster as a model dimension: one element per cell that has a
value, numbered 1:n.  `raster` is any DimArray over `X` and `Y` (a
Rasters.jl `Raster`, a YAXArrays cube, a hand-built DimArray): a cell has a
value when it isn't `missing` or `NaN` (nor the raster's `missingval`, for a
`Raster`), or, for an array of `Bool`, when it's `true`.  The dimension keeps
where its cells are ([`cell_grid`](@ref)) for [`cell_values`](@ref) and
[`grid_array`](@ref).

A study area is a mask first: `grid_cells(Rasters.mask(landcover; with = region_geometry(region)))`.

```jldoctest
julia> using PySD, DimensionalData

julia> land = DimArray([1 2; missing 1], (X(0.0:1.0), Y(0.0:1.0)));

julia> cell = grid_cells(land);

julia> length(cell), cell_grid(cell).index
(3, CartesianIndex{2}[CartesianIndex(1, 1), CartesianIndex(1, 2), CartesianIndex(2, 2)])
```
"""
function grid_cells(x::AbstractDimArray; name::Symbol = :cell)
    xy = _xy(x)
    m = permutedims(x, xy)
    index = vec(findall(_hasvalue, parent(m)))
    isempty(index) && error("the raster has no cell with a value")
    return _spatial_dim(name, 1:length(index), Dict{Symbol,Any}(_GRID_KEY => CellGrid(xy, index)))
end
_hasvalue(v::Bool) = v
_hasvalue(::Missing) = false
_hasvalue(v::AbstractFloat) = !isnan(v)
_hasvalue(v) = true

# the X and Y dimensions of a raster (any of DimensionalData's XDim and YDim)
function _xy(@nospecialize(x::AbstractDimArray))
    ndims(x) == 2 || error("a raster of cells has two dimensions, X and Y; this one has $(_dimstr(DimensionalData.dims(x)))")
    xd = DimensionalData.dims(x, DimensionalData.XDim)
    yd = DimensionalData.dims(x, DimensionalData.YDim)
    (xd === nothing || yd === nothing) &&
        error("a raster of cells has dimensions X and Y; this one has $(_dimstr(DimensionalData.dims(x)))")
    return (xd, yd)
end

_float(x::Real) = Float64(x)
_float(::Missing) = NaN

function _grid_names(@nospecialize(x::AbstractDimArray), g::CellGrid)
    names = map(_dname, g.dims)
    for (n, gd) in zip(names, g.dims)
        DimensionalData.hasdim(x, n) || error("an array over $(_dimstr(DimensionalData.dims(x))) isn't on the grid " *
                                              "(it has no `$n`)")
        _labels(DimensionalData.dims(x, n)) == _labels(gd) ||
            error("`$n` of the array isn't the grid's: resample it onto the grid first (on_grid)")
    end
    return names
end

"""
    cell_values(x, cell)

The values of an array over the grid's X and Y (a `Raster`, or any DimArray
on the same grid) at the cells of `cell`: an array over `cell` and the other
dimensions of `x` (a time dimension, for instance).  Missing values become
`NaN`.  An array on another grid is resampled first ([`on_grid`](@ref)).

```jldoctest
julia> using PySD, DimensionalData

julia> land = DimArray([1 2; missing 1], (X(0.0:1.0), Y(0.0:1.0)));

julia> cell = grid_cells(land);

julia> parent(cell_values(land .== 1, cell))
3-element Vector{Float64}:
 1.0
 0.0
 1.0
```
"""
function cell_values(x::AbstractDimArray, @nospecialize(cell::DimensionalData.Dimension))
    g = cell_grid(cell)
    g === nothing && error("`$(_dname(cell))` isn't a dimension of raster cells: make it with grid_cells")
    names = _grid_names(x, g)
    rest = Tuple(d for d in DimensionalData.dims(x) if !(_dname(d) in names))
    a = parent(permutedims(x, (names..., map(_dname, rest)...)))
    lin = LinearIndices(map(length, g.dims))[g.index]
    vals = _float.(reshape(a, prod(map(length, g.dims)), :)[lin, :])
    return DimArray(reshape(vals, length(lin), map(length, rest)...), (cell, rest...))
end

"""
    grid_array(x; missingval = NaN)
    grid_array(x, cell; missingval = NaN)

An array over a `cell` dimension back on the grid's X and Y, a DimArray:
the cells that aren't in the dimension are `missingval`; the other
dimensions of `x` stay.  With Rasters.jl, `Raster(grid_array(x))` is a raster
with the grid's CRS, and [`result_raster`](@ref) does it for results.

The grid is in the `cell` dimension's metadata.  Arithmetic on DimArrays
(`x .* 2`, `forest ./ area`) gives an array whose dimensions have lost it:
give the cells then, `grid_array(forest ./ area, cell)`.

```jldoctest
julia> using PySD, DimensionalData

julia> cell = grid_cells(DimArray([1 2; missing 1], (X(0.0:1.0), Y(0.0:1.0))));

julia> parent(grid_array(DimArray([10.0, 20.0, 30.0], (cell,))))
2×2 Matrix{Float64}:
  10.0  20.0
 NaN    30.0
```
"""
function grid_array(x::AbstractDimArray; missingval = NaN)
    k = findfirst(d -> cell_grid(d) !== nothing, DimensionalData.dims(x))
    k === nothing && error("no dimension of raster cells in $(_dimstr(DimensionalData.dims(x))) (if it lost " *
                           "its grid in arithmetic, give the cells: grid_array(x, cell))")
    cell = DimensionalData.dims(x)[k]
    g = cell_grid(cell)
    rest = Tuple(d for (i, d) in enumerate(DimensionalData.dims(x)) if i != k)
    a = parent(permutedims(x, (_dname(cell), map(_dname, rest)...)))
    T = promote_type(eltype(a), typeof(missingval))
    out = fill(convert(T, missingval), map(length, g.dims)..., map(length, rest)...)
    lin = LinearIndices(map(length, g.dims))[g.index]
    reshape(out, prod(map(length, g.dims)), :)[lin, :] .= reshape(a, length(lin), :)
    return DimArray(out, (g.dims..., rest...))
end

function grid_array(x::AbstractDimArray, @nospecialize(cell::DimensionalData.Dimension); missingval = NaN)
    cell_grid(cell) === nothing && error("`$(_dname(cell))` isn't a dimension of raster cells: make it with grid_cells")
    ds = DimensionalData.dims(x)
    k = findfirst(d -> _dname(d) === _dname(cell), ds)
    k === nothing && error("no dimension `$(_dname(cell))` in $(_dimstr(ds))")
    _labels(ds[k]) == _labels(cell) || error("`$(_dname(cell))` of the array isn't the cells given")
    return grid_array(DimArray(parent(x), Base.setindex(ds, cell, k)); missingval)
end

"""
    time_series(x; dim = Ti, method = :interpolate, time = identity)

An array with a time dimension `dim` (rasters of a NetCDF file over X, Y and
time, put on the cells with [`cell_values`](@ref)) as a data series per
element: an array over the other dimensions of series called with the time,
`rain(t)` in equations, as the data read from Excel.  `method` is
`:interpolate`, `:hold_backward`, `:look_forward` or `:raw`; `time` converts
the dimension's labels to the model's time (`time = year` for dates).

```jldoctest
julia> using PySD, DimensionalData

julia> rain = DimArray([1.0 3.0; 2.0 4.0], (Dim{:cell}(1:2), Ti([2000.0, 2010.0])));

julia> s = time_series(rain);

julia> s[1](2005.0)
2.0
```
"""
function time_series(x::AbstractDimArray; dim = Ti, method::Symbol = :interpolate, time = identity)
    td = DimensionalData.dims(x, dim)
    td === nothing && error("no time dimension `$dim` in $(_dimstr(DimensionalData.dims(x)))")
    ts = Float64.(time.(_labels(td)))
    rest = Tuple(d for d in DimensionalData.dims(x) if _dname(d) !== _dname(td))
    a = parent(permutedims(x, (map(_dname, rest)..., _dname(td))))
    flat = reshape(a, :, length(ts))
    series = [_series(ts, _float.(flat[i, :]), method) for i in axes(flat, 1)]
    return DimArray(reshape(series, map(length, rest)...), rest)
end

# ---------------------------------------------------------------------------
# cells and regions

"""
    aggregation_matrix(membership; weights = nothing)

From which cells are in which region (`membership`, over `[region, cell]`, as
[`region_membership`](@ref) or [`region_coverage`](@ref) give it), the matrix
of a regional mean: `M * x` is the mean of `x[cell]` in each region, weighted
by `weights` (over `cell`, e.g. the cells' areas; all equal when `nothing`).

The regional sum needs no other matrix: it is `membership * x`.  In equations
both are matrix products, a parameter over `[region, cell]` times a variable
over `[cell]`: `forest_by_region ~ in_region * forest`.

A sparse matrix gives a sparse matrix.  For any weights matrix (neighbours,
[`cell_neighbours`](@ref); adjacent regions, [`region_adjacency`](@ref)),
`aggregation_matrix(W)` is the row-standardised matrix: `W * x` the sum over
the neighbours, `aggregation_matrix(W) * x` their mean.

```jldoctest
julia> using PySD, DimensionalData

julia> region, cell = Dim{:region}([:a, :b]), Dim{:cell}(1:3);

julia> in_region = DimArray([1.0 1.0 0.0; 0.0 0.0 1.0], (region, cell));

julia> parent(aggregation_matrix(in_region; weights = [1.0, 3.0, 2.0]))
2×3 Matrix{Float64}:
 0.25  0.75  0.0
 0.0   0.0   1.0
```
"""
function aggregation_matrix(membership::AbstractDimArray; weights = nothing)
    ndims(membership) == 2 || error("a membership matrix is over [region, cell]")
    A = _float_matrix(parent(membership))
    w = weights === nothing ? ones(size(A, 2)) : _cellweights(weights, DimensionalData.dims(membership, 2))
    W = A * LinearAlgebra.Diagonal(w)                  # (sparse stays sparse)
    totals = vec(sum(W; dims = 2))
    return DimArray(LinearAlgebra.Diagonal(map(t -> t > 0 ? 1 / t : 0.0, totals)) * W, DimensionalData.dims(membership))
end
_float_matrix(A::SparseArrays.AbstractSparseMatrix) = SparseArrays.SparseMatrixCSC{Float64,Int}(A)
_float_matrix(A::AbstractMatrix) = Matrix{Float64}(A)

"""
    disaggregation_matrix(membership, weights)

The matrix that shares a value per region among its cells in proportion to
`weights` (over `cell`): `D * x`, `D` over `[cell, region]` times
`x[region]`.  A cell gets its weight over its region's total weight (a
region whose weights are all zero gives nothing); with fractional membership
a cell in two regions gets its part of each.  It is the transpose of the
weighted [`aggregation_matrix`](@ref).

```jldoctest
julia> using PySD, DimensionalData

julia> region, cell = Dim{:region}([:a, :b]), Dim{:cell}(1:3);

julia> in_region = DimArray([1.0 1.0 0.0; 0.0 0.0 1.0], (region, cell));

julia> D = disaggregation_matrix(in_region, [1.0, 3.0, 2.0]);

julia> parent(D) * [100.0, 10.0]
3-element Vector{Float64}:
 25.0
 75.0
 10.0
```
"""
disaggregation_matrix(membership::AbstractDimArray, weights) =
    permutedims(aggregation_matrix(membership; weights))

_cellweights(w::Real, cell) = fill(Float64(w), length(cell))
_cellweights(w::AbstractDimArray, cell) = Float64.(vec(parent(_align(w, (cell,)))))
_cellweights(w::AbstractVector, cell) =
    length(w) == length(cell) ? Float64.(w) : error("$(length(w)) weights for $(length(cell)) cells")

# ---------------------------------------------------------------------------
# results

"""
    region_table(results; kwargs...)
    region_table(results, names...; every = 1)

The results of the names over a region dimension ([`region_dim`](@ref)) as
a long table with the regions' geometries: [`results_table`](@ref) (a row
per name, element and time: the columns `variable`, `element`, a column per
dimension, `time`, `value`) and a column `geometry`, each row's region's.
It is a `NamedTuple` of columns, a Tables.jl table that `DataFrame` takes and
GeoDataFrames writes ([`save_regions`](@ref)).  Choose the names and times
first, as for any table, and the keywords (`constants`, `element`,
`dimensions`) go to `results_table`:

```julia
results |> select_variables([:forest_by_region]) |> select_times(every = 5) |> region_table
```

Without a choice, the table has every name over a region dimension (the
names must all be over the same one).  The second form chooses the names
and the times itself: `region_table(select_times(select_variables(results, names); every))`.
A name over the region and another dimension has a row per element
(`element = "west,1"`, and a column of each dimension's labels).  For a
column per name (a map layer per name), pivot the table, for instance with
DataFrames' `unstack(df, :variable, :value)`.

```jldoctest
julia> using PySD, DimensionalData, Unitful

julia> region = region_dim([:north, :south], ["geometry of north", "geometry of south"]);

julia> m = Model(@equations(begin
           @parameters begin
               g = 1.0, [unit = u"1/yr"]
           end
           @variables begin
               x(t)[region], [unit = NoUnits]
           end
           ∂t(x) ~ g
           x(t₀) ~ 0
       end); time = 0:1:1, time_unit = u"yr");

julia> t = region_table(run_model(m));

julia> t.region, t.time, t.value, t.geometry
(["north", "north", "south", "south"], [0.0, 1.0, 0.0, 1.0], [0.0, 1.0, 0.0, 1.0], ["geometry of north", "geometry of north", "geometry of south", "geometry of south"])
```
"""
function region_table(res::Results; kwargs...)
    get(kwargs, :layout, :long) === :long || throw(ArgumentError("a region table is a long table (layout = :long)"))
    names, region = _region_names(res)
    cols = Tables.columntable(results_table(select_variables(res, names); kwargs...))
    rcol = _region_column(region, keys(cols))
    labels = collect(String, cols[rcol])
    geometry_of = Dict(zip(string.(_labels(region)), region_geometry(region)))
    return merge(cols, NamedTuple{(rcol, :geometry)}((labels, [geometry_of[l] for l in labels])))
end

function region_table(res::Results, names::Symbol...; every::Integer = 1)
    _place_dim(res, names, _isregion, "a region dimension (region_dim)")
    return region_table(select_times(select_variables(res, collect(names)); every))
end

_isregion(@nospecialize(d)) = _metaget(d, _GEOMETRY_KEY) !== nothing

# the results' names over a region dimension, and that dimension
function _region_names(res::Results)
    names = [n for n in _tabular_names(res) if any(_isregion, res.model.byname[n].dims)]
    isempty(names) && error("none of the results' names is over a region dimension (made with region_dim)")
    return names, _place_dim(res, names, _isregion, "a region dimension (region_dim)")
end

# the region's column in results_table (prefixed when it is named as another column)
function _region_column(@nospecialize(region), columns)
    n = Symbol(_dname(region))
    n in (:variable, :element, :time, :value) && (n = Symbol("dim_", n))
    n in columns || error("the table has no column of the regions `$n` (dimensions = false?)")
    return n
end

"""
    save_regions(path, results, names...; every = 1, kwargs...) -> path

Write the names over a region dimension, with the regions' geometries and
CRS, to a vector file (GeoPackage `.gpkg`, GeoJSON `.geojson`, shapefile
`.shp`): the long [`region_table`](@ref), written by GeoDataFrames (load it
first, `using GeoDataFrames`).  Without names, every name over a region
dimension.  It is [`save_results`](@ref) for these formats:

```julia
save_regions("regions.gpkg", res, :forest_by_region; every = 5)
res |> select_variables([:forest_by_region]) |> select_times(every = 5) |> save_results("regions.gpkg")
PySD.write_table("regions.gpkg", region_table(res); crs = region_crs(region))   # the same, step by step
```

The keywords go to [`results_table`](@ref) (`constants`, `element`,
`dimensions`) and the rest to `GeoDataFrames.write`.
"""
function save_regions(path::AbstractString, res::Results, names::Symbol...; every::Integer = 1, kwargs...)
    f = file_format(path)
    f in _VECTOR_FORMATS ||
        throw(ArgumentError("save_regions writes vector files (.gpkg, .geojson, .shp), not \"$path\": use save_results"))
    isempty(names) || _place_dim(res, names, _isregion, "a region dimension (region_dim)")
    r = isempty(names) ? res : select_variables(res, collect(names))
    return save_results(select_times(r; every), path, FileFormat(f); kwargs...)
end

const _VECTOR_FORMATS = (:gpkg, :geojson, :shp)

# a vector file: the region table, with the regions' CRS
function save_results(r::Results, path::AbstractString, f::Union{FileFormat{:gpkg},FileFormat{:geojson},FileFormat{:shp}};
                      kwargs...)
    table_kw = (k => v for (k, v) in kwargs if k in _TABLE_KEYWORDS)
    writer_kw = (k => v for (k, v) in kwargs if !(k in _TABLE_KEYWORDS))
    _, region = _region_names(r)
    write_table(f, path, region_table(r; table_kw...); crs = region_crs(region), writer_kw...)
    return path
end

# the dimension of places the variables share
function _place_dim(res, names, isplace, what)
    found = nothing
    for n in names
        haskey(res, n) || throw(KeyError(n))
        ds = res.model.byname[n].dims
        k = findfirst(isplace, ds)
        k === nothing && error("`$n` isn't over $what")
        found === nothing ? (found = ds[k]) :
            (_samedim(found, ds[k]) || error("`$n` is over another place than the other names"))
    end
    return found
end

# ---------------------------------------------------------------------------
# the area check

"""
    AreaCheck

What [`check_area`](@ref) found: `ok`, and where the classes' total is
farthest from the area, `worst` (the relative difference), `absolute` (the
difference), `time` and `place` (the element, as labels).
"""
struct AreaCheck
    ok::Bool
    worst::Float64
    absolute::Float64
    time::Float64
    place::Any
    rtol::Float64
    atol::Float64
end
Base.show(io::IO, c::AreaCheck) =
    print(io, c.ok ? "area conserved" : "area NOT conserved",
          " (worst relative difference ", round(c.worst; sigdigits = 3), ", absolute ",
          round(c.absolute; sigdigits = 3), isnan(c.time) ? "" : ", at t = $(c.time)",
          c.place === () ? "" : ", at $(c.place)", "; rtol = $(c.rtol), atol = $(c.atol))")

"""
    check_area(res, classes, area; over = nothing, at = :all, rtol = 1e-6, atol = 0)
    check_area(total, area; rtol = 1e-6, atol = 0)

Area conservation: the land classes in each place add up to its area, within
`rtol` (relative) or `atol` (absolute).  `classes` are names of the results'
variables (or one name, with `over` the dimension of its classes to add up),
`area` a name in the results, an array over the places or a number;
`at = :end` checks only the last saved time.  Returns an
[`AreaCheck`](@ref), `ok` if it holds everywhere, else where it fails worst.

The second form checks one array of totals (a number or an array).

```jldoctest
julia> using PySD, DimensionalData

julia> cell = Dim{:cell}(1:2);

julia> check_area(DimArray([1.0, 2.0], (cell,)), DimArray([1.0, 2.0 + 1e-9], (cell,))).ok
true

julia> check_area(DimArray([1.0, 2.5], (cell,)), DimArray([1.0, 2.0], (cell,)))
area NOT conserved (worst relative difference 0.25, absolute 0.5, at (2,); rtol = 1.0e-6, atol = 0.0)
```
"""
function check_area(res::Results, classes, area; over = nothing, at::Symbol = :all, rtol::Real = 1e-6,
                    atol::Real = 0)
    at in (:all, :end) || error("at = :all or :end")
    names = classes isa Union{Symbol,AbstractString} ? [Symbol(classes)] : Symbol.(collect(classes))
    isempty(names) && error("no classes to add up")
    series = [res[n] for n in names]
    area_values = area isa Union{Symbol,AbstractString} ? res[Symbol(area)] : area
    ks = at === :end ? (length(res.time):length(res.time)) : eachindex(res.time)
    worst = nothing
    for k in ks
        parts = [_at_time(s, k) for s in series]
        a = _at_time(area_values, k)
        c = _check_area(_add_classes(parts, over), a, Float64(rtol), Float64(atol), res.time[k])
        worst = worst === nothing || _worse(c, worst) ? c : worst
    end
    return worst
end

# a value at the k-th saved time: a variable's results are a vector over the
# saved times (a plain Vector), a parameter's value is the same at all
_at_time(x::Vector, k) = x[k]
_at_time(x, k) = x

check_area(total, area; rtol::Real = 1e-6, atol::Real = 0) = _check_area(total, area, Float64(rtol), Float64(atol), NaN)

_worse(c::AreaCheck, w::AreaCheck) = c.ok == w.ok ? c.worst > w.worst : !c.ok

function _add_classes(parts, over)
    s = reduce((a, b) -> a .+ _like(b, a), parts)
    over === nothing && return s
    n = over isa Symbol ? over : _dname(over)
    s isa AbstractDimArray && DimensionalData.hasdim(s, n) || error("no dimension `$n` to add the classes over")
    return dropdims(sum(s; dims = n); dims = n)
end
_like(b::AbstractDimArray, a::AbstractDimArray) = _align(b, DimensionalData.dims(a))
_like(b, a) = b

function _check_area(total, area, rtol, atol, t)
    tot = total isa AbstractArray ? total : fill(total)
    ar = area isa AbstractDimArray && tot isa AbstractDimArray ? _align(area, DimensionalData.dims(tot)) :
         area isa Number ? fill(area, size(tot)) : area
    T, A = parent(tot), parent(ar)
    size(T) == size(A) || error("the classes' total is of size $(size(T)), the area of size $(size(A))")
    worst = AreaCheck(true, 0.0, 0.0, t, (), rtol, atol)
    for I in CartesianIndices(T)
        d = abs(Float64(T[I]) - Float64(A[I]))
        r = d / max(abs(Float64(A[I])), floatmin(Float64))
        c = AreaCheck(d <= atol || r <= rtol, r, d, t, _place(tot, I), rtol, atol)
        _worse(c, worst) && (worst = c)
    end
    return worst
end
_place(x::AbstractDimArray, I) = Tuple(_labels(DimensionalData.dims(x)[i])[I[i]] for i in 1:ndims(x))
_place(x, I) = Tuple(I)

# ---------------------------------------------------------------------------
# what the extensions implement (with a hint when the package isn't loaded)

"""
    on_grid(raster, target; method = :near)

`raster` resampled (or reprojected) onto the model's grid: `target` is a
`cell` dimension ([`grid_cells`](@ref)) or a raster whose grid to take.  A
thin wrapper of `Rasters.resample(raster; to, method)` (GDAL's warp: `method`
is `:near`, `:average`, `:mode`, `:sum`, `:bilinear`, …), and the raster as
it is when it's already on the grid.  Chain [`cell_values`](@ref) after it.

Needs Rasters.jl (and ArchGDAL.jl, for GDAL).
"""
function on_grid end

"""
    cell_area(cell; unit = u"m^2", method = Planar())

The area of each cell of a `cell` dimension, a number in `unit` (declare the
parameter with the same unit), from `Rasters.cellarea(method, grid)` and
[`cell_values`](@ref).  `Planar()` takes the CRS's units (metres, for most
projected grids); `Spherical()` the sphere, for longitude/latitude grids
(needs Proj.jl).

Needs Rasters.jl.
"""
function cell_area end

"""
    zonal_values(f, raster, region; boundary = :center)

A statistic of a raster per region: `f` (`sum`, `Statistics.mean`,
`maximum`, …) of the values of the cells in each region's geometry, an array
over `region` — `Rasters.zonal(f, raster; of = region_geometry(region))`.
Compose the raster first: the forest area per region is
`zonal_values(sum, (landcover .== 1) .* Rasters.cellarea(Planar(), landcover), region)`,
the share of a class `zonal_values(mean, landcover .== 1, region)`.

Needs Rasters.jl.
"""
function zonal_values end

"""
    region_membership(cell, region; boundary = :center, sparse = false)

Which cells are in which region: a matrix over `[region, cell]` of 1 and 0,
the region that has the cell's centre (`Rasters.rasterize`).  The regional
sum of a cell value is `membership * x`; see [`aggregation_matrix`](@ref)
and [`disaggregation_matrix`](@ref).

With `sparse = true`, a sparse matrix (SparseArrays), built without the dense
one: a value per cell rather than per region and cell (23 MB rather than
380 MB for a million cells and 50 regions).  Equations use it as the dense
one (the matrix product is sparse).

Needs Rasters.jl.
"""
function region_membership end

"""
    region_coverage(cell, region; sparse = false)

The fraction of each cell covered by each region (`Rasters.coverage`), a
matrix over `[region, cell]`: as [`region_membership`](@ref), for cells that
regions share; `sparse = true` for a sparse one.

Needs Rasters.jl.
"""
function region_coverage end

"""
    result_raster(results, name; every = 1)

A name over a `cell` dimension (or over the raster's X and Y) as a `Raster`
on the grid, with its CRS and a time dimension `Ti` last; a parameter gives
one without `Ti`.  Other dimensions stay.  It is
`Raster(grid_array(DimArray(select_times(results; every), name)))`: the
values, the time (with its unit) and the metadata (`units`, `long_name`,
`description`) are [`DimArray`](@ref DimensionalData.DimArray(::Results, ::Union{Symbol,AbstractString}))`(results, name)`'s,
which NetCDF files keep as attributes.

Needs Rasters.jl.

```julia
forest_map = result_raster(res, :forest; every = 5)
forest_map = result_raster(select_times(res; saveat = 10), :forest)      # the same idea, other times
```
"""
function result_raster end

"""
    save_rasters(path, results; force = true) -> path
    save_rasters(path, results, names...; every = 1, force = true) -> path

Write the names over a `cell` dimension (or over X and Y) to a raster file,
a layer per name with a time dimension: `Rasters.write(path, RasterStack(…))`
of their [`result_raster`](@ref)s, in the format of the extension of `path`
(`.nc`, NetCDF, the format tested).  Zarr doesn't work yet: Rasters' Zarr
writer (with ZarrDatasets.jl 0.1) fails on the NaN of cells without data.
Choose the names and times first, as for any file
([`select_variables`](@ref), [`select_times`](@ref)); the second form does it
for you.  A name with more dimensions than the cells gives a layer per
element (`allocated_west`).  Layers have the names' units and descriptions.
NetCDF files have X/Y coordinates and the grid's CRS as a CF grid mapping
(a variable `crs` with the WKT, named by each layer's `grid_mapping`), which
GDAL, QGIS and xarray read; writing the WKT needs ArchGDAL or Proj loaded.

Needs Rasters.jl.

```julia
save_rasters("forest.nc", res, :forest, :farmland; every = 5)
res |> select_variables([:forest, :farmland]) |> select_times(every = 5) |> r -> save_rasters("forest.nc", r)
```
"""
function save_rasters end

"""
    distance_to(cell, features)

The distance from the centre of each cell ([`cell_centres`](@ref)) to the
nearest of `features`, an array over `cell` in the units of the CRS (metres
for most projected grids).  Two kinds of features:

- **cells of a class**: `features` is an array over `cell`, a cell is a
  feature where it is `true` (or not 0): the distance to the nearest forest
  cell, to the forest edge, to a town's cells.  A k-d tree of the features'
  centres (`NearestNeighbors.KDTree`, `nn`): fast for any number of cells.
  Needs NearestNeighbors.jl.
- **vector features**: a GeoInterface.jl geometry or a vector of them (roads,
  rivers, towns as points or polygons), in the grid's CRS:
  `minimum(GeometryOps.distance(centre, g) for g in features)`, exact, in
  time proportional to cells × vertices.  For a large network, rasterize it
  first and measure the distance to its cells:
  `distance_to(cell, cell_values(Rasters.boolmask(Rasters.rasterize(last, roads; to = landcover, fill = 1)), cell))`.
  Needs GeometryOps.jl (loaded by GeoDataFrames).

A cell that is a feature, or that a geometry covers, is at distance 0.  The
distance is computed once, as a parameter: `dist_road[cell] = distance_to(cell, roads)`.
For a distance to a class that changes during the run, use a neighbourhood
in the equations instead (cells next to the class, [`cell_neighbours`](@ref)).

```julia
using NearestNeighbors
dist_forest = distance_to(cell, cell_values(landcover .== 1, cell))
using GeometryOps
dist_road = distance_to(cell, GeoDataFrames.read("roads.gpkg").geometry)
```
"""
function distance_to end

"""
    region_adjacency(region; rule = :queen, from = :region_from)

Which regions share a border, a sparse symmetric 0/1 matrix over
`[region, region_from]` (spatial weights): `:queen` when their boundaries
meet at a point or more (`GeometryOps.touches`), `:rook` when they share a
line (`GeometryOps.relate(a, b, "F***1****")`).  A region isn't its own
neighbour; one with no neighbour (an island) has a row of zeros.  Regions
whose bounding boxes don't meet aren't compared.

The spatial lag of a value over the regions is a matrix product:
`W * set(x, :region => :region_from)`, the sum over the neighbours, and with
`aggregation_matrix(W)` (each row divided by its sum: row-standardised
weights) their mean.

Needs GeometryOps.jl (loaded by GeoDataFrames).

```julia
using GeometryOps
W = region_adjacency(region)                    # queen
region_from = dims(W, 2)
@parameters begin
    neighbours_mean[region, region_from] = aggregation_matrix(W), [unit = NoUnits]
end
lag ~ neighbours_mean * set(price, :region => :region_from)
```
"""
function region_adjacency end

# which package a function's methods come with
const _GEO_EXTENSIONS = Dict{Any,Tuple{Symbol,String}}(
    on_grid => (:PySDRastersExt, "Rasters"), cell_area => (:PySDRastersExt, "Rasters"),
    zonal_values => (:PySDRastersExt, "Rasters"), region_membership => (:PySDRastersExt, "Rasters"),
    region_coverage => (:PySDRastersExt, "Rasters"), result_raster => (:PySDRastersExt, "Rasters"),
    save_rasters => (:PySDRastersExt, "Rasters"), region_adjacency => (:PySDGeometryOpsExt, "GeometryOps"))

# the hint a MethodError of one of them shows when its package isn't loaded
function _geo_hint(f, argtypes, loaded = name -> Base.get_extension(@__MODULE__, name) !== nothing)
    if haskey(_GEO_EXTENSIONS, f)
        ext, pkg = _GEO_EXTENSIONS[f]
        loaded(ext) || return "\n`$(nameof(f))` needs $pkg.jl: load it first, `using $pkg`."
    elseif f === distance_to && length(argtypes) == 2
        if argtypes[2] <: AbstractDimArray
            loaded(:PySDNearestNeighborsExt) ||
                return "\nThe distance to cells of a class needs NearestNeighbors.jl: load it first, `using NearestNeighbors`."
        else
            loaded(:PySDGeometryOpsExt) ||
                return "\nThe distance to geometries needs GeometryOps.jl: load it first, `using GeometryOps`."
        end
    elseif f === region_dim && length(argtypes) == 2 && !(argtypes[2] <: AbstractVector)
        if argtypes[1] <: AbstractString
            loaded(:PySDGeoDataFramesExt) || return "\nTo read a vector file, load GeoDataFrames.jl first, `using GeoDataFrames`."
        else
            loaded(:PySDGeoInterfaceExt) ||
                return "\nA table of geometries needs GeoInterface.jl: load it (or the package of the table) first."
        end
    end
    return nothing
end

function _register_geo_hints()
    Base.Experimental.register_error_hint(MethodError) do io, exc, argtypes, kwargs
        h = _geo_hint(exc.f, argtypes)
        h === nothing || print(io, h)
    end
end
