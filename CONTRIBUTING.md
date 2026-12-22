# Contributing to eglot-csharp

How the package works inside is in [DESIGN.md](DESIGN.md). How to cut a
release is in [RELEASING.md](RELEASING.md).

## Building and testing

Compiling, linting and testing run in a Docker (or Podman) container via
[Eask](https://emacs-eask.github.io/), so they don't depend on your own Emacs.
This is the same setup as [octocat.el](https://github.com/octocat.el/octocat.el).

```sh
make ci        # build the image, install deps, then compile, lint and test in parallel
make compile   # byte-compile with -Wall (eask compile --strict)
make lint      # checkdoc + package-lint (eask lint checkdoc / eask lint package)
make test      # run the ERT suite in test/eglot-csharp-tests.el
make csharp-ls-image roslyn-image integration  # run the tests against real csharp-ls and Roslyn
make melpazoid  # MELPA's review checks, as before a submission; reports in .ci/
```

`make ci` builds a local `eglot-csharp-test:emacs-$EMACS` image from the
`Dockerfile` and runs `eask install-deps --dev` in it, so dependencies are
installed in the container. After that, `compile`, `lint` and `test` can run
on their own. `EMACS` picks the
release, 31.1 by default, or `master` to build Emacs's development branch;
add `EMACS_COMMIT=latest` to rebuild that from its newest commit:

```sh
make ci EMACS=30.2
```

GitHub Actions (`.github/workflows/test.yml`) runs the same targets on every
push and PR, against Emacs 30.2 and 31.1, and also against Emacs master,
weekly too; a master failure doesn't fail the run.

`test/eglot-csharp-tests.el` covers in-process logic and never starts a
real server. `test/eglot-csharp-csharp-ls-integration-tests.el` and
`test/eglot-csharp-roslyn-integration-tests.el` run against real csharp-ls
and Roslyn; they need an image with the .NET SDK, so they aren't part of
`make ci`, but CI runs them too. Each file's Commentary says what it covers.

## JSON sent to the server

Before building any plist that's sent to `csharp-ls`, read
[`(elisp) Parsing JSON`](https://www.gnu.org/software/emacs/manual/html_node/elisp/Parsing-JSON.html)
and how `jsonrpc--json-encode` in `jsonrpc.el` calls `json-serialize`.

In particular, jsonrpc encodes with `:false-object :json-false`. Use
`:json-false` for JSON `false`, not `:false` (which is `json-serialize`'s
default). A `:false` value makes the whole payload fail with
`(wrong-type-argument json-value-p :false)`. Note that `nil` encodes as
`null`, not `false`.
