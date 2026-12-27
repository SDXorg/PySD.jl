# Saving a run's results: a long table (a row per name, element and time),
# NetCDF, and, with their packages loaded, Parquet (Parquet2) and CSV (CSV).
# Every table format writes the same Tables.jl table, `results_table`; a format
# is one method of `write_table` (ext/), so no format's encoding is written here.

const _TABLE_KEYWORDS = (:layout, :constants, :dimensions, :element, :partition_rows)

# ---------------------------------------------------------------------------
# choosing names and times: results in, results out (the values are shared,
# not copied), so the steps chain in any order

"""
    select_variables(results, names) -> Results
    select_variables(names) -> results -> Results

The results of only those names (`[:inventory, "sales"]`, or one name): the
same values, not a copy; everything that reads results (tables, `DimStack`,
[`save_results`](@ref), a run's results as the data of another model) sees
only them.  `nothing` keeps them all.  With the names only, a function to
chain: `results |> select_variables([:x, :y]) |> results_table`.

Lookups and data series are functions, not values: they can't be chosen.

```jldoctest
julia> keys(select_variables(r, [:population]))
1-element Vector{Symbol}:
 :population
```
"""
select_variables(r::Results, ::Nothing) = r
select_variables(r::Results, name::Union{Symbol,AbstractString}) = select_variables(r, (name,))
function select_variables(r::Results, names)
    kept = Set{Symbol}()
    for x in names
        v = get(r.model.byname, Symbol(x), nothing)
        v === nothing && throw(ArgumentError("the model has no name `$x`"))
        _kept(r, v) || throw(ArgumentError("`$x` is not among the results' names (an earlier select_variables)"))
        if v.kind in (:parameter, :constant) && !_tabular(getfield(r.par, v.id))
            throw(ArgumentError("`$x` is a lookup or a data series (a function, not values): it can't be chosen"))
        end
        push!(kept, v.name)
    end
    return Results(r.time, r.saved, r.index, r.par, r.model, kept)
end
select_variables(names) = r -> select_variables(r, names)

"""
    select_times(results; every = 1, saveat = nothing) -> Results
    select_times(; every, saveat) -> results -> Results

The results at only some of the saved times: every `every`-th, and of those
the ones at a multiple of `saveat` from the first (to `saveat`·10⁻⁶).  The
values are shared, not copied.  With keywords only, a function to chain:
`results |> select_times(every = 4) |> results_table`.

```jldoctest
julia> select_times(r; every = 2).time
3-element Vector{Float64}:
 0.0
 2.0
 4.0
```
"""
function select_times(r::Results; every::Integer = 1, saveat = nothing)
    every >= 1 || throw(ArgumentError("every is a whole number ≥ 1, not $every"))
    idx = 1:Int(every):length(r.time)
    if saveat !== nothing
        (saveat isa Real && saveat > 0) || throw(ArgumentError("saveat is a time > 0, not $(repr(saveat))"))
        t0 = first(r.time)
        idx = [k for k in idx if _saves(r.time[k] - t0, saveat, saveat * 1e-6)]
    end
    return Results(r.time[idx], r.saved[idx], r.index, r.par, r.model, r.selected)
end
select_times(; kwargs...) = r -> select_times(r; kwargs...)

# ---------------------------------------------------------------------------
# a name's values as a DimArray

"""
    DimArray(results, name)

A name's values as a DimensionalData `DimArray`, over the time (`Ti`, its
unit in the lookup's metadata) and the name's dimensions; a parameter or
constant without the time.  Its metadata hold the name's `units`, `long_name`
(the name to show), `description` and `kind`, which
[`PySD.write_netcdf`](@ref) saves as attributes.  For plotting (Makie,
AlgebraOfGraphics), arithmetic, or any package of DimArrays.

```jldoctest
julia> x = DimArray(r, :population);

julia> size(x), DimensionalData.metadata(x)["units"]
((5, 2), "1")
```
"""
function DimensionalData.DimArray(r::Results, name::Union{Symbol,AbstractString})
    haskey(r, name) || throw(KeyError(name))
    v = r.model.byname[Symbol(name)]
    md = _metadata(v)
    if v.kind in (:parameter, :constant)
        x = getfield(r.par, v.id)
        return isempty(v.dims) ? DimArray(fill(x), (); metadata = md) : DimArray(x, v.dims; metadata = md)
    end
    ti = _time_dim(r)
    x = _saved_values(r, v)                        # the plain arrays: no DimArray per saved time
    isempty(v.dims) && return DimArray(x, (ti,); metadata = md)
    return DimArray(stack(x; dims = 1), (ti, v.dims...); metadata = md)
