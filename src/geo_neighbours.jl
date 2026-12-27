# Neighbourhoods on the cells of a raster, as sparse matrices.
#
# A neighbourhood operation on a `cell` dimension is a weighted sum of other
# cells' values: a matrix over `[cell, cell_from]` times the values.  The
# matrix is computed once, as a parameter, and the equations use the matrix
# product the code generator already compiles (`mul!`), at every step and
# with masked cells simply absent.  Everything here needs only the standard
# library (SparseArrays).

# the cells' positions on the grid: pos[i, j] is the cell at (i, j), 0 for none
function _positions(g::CellGrid)
    pos = zeros(Int, map(length, g.dims))
    for (k, I) in enumerate(g.index)
        pos[I] = k
    end
    return pos
end

function _need_grid(@nospecialize(cell::DimensionalData.Dimension))
    g = cell_grid(cell)
    g === nothing && error("`$(_dname(cell))` isn't a dimension of raster cells: make it with grid_cells")
    return g
end

# the dimension of the cells a matrix reads from: the cells again, by another name
_from_dim(@nospecialize(cell), from::Symbol) =
    from === _dname(cell) ? error("the cells to read from need another name than `$from`") :
                            Dim{from}(DimensionalData.lookup(cell))

_default_from(@nospecialize(cell)) = Symbol(_dname(cell), "_from")

# a sparse [cell, cell_from] matrix of the weights w(i, j, di, dj) of the cells
# at offsets (di, dj) within (a, b) of each cell
function _offset_matrix(weight, @nospecialize(cell), a::Int, b::Int, from::Symbol)
    g = _need_grid(cell)
    n = length(g.index)
    I, J, V = _offset_entries(weight, g.index, _positions(g), a, b)
    return DimArray(SparseArrays.sparse(I, J, V, n, n), (cell, _from_dim(cell, from)))
end

# (behind a function barrier: the grid comes from untyped metadata)
function _offset_entries(weight, index::Vector{CartesianIndex{2}}, pos::Matrix{Int}, a::Int, b::Int)
    nx, ny = size(pos)
    I, J, V = Int[], Int[], Float64[]
    for (k, c) in enumerate(index), dj in -b:b, di in -a:a
        i, j = c[1] + di, c[2] + dj
        (1 <= i <= nx && 1 <= j <= ny) || continue
        s = pos[i, j]
        s == 0 && continue
        w = Float64(weight(c[1], c[2], di, dj))
        iszero(w) && continue
        push!(I, k)
        push!(J, s)
        push!(V, w)
    end
    return I, J, V
end

"""
    focal_matrix(cell, kernel; from = :cell_from)
    focal_matrix(f, cell; radius, from = :cell_from)

The weights of a focal (moving window) operation on the cells of a raster, a
sparse matrix over `[cell, cell_from]`: `W * x` is, for each cell, the
weighted sum of `x` over the cells around it.  `cell_from` is the same cells
by another name, so that the product is a matrix product; in equations,
rename the values first:

```julia
cell_from = dims(W, 2)                          # to declare the parameter
@parameters begin
    W[cell, cell_from] = focal_matrix(cell, kernel), [unit = NoUnits]
end
near_forest ~ W * set(forest, :cell => :cell_from)
```

With a `kernel` (a matrix of odd sizes, over X and Y as the raster), cell
`c` gets `kernel[i, j]` times the value of the cell at offset
`(i - (size(kernel, 1) + 1) ÷ 2, j - (size(kernel, 2) + 1) ÷ 2)` along the
grid's X and Y indices (the centre is the cell itself), the correlation
`ImageFiltering.imfilter` computes.  With a function `f`, the weight of each
cell within `radius` of `c` (between the cells' centres, in the units of the
CRS) is `f(distance)`; the cell itself is at distance 0, so `f(0)` is its own
weight: a distance decay, `d -> exp(-d / 200)`.

Cells outside the grid or without a value (masked) are not there: a sum
over fewer cells at the borders.  Weights that are 0 aren't stored.  For the
mean over the neighbours rather than the sum, use
[`aggregation_matrix`](@ref) (each row divided by its sum).

Three cells in a row; the kernel weighs the cell to the west 1, the cell itself 2 and the one to
the east 3:

```jldoctest
julia> using PySD, DimensionalData

julia> cell = grid_cells(DimArray(ones(3, 1), (X(1:3), Y(1:1))));

julia> W = focal_matrix(cell, [1 2 3]');

julia> Matrix(parent(W))
3×3 Matrix{Float64}:
 2.0  3.0  0.0
 1.0  2.0  3.0
 0.0  1.0  2.0

julia> Matrix(parent(focal_matrix(d -> 1 / (1 + d), cell; radius = 1)))
3×3 Matrix{Float64}:
 1.0  0.5  0.0
 0.5  1.0  0.5
 0.0  0.5  1.0
```
"""
function focal_matrix(@nospecialize(cell::DimensionalData.Dimension), kernel::AbstractMatrix{<:Real};
                      from::Symbol = _default_from(cell))
    all(isodd, size(kernel)) || error("a kernel has odd sizes (its centre is the cell), not $(size(kernel))")
    all(isfinite, kernel) || error("a kernel's weights are finite numbers")
    a, b = size(kernel) .÷ 2
    k = collect(kernel)
    return _offset_matrix((_, _, di, dj) -> k[di + a + 1, dj + b + 1], cell, a, b, from)
