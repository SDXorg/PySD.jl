# Parquet files of a run's results (save_results(r, "run.parquet")): the long
# table of results_table, written by Parquet2, zstd-compressed unless the
# caller picks another `compression_codec` (snappy files of results are ~15× larger).
module PySDParquet2Ext

using PySD
using Parquet2

PySD.write_table(::PySD.FileFormat{:parquet}, path, table; kwargs...) =
    Parquet2.writefile(path, table; compression_codec = :zstd, kwargs...)

end