end

function _metadata(v)
    unit = _unit_text(_meta(v, :unit, NoUnits))
    md = Dict{String,Any}("units" => isempty(unit) ? "1" : unit,
                          "long_name" => string(_meta(v, :title, v.name)),
                          "kind" => string(v.kind))
    desc = string(_meta(v, :description, ""))
    isempty(desc) || (md["description"] = desc)
    return md
end

function _time_dim(r::Results)
    unit = _unit_text(r.model.time_unit)
    md = Dict{String,Any}("units" => isempty(unit) ? "1" : unit, "axis" => "T", "long_name" => "time")
    return Ti(DimensionalData.Lookups.Sampled(r.time; metadata = md))
end

"""
    dimarrays(results)

The results as `name => DimArray(results, name)` pairs, made one at a time
as they are read (a model of thousands of names is never all copied at once):
what [`PySD.write_netcdf`](@ref) takes, as it takes a `DimStack`.  Lookups and
data series are not there.

```jldoctest
julia> [name for (name, x) in dimarrays(r)]
3-element Vector{Symbol}:
 :growth
 :population
 :total
```
"""
dimarrays(r::Results) = (name => DimArray(r, name) for name in _tabular_names(r))

# ---------------------------------------------------------------------------
# the long table

# a name's rows: an element after another (the first dimension slowest, as the
# wide table's columns), its times within each
struct _Block
    name::String
    saved::Int                         # its place among each time's saved values; 0: a parameter or constant
    value::Any                         # a parameter's or constant's value
    linear::Vector{Int}                # element k (first dimension slowest) in the array (column-major)
    elements::Vector{String}           # "north,a"; "" for a scalar
    labels::Vector{Vector{String}}     # each dimension's labels
    dimcols::Vector{Int}               # the column of each of its dimensions
    cartesian::CartesianIndices        # element k → its label along each dimension (reversed)
    ntimes::Int                        # rows per element
    offset::Int                        # rows before its first
end

"""
    ResultsTable

What [`results_table`](@ref) returns in the long layout: a Tables.jl table,
read from the results as it is used (no copy of the values or the labels),
and in parts of about a million rows (`Tables.partitions`) for writers that
write a part at a time.

```jldoctest
julia> t = results_table(r);

julia> PySD.Tables.getcolumn(t, :value)[1:2]      # read as they are used
2-element Vector{Float64}:
 0.1
 0.1
```
"""
struct ResultsTable{T} <: Tables.AbstractColumns
    results::Results
    times::Vector{Int}                 # the saved times kept
    blocks::Vector{_Block}
    offsets::Vector{Int}               # the rows before each block
    nrows::Int
    names::Vector{Symbol}              # the columns
    dimnames::Vector{Symbol}           # the dimension columns' names (the dimensions')
    element::Bool
    partition_rows::Int
end

