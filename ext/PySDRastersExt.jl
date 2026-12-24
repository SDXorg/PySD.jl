# Rasters.jl for spatial models: resampling onto the model's grid, cell areas,
# zonal statistics, cells and regions, and results as rasters.  Each method is
# a thin wrapper of one Rasters function (src/geo.jl documents them).
module PySDRastersExt

using PySD
using PySD: Results, CellGrid, cell_grid, region_geometry, region_crs, grid_array, cell_values, _dname, _labels,
            _dimstr
using Rasters
using Rasters: AbstractRaster, GeoFormatTypes
using DimensionalData
using DimensionalData: Dimension, XDim, YDim
import Unitful
import SparseArrays

# a Raster's missingval marks the cells without a value too
PySD.grid_cells(x::AbstractRaster; name::Symbol = :cell) =
    PySD.grid_cells(DimArray(Array(parent(boolmask(x))), DimensionalData.dims(x)); name)

function _grid(@nospecialize(cell::Dimension))
    g = cell_grid(cell)
    g === nothing && error("`$(_dname(cell))` isn't a dimension of raster cells: make it with grid_cells")
    return g
end

# an empty raster on the grid (its X/Y lookups carry the CRS)
_template(g::CellGrid) = Raster(zeros(map(length, g.dims)), g.dims; missingval = NaN)

function PySD.on_grid(x::AbstractDimArray, to::AbstractDimArray; method::Symbol = :near)
    r = x isa AbstractRaster ? x : Raster(x)
    _same_grid(r, to) && return r
    return resample(r; to = to isa AbstractRaster ? to : Raster(to), method)
end
PySD.on_grid(x::AbstractDimArray, @nospecialize(cell::Dimension); method::Symbol = :near) =
    PySD.on_grid(x, _template(_grid(cell)); method)

function _same_grid(a, b)
    for D in (XDim, YDim)
        da, db = DimensionalData.dims(a, D), DimensionalData.dims(b, D)
        (da === nothing || db === nothing || _labels(da) != _labels(db)) && return false
    end
    return _samecrs(Rasters.crs(a), Rasters.crs(b)) !== false
end

# the same CRS: true, false, or nothing when that can't be told (no CRS, or no
# package loaded that converts between CRS formats, as ArchGDAL or Proj)
function _samecrs(a, b)
    (a === nothing || b === nothing) && return nothing
    a == b && return true
    try
        return convert(GeoFormatTypes.ProjString, a) == convert(GeoFormatTypes.ProjString, b)
    catch
        return nothing
    end
end

function _check_crs(@nospecialize(region::Dimension), g::CellGrid)
    rc, gc = region_crs(region), Rasters.crs(_template(g))
    _samecrs(rc, gc) === false &&
        error("the regions `$(_dname(region))` and the grid aren't in the same CRS: reproject the regions first " *
              "(GeoDataFrames.reproject, GeometryOps.reproject) or the raster (on_grid)")
    return nothing
end
function _check_crs(@nospecialize(region::Dimension), x::AbstractRaster)
    _samecrs(region_crs(region), Rasters.crs(x)) === false &&
        error("the regions `$(_dname(region))` and the raster aren't in the same CRS: reproject one of them first")
    return nothing
end

function PySD.cell_area(@nospecialize(cell::Dimension); unit::Unitful.Units = Unitful.u"m^2",
                        method = Planar())
    a = cellarea(method, _grid(cell).dims)                   # m² (or the CRS's units squared)
    factor = Unitful.ustrip(unit, 1.0 * Unitful.u"m^2")
    return cell_values(a, cell) .* factor
end

function PySD.zonal_values(f, x::AbstractDimArray, @nospecialize(region::Dimension); boundary::Symbol = :center)
    r = x isa AbstractRaster ? x : Raster(x)
    _check_crs(region, r)
    v = zonal(f, r; of = region_geometry(region), boundary, progress = false, threaded = false)
    return DimArray([ismissing(y) ? NaN : y for y in v], (region,))
end

function PySD.region_membership(@nospecialize(cell::Dimension), @nospecialize(region::Dimension);
                                boundary::Symbol = :center, sparse::Bool = false)
    g = _grid(cell)
    _check_crs(region, g)
    geoms = region_geometry(region)
    ids = rasterize(last, geoms; to = _template(g), fill = 1:length(geoms), missingval = 0, boundary,
                    progress = false, threaded = false)
    at = parent(cell_values(ids, cell))
    cells = findall(>(0), at)
    M = SparseArrays.sparse(Int.(at[cells]), cells, 1.0, length(geoms), length(at))
    return DimArray(sparse ? M : Matrix(M), (region, cell))
end