end

function focal_matrix(f, @nospecialize(cell::DimensionalData.Dimension); radius::Real,
                      from::Symbol = _default_from(cell))
    (isfinite(radius) && radius >= 0) || error("the radius is a distance ≥ 0, not $radius")
    g = _need_grid(cell)
    xs, ys = map(d -> Float64.(_labels(d)), g.dims)
    a, b = _reach(xs, radius), _reach(ys, radius)
    weight(dx, dy) = (d = hypot(dx, dy); d <= radius ? Float64(f(d)) : 0.0)
    sx, sy = _spacing(xs), _spacing(ys)
    if sx !== nothing && sy !== nothing       # a regular grid: the same weights around every cell
        return focal_matrix(cell, [weight(di * sx, dj * sy) for di in -a:a, dj in -b:b]; from)
    end
    return _offset_matrix((i, j, di, dj) -> weight(xs[i + di] - xs[i], ys[j + dj] - ys[j]), cell, a, b, from)
end

# the step between coordinates when they are equally spaced (nothing if not)
function _spacing(cs::Vector{Float64})
    length(cs) < 2 && return 0.0
    d = diff(cs)
    return all(x -> isapprox(x, d[1]; rtol = 1e-9), d) ? d[1] : nothing
end

# how many cells along a coordinate a radius reaches (the smallest spacing)
function _reach(cs::Vector{Float64}, radius)
    length(cs) < 2 && return 0
    step = minimum(abs, diff(cs))
    step > 0 || error("the grid's coordinates repeat")
    return min(floor(Int, radius / step + 1e-9), length(cs) - 1)
end

"""
    cell_neighbours(cell; connectivity = 8, from = :cell_from)

Which cells are next to which, a sparse 0/1 matrix over `[cell, cell_from]`:
the 4 cells that share a side (`connectivity = 4`, rook) or those 8 and the
4 that share a corner (`connectivity = 8`, queen), on the grid's X and Y; a
cell isn't its own neighbour.  `W * x` is the sum over each cell's
neighbours, `aggregation_matrix(W) * x` their mean; cells at the borders and
next to masked cells have fewer.  It is [`focal_matrix`](@ref) with the
kernel of the neighbours.  Three cells of a 2 × 2 grid (one has no value):

```jldoctest
julia> using PySD, DimensionalData

julia> cell = grid_cells(DimArray([1.0 1.0; 1.0 NaN], (X(1:2), Y(1:2))));

julia> Matrix(parent(cell_neighbours(cell; connectivity = 4)))
3×3 Matrix{Float64}:
 0.0  1.0  1.0
 1.0  0.0  0.0
 1.0  0.0  0.0
```
"""
function cell_neighbours(@nospecialize(cell::DimensionalData.Dimension); connectivity::Integer = 8,
                         from::Symbol = _default_from(cell))
    connectivity in (4, 8) || error("connectivity is 4 (sides) or 8 (sides and corners), not $connectivity")
    kernel = connectivity == 4 ? [0 1 0; 1 0 1; 0 1 0] : [1 1 1; 1 0 1; 1 1 1]
    return focal_matrix(cell, kernel; from)
end

"""
    shift_matrix(cell; dx = 0, dy = 0, from = :cell_from)

A shift of the cells' values along the grid, a sparse matrix over
`[cell, cell_from]`: `S * x` gives each cell the value of the cell `dx`
places before it along X and `dy` along Y (by index, as `previous` along a
dimension), and 0 where that cell is outside the grid or masked.  For a
model with the raster's X and Y as dimensions, `previous(x, X)` does the
same.  It is [`focal_matrix`](@ref) with a kernel of a single 1.

```jldoctest
julia> using PySD, DimensionalData

julia> cell = grid_cells(DimArray(ones(3, 1), (X(1:3), Y(1:1))));

julia> parent(shift_matrix(cell; dx = 1)) * [10.0, 20.0, 30.0]
3-element Vector{Float64}:
  0.0
 10.0
 20.0
```
"""
function shift_matrix(@nospecialize(cell::DimensionalData.Dimension); dx::Integer = 0, dy::Integer = 0,
                      from::Symbol = _default_from(cell))
    a, b = abs(dx), abs(dy)
    return _offset_matrix((_, _, di, dj) -> di == -dx && dj == -dy ? 1.0 : 0.0, cell, a, b, from)
end