"""
    results_table(results; layout = :long, constants = :all, dimensions = true, element = true)
    results_table(; kwargs...) -> results -> table

The results of a run as a [Tables.jl](https://github.com/JuliaData/Tables.jl)
table, for any package that takes tables (`DataFrame(t)`, `CSV.write(path, t)`,
`Arrow.write(path, t)`, `Parquet2.writefile(path, t)`, DuckDB…).  Choose the
names and times first ([`select_variables`](@ref), [`select_times`](@ref)):
`results |> select_variables([:x]) |> select_times(every = 4) |> results_table`.

`layout = :long` (a row per name, element and time) has the columns

- `variable`: the name (`"inventory"`)
- `element`: the element's labels, as in the wide table's column names
  (`"north,a"`; `""` for a name without dimensions); not there with `element = false`
- a column per dimension of the names (`region`, `sector`…): the element's
  label along it, or `missing` for a name without that dimension; none with
  `dimensions = false`
- `time` and `value`

The same columns whatever the names' dimensions, so runs and models append to
one another; the dimension columns are for filtering and pivoting (`region ==
"north"`).  The table reads the results as it goes: nothing is copied
([`PySD.ResultsTable`](@ref)).

`layout = :wide` is the table [`Results`](@ref) are by themselves: a row per
time and a column per name and element (`inventory[north,a]`), for a small
model or a few names.

Parameters and constants have a row at every time with `constants = :all` (as
in the wide table), at the first time only with `:first`, and none with
`:none`.  Lookups and data series are functions, not values: never there.

```jldoctest
julia> r |> select_variables([:population, :total]) |> results_table
ResultsTable(15 rows: variable, element, region, time, value)
```

```julia
using DataFrames
df = DataFrame(results_table(r))
df = r |> select_variables([:stock]) |> results_table(element = false) |> DataFrame
```
"""
function results_table(r::Results; layout::Symbol = :long, constants::Symbol = :all,
                       dimensions::Bool = true, element::Bool = true, partition_rows::Integer = 1_000_000)
    layout in (:long, :wide) || throw(ArgumentError("layout is :long or :wide, not $(repr(layout))"))
    constants in (:all, :first, :none) ||
        throw(ArgumentError("constants is :all, :first or :none, not $(repr(constants))"))
    if constants === :none
        r = select_variables(r, [n for n in _tabular_names(r) if !(r.model.byname[n].kind in (:parameter, :constant))])
    end
    if layout === :wide
        constants === :first && throw(ArgumentError("constants = :first is for the long layout"))
        return Tables.columns(r)
    end
    return _long_table(r, _tabular_names(r), collect(eachindex(r.time)), constants, dimensions, element,
                       Int(partition_rows))
end
results_table(; kwargs...) = r -> results_table(r; kwargs...)

function _long_table(r::Results, names, tidx, constants, dimensions, element, partition_rows)
    dimnames = Symbol[]
    if dimensions
        for name in names, d in r.model.byname[name].dims
            DimensionalData.name(d) in dimnames || push!(dimnames, DimensionalData.name(d))
        end
    end
    # (a dimension named as one of the other columns gets a prefix)
    columns = Symbol[:variable; element ? [:element] : Symbol[]]
    dimcolnames = [d in (:variable, :element, :time, :value) ? Symbol("dim_", d) : d for d in dimnames]
    columns = [columns; dimcolnames; :time; :value]
    blocks, offsets = _Block[], Int[]
    nrows = 0
    T = Union{}
    for name in names
        v = r.model.byname[name]
        constant = v.kind in (:parameter, :constant)
        value = constant ? getfield(r.par, v.id) : nothing
        saved = constant ? 0 : r.index[v.name]
        sz = map(length, v.dims)
        rev = CartesianIndices(reverse(sz))
        lin = LinearIndices(sz)
        linear = vec([lin[CartesianIndex(reverse(Tuple(J)))] for J in rev])
        labels = [string.(DimensionalData.lookup(d)) for d in v.dims]
        elements = isempty(sz) ? [""] :
            vec([join((labels[k][I] for (k, I) in enumerate(reverse(Tuple(J)))), ",") for J in rev])
        dimcols = dimensions ? [findfirst(==(DimensionalData.name(d)), dimnames) for d in v.dims] : Int[]
        ntimes = constant && constants === :first ? min(1, length(tidx)) : length(tidx)
        push!(offsets, nrows)
        push!(blocks, _Block(string(name), saved, value, linear, elements, labels, dimcols, rev, ntimes, nrows))
        nrows += length(elements) * ntimes
        sample = constant ? value : (isempty(r.saved) ? 0.0 : r.saved[1][saved])
        T = promote_type(T, sample isa AbstractArray ? eltype(sample) : typeof(sample))
    end
    T === Union{} && (T = Float64)
    return ResultsTable{T}(r, tidx, blocks, offsets, nrows, columns, dimnames, element, partition_rows)
end

# a row: its block, element and time (k-th of the kept)
@inline function _locate(t::ResultsTable, row::Int)
    @boundscheck 1 <= row <= getfield(t, :nrows) || throw(BoundsError(t, row))
    j = searchsortedlast(getfield(t, :offsets), row - 1)
    b = getfield(t, :blocks)[j]
    q = row - 1 - b.offset
    return b, q ÷ b.ntimes + 1, q % b.ntimes + 1
end

