# Pins the test models (SDXorg/test-models) the tests run, as a lazy artifact
# in Artifacts.toml: `Pkg.test()` downloads that commit once; installing
# PySD.jl doesn't.
#
#     julia test/update_test_models.jl             # the latest commit of master
#     julia test/update_test_models.jl 21aab02…    # a commit
using Pkg, Pkg.Artifacts, SHA, Downloads

const REPO = "SDXorg/test-models"
const TOML = joinpath(@__DIR__, "..", "Artifacts.toml")

function latest(branch = "master")
    io = IOBuffer()
    Downloads.download("https://api.github.com/repos/$REPO/commits/$branch", io;
                       headers = ["Accept" => "application/vnd.github.sha"])
    return String(take!(io))
end

commit = isempty(ARGS) ? latest() : ARGS[1]
url = "https://github.com/$REPO/archive/$commit.tar.gz"
tarball = Downloads.download(url)
sha256 = bytes2hex(open(SHA.sha256, tarball))
tree = create_artifact() do dir
    Pkg.PlatformEngines.unpack(tarball, dir)
end
bind_artifact!(TOML, "test_models", tree; download_info = [(url, sha256)], lazy = true, force = true)
println("test_models: $REPO at $commit (git-tree-sha1 $(bytes2hex(tree.bytes)))")
