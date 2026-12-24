# Parquet files of a run's results (save_results(r, "run.parquet")): the long
# table of results_table, written by Parquet2.
module PySDParquet2Ext

using PySD
using Parquet2

PySD.write_table(::PySD.FileFormat{:parquet}, path, table; kwargs...) =
    Parquet2.writefile(path, table; kwargs...)

end