function _value(t::ResultsTable{T}, b::_Block, e::Int, k::Int) where {T}
    x = b.saved == 0 ? b.value : getfield(t, :results).saved[getfield(t, :times)[k]][b.saved]
    return convert(T, x isa AbstractArray ? x[b.linear[e]] : x)
end

# a column, read from the results at each row
struct ResultsTableColumn{T,K} <: AbstractVector{T}
    table::ResultsTable
    dim::Int                           # a dimension column's dimension
end
Base.size(c::ResultsTableColumn) = (getfield(c.table, :nrows),)
Base.IndexStyle(::Type{<:ResultsTableColumn}) = IndexLinear()
function Base.getindex(c::ResultsTableColumn{T,K}, row::Int) where {T,K}
    t = c.table
    b, e, k = _locate(t, row)
    K === :variable && return b.name
    K === :element && return b.elements[e]
    K === :time && return getfield(t, :results).time[getfield(t, :times)[k]]
    K === :value && return _value(t, b, e, k)
    # a dimension column
    p = findfirst(==(c.dim), b.dimcols)
    p === nothing && return missing
    return b.labels[p][reverse(Tuple(b.cartesian[e]))[p]]
end

Tables.istable(::Type{<:ResultsTable}) = true
Tables.columnaccess(::Type{<:ResultsTable}) = true
Tables.columns(t::ResultsTable) = t
Tables.columnnames(t::ResultsTable) = getfield(t, :names)
function Tables.schema(t::ResultsTable{T}) where {T}
    ndims = length(getfield(t, :dimnames))
    types = Type[String; getfield(t, :element) ? Type[String] : Type[]; fill(Union{Missing,String}, ndims); Float64; T]
    return Tables.Schema(getfield(t, :names), types)
end
function Tables.getcolumn(t::ResultsTable{T}, i::Int) where {T}
    names = getfield(t, :names)
    n = length(names)
    first_dim = getfield(t, :element) ? 3 : 2
    i == 1 && return ResultsTableColumn{String,:variable}(t, 0)
    i == 2 && getfield(t, :element) && return ResultsTableColumn{String,:element}(t, 0)
    i == n - 1 && return ResultsTableColumn{Float64,:time}(t, 0)
    i == n && return ResultsTableColumn{T,:value}(t, 0)
    1 <= i <= n || throw(BoundsError(names, i))
    return ResultsTableColumn{Union{Missing,String},:dim}(t, i - first_dim + 1)
end
function Tables.getcolumn(t::ResultsTable, name::Symbol)
    i = findfirst(==(name), getfield(t, :names))
    i === nothing && throw(ArgumentError("the table has no column `$name`"))
    return Tables.getcolumn(t, i)
end
Base.show(io::IO, t::ResultsTable) =
    print(io, "ResultsTable(", getfield(t, :nrows), " rows: ", join(getfield(t, :names), ", "), ")")

# Parts of about `partition_rows` rows, whole names each, their columns filled
# a name at a time (fast: the arrays' type known behind a function barrier).
function Tables.partitions(t::ResultsTable)
    blocks, limit = getfield(t, :blocks), getfield(t, :partition_rows)
    groups = UnitRange{Int}[]
    start, rows = 1, 0
    for (j, b) in enumerate(blocks)
        rows += length(b.elements) * b.ntimes
        if rows >= limit || j == length(blocks)
            push!(groups, start:j)
            start, rows = j + 1, 0
        end
    end
    isempty(groups) && push!(groups, 1:0)           # no rows: the columns still
    return (_partition(t, g) for g in groups)
end

