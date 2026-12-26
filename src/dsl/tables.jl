# Results as tables: a DimensionalData DimStack (a layer per name, over time
# and its dimensions), and Tables.jl's interface, a column per name and
# element, as Vensim's outputs and Python PySD's DataFrame (`x[north,a]`).
# Lookups and data series among the parameters are functions, not values:
# neither has them.

_tabular(x) = x isa Number || x isa AbstractArray{<:Number}

# the names a table has: every name but the lookups and data series (checked on
# the stored value: r[name] can't wrap an array of lookups as a DimArray)
_tabular_names(r::Results) =
    [name for name in keys(r) if (v = r.model.byname[name]; !(v.kind in (:parameter, :constant)) ||
                                  _tabular(getfield(r.par, v.id)))]

"""
    DimStack(results)

The results as a DimensionalData `DimStack`: a layer per name, over the time
(`Ti`) and the name's dimensions; parameters and constants without the time.
Saved to NetCDF, plotted, or as a long table (a row per time and element)
with Tables.jl.
"""
function DimensionalData.DimStack(r::Results)
    ti = Ti(r.time)
    names, layers = Symbol[], AbstractDimArray[]
    for name in _tabular_names(r)
        v = r.model.byname[name]
        if v.kind in (:parameter, :constant)
            x = r[name]
            push!(layers, isempty(v.dims) ? DimArray(fill(x), ()) : x)
        elseif isempty(v.dims)
            push!(layers, DimArray(_saved_values(r, v), (ti,)))
        else
            push!(layers, DimArray(stack(_saved_values(r, v); dims = 1), (ti, v.dims...)))
        end
        push!(names, name)
    end
    return DimStack(NamedTuple{Tuple(names)}(Tuple(layers)))
end

# a name's values at each saved time, the arrays as they were saved (r[name]
# gives DimArrays, whose constructor Julia compiles again for each combination
# of dimensions: seconds over the names of a large model)
_saved_values(r::Results, v) = (i = r.index[v.name]; [s[i] for s in r.saved])

# The columns of a run's results: Vensim's names for the elements of arrays,
# the first dimension slowest.  (A NamedTuple would make Julia compile a type
# with a field per column: thousands for a large model.)
struct ResultsColumns <: Tables.AbstractColumns
    names::Vector{Symbol}
    columns::Vector{AbstractVector}
    index::Dict{Symbol,Int}
end

Tables.istable(::Type{Results}) = true
Tables.columnaccess(::Type{Results}) = true

function Tables.columns(r::Results)
    names, columns = Symbol[:time], AbstractVector[r.time]
    n = length(r.time)
    for name in _tabular_names(r)
        v = r.model.byname[name]
        constant = v.kind in (:parameter, :constant)
        x = constant ? r[name] : _saved_values(r, v)
        if isempty(v.dims)
            push!(names, name)
            push!(columns, constant ? fill(x, n) : x)
            continue
        end
        labels = [string.(_labels(d)) for d in v.dims]
        for J in CartesianIndices(reverse(map(length, v.dims)))
            I = reverse(Tuple(J))
            push!(names, Symbol(name, "[", join((labels[k][I[k]] for k in eachindex(I)), ","), "]"))
        end
        constant ? _element_columns!(columns, parent(x), n) : _element_columns!(columns, x, map(length, v.dims))
    end
    return ResultsColumns(names, columns, Dict(nm => i for (i, nm) in enumerate(names)))
end

# a column per element, the first dimension slowest (behind a function
# barrier: the arrays' type is known here, so the loops are compiled for it)
function _element_columns!(columns, A::AbstractArray, n::Int)
    for J in CartesianIndices(reverse(size(A)))
        push!(columns, fill(A[CartesianIndex(reverse(Tuple(J)))], n))
    end
end
function _element_columns!(columns, As::AbstractVector, sz::Tuple)
    for J in CartesianIndices(reverse(sz))
        I = CartesianIndex(reverse(Tuple(J)))
        push!(columns, [A[I] for A in As])
    end
end

Tables.columnnames(c::ResultsColumns) = getfield(c, :names)
Tables.getcolumn(c::ResultsColumns, i::Int) = getfield(c, :columns)[i]
Tables.getcolumn(c::ResultsColumns, name::Symbol) = getfield(c, :columns)[getfield(c, :index)[name]]
Tables.schema(c::ResultsColumns) = Tables.Schema(getfield(c, :names), eltype.(getfield(c, :columns)))
