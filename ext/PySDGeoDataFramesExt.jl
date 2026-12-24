# Vector files for spatial models, with GeoDataFrames.jl (GDAL): regions read
# from a file, regions' results written to one.
module PySDGeoDataFramesExt

using PySD
using PySD: Results, region_crs, region_table, _place_dim, _metaget, _GEOMETRY_KEY
import GeoDataFrames

function PySD.region_dim(path::AbstractString, column::Union{Symbol,AbstractString}; name::Symbol = :region,
                         layer = nothing)
    isfile(path) || isdir(path) || error("no file $path")
    table = layer === nothing ? GeoDataFrames.read(path) : GeoDataFrames.read(path; layer)
    return PySD.region_dim(table, column; name)
end

function PySD.save_regions(path::AbstractString, res::Results, names::Symbol...; every::Integer = 1)
    table = region_table(res, names...; every)
    region = _place_dim(res, names, d -> _metaget(d, _GEOMETRY_KEY) !== nothing, "a region dimension")
    crs = region_crs(region)
    # GDAL's drivers for every format (GeoDataFrames' native ones don't all take a CRS)
    GeoDataFrames.write(GeoDataFrames.ArchGDALDriver(), path, table;
                        crs = crs isa GeoDataFrames.GFT.GeoFormat ? crs : nothing, geometrycolumn = :geometry)
    return path
end

end