function _partition(t::ResultsTable{T}, group::UnitRange{Int}) where {T}
    blocks = getfield(t, :blocks)[group]
    n = sum(b -> length(b.elements) * b.ntimes, blocks; init = 0)
    r, tidx = getfield(t, :results), getfield(t, :times)
    # the labels as references to their distinct values (a writer that knows
    # it, as Parquet2, writes them dictionary encoded)
    variable = PooledLabels(Vector{UInt32}(undef, n), String[b.name for b in blocks])
    element = getfield(t, :element) ? PooledLabels(Vector{UInt32}(undef, n), String[]) : nothing
    ndim = length(getfield(t, :dimnames))
    dimcols = [PooledLabels(ones(UInt32, n), Union{Missing,String}[missing]) for _ in 1:ndim]
    dimrefs = [Dict{String,UInt32}() for _ in 1:ndim]
    time = Vector{Float64}(undef, n)
    value = Vector{T}(undef, n)
    o = 0
    for (j, b) in enumerate(blocks)
        rows = length(b.elements) * b.ntimes
        fill!(view(variable.refs, o+1:o+rows), j)
        base = element === nothing ? 0 : length(element.pool)
        element === nothing || append!(element.pool, b.elements)
        # each of its dimensions' labels, as references in its column
        labrefs = [[get!(() -> (push!(dimcols[c].pool, l); UInt32(length(dimcols[c].pool))), dimrefs[c], l)
                    for l in b.labels[p]] for (p, c) in enumerate(b.dimcols)]
        for e in eachindex(b.elements)
            span = o + (e - 1) * b.ntimes .+ (1:b.ntimes)
            element === nothing || fill!(view(element.refs, span), base + e)
            I = reverse(Tuple(b.cartesian[e]))
            for (p, c) in enumerate(b.dimcols)
                fill!(view(dimcols[c].refs, span), labrefs[p][I[p]])
            end
            for (k, s) in enumerate(span)
                time[s] = r.time[tidx[k]]
            end
        end
        if b.saved == 0
            _fill_values!(value, o, b.value, b.linear, b.ntimes, 1)
        else
            for k in 1:b.ntimes
                _fill_values!(value, o + k - 1, r.saved[tidx[k]][b.saved], b.linear, b.ntimes, 0)
            end
        end
        o += rows
    end
    columns = AbstractVector[variable]
    element === nothing || push!(columns, element)
    append!(columns, dimcols)
    push!(columns, time, value)
    names = getfield(t, :names)
    return ResultsColumns(names, columns, Dict(nm => i for (i, nm) in enumerate(names)))
end

"""
    PySD.PooledLabels{T} <: AbstractVector{T}

A column of labels as references to its distinct values (DataAPI's
`refarray`/`refpool`), as the parts of a [`PySD.ResultsTable`](@ref) hold
them: small in memory, and written dictionary encoded by writers that know
the interface (Parquet2; `DataFrame` keeps it as it is).

```jldoctest
julia> x = PySD.PooledLabels(UInt32[1, 1, 2], ["north", "south"])
3-element PySD.PooledLabels{String}:
 "north"
 "north"
 "south"
```
"""
struct PooledLabels{T} <: AbstractVector{T}
    refs::Vector{UInt32}
    pool::Vector{T}
end
Base.size(x::PooledLabels) = size(x.refs)
Base.IndexStyle(::Type{<:PooledLabels}) = IndexLinear()
Base.@propagate_inbounds Base.getindex(x::PooledLabels, i::Int) = x.pool[x.refs[i]]
DataAPI.refarray(x::PooledLabels) = x.refs
DataAPI.refpool(x::PooledLabels) = x.pool

# the values of a block at one time (repeat = 0), or a constant's at all its
# times (repeat = 1): element e's rows are ntimes apart
function _fill_values!(dest, o, x::Number, linear, ntimes, repeat)
    repeat == 0 ? (dest[o+1] = x) : fill!(view(dest, o+1:o+ntimes), x)
    return dest
end
function _fill_values!(dest, o, A::AbstractArray, linear, ntimes, repeat)
    for (e, i) in enumerate(linear)
        s = o + (e - 1) * ntimes
        repeat == 0 ? (dest[s+1] = A[i]) : fill!(view(dest, s+1:s+ntimes), A[i])
    end
    return dest
end

# ---------------------------------------------------------------------------
# writing tables: any Tables.jl table, the format from the file's extension

"""
    PySD.FileFormat{F}

A file format, by name (`FileFormat(:parquet)`), that [`PySD.write_table`](@ref)
and [`save_results`](@ref) dispatch on.  A package or extension adds a table
format with a method of `PySD.write_table(::FileFormat{:name}, path, table; kwargs...)`,
and any other way to save results with one of
`PySD.save_results(::Results, path, ::FileFormat{:name}; kwargs...)`.

```julia
# a package adding Arrow files (`save_results(r, "run.arrow")`)
PySD.write_table(::PySD.FileFormat{:arrow}, path, table; kwargs...) = Arrow.write(path, table; kwargs...)
```
"""
struct FileFormat{F} end
FileFormat(name::Symbol) = FileFormat{name}()

