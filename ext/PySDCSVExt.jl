# CSV files of a run's results (save_results(r, "run.csv")): the long table of
# results_table, written by CSV, a part at a time (Tables.partitions) so that
# the long table is never all in memory.
module PySDCSVExt

using PySD
using CSV
import Tables

function PySD.write_table(::PySD.FileFormat{:csv}, path, table; kwargs...)
    for (i, part) in enumerate(Tables.partitions(table))
        CSV.write(path, part; append = i > 1, kwargs...)
    end
    return path
end

end
