# Land use allocation with several classes competing for cells (CLUE-type):
# a pure function, arrays in, an array out, usable in equations.

"""
    allocate_land(suitability, demand, membership, area)

Which land use class each cell gets, when the classes compete for the cells
of each region: an array over `[cell, class]` of 1 (the cell's class) and 0,
one 1 per cell of a region.  The arguments:

- `suitability[cell, class]`: how suitable each cell is for each class (any
  numbers; `-Inf` forbids a class in a cell, a conversion rule);
- `demand[region, class]`: the area each region needs of each class;
- `membership[region, cell]`: which cells are in which region (as
  [`region_membership`](@ref) gives it, dense or sparse; a cell in several
  regions goes to the one with the largest share, a cell in none gets no
  class);
- `area[cell]`: each cell's area, in the unit of the demand (or a number).

Each cell gets the class with the largest `suitability[cell, class] + ν[class]`,
where `ν` (CLUE's "iteration variables", one per region and class) is
adjusted until the area each class gets in each region matches its demand
as closely as whole cells allow (within a cell or two with many cells and
classes).  `ν` is found by coordinate ascent, one
class at a time: holding the others, it is the threshold that gives the
class its demanded area (the cells sorted by how much more suitable they are
for it than for the best other class).  The sweeps stop when no class's area
changes, or after 100.  Cells for which classes tie (identical cells) go, one
after the other, to the tied class furthest below its demand.

The demands of a region should add up to its area (every land use is a
class); otherwise the classes get what they can.  As in CLUE-S, resistance
to change and conversion rules are part of the suitability:
`suitability .+ elasticity' .* current` (a bonus for the class a cell has)
and `-Inf` where a conversion isn't allowed.

In equations, its value is the target map at each step, for instance
`∂t(land) ~ (allocate_land(suitability, demand, in_region, area) .* area .- land) ./ τ`;
the allocation jumps when a cell changes class, so run such a model with
fixed steps (`Euler`).

One region of four cells of 1 ha, which needs 1 ha of forest and 3 of crops:

```jldoctest
julia> using PySD, DimensionalData

julia> cell, class, region = Dim{:cell}(1:4), Dim{:class}([:forest, :crop]), Dim{:region}([:r]);

julia> suitability = DimArray([0.9 0.1; 0.8 0.7; 0.2 0.6; 0.1 0.9], (cell, class));

julia> demand = DimArray([1.0 3.0], (region, class));

julia> parent(allocate_land(suitability, demand, DimArray(ones(1, 4), (region, cell)), 1.0))
4×2 Matrix{Float64}:
 1.0  0.0
 0.0  1.0
 0.0  1.0
 0.0  1.0
```
"""
function allocate_land(suitability::AbstractDimArray, demand::AbstractDimArray, membership::AbstractDimArray, area)
    ndims(membership) == 2 || error("the membership is over [region, cell]")
    region, cell = DimensionalData.dims(membership)
    ndims(suitability) == 2 && DimensionalData.hasdim(suitability, _dname(cell)) ||
        error("the suitability is over [cell, class]: the cells of the membership, `$(_dname(cell))`, and the classes")
    class = only(d for d in DimensionalData.dims(suitability) if _dname(d) !== _dname(cell))
    S = Float64.(parent(_align(suitability, (cell, class))))
    D = Float64.(parent(_align(demand, (region, class))))
    A = area isa Real ? fill(Float64(area), length(cell)) : Float64.(vec(parent(_align(area, (cell,)))))
    w = zeros(length(cell), length(class))
    _allocate_land!(w, S, D, parent(membership), A)
    return DimArray(w, (cell, class))
end

# w[cell, class] (filled), s[cell, class], d[region, class], m[region, cell], a[cell]
function _allocate_land!(w::AbstractMatrix, s::AbstractMatrix, d::AbstractMatrix, m::AbstractMatrix, a)
    nc, nk = size(s)
    size(w) == (nc, nk) && size(d, 2) == nk && size(m) == (size(d, 1), nc) ||
        error("allocate_land: sizes don't agree (suitability $(size(s)), demand $(size(d)), membership $(size(m)))")
    fill!(w, 0)
    owner = _owners(m)
    for r in axes(d, 1)
        cells = findall(==(r), owner)
        isempty(cells) && continue
        _allocate_region!(w, s, view(d, r, :), cells, a isa Real ? fill(Float64(a), nc) : a)
    end
    return w
