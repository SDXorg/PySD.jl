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
                                boundary::Symbol = :center)
    g = _grid(cell)
    _check_crs(region, g)
    geoms = region_geometry(region)
    ids = rasterize(last, geoms; to = _template(g), fill = 1:length(geoms), missingval = 0, boundary,
                    progress = false, threaded = false)
    at = parent(cell_values(ids, cell))
    return DimArray(Float64[at[c] == k for k in eachindex(geoms), c in eachindex(at)], (region, cell))
end

function PySD.region_coverage(@nospecialize(cell::Dimension), @nospecialize(region::Dimension))
    g = _grid(cell)
    _check_crs(region, g)
    tmpl = _template(g)
    shares = [parent(cell_values(Rasters.coverage(geom; to = tmpl, progress = false, verbose = false), cell))
              for geom in region_geometry(region)]
    return DimArray(permutedims(reduce(hcat, shares)), (region, cell))
end

# --- results ----------------------------------------------------------------------

_onplace(@nospecialize(d)) = cell_grid(d) !== nothing || d isa XDim || d isa YDim

# the declared unit as CF writes it ("1" for none)
function _units(res::Results, name::Symbol)
    u = PySD._declared_unit(res.model.byname[name])
    return u == Unitful.NoUnits ? "1" : string(u)
end

function PySD.result_raster(res::Results, name::Symbol; every::Integer = 1)
    every >= 1 || error("every must be at least 1")
    haskey(res, name) || throw(KeyError(name))
    v = res.model.byname[name]
    any(_onplace, v.dims) || error("`$name` isn't over raster cells: it's over $(_dimstr(v.dims))")
    vals = res[name]
    # (Rasters writes a layer's metadata as NetCDF/Zarr attributes when it's of a CDM source)
    meta = DimensionalData.Metadata{Rasters.CDMsource}(Dict{String,Any}("units" => _units(res, name)))
    ongrid(x) = any(d -> cell_grid(d) !== nothing, DimensionalData.dims(x)) ? grid_array(x) : x
    if vals isa AbstractDimArray                                   # a parameter: no time
        a = ongrid(vals)
        return Raster(parent(a), DimensionalData.dims(a); missingval = NaN, name, metadata = meta)
    end
    ks = 1:every:length(res.time)
    slices = [ongrid(vals[k]) for k in ks]
    data = stack(parent.(slices))
    return Raster(data, (DimensionalData.dims(first(slices))..., Ti(res.time[ks])); missingval = NaN, name,
                  metadata = meta)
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

function PySD.save_rasters(path::AbstractString, res::Results, names::Symbol...; every::Integer = 1,
                           force::Bool = true)
    names = isempty(names) ? Tuple(v.name for v in res.model.vars if any(_onplace, v.dims)) : names
    isempty(names) && error("no variable of the run is over raster cells")
    layers = reduce(vcat, [_layers(PySD.result_raster(res, n; every), n) for n in names])
    st = RasterStack((; (first(l) => Raster(copy(last(l))) for l in layers)...))
    write(path, st; force, verbose = false)        # (no-data cells read back as missing)
    return path
end

end
