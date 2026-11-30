# Plan: Support More Than One C# Language Server

## Goal

Let the user pick which C# server `eglot-csharp-mode` starts, with
csharp-ls staying the default. The first addition is Microsoft's Roslyn
language server, the one VS Code's C# extension uses.

## Background

### The servers

| Server | State | What it would take here |
|---|---|---|
| **csharp-ls** (current) | Active; what this package is built around | Nothing new |
| **Roslyn LSP** (`Microsoft.CodeAnalysis.LanguageServer`) | Microsoft's server, behind VS Code's C# extension and C# Dev Kit. It now ships as a .NET tool: `dotnet tool install -g roslyn-language-server --prerelease`, prerelease builds only | A launcher, a solution-loading step, its own settings, and handling for its non-`file://` URIs |
| **OmniSharp** (`omnisharp-roslyn`, `-lsp`) | Widely described as maintenance mode; VS Code dropped it as the default | Eglot already lists it in `eglot-server-programs`, so users get it without this package |
| **rzls** (Razor) | Being folded into Roslyn ("cohosting") | Only as part of Roslyn, later |

### Roslyn spike results

Run on 2026-11-30 in the Dockerfile's `roslyn` stage: Emacs 31.1 (eglot
1.24.31), `roslyn-language-server` 5.12.0-1.26426.8, on the
`test/fixtures/hello` Razor Pages app (`net10.0`), with a
`[GeneratedRegex]` file added. Roslyn's source at
[dotnet/roslyn](https://github.com/dotnet/roslyn)
`src/LanguageServer` confirmed the details below.

Startup:

- `roslyn-language-server --stdio` is a thin client. It starts a shared
  background server (a "daemon") that stays up for 900 seconds after its
  last client disconnects. The server's own errors don't reach the
  client's stderr, so eglot's stderr buffer stays empty.
- The tool targets .NET 10 and runs on the .NET 11 runtime by rolling
  forward, so the integration image needs no second runtime.

Loading a solution:

- `--autoLoadProjects` (or `initializationOptions.autoLoadProjects`, a
  maximum project count where 0 means off) works as follows:
  1. It uses `dotnet.defaultSolution` from `.vscode/settings.json` if
     there is one (`"disable"` turns loading off).
  2. Otherwise, if the workspace root holds exactly one `.sln`/`.slnx`, it
     opens that solution. This works: the fixture loaded in about 2 s,
     followed by `workspace/projectInitializationComplete`.
  3. Otherwise it collects every `*.csproj` under the root. This branch is
     broken in this build: it logs "Discovered 1 projects", reports
     "Loaded 1 project(s)", and loads nothing. No
     `projectInitializationComplete` follows, and files fall back to
     Roslyn's loose-file project (`net11.0`, no ASP.NET references).
     Seen with the solution in `src/` and with two solutions at the root.
- Sending `solution/open` (`{solution: uri}`) or `project/open`
  (`{projects: [uri...]}`) ourselves after `initialized` works in those
  layouts: the project loads and `projectInitializationComplete` arrives.
- **An unrestored project doesn't recover.** Roslyn runs `dotnet restore`
  itself, then waits for a `workspace/didChangeWatchedFiles` event for
  `obj/project.assets.json` before reloading. Eglot never sends one,
  probably because `obj/` didn't exist when the watch was registered. The
  project then stays without references: no diagnostics, no hover, no
  definitions. A project that was already restored or built works.
  csharp-ls doesn't have this problem.

Features, on a project that has already been restored:

- **Diagnostics** come only by pull (`textDocument/diagnostic`), and
  eglot 1.24 handles them: `CS0029` and an `IDE0059` analyzer hint
  arrived 0.7 s after the edit. Eglot supports pull diagnostics from 1.20
  (January 2026). Emacs 30's bundled eglot is older; it remains untested
  here.
- **Settings:** Roslyn asks for dozens of settings through
  `workspace/configuration`, named like
  `csharp|completion.dotnet_show_name_completion_suggestions` or
  `navigation.dotnet_navigate_to_decompiled_sources`. Eglot answers
  `null` for each, and Roslyn's defaults, decompiled sources included,
  apply. Users can set any of them in `eglot-workspace-configuration`,
  e.g. `(:navigation (:dotnet_navigate_to_decompiled_sources t))`. We
  don't need to send any.
- **Go-to-definition into the BCL/NuGet** returns plain `file://` paths
  under `$TMPDIR/MetadataAsSource/...` (e.g. `Console.cs`,
  `WebApplication.cs`, `PageModel.cs`), so no URI handler is needed. But
  the files sit outside the project, so visiting one makes eglot start a
  second, empty Roslyn. Navigating on from there finds nothing.
- **Source-generated code:** go-to-implementation on a
  `[GeneratedRegex]` method returns
  `roslyn-source-generated://<guid>/RegexGenerator.g.cs?documentId=...`.
  Its text comes from LSP 3.18's standard `workspace/textDocumentContent`
  (`{uri}` → `{text}`); there's no `sourceGeneratedDocument/_roslyn_getText`.
- **Razor:** the tool ships Roslyn's Razor extension, and the log shows
  "Razor extension startup finished" and a Razor cohost registration.
  `.cshtml` with Roslyn remains untested.
- Other server→client traffic: `client/registerCapability` (file
  watchers), `window/workDoneProgress/create` with `$/progress`, and
  `workspace/semanticTokens/refresh`. Eglot handles all of them already.

### How other eglot packages offer a choice

- **Eglot itself:** `eglot-alternatives` in `eglot-server-programs`
  prompts for one of the installed servers when it finds more than one.
  That's how eglot offers OmniSharp or csharp-ls today. It works for
  servers that need nothing beyond a command line, which isn't true of
  either of ours.
- **eglot-python-preset:** one `defcustom`,
  `eglot-python-preset-lsp-server`, set to a symbol (`ty`,
  `basedpyright`, `pyrefly`, ...). The package builds the matching
  contact and settings from it. That's the closest match for this plan.
- **lsp-mode:** registers every C# client and picks one by priority, and
  the user turns others off with `lsp-disabled-clients`. That depends on
  lsp-mode's client registry, which eglot doesn't have.

## Design

### Customization

- New `eglot-csharp-server`, a `choice` of `auto` (default), `csharp-ls`
  and `roslyn`. It's safe as a file-local variable when it holds one of
  those symbols, so a project can pick its server in `.dir-locals.el`.
- `auto` starts the first server it finds installed, checking csharp-ls
  first and Roslyn second, so someone with only Roslyn installed gets it
  without setting anything. It looks on `exec-path` and in
  `~/.dotnet/tools`, where `dotnet tool install -g` puts both. That
  folder is often missing from a macOS GUI Emacs's `PATH`. With neither
  found, the error names both servers and how to install them.
- The choice is made each time a connection starts. Buffers that join a
  running connection use that connection's server, so `.cs` and `.cshtml`
  buffers in one project never end up on different servers.
- `eglot-csharp-server-program` becomes "the command for the chosen
  server", either a string or a list of strings. It defaults to nil, which
  means each server's usual command: `csharp-ls`, or `roslyn-language-server
  --stdio`. A string the user already set keeps working.
  With `auto`, a command set here is taken to be csharp-ls, as it is today.
- The existing settings (`eglot-csharp-razor-support`,
  `eglot-csharp-analyzers-enabled`, ...) remain csharp-ls settings. Their
  docstrings say so. Roslyn users configure it through
  `eglot-workspace-configuration` for now. We add our own settings for
  Roslyn only after we know which ones people need.

### Server classes

- `eglot-csharp--server` stays the base class, so
  `eglot-csharp--find-server` and buffer adoption keep working unchanged.
- Two subclasses, `eglot-csharp--csharp-ls-server` and
  `eglot-csharp--roslyn-server`. `eglot-csharp--contact` returns whichever
  class `eglot-csharp-server` picks.
- The current `eglot-initialization-options` method moves to the csharp-ls
  subclass. The Roslyn subclass gets its own methods only where Roslyn
  needs them, listed below.

### Loading the solution (Roslyn)

Leave `--autoLoadProjects` off and open the solution ourselves once the
connection is up (from `eglot-connect-hook`, or an
`eglot-initialized` hook on the class):

1. `eglot-csharp-solution-path-override` if set;
2. otherwise the single `.sln`/`.slnx` at the project root, then the
   one found below it, choosing the one closest to the root;
3. otherwise `project/open` with every `.csproj` under the root.

The existing setting thereby works for both servers, and loading doesn't
depend on Roslyn's broken project-discovery branch. Wait for
`workspace/projectInitializationComplete` before reporting "loaded",
e.g. in a message.

Unrestored projects: send `workspace/didChangeWatchedFiles` for each
project's `obj/project.assets.json` ourselves when Roslyn's "Restore
complete" progress ends. Otherwise, document "run `dotnet restore` once"
as a limitation.

### Navigation

- The `csharp:/` handler and the `eglot-path-to-uri` advice only ever see
  csharp-ls URIs. They stay as they are.
- Decompiled sources are plain files under `MetadataAsSource`. Buffers
  visiting them adopt into the Roslyn connection that returned them, as
  `.cshtml` buffers already do, instead of starting a second server. The
  connection's process ID (`_roslyn_processId` in the `initialize`
  reply) or simply "the last Roslyn server that navigated there" can
  pair them up.
- `roslyn-source-generated://` URIs get a second file-name handler on the
  `csharp:/` pattern. It fetches the text with
  `workspace/textDocumentContent` and caches it read-only.

### Razor

`eglot-csharp-cshtml-mode` stays csharp-ls only at first. The Roslyn tool
ships its Razor extension and starts Razor cohosting, so `.cshtml` might
work without extra DLLs. Trying it is a separate plan.

### OmniSharp

Leave it out. Eglot already supports it, and it's no longer where
Microsoft's work is going. If a user asks for it, it can be a third
`choice` that adds no server-specific code.

## Steps

1. ~~Spike in the Docker image.~~ Done; see "Roslyn spike results". The
   Dockerfile's `roslyn` stage holds the pinned server.
2. ~~Add `eglot-csharp-server` and the class split.~~ Done.
3. ~~Add the Roslyn contact and solution loading.~~ Done.
4. Adopt `MetadataAsSource` buffers into their Roslyn connection, and add
   the `roslyn-source-generated://` handler.
5. ~~Extend the integration test to Roslyn.~~ Done:
   `test/eglot-csharp-roslyn-integration-tests.el` (`make roslyn-image
   integration-roslyn`), sharing `test/eglot-csharp-itest-common.el` with
   the csharp-ls tests. Step 4 adds its cases there.
6. ~~README, docstrings and CHANGELOG.~~ Done for steps 2–3; update the
   README's Roslyn limitations after step 4.

## Open questions

- Should the minimum Emacs version stay 30.1, with a note that Roslyn
  needs eglot ≥ 1.20 from ELPA? Emacs 30.2 with Roslyn hasn't been tried.
- Unrestored projects: send the file-change event ourselves, or document
  `dotnet restore`? Does eglot fail to watch `obj/` because it doesn't
  exist yet, and is that worth reporting upstream?
- Is the broken `*.csproj` auto-load branch a known Roslyn bug, or
  specific to this build? Worth an issue on dotnet/roslyn once we have a
  minimal reproduction.
- When `auto` starts Roslyn, should eglot report which server it picked,
  for example in the mode line or a message, since the settings that
  apply differ between the two?
