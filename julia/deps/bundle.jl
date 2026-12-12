using Libdl: dlext

length(ARGS) == 1 || error("Usage: julia julia/deps/bundle.jl DESTINATION")
package = dirname(@__DIR__)
library = "libdplyr_jl.$dlext"
dest = abspath(only(ARGS))
mkdir(dest)
for name in ("Project.toml", "Artifacts.toml", "README.md", "src", "examples", "test")
    cp(joinpath(package, name), joinpath(dest, name))
end
cp(joinpath(dirname(package), "LICENSE.md"), joinpath(dest, "LICENSE.md"))
mkdir(joinpath(dest, "deps"))
cp(joinpath(@__DIR__, library), joinpath(dest, "deps", library))
