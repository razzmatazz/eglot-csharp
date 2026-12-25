# Changelog
All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/).

## [Unreleased]

## [0.3.0] - 2026-12-25
* Add support for Microsoft's Roslyn language server; `eglot-csharp-server` picks the server, by default whichever is installed.
* With Roslyn, decompiled and source-generated code opens read-only on the same server, and navigates on from there.
* `eglot-csharp-server-program` now defaults to the chosen server's usual command, and accepts a list with arguments.
* Find servers in `~/.dotnet/tools` even when it isn't on `exec-path`.
* Test against Roslyn in CI.
* **Breaking:** removed the csharp-ls setting options except `eglot-csharp-solution-path-override`; set them in `eglot-workspace-configuration` instead.
* **Breaking:** require csharp-ls 0.30.0+; settings go in `initializationOptions`, leaving `eglot-workspace-configuration` to you.
* csharp-ls 0.30.0 needs the .NET 11 SDK installed.
* Test on Emacs 30.2 and 31.1 in CI.
* Test on Emacs master in CI, without failing the run.
* Test against csharp-ls 0.30.0 in CI, including navigation into decompiled and source-generated code and from `.cshtml` files.
* Fix `LICENSE` to hold the GPL v3 text the headers state.
* **Breaking:** `.cshtml` files are no longer claimed automatically; see README to opt in.
* Disabling `eglot-csharp-mode` in a buffer no longer stops the project's server.
* `web-mode` is now a dependency, so `eglot-csharp-cshtml-mode` always works.
* Loading eglot-csharp now loads `web-mode` too.

## [0.2.1] - 2026-10-20
* Fix settings never reaching csharp-ls when a boolean option was off. Reported by Craig Brozefsky.

## [0.2.0] - 2026-07-03
* **Breaking:** require Emacs 30.1+.
* Add `.cshtml` (Razor) support via `eglot-csharp-cshtml-mode`, sharing the `.cs` buffers' connection.
* Fix `eglot-csharp-use-metadata-uris` and `eglot-csharp-razor-support` never reaching csharp-ls.
* Add options for analyzers, formatting options, locale, solution path, log level and debug mode.
* Fix navigation inside decompiled and source-generated buffers, which are now read-only.
* Add a Docker/Eask build harness and GitHub Actions CI.

## [0.1.0] - 2026
* Initial release: csharp-ls for `csharp-mode`/`csharp-ts-mode`, with navigation into decompiled sources.