end

# the region of each cell: the one with the largest share (0: none)
function _owners(m::AbstractMatrix)
    owner, best = zeros(Int, size(m, 2)), zeros(size(m, 2))
    for c in axes(m, 2), r in axes(m, 1)
        v = m[r, c]
        if v > best[c]
            owner[c], best[c] = r, v
        end
    end
    return owner
end
function _owners(m::SparseArrays.AbstractSparseMatrixCSC)
    owner, best = zeros(Int, size(m, 2)), zeros(size(m, 2))
    rows, vals = SparseArrays.rowvals(m), SparseArrays.nonzeros(m)
    for c in axes(m, 2), p in SparseArrays.nzrange(m, c)
        if vals[p] > best[c]
            owner[c], best[c] = rows[p], vals[p]
        end
    end
    return owner
end

const _ALLOCATE_SWEEPS = 100

function _allocate_region!(w, s, demand, cells, a)
    nk = size(s, 2)
    ν = zeros(nk)
    margin = zeros(length(cells))
    assigned = zeros(Int, length(cells))
    for _ in 1:_ALLOCATE_SWEEPS
        for k in 1:nk
            # how much more suitable each cell is for k than for the best other class
            for (i, c) in enumerate(cells)
                other = -Inf
                for j in 1:nk
                    j == k || (other = max(other, s[c, j] + ν[j]))
                end
                margin[i] = s[c, k] == -Inf ? -Inf : s[c, k] - other     # (forbidden: never)
            end
            ν[k] = -_threshold(margin, a, cells, demand[k])
        end
        changed = false
        for (i, c) in enumerate(cells)
            best = _best_class(s, ν, c, nk)
            changed |= best != assigned[i]
            assigned[i] = best
        end
        changed || break
    end
    _break_ties!(assigned, s, ν, demand, cells, a)
    for (i, c) in enumerate(cells)
        assigned[i] > 0 && (w[c, assigned[i]] = 1.0)
    end
    return w
end

# cells for which classes tie (identical cells, which no ν separates): each,
# in turn, to the tied class furthest below its demand
function _break_ties!(assigned, s, ν, demand, cells, a)
    nk = size(s, 2)
    tied = Dict{Int,Vector{Int}}()
    for (i, c) in enumerate(cells)
        assigned[i] == 0 && continue
        best = s[c, assigned[i]] + ν[assigned[i]]
        isfinite(best) || continue
        ks = [k for k in 1:nk if abs(s[c, k] + ν[k] - best) <= 8eps(max(1.0, abs(best)))]
        length(ks) > 1 && (tied[i] = ks)
    end
    isempty(tied) && return assigned
    got = zeros(nk)
    for (i, c) in enumerate(cells)
        haskey(tied, i) || assigned[i] == 0 || (got[assigned[i]] += a[c])
    end
    for i in sort!(collect(keys(tied)))
        ks = tied[i]
        k = ks[argmax([demand[k] - got[k] for k in ks])]
        assigned[i] = k
        got[k] += a[cells[i]]
    end
    return assigned
end

function _best_class(s, ν, c, nk)
    best, value = 0, -Inf
    for k in 1:nk
        v = s[c, k] + ν[k]
        if v > value
            best, value = k, v
        end
    end
    return best
end

# the margin above which a class gets its demand: between the last cell it
# takes and the first it doesn't, cells taken in order of margin while that
# brings the area closer to the demand (a forbidden cell, margin -Inf, never)
function _threshold(margin, a, cells, demand)
    order = sortperm(margin; rev = true)
    taken, n = 0.0, 0
    for i in order
        isfinite(margin[i]) || margin[i] > 0 || break
        abs(taken + a[cells[i]] - demand) < abs(taken - demand) || break
        taken += a[cells[i]]
        n += 1
    end
    hi = n == 0 ? Inf : margin[order[n]]
    lo = n == length(order) ? -Inf : margin[order[n + 1]]
    isfinite(hi) && isfinite(lo) && return (hi + lo) / 2
    isfinite(hi) && return hi - max(1.0, abs(hi))
    isfinite(lo) && return lo + max(1.0, abs(lo))
    return 0.0
end