const _EXTENSIONS = Dict(".parquet" => :parquet, ".pq" => :parquet,
                         ".nc" => :netcdf, ".nc4" => :netcdf, ".cdf" => :netcdf,
                         ".csv" => :csv, ".arrow" => :arrow, ".feather" => :arrow,
                         ".gpkg" => :gpkg, ".geojson" => :geojson, ".shp" => :shp)

# what to load for a format an extension writes
const _FORMAT_PACKAGES = Dict(:parquet => "Parquet2", :csv => "CSV",
                              :gpkg => "GeoDataFrames", :geojson => "GeoDataFrames", :shp => "GeoDataFrames")

"""
    PySD.file_format(path) -> Symbol

The format of a file from its extension: `:parquet` (`.parquet`, `.pq`),
`:netcdf` (`.nc`, `.nc4`, `.cdf`), `:csv`, `:arrow` (`.arrow`, `.feather`),
and the vector files of spatial models `:gpkg`, `:geojson`, `:shp`
([`save_regions`](@ref)).

```jldoctest
julia> PySD.file_format("run.parquet")
:parquet
```
"""
function file_format(path::AbstractString)
    ext = lowercase(last(splitext(path)))
    f = get(_EXTENSIONS, ext, nothing)
    f === nothing && throw(ArgumentError("can't tell the format of \"$path\" from its extension: " *
        "use .parquet, .nc or .csv, or give `format` (:parquet, :netcdf, :csv)"))
    return f
end

"""
    PySD.write_table(path, table; format = PySD.file_format(path), kwargs...) -> path

Write any Tables.jl `table` to `path` in the format of its extension, the
keywords to the format's writer: `.parquet` with Parquet2
(`Parquet2.writefile`; load Parquet2 first), `.csv` with CSV (`CSV.write`;
load CSV first), `.gpkg`, `.geojson` and `.shp` with GeoDataFrames (a table
with a `geometry` column, `crs` a keyword; load GeoDataFrames first).
Without the package loaded, the error says which to load.
A [`results_table`](@ref), or any other table:

```julia
using Parquet2
PySD.write_table("run.parquet", results_table(r); compression_codec = :zstd)
```
"""
write_table(path::AbstractString, table; format::Symbol = file_format(path), kwargs...) =
    write_table(FileFormat(format), path, table; kwargs...)

function write_table(::FileFormat{F}, path, table; kwargs...) where {F}
    pkg = get(_FORMAT_PACKAGES, F, nothing)
    pkg === nothing || error("load $pkg to write .$F files: `using $pkg`")
    F === :arrow && error("write .arrow files with Arrow.jl: `Arrow.write(path, table)`")
    error("PySD.jl can't write $(repr(F)) files as tables")
end

# ---------------------------------------------------------------------------
# saving results: choose names and times, then a table or NetCDF

"""
    save_results(results, path; format = PySD.file_format(path),
                 variables = nothing, every = 1, saveat = nothing, kwargs...) -> path
    save_results(path; kwargs...) -> results -> path

Save the results of [`run_model`](@ref) to a file in the format of its
extension.  It is these steps, each a function of its own:

```julia
r2 = r |> select_variables(variables) |> select_times(; every, saveat)
PySD.write_netcdf(path, dimarrays(r2); kwargs...)              # .nc
PySD.write_table(path, results_table(r2; table_kw...); kwargs...)  # .parquet, .csv
```

- `.nc`: NetCDF, a variable per name over `time` and its dimensions, with
  units and descriptions ([`PySD.write_netcdf`](@ref): `deflatelevel`, `attrib`).
- `.parquet`: the long table of [`results_table`](@ref) (`layout`,
  `constants`, `dimensions`, `element`), written by Parquet2: load it first
  (`using Parquet2`).  Other keywords go to `Parquet2.writefile`.
- `.csv`: the same, written by CSV: load it first (`using CSV`).  Other
  keywords go to `CSV.write`.
- `.gpkg`, `.geojson`, `.shp`: the names over a region dimension with the
  regions' geometries and CRS ([`region_table`](@ref)), written by
  GeoDataFrames: load it first (`using GeoDataFrames`); see [`save_regions`](@ref).

```julia
save_results(r, "run.nc")
save_results(r, "prices.parquet"; variables = [:price], every = 4)
r |> select_variables([:price]) |> save_results("prices.nc")
```
"""
save_results(r::Results, path::AbstractString; format::Symbol = file_format(path),
             variables = nothing, every::Integer = 1, saveat = nothing, kwargs...) =
    save_results(select_times(select_variables(r, variables); every, saveat), path, FileFormat(format); kwargs...)
