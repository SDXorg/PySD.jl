# NearestNeighbors.jl for spatial models: the distance from each cell to the
# nearest cell of a class (a k-d tree of the class's cell centres).
module PySDNearestNeighborsExt

using PySD
using PySD: cell_centres, _dname, _align
using DimensionalData
using DimensionalData: Dimension
import NearestNeighbors

function PySD.distance_to(@nospecialize(cell::Dimension), target::AbstractDimArray)
    t = vec(parent(_align(target, (cell,))))
    centres = parent(cell_centres(cell))
    points = reduce(hcat, [[p[1], p[2]] for p in centres])
    inclass = findall(v -> !ismissing(v) && !iszero(v) && !(v isa AbstractFloat && isnan(v)), t)
    isempty(inclass) && error("no cell of `$(_dname(cell))` is in the class to measure the distance to")
    tree = NearestNeighbors.KDTree(points[:, inclass])
    _, dists = NearestNeighbors.nn(tree, points)
    return DimArray(dists, (cell,))
end

end
