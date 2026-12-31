# Development

## Running the tests

The tests run PySD.jl's translations of the reference models of
[SDXorg/test-models](https://github.com/SDXorg/test-models) against their
expected output:

```sh
julia --project -e 'using Pkg; Pkg.test()'
```

The models are a lazy [artifact](https://pkgdocs.julialang.org/v1/artifacts/):
`Artifacts.toml` pins one commit of test-models, which the first test run
downloads (once; installing PySD.jl doesn't).  Every pull request is tested
against all of them, in CI as here.  To test against another commit, move the
pin, and the change is part of the pull request:

```sh
julia test/update_test_models.jl            # the latest commit of master
julia test/update_test_models.jl 21aab02…   # a commit
```

Set `PYSD_TEST_MODELS` to use another checkout of test-models instead (its
`tests` folder: `tests/test-models/tests` in a PySD checkout).  Without the
models the reference tests are skipped with a warning, and fail in CI.

`Pkg.test()` checks the models `write_mtk` writes as text.  Running them, and
comparing them with the models' own runs, needs ModelingToolkit, which PySD.jl
doesn't depend on: in an environment of its own that has PySD.jl (developed
from this checkout), ModelingToolkit, OrdinaryDiffEq, OrdinaryDiffEqLowOrderRK
and NCDatasets, as the CI job "ModelingToolkit (write_mtk)" does,

```sh
julia --project=<that environment> test/write_mtk_run.jl
```

## Building this documentation

```sh
julia --project=docs -e 'using Pkg; Pkg.instantiate()'
julia --project=docs docs/make.jl
```

writes the site to `docs/build` (open `docs/build/index.html`).  The code
examples run while it builds, so a change that breaks one fails the build.
On GitHub, every push to `main` publishes it as the development version,
and every release tag as that version and `stable`.

## Releasing a version

1. A pull request sets `version` in `Project.toml` and turns NEWS's
   "Unreleased" into "## X.Y.Z (date)"; merge it once CI passes.
2. Tag and release its merge commit (`gh release create vX.Y.Z --target <commit>`,
   with the NEWS section as the notes): the documentation of the tag is
   published as that version and `stable`.
3. Register it in Julia's General registry: comment `@JuliaRegistrator register`
   on that commit on GitHub.  A new version is merged after the registry's
   checks (a new package waits three days); TagBot then finds the tag already
   made and does nothing (it tags the versions registered without one).

## Version compatibility

Generated models embed the PySD.jl version they were translated against.
On load, `check_compat` verifies that the installed PySD.jl is compatible.
A major-version mismatch raises an error; a minor-version mismatch emits a
warning.

## Contributing

See [CONTRIBUTING.md](https://github.com/SDXorg/PySD.jl/blob/main/CONTRIBUTING.md).
