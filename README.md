# eglot-csharp

C# language support for the [eglot](https://github.com/joaotavora/eglot) LSP client.

Works with [csharp-language-server](https://github.com/razzmatazz/csharp-language-server)
(`csharp-ls`) or Microsoft's [Roslyn language server](https://github.com/dotnet/roslyn),
whichever you have installed; see [Language servers](#language-servers). Requires Emacs 30.1+.

## AI Assistance

Written with help from `claude-sonnet-4-6`, `claude-sonnet-5` and `claude-opus-5-5`;
each source file names its models in an `Assisted-by:` line.

## Features

- Registers `csharp-ls` (or Roslyn) as the eglot server for `csharp-mode` and `csharp-ts-mode`
- Registers `csharp-ls` for `.cshtml` (Razor) files too, via a thin `web-mode`-derived
  `eglot-csharp-cshtml-mode` — sharing the *same* connection as a project's `.cs` buffers
  rather than starting a redundant second `csharp-ls` process
- Enables `useMetadataUris` so that **go-to-definition**, **go-to-implementation**, and
  **find-references** all navigate into decompiled BCL and NuGet sources
- Enables `razorSupport` so that `.cshtml` documents get diagnostics, hover, completion,
  and navigation from `csharp-ls`
- Handles `csharp:/` URIs returned by `csharp-ls` by fetching decompiled source via the
  `csharp/metadata` extension method and caching it to disk as a plain `.cs` file

The `csharp:/` URI handler is modeled after
[eglot-java](https://github.com/yveszoundi/eglot-java)'s `jdt://` handler: decompiled
source is written to a per-project cache directory so Emacs opens it as a normal file.

## Language servers

Install one, or both, with the .NET SDK:

```sh
dotnet tool install -g csharp-ls                             # csharp-ls
dotnet tool install -g roslyn-language-server --prerelease   # Roslyn (prerelease builds only)
```

`eglot-csharp-server` picks which one starts. The default, `auto`, starts csharp-ls if
it's installed, otherwise Roslyn. Servers are found on `exec-path` or in `~/.dotnet/tools`.

- **csharp-ls** 0.29.0+ needs the .NET 11 SDK to run; your projects can still target older
  .NET versions. It reads the settings under [Customization](#customization) from
  `initializationOptions`; older versions ignore them. All of the [Features](#features) work with it.
- **Roslyn** needs each project restored (`dotnet restore` or a build) before you open it,
  and eglot 1.20+ (bundled with Emacs 31) for diagnostics. Of the settings under
  Customization, only `eglot-csharp-solution-path-override` applies to it; set Roslyn's own
  settings in `eglot-workspace-configuration`. `.cshtml` support is csharp-ls only for now.

## Installation

### Manual

Clone this repo and add it to your load path:

```elisp
(add-to-list 'load-path "/path/to/eglot-csharp")
(require 'eglot-csharp)
```

### straight.el

```elisp
(straight-use-package
 '(eglot-csharp :type git :host github :repo "razzmatazz/eglot-csharp"))
```

### use-package + straight.el

```elisp
(use-package eglot-csharp
  :straight (eglot-csharp :type git :host github :repo "razzmatazz/eglot-csharp")
  :hook ((csharp-mode csharp-ts-mode eglot-csharp-cshtml-mode) . eglot-csharp-mode))
```

### Doom Emacs

Add to `packages.el`:

```elisp
(package! eglot-csharp
  :recipe (:host github :repo "razzmatazz/eglot-csharp"))
```

Add to `config.el`:

```elisp
(use-package! eglot-csharp
  :hook ((csharp-mode csharp-ts-mode eglot-csharp-cshtml-mode) . eglot-csharp-mode))
```

Then run `doom sync` and restart Emacs.

#### Local checkout (Doom Emacs)

If you have cloned the repo locally and want Doom to load it directly from
disk without fetching from GitHub, use `:local-repo` with the absolute path
in `packages.el`:

```elisp
(package! eglot-csharp
  :recipe (:local-repo "/path/to/eglot-csharp"))
```

straight.el will symlink that directory into its repos folder instead of
cloning it, so edits to your local checkout are reflected immediately after
`doom sync`.

## Configuration

Activate `eglot-csharp-mode` via a hook — this registers `csharp-ls`, enables
`useMetadataUris`, and starts eglot automatically when you open a `.cs` file:

```elisp
(require 'eglot-csharp)
(add-hook 'csharp-mode-hook    #'eglot-csharp-mode)
(add-hook 'csharp-ts-mode-hook #'eglot-csharp-mode)
```

Or activate manually in any `.cs` buffer:

```
M-x eglot-csharp-mode
```

Disabling the mode in a buffer detaches only that buffer; the project's server keeps
running for the others. `M-x eglot-shutdown` stops it, and with `eglot-autoshutdown`
set, disabling the mode in the last buffer stops it too.

### `.cshtml` (Razor) support

`eglot-csharp-cshtml-mode` is a thin wrapper around [`web-mode`](https://web-mode.org/)
that gives Razor views their own major-mode symbol without affecting other `web-mode`
buffers (`.html`, `.php`, `.vue`, ...). `web-mode` itself is **not** a dependency of this
package and must be installed separately. The package doesn't claim `.cshtml` files
itself; opt in, and wire up eglot the same way as for `.cs` files:

```elisp
(add-to-list 'auto-mode-alist '("\\.cshtml\\'" . eglot-csharp-cshtml-mode))
(add-hook 'eglot-csharp-cshtml-mode-hook #'eglot-csharp-mode)
```

Opening a `.cshtml` file in a project whose `.cs` files are already managed by
`eglot-csharp-mode` (or vice versa) shares the *same* `csharp-ls` connection rather than
starting a second one — see [DESIGN.md](DESIGN.md) for why that matters and how it works.

## Customization

| Variable | Default | Description |
|---|---|---|
| `eglot-csharp-server` | `auto` | Server to start: `auto` (csharp-ls if installed, else Roslyn), `csharp-ls` or `roslyn` |
| `eglot-csharp-server-program` | `nil` | Command for that server, as a string or a list with arguments; `nil` uses its usual command |
| `eglot-csharp-use-metadata-uris` | `t` | Enable `csharp:/` URIs for decompiled sources |
| `eglot-csharp-metadata-cache-directory` | `".cache/eglot-csharp/metadata"` | Cache directory for decompiled files, relative to the project root |
| `eglot-csharp-razor-support` | `t` | Enable csharp-ls's Razor (`.cshtml`) document support |
| `eglot-csharp-analyzers-enabled` | `nil` | Run Roslyn analyzers as part of diagnostics (IDE style rules, NuGet analyzers); increases latency |
| `eglot-csharp-apply-formatting-options` | `nil` | Let csharp-ls use client-supplied formatting options (may override `.editorconfig`) |
| `eglot-csharp-locale` | `nil` | Force csharp-ls's diagnostics/message locale, e.g. `"en-US"` or `"de"`; `nil` follows the system locale |
| `eglot-csharp-solution-path-override` | `nil` | Force a specific `.sln`/`.slnx` file when a workspace has more than one (csharp-ls and Roslyn) |
| `eglot-csharp-log-level` | `nil` | csharp-ls's own log level (`"trace"`/`"debug"`/`"info"`/`"warning"`/`"error"`); `nil` leaves it at csharp-ls's default (`"info"`) |
| `eglot-csharp-debug-mode` | `nil` | Enable csharp-ls's periodic request-queue statistics logging |

All options are in the `eglot-csharp` customization group (`M-x customize-group RET eglot-csharp`).
Every setting above that maps to a `csharp.*` key can also be overridden **per
project** via that project's `.dir-locals.el`. A `:csharp` section in your own
`eglot-workspace-configuration` also works and wins key by key, since csharp-ls reads it
after the settings eglot-csharp sends; see [DESIGN.md](DESIGN.md)'s "Mechanism 2:
server settings".

## How decompilation works

When `useMetadataUris` is enabled, `csharp-ls` returns `csharp:/` URIs for symbols
defined in compiled assemblies (BCL, NuGet packages) or generated by source
generators. `eglot-csharp` fetches their source via the `csharp/metadata` LSP
extension method, caches it to disk, and opens it as an ordinary read-only
buffer — including for navigation performed *from within* such a buffer
(e.g. go-to-definition on a type used in a decompiled method signature).

See [DESIGN.md](DESIGN.md) for how this is implemented under the hood.

## Development

Byte-compiling, linting, and running the test suite all happen inside a
Docker (or Podman) container, via [Eask](https://emacs-eask.github.io/), so
none of it depends on what's installed in your own Emacs. This mirrors the
same mechanism used by [octocat.el](https://github.com/octocat.el/octocat.el).

```sh
make ci        # build the image, install deps, then compile, lint and test in parallel
make compile   # byte-compile with -Wall (eask compile --strict)
make lint      # checkdoc + package-lint (eask lint checkdoc / eask lint package)
make test      # run the ERT suite in test/eglot-csharp-tests.el
make integration-image integration  # run the tests against a real csharp-ls
make roslyn-image integration-roslyn  # ... and against a real Roslyn
```

`make ci` builds a local `eglot-csharp-test:emacs-$EMACS` image (see
`Dockerfile` — Emacs built from the GNU release, plus
[Eask](https://github.com/emacs-eask/cli) on `$PATH`) and runs
`eask install-deps --dev` in it, so dependencies (including the dev-only
`web-mode`, needed to exercise `eglot-csharp-cshtml-mode` in tests — see
`Eask`) are resolved inside the container, not on the host. `compile`,
`lint` and `test` can then run on their own.

`EMACS` selects the release, 31.1 by default:

```sh
make ci EMACS=30.2
```

GitHub Actions (`.github/workflows/test.yml`) runs the same targets on every
push/PR against Emacs 30.2 and 31.1.

The test suite in `test/eglot-csharp-tests.el` covers pure, in-process
logic (the `eglot-server-programs`/contact-function resolution,
the `initializationOptions` plist and its JSON encoding,
language-ID mapping). It doesn't start a real `csharp-ls`; tests that need
an `eglot-csharp--server` instance get one backed by a throwaway pipe process.

`test/eglot-csharp-integration-tests.el` and
`test/eglot-csharp-roslyn-integration-tests.el` run against a real csharp-ls and
Roslyn (see their Commentary for what they cover). They need an image with the .NET
SDK, so they aren't part of `make ci`; CI runs them too.

See also [CONTRIBUTING.md](CONTRIBUTING.md).

## License

GPL-3.0-or-later. See [LICENSE](LICENSE).
