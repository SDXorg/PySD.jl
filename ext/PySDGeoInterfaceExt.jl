# Regions from any GeoInterface.jl source: a Tables.jl table with a geometry
# column (GeoDataFrames, Shapefile.jl, GeoJSON.jl, …) or a feature collection.
module PySDGeoInterfaceExt

using PySD
import GeoInterface as GI
import Tables

PySD.region_dim(source, column::Union{Symbol,AbstractString}; name::Symbol = :region) =
    _region_dim(source, Symbol(column), name)

function _region_dim(source, column::Symbol, name::Symbol)
    if Tables.istable(source)
        cols = Tables.columns(source)
        names = Tables.columnnames(cols)
        gcol = first(GI.geometrycolumns(source))
        gcol in names || error("no geometry column `$gcol` in the table (its columns: $(join(names, ", ")))")
        column in names || error("no column `$column` in the table (its columns: $(join(names, ", ")))")
        rest = Tuple(n for n in names if n !== gcol)
        attributes = NamedTuple{rest}(Tuple(collect(Tables.getcolumn(cols, n)) for n in rest))
        geometry = collect(Tables.getcolumn(cols, gcol))
    elseif GI.isfeaturecollection(source)
        features = collect(GI.getfeature(source))
        geometry = [GI.geometry(f) for f in features]
        props = [GI.properties(f) for f in features]
        keys_ = isempty(props) ? Symbol[] : collect(Symbol.(keys(first(props))))
        column in keys_ || error("no property `$column` in the features (they have: $(join(keys_, ", ")))")
        attributes = NamedTuple{Tuple(keys_)}(Tuple([p[k] for p in props] for k in keys(first(props))))
    else
        error("regions come from a table with a geometry column or a feature collection, not a $(typeof(source))")
    end
    labels = attributes[column]
    any(ismissing, labels) && error("column `$column` has missing values: every region needs a label")
    return region_dim(labels, geometry; name, crs = GI.crs(source), attributes)
end

end
