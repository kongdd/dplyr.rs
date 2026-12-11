using PackageCompiler, Libdl

root = normpath(joinpath(@__DIR__, "..", ".."))
image = joinpath(mkpath(joinpath(root, "dist")), "dplyr-small.$(Libdl.dlext)")
create_sysimage([:DataFrames, :dplyr]; project=joinpath(root, "julia"), sysimage_path=image,
                precompile_execution_file=joinpath(root, "julia", "examples", "analysis.jl"),
                incremental=false, filter_stdlibs=true, cpu_target="native")
println(image)
