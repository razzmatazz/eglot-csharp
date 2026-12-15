# eglot-csharp

C# support for Emacs's [eglot](https://github.com/joaotavora/eglot) LSP client, using
[csharp-ls](https://github.com/razzmatazz/csharp-language-server) or Microsoft's
[Roslyn language server](https://github.com/dotnet/roslyn). Requires Emacs 30.1+.

## Features

- Starts csharp-ls (or Roslyn) for `csharp-mode` and `csharp-ts-mode` buffers.
- Go-to-definition, go-to-implementation and find-references reach into decompiled
  .NET and NuGet sources, which open as ordinary read-only buffers.
- Razor (`.cshtml`) views get diagnostics, hover, completion and navigation, sharing
  the project's csharp-ls rather than starting a second one.

How it works is in [DESIGN.md](DESIGN.md).

## Language servers

Install one, or both, with the .NET SDK:

```sh
dotnet tool install -g csharp-ls                             # csharp-ls
dotnet tool install -g roslyn-language-server --prerelease   # Roslyn (prerelease builds only)
```

By default csharp-ls is used if installed, otherwise Roslyn; set `eglot-csharp-server`
to choose. Servers are found on `exec-path` or in `~/.dotnet/tools`.

- **csharp-ls** 0.30.0+ needs the .NET 11 SDK to run, though your projects can target
  older .NET versions. Everything above works with it.
- **Roslyn** needs each project restored (`dotnet restore` or a build) before you open it,
  and eglot 1.20+ (bundled with Emacs 31) for diagnostics. No `.cshtml` support yet.

## Installation

With `use-package` and straight.el:

```elisp
(use-package eglot-csharp
  :straight (eglot-csharp :type git :host github :repo "razzmatazz/eglot-csharp")
  :mode ("\\.cshtml\\'" . eglot-csharp-cshtml-mode)
  :hook ((csharp-mode csharp-ts-mode eglot-csharp-cshtml-mode) . eglot-csharp-mode))
```

With Doom Emacs, in `packages.el` (or `:recipe (:local-repo "/path/to/eglot-csharp")`
for a local checkout):

```elisp
(package! eglot-csharp
  :recipe (:host github :repo "razzmatazz/eglot-csharp"))
```

and in `config.el`, then `doom sync`:

```elisp
(use-package! eglot-csharp
  :mode ("\\.cshtml\\'" . eglot-csharp-cshtml-mode)
  :hook ((csharp-mode csharp-ts-mode eglot-csharp-cshtml-mode) . eglot-csharp-mode))
```

Or by hand, from a clone:

```elisp
(add-to-list 'load-path "/path/to/eglot-csharp")
(require 'eglot-csharp)
(add-hook 'csharp-mode-hook    #'eglot-csharp-mode)
(add-hook 'csharp-ts-mode-hook #'eglot-csharp-mode)
(add-to-list 'auto-mode-alist '("\\.cshtml\\'" . eglot-csharp-cshtml-mode))
(add-hook 'eglot-csharp-cshtml-mode-hook #'eglot-csharp-mode)
```

`eglot-csharp-mode` starts eglot when you open a `.cs` file; `M-x eglot-csharp-mode`
does the same for one buffer. Turning it off detaches only that buffer; `M-x
eglot-shutdown` stops the server.

The `.cshtml` lines are for Razor views and need [`web-mode`](https://web-mode.org/),
installed separately; leave them out if you don't use Razor.

## Customization

| Variable | Default | Description |
|---|---|---|
| `eglot-csharp-server` | `auto` | `auto` (csharp-ls if installed, else Roslyn), `csharp-ls` or `roslyn` |
| `eglot-csharp-server-program` | `nil` | Command for that server, as a string or list; `nil` uses its usual command |
| `eglot-csharp-solution-path-override` | `nil` | The `.sln`/`.slnx` file to load when a project has more than one |

Server settings go in `eglot-workspace-configuration` (csharp-ls's under `:csharp`),
for example in a project's `.dir-locals.el`:

```elisp
((nil . ((eglot-workspace-configuration
          . (:csharp (:analyzersEnabled t :locale "en-US"))))))
```

## Known limitations

To recheck with newer eglot and csharp-ls:

- In `.cshtml` on Emacs 31 (eglot 1.24), the end tag csharp-ls adds on `>` leaves point
  after it rather than between the tags.
- On Emacs 31, csharp-ls's semantic tokens on HTML tags and attributes hide web-mode's colours.

## Development

`make ci` builds, lints and tests in Docker; see [CONTRIBUTING.md](CONTRIBUTING.md).

## AI Assistance

Written with help from `claude-sonnet-4-6`, `claude-sonnet-5` and `claude-opus-5-5`;
each source file names its models in an `Assisted-by:` line.

## License

GPL-3.0-or-later. See [LICENSE](LICENSE).
