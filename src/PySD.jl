module PySD

using DataInterpolations
import ForwardDiff   # ∂t(y) through any function (DataInterpolations loads it anyway)
import Libdl
import LinearAlgebra
import SparseArrays
import NaNMath
using FunctionWrappers: FunctionWrapper
using NCDatasets
using Random
using SpecialFunctions: erfc
using XLSX
using LibXLS
using DelimitedFiles: readdlm
using DimensionalData
using DimensionalData: AbstractDimArray, DimArray, broadcast_dims
using RuntimeGeneratedFunctions
import CommonSolve
using CommonSolve: init, step!, solve!, solve
import PrecompileTools
import Tables
import DataAPI
import Unitful
using Unitful: @u_str, NoUnits

RuntimeGeneratedFunctions.init(@__MODULE__)

const PYSD_JL_VERSION = let
    proj = joinpath(@__DIR__, "..", "Project.toml")
    m = match(r"version\s*=\s*\"([^\"]+)\"", read(proj, String))
    VersionNumber(m[1])
end

"""
    check_compat(built_with::VersionNumber)

Verify that the installed PySD.jl is compatible with the version the model
was translated against.  Raises an error when the major version differs.
"""
function check_compat(built_with::VersionNumber)
    if PYSD_JL_VERSION.major != built_with.major
        error(
            "This model was translated with PySD.jl v", built_with,
            " but the installed version is v", PYSD_JL_VERSION,
            ". Major-version mismatch — please update PySD.jl or re-translate the model."
        )
    end
    if PYSD_JL_VERSION < built_with
        @warn(
            "This model was translated with PySD.jl v$built_with " *
            "but the installed version is v$PYSD_JL_VERSION (older). " *
            "Some features may be missing."
        )
    end
end

export PythonMath,
       pysd_xidz, pysd_zidz,
       pysd_pulse, pysd_pulse_train, pysd_ramp, pysd_step,
       pysd_active_initial, pysd_ifelse,
       pysd_inv_mat2d_elem, pysd_inv_mat3d_elem,
       pysd_invert_matrix, pysd_sum, pysd_sum_seq,
       pysd_power, pysd_quantum,
       pysd_xpulse, pysd_xpulse_train, pysd_xramp,
       pysd_random_0_1, pysd_random_uniform,
       pysd_random_normal, pysd_random_exponential,
       pysd_vector_select, pysd_vector_sort_order,
       pysd_vector_reorder, pysd_vector_rank,
       pysd_get_time_value,
       pysd_logical_and, pysd_logical_or, pysd_logical_not,
       pysd_safe, SafeArray,
       pysd_xlsx_read_constant, pysd_xlsx_read_series,
       pysd_xlsx_build_lookup_dispatch,
       pysd_allocate_by_priority, pysd_allocate_available,
       pysd_tab_read_series, pysd_build_tab_itp,
       pysd_export_latex,
       pysd_not_implemented, pysd_input, pysd_lookup, pysd_check_inputs, pysd_check_fixed, pysd_file, PySDFunction,
       save_results,
       check_compat, PYSD_JL_VERSION,
       PySDTicks, PySDRecord, pysd_reset_ticks!, pysd_begin_tick!, pysd_end_tick!, pysd_at_first_tick, pysd_fixed_delay,
       pysd_sampled, pysd_tick_time, pysd_record!, pysd_ticks_callback, pysd_free_ticks!,
       pysd_tick_uniform, pysd_tick_normal, pysd_tick_exponential

# the DSL (src/dsl).  The functions for equations (smooth, previous, data, …)
# are found by @equations without being exported; those with names no other
# package uses (piecewise_linear, sum_over, …) are exported too, for code
# outside the equations.  New stateful operators extend PySD.nstates,
# PySD.initial_states, PySD.rates! and PySD.output.
export @equations, EquationSet, Model, run_model, Results, StatefulOperator, results_table, write_mtk,
       select_variables, select_times, dimarrays, excel, check_units, variables,
       series_file, @precompile_model, @u_str, NoUnits, PySDUnits,
       piecewise_linear, sum_over, prod_over, maximum_over, minimum_over

# a run step by step: CommonSolve's functions (the same as SciML's and
# Agents.jl's, so the names never clash), for models
export Simulation, init, step!, solve!, solve, results

# spatial models (src/geo.jl; reading and writing geodata in the extensions
# for GeoInterface, Rasters and GeoDataFrames)
export region_dim, region_geometry, region_crs, region_attribute,
       grid_cells, cell_grid, CellGrid, cell_values, grid_array, time_series,
       aggregation_matrix, disaggregation_matrix, region_table, check_area, AreaCheck,
       on_grid, cell_area, zonal_values, region_membership, region_coverage,
       result_raster, save_rasters, save_regions,
       focal_matrix, cell_neighbours, shift_matrix, cell_centres, distance_to, region_adjacency,
       allocate_land

include("libm.jl")
include("pythonmath.jl")
include("helpers.jl")
include("deprecated.jl")
include("xlsx.jl")
include("latex.jl")
include("save_results.jl")
include("params.jl")
include("ticks.jl")
include("dsl/units.jl")
include("dsl/syntax.jl")
include("dsl/operators.jl")
include("geo_allocation.jl")      # (an operator of the equations too)
include("dsl/history.jl")
include("dsl/inputs.jl")
include("dsl/resolve.jl")
include("dsl/build.jl")
include("dsl/derivatives.jl")
include("dsl/lower.jl")
include("dsl/numerics.jl")
include("dsl/codegen.jl")
include("dsl/run.jl")
include("dsl/stepping.jl")
include("dsl/tables.jl")
include("dsl/export.jl")
include("dsl/variables.jl")
include("dsl/units_check.jl")
include("dsl/latex.jl")
include("dsl/write_mtk.jl")
include("geo.jl")
include("geo_neighbours.jl")
include("precompile.jl")

function __init__()
    _load_libm()
    _register_geo_hints()
end

end
