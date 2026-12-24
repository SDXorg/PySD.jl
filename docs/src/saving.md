# Saving results

This page shows how to save the results of [`run_model`](@ref) to files, and
how to hand them to other Julia packages (DataFrames, DuckDB, plotting).

## In one line

```julia
r = run_model(m)
save_results(r, "run.nc")          # NetCDF

using Parquet2
save_results(r, "run.parquet")     # Parquet

using CSV
save_results(r, "run.csv")         # CSV
```

The file's extension picks the format. PySD.jl writes NetCDF by itself.
Parquet and CSV are written by
[Parquet2.jl](https://gitlab.com/ExpandingMan/Parquet2.jl) and
[CSV.jl](https://github.com/JuliaData/CSV.jl): load the package first. If
you forget, `save_results` tells you which package to load.

## Which format?

| Format | Good for | Size of a large model's run |
|:-------|:---------|:----------------------------|
| NetCDF (`.nc`) | Arrays with their dimensions: xarray, R, Panoply, maps; reading one variable fast | small (compressed) |
| Parquet (`.parquet`) | Tables: DataFrames, DuckDB, pandas/polars, R's `arrow`; filtering by name, region, time | small (zstd compression by default) |
| CSV (`.csv`) | Spreadsheets and quick looks at a few names | large: choose names and times first |

As an example, take a run of a model with 40 000 array elements and 101
saved times (4.1 million rows in the long table). The files were about
2 MiB as NetCDF or as Parquet with zstd compression, and 173 MiB as CSV.

## Step by step

`save_results` is a few small steps chained together. Each step is a
function of its own, and you can use the steps one at a time:

```julia
r |>
    select_variables([:population, :births]) |>   # results with only these names
    select_times(every = 4) |>                    # … at every 4th saved time
    results_table |>                              # … as a long table
    CSV.write("births.csv")                       # … written by CSV
```

- [`select_variables`](@ref) and [`select_times`](@ref) take results and
  give back results. The values are shared, not copied, so the steps are
  cheap and can come in any order. Everything else that reads results sees
  only the names and times you kept, including another model that takes the
  run as data.
- [`results_table`](@ref) gives the results as a
  [Tables.jl](https://github.com/JuliaData/Tables.jl) table. Any package that
  reads tables takes it.
- [`DimArray`](@ref DimensionalData.DimArray(::Results, ::Union{Symbol,AbstractString}))`(r, name)`
  gives one name's values as a DimensionalData array, over time and the
  name's dimensions. [`dimarrays`](@ref)`(r)` gives all of them, one at a
  time.
- [`PySD.write_table`](@ref) writes any table, and
  [`PySD.write_netcdf`](@ref) writes any collection of DimArrays.

`save_results(r, path; variables, every, saveat, …)` does exactly this:

```julia
save_results(r, "energy.nc"; variables = [:demand, :supply])
save_results(r, "yearly.parquet"; every = 4)     # every 4th saved time
save_results(r, "decades.csv"; saveat = 10)      # the times 10, 20, … from the start
r |> select_variables([:price]) |> save_results("price.nc")
```

## The long table

[`results_table`](@ref) gives one row per name, element and time:

```julia
using DataFrames
df = r |> select_variables([:population, :births]) |> results_table |> DataFrame
```

| variable     | element       | region  | age     | time | value |
|:-------------|:--------------|:--------|:--------|-----:|------:|
| `population` | `north,young` | `north` | `young` | 0.0  | 100.0 |
| `population` | `north,young` | `north` | `young` | 1.0  | 104.0 |
| …            |               |         |         |      |       |
| `births`     | `north`       | `north` | missing | 0.0  | 3.0   |

It has the same columns whatever the names' dimensions:

- `variable`: the name.
- `element`: the element's labels, separated by commas, as in the wide
  table's column names (`population[north,young]`). It is `""` for a name
  without dimensions.
- One column per dimension (`region`, `age`): the element's label along it,
  or `missing` when the name doesn't have that dimension. Use these columns
  to filter, group and pivot.
- `time` and `value`.

Because the columns don't depend on which names you save, the tables of
several runs, scenarios or models can go into one file or one database
table. The table is not a copy. It reads the results as it goes, and
writers get it in parts of about a million rows, so even a large model's
long table is never all in memory at once.

Options:

- `element = false` leaves out the `element` column.
- `dimensions = false` leaves out the dimension columns.
- `constants = :first` writes parameters and constants only at the first
  time, not at every time. `constants = :none` leaves them out.
- `layout = :wide` gives one row per time and one column per name and
  element instead. This is the table the results already are by themselves.
  It suits a small model or a few names.

Any Tables.jl package writes the table directly, with no wrapper:

```julia
using Arrow
Arrow.write("run.arrow", results_table(r))

using Parquet2
Parquet2.writefile("run.parquet", results_table(r); compression_codec = :zstd)
```

Keywords that `save_results` doesn't know go to the writer. For example,
`compression_codec` goes to `Parquet2.writefile` and `delim` to
`CSV.write`:

```julia
save_results(r, "run.parquet"; compression_codec = :snappy)   # zstd is the default
save_results(r, "run.tsv"; format = :csv, delim = '\t')
```

## Opening the files

In DataFrames:

```julia
using Parquet2, DataFrames
df = DataFrame(Parquet2.Dataset("run.parquet"))

using CSV
df = CSV.read("run.csv", DataFrame)
```

In DuckDB, with SQL and without loading the whole file:

```julia
using DuckDB, DataFrames
db = DBInterface.connect(DuckDB.DB)
DataFrame(DBInterface.execute(db, """
    SELECT time, value FROM 'run.parquet'
    WHERE variable = 'population' AND region = 'north'
    ORDER BY time"""))
```

With NCDatasets:

```julia
using NCDatasets
NCDataset("run.nc") do ds
    ds["population"][:, :, end]   # NCDatasets lists the dimensions in reverse: (age, region, time)
    ds["region"][:]               # the labels
end
```

## NetCDF

NetCDF keeps arrays as arrays. A `.nc` file follows the CF conventions:

- It has a dimension `time`, with the times in the model's time unit.
- It has one dimension per subscript range, named after the range. Its
  coordinate holds the elements' labels: strings, or numbers for numeric
  labels.
- Each name is a variable over `(time, range₁, …, rangeₙ)`, with the
  attributes `units`, `long_name` (the name to show), `description` and
  `kind` (stock, aux, constant or parameter).
- Parameters and constants have no `time` dimension.

xarray, R's `ncdf4` and Panoply read the file with its dimensions. The file
is compressed (`deflatelevel = 4`, from `0` to `9`), and `attrib` adds
global attributes:

```julia
save_results(r, "run.nc"; deflatelevel = 6, attrib = ["title" => "Base scenario"])
```

The NetCDF writer takes any DimArrays, not only results:
`PySD.write_netcdf(path, dimarrays(r))`, `PySD.write_netcdf(path, DimStack(r))`,
or your own arrays. To add more to a file (a grid, observed data over the
same dimensions), open it yourself and write the results into it:

```julia
using NCDatasets, DimensionalData
NCDataset("run.nc", "c") do ds
    coords = PySD.NetCDFCoordinates()
    PySD.write_netcdf!(ds, dimarrays(r); coords)
    PySD.netcdf_variable!(ds, "observed", observed; coords)   # shares `region`, `time`
end
```

## Plotting

`DimArray(r, name)` works with anything that plots DimensionalData arrays.
The long table works with AlgebraOfGraphics:

```julia
using CairoMakie, AlgebraOfGraphics
t = r |> select_variables([:population]) |> results_table
draw(data(t) * mapping(:time, :value; color = :region) * visual(Lines))
```