save_results(path::AbstractString; kwargs...) = r -> save_results(r, path; kwargs...)

# a table format
function save_results(r::Results, path::AbstractString, f::FileFormat; kwargs...)
    table_kw = (k => v for (k, v) in kwargs if k in _TABLE_KEYWORDS)
    writer_kw = (k => v for (k, v) in kwargs if !(k in _TABLE_KEYWORDS))
    write_table(f, path, results_table(r; table_kw...); writer_kw...)
    return path
end

save_results(r::Results, path::AbstractString, ::FileFormat{:netcdf}; kwargs...) =
    write_netcdf(path, dimarrays(r); kwargs...)

# ---------------------------------------------------------------------------
# NetCDF: any collection of DimArrays

"""
    PySD.NetCDFCoordinates()

The dimensions written so far to one NetCDF dataset (name => labels), so
that the variables written by several calls of [`PySD.netcdf_variable!`](@ref)
share them.

```julia
NCDataset("run.nc", "c") do ds
    coords = PySD.NetCDFCoordinates()
    PySD.write_netcdf!(ds, dimarrays(r); coords)
    PySD.netcdf_variable!(ds, "observed", observed; coords)   # over the same `region`
end
```
"""
struct NetCDFCoordinates
    labels::Dict{String,Vector}
end
NetCDFCoordinates() = NetCDFCoordinates(Dict{String,Vector}())

"""
    PySD.write_netcdf(path, arrays; deflatelevel = 4, attrib = ()) -> path

Write DimArrays to a new NetCDF file, following the CF conventions (1.8):
`arrays` is a `DimStack`, a `NamedTuple` or `AbstractDict` of DimArrays, any
iterable of `name => DimArray` pairs ([`dimarrays`](@ref)`(results)`), or one
DimArray.  Each array is a variable over its dimensions, in the file's order
as in the array (as xarray reads it: `(time, region, …)`), with its metadata
(`units`, `long_name`, …) as attributes; each dimension one NetCDF dimension
with its labels as coordinate ([`PySD.netcdf_dimension!`](@ref)).
`deflatelevel` (0–9) compresses; `attrib` are global attributes.

```julia
PySD.write_netcdf("run.nc", dimarrays(r); attrib = ["title" => "Base scenario"])
PySD.write_netcdf("run.nc", DimStack(r))                    # the same file
```
"""
function write_netcdf(path::AbstractString, arrays; deflatelevel::Integer = 4, attrib = ())
    NCDatasets.NCDataset(path, "c") do ds
        ds.attrib["source"] = "PySD.jl $PYSD_JL_VERSION"
        for (k, v) in attrib
            ds.attrib[string(k)] = v
        end
        write_netcdf!(ds, arrays; deflatelevel)
    end
    return path
end

"""
    PySD.write_netcdf!(ds::NCDataset, arrays; deflatelevel = 4,
                       coords = PySD.NetCDFCoordinates()) -> ds

[`PySD.write_netcdf`](@ref) into a dataset already open, which stays open:
add to it before or after (a grid mapping, attributes, more variables).
`coords` remembers the dimensions written, so that later calls share them.

```julia
NCDataset("run.nc", "c") do ds
    PySD.write_netcdf!(ds, dimarrays(r))
    ds.attrib["scenario"] = "base"
end
```
"""
function write_netcdf!(ds, arrays; deflatelevel::Integer = 4, coords::NetCDFCoordinates = NetCDFCoordinates())
    ds.attrib["Conventions"] = "CF-1.8"
    for (name, A) in _named_arrays(arrays)
        netcdf_variable!(ds, string(name), A; deflatelevel, coords)
    end
    return ds
end

_named_arrays(s::DimensionalData.AbstractDimStack) = pairs(DimensionalData.layers(s))
_named_arrays(x::Union{NamedTuple,AbstractDict}) = pairs(x)
_named_arrays(A::AbstractDimArray) = (_array_name(A) => A,)
_named_arrays(x) = x
function _array_name(A)
    n = DimensionalData.name(A)
    return n isa DimensionalData.NoName ? "data" : n
