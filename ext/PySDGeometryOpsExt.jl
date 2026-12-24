# GeometryOps.jl for spatial models: which regions share a border, and the
# distance from each cell to vector features.  Each method is a thin wrapper
# of GeometryOps' predicates and distance (src/geo.jl documents them).
module PySDGeometryOpsExt

using PySD
using PySD: region_geometry, cell_centres, _dname, _from_dim, _default_from
using DimensionalData
using DimensionalData: Dimension
import GeometryOps as GO
import GeoInterface as GI
import SparseArrays

function PySD.region_adjacency(@nospecialize(region::Dimension); rule::Symbol = :queen,
                               from::Symbol = _default_from(region))
    rule in (:queen, :rook) || error("rule is :queen (a shared point) or :rook (a shared border), not $(repr(rule))")
    geoms = region_geometry(region)
    any(isnothing, geoms) && error("some regions of `$(_dname(region))` have no geometry")
    exts = [GI.extent(g) for g in geoms]
    I, J = Int[], Int[]
    for i in eachindex(geoms), j in i+1:lastindex(geoms)
        GI.Extents.intersects(exts[i], exts[j]) || continue        # boxes apart: not neighbours
        if _adjacent(Val(rule), geoms[i], geoms[j])
            push!(I, i, j)
            push!(J, j, i)
        end
    end
    n = length(geoms)
    return DimArray(SparseArrays.sparse(I, J, ones(length(I)), n, n), (region, _from_dim(region, from)))
end

# queen: the boundaries meet, the interiors don't; rook: the boundaries share a line
_adjacent(::Val{:queen}, a, b) = GO.touches(a, b)
_adjacent(::Val{:rook}, a, b) = GO.relate(a, b, "F***1****")

function PySD.distance_to(@nospecialize(cell::Dimension), features)
    features isa AbstractDimArray &&
        error("the distance to cells of a class needs NearestNeighbors.jl: load it first, `using NearestNeighbors`")
    geoms = GI.isgeometry(features) ? [features] : collect(features)
    isempty(geoms) && error("no features to measure the distance to")
    all(GI.isgeometry, geoms) || error("the features are GeoInterface geometries (or a vector of them)")
    centres = cell_centres(cell)
    return DimArray([minimum(g -> GO.distance(p, g), geoms) for p in parent(centres)], (cell,))
end

end
