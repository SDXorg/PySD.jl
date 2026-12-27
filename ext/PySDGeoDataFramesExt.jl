# Vector files for spatial models, with GeoDataFrames.jl (GDAL): regions read
# from a file, and any table with a geometry column (a region table) written
# to one, as the vector formats of PySD.write_table.
module PySDGeoDataFramesExt

using PySD
using PySD: FileFormat
import GeoDataFrames

function PySD.region_dim(path::AbstractString, column::Union{Symbol,AbstractString}; name::Symbol = :region,
                         layer = nothing)
    isfile(path) || isdir(path) || error("no file $path")
    table = layer === nothing ? GeoDataFrames.read(path) : GeoDataFrames.read(path; layer)
    return PySD.region_dim(table, column; name)
end

# GDAL's drivers for every format (GeoDataFrames' native ones don't all take a CRS)
for F in (:gpkg, :geojson, :shp)
    @eval function PySD.write_table(::FileFormat{$(QuoteNode(F))}, path, table; crs = nothing, kwargs...)
        GeoDataFrames.write(GeoDataFrames.ArchGDALDriver(), path, table;
                            crs = crs isa GeoDataFrames.GFT.GeoFormat ? crs : nothing, geometrycolumn = :geometry,
                            kwargs...)
        return path
    end
end

end