end


"""
    PySD.netcdf_dimension!(ds, dim::Dimension; coords = NetCDFCoordinates()) -> String

The NetCDF dimension of a DimensionalData dimension: the one already written
with the same name and labels, or a new one and its coordinate variable, with
the lookup's metadata as attributes.  `Ti` is named `time`; a dimension of
the same name with other labels (a subrange), or named as a variable, gets a
suffix (`region_2`).  Labels are saved as strings, numbers as numbers.

```julia
NCDataset("grid.nc", "c") do ds
    PySD.netcdf_dimension!(ds, Dim{:region}([:north, :south]))   # "region"
end
```
"""
function netcdf_dimension!(ds, d::DimensionalData.Dimension; coords::NetCDFCoordinates = NetCDFCoordinates())
    base = d isa Ti ? "time" : _netcdf_name(DimensionalData.name(d))
    raw = collect(DimensionalData.lookup(d))
    labels = eltype(raw) <: Number ? raw : string.(raw)
    name, n = base, 1
    while true
        known = get(coords.labels, name, nothing)
        known == labels && return name
        known === nothing && !haskey(ds.dim, name) && !haskey(ds, name) && break
        n += 1
        name = string(base, "_", n)
    end
    NCDatasets.defDim(ds, name, length(labels))
    attrib = _attributes(DimensionalData.metadata(DimensionalData.lookup(d)))
    any(p -> first(p) == "long_name", attrib) ||
        push!(attrib, "long_name" => (d isa Ti ? "time" : string(DimensionalData.name(d))))
    c = NCDatasets.defVar(ds, name, eltype(labels), (name,); attrib)
    c[:] = labels
    coords.labels[name] = labels
    return name
end

"""
    PySD.netcdf_variable!(ds, name, A::AbstractDimArray; deflatelevel = 4,
                          coords = NetCDFCoordinates()) -> String

Write a DimArray to an open NetCDF dataset as the variable `name` (a suffix
if the name is taken), over its dimensions ([`PySD.netcdf_dimension!`](@ref))
in the file's order as in the array, with its metadata as attributes.  What
[`PySD.write_netcdf!`](@ref) writes each array with.

```julia
NCDataset("run.nc", "a") do ds
    PySD.netcdf_variable!(ds, "observed", DimArray([1.0, 2.0], Dim{:region}([:north, :south])))
end
```
"""
function netcdf_variable!(ds, name::AbstractString, A::AbstractDimArray; deflatelevel::Integer = 4,
                          coords::NetCDFCoordinates = NetCDFCoordinates())
    name = _netcdf_name(name)
    dnames = [netcdf_dimension!(ds, d; coords) for d in DimensionalData.dims(A)]
    base, n = name, 1
    while haskey(ds, name)
        n += 1
        name = string(base, "_", n)
    end
    attrib = _attributes(DimensionalData.metadata(A))
    data = _netcdf_values(parent(A))
    if ndims(data) == 0
        v = NCDatasets.defVar(ds, name, eltype(data), (); attrib)
        v[] = data[]
    else
        # NCDatasets lists the dimensions fastest first: reversed, as in the array in the file
        NCDatasets.defVar(ds, name, permutedims(data, ndims(data):-1:1), Tuple(reverse(dnames));
                          attrib, deflatelevel)
    end
    return name
end

# NetCDF names can't have a /
_netcdf_name(name) = replace(string(name), '/' => '_')

# metadata as attributes: the entries NetCDF can hold
_attributes(md::AbstractDict) =
    Pair{String,Any}[string(k) => v for (k, v) in md
                     if v isa Union{AbstractString,Real,AbstractVector{<:Real}} && !(v isa Bool)]
_attributes(md) = Pair{String,Any}[]

_netcdf_values(A::AbstractArray{<:Union{Float32,Float64,Int8,Int16,Int32,Int64}}) = A
_netcdf_values(A::AbstractArray{<:Union{Integer,AbstractFloat,Rational,AbstractIrrational}}) = Float64.(A)
_netcdf_values(A::AbstractArray) =
    throw(ArgumentError("NetCDF saves numbers: values of type $(eltype(A)) can't be saved"))