function PySD.region_coverage(@nospecialize(cell::Dimension), @nospecialize(region::Dimension); sparse::Bool = false)
    g = _grid(cell)
    _check_crs(region, g)
    tmpl = _template(g)
    I, J, V = Int[], Int[], Float64[]
    for (k, geom) in enumerate(region_geometry(region))          # one region's raster at a time
        share = parent(cell_values(Rasters.coverage(geom; to = tmpl, progress = false, verbose = false), cell))
        for (c, v) in enumerate(share)
            v > 0 || continue
            push!(I, k)
            push!(J, c)
            push!(V, v)
        end
    end
    M = SparseArrays.sparse(I, J, V, length(region), length(cell))
    return DimArray(sparse ? M : Matrix(M), (region, cell))
end

# --- results ----------------------------------------------------------------------

_onplace(@nospecialize(d)) = cell_grid(d) !== nothing || d isa XDim || d isa YDim

# a name's values as DimArray(results, name), its cells on the grid, the time last
function PySD.result_raster(res::Results, name::Symbol; every::Integer = 1)
    haskey(res, name) || throw(KeyError(name))
    v = res.model.byname[name]
    any(_onplace, v.dims) || error("`$name` isn't over raster cells: it's over $(_dimstr(v.dims))")
    a = DimArray(select_times(res; every), name)           # units, long_name, … in its metadata
    md = DimensionalData.metadata(a)
    g = any(d -> cell_grid(d) !== nothing, DimensionalData.dims(a)) ? grid_array(a) : a
    order = (Tuple(d for d in DimensionalData.dims(g) if !(d isa Ti))..., Tuple(d for d in DimensionalData.dims(g) if d isa Ti)...)
    g = permutedims(g, order)
    # (Rasters writes a layer's metadata as NetCDF/Zarr attributes when it's of a CDM source)
    return Raster(parent(g), DimensionalData.dims(g); missingval = NaN, name,
                  metadata = DimensionalData.Metadata{Rasters.CDMsource}(md))
end

# a layer per element of the dimensions other than the place and the time
function _layers(r::AbstractRaster, name::Symbol)
    rest = Tuple(d for d in DimensionalData.dims(r) if !(d isa XDim || d isa YDim || d isa Ti))
    isempty(rest) && return [name => r]
    out = Pair{Symbol,Any}[]
    for I in CartesianIndices(map(length, rest))
        sels = Tuple(DimensionalData.rebuild(rest[i], I[i]) for i in eachindex(rest))
        n = Symbol(name, join(("_" * string(_labels(rest[i])[I[i]]) for i in eachindex(rest))))
        push!(out, n => DimensionalData.rebuild(view(r, sels...); name = n))
    end
    return out
end

function PySD.save_rasters(path::AbstractString, res::Results; force::Bool = true)
    names = [n for n in PySD._tabular_names(res) if any(_onplace, res.model.byname[n].dims)]
    isempty(names) && error("no variable of the run is over raster cells")
    layers = reduce(vcat, [_layers(PySD.result_raster(res, n), n) for n in names])
    st = RasterStack((; (first(l) => Raster(copy(last(l))) for l in layers)...))
    write(path, st; force, verbose = false)        # (no-data cells read back as missing)
    PySD.file_format(path) === :netcdf && _grid_mapping!(path, map(first, layers), Rasters.crs(st))
    return path
end

# The grid's CRS as a CF grid mapping, which Rasters' NetCDF writer doesn't
# write: a variable `crs` with the CRS's WKT (`crs_wkt`, and `spatial_ref` as
# GDAL writes it) that each layer names (`grid_mapping`).  GDAL, QGIS and
# xarray (rioxarray) read it.  Without a CRS, or without a package that
# converts it to WKT (ArchGDAL, Proj), there is nothing to write.
function _grid_mapping!(path, layers, crs)
    wkt = _wkt(crs)
    wkt === nothing && return nothing
    PySD.NCDatasets.NCDataset(path, "a") do ds
        haskey(ds, "crs") && return
        PySD.NCDatasets.defVar(ds, "crs", Int32, (); attrib = ["crs_wkt" => wkt, "spatial_ref" => wkt])
        for l in layers
            ds[string(l)].attrib["grid_mapping"] = "crs"
        end
    end
    return nothing
end

_wkt(::Nothing) = nothing
_wkt(crs::GeoFormatTypes.WellKnownText) = GeoFormatTypes.val(crs)
function _wkt(crs)
    try
        return GeoFormatTypes.val(convert(GeoFormatTypes.WellKnownText, crs))
    catch
        return nothing
    end
end

function PySD.save_rasters(path::AbstractString, res::Results, names::Symbol...; every::Integer = 1,
                           force::Bool = true)
    for n in names
        haskey(res, n) || throw(KeyError(n))
        any(_onplace, res.model.byname[n].dims) || error("`$n` isn't over raster cells")
    end
    r = isempty(names) ? res : select_variables(res, collect(names))
    return PySD.save_rasters(path, select_times(r; every); force)
end

end
