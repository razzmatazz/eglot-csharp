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

Roslyn's quirks, per roslyn.nvim, lsp-mode's `csharp-roslyn` client and
the tool's NuGet page:

- It doesn't open a solution by itself. The client either passes
  `--autoLoadProjects`, or sends a `solution/open` (or `project/open`)
  notification after `initialize`.
- It reports diagnostics by pull (`textDocument/diagnostic`). Eglot
  supports pull diagnostics from 1.20 (January 2026). Emacs 31.1 bundles
  1.24; Emacs 30's bundled eglot is older, so Emacs 30 users would need
  eglot from GNU ELPA.
- It reads settings through `workspace/configuration`, with section names
  like `csharp|inlay_hints` instead of a `:csharp` plist.
- Source-generated files come back as `roslyn-source-generated://` URIs,
  fetched with a custom request. Decompiled metadata may come back as
  plain `file://` paths in a temp directory.
- It sends custom notifications, such as
  `workspace/projectInitializationComplete` and a request to restore
  projects.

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
  --stdio --autoLoadProjects`. A string the user already set keeps working.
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
  needs them: opening the solution, if `--autoLoadProjects` turns out not
  to be enough, and its custom notifications.

### Navigation

- The `csharp:/` handler and the `eglot-path-to-uri` advice only ever see
  csharp-ls URIs. They stay as they are.
- For Roslyn, find out what go-to-definition into the BCL and into source
  generators actually returns. If it's `roslyn-source-generated://`, add a
  second file-name handler on the same pattern as `csharp:/`.

### Razor

`eglot-csharp-cshtml-mode` stays csharp-ls only at first. Roslyn's Razor
support needs extra Razor DLLs and settings; that's a separate plan.

### OmniSharp

Leave it out. Eglot already supports it, and it's no longer where
Microsoft's work is going. If a user asks for it, it can be a third
`choice` that adds no server-specific code.

## Steps

1. Spike in the Docker image: install `roslyn-language-server`, run it
   from eglot on a sample solution, and record what loading, diagnostics,
   go-to-definition into the BCL and source-generated files actually do.
   Confirm or correct the "Background" section.
2. Add `eglot-csharp-server` and the class split. csharp-ls behavior must
   not change, and ERT tests must check that.
3. Add the Roslyn contact and whatever step 1 showed it needs.
4. Extend the integration test to Roslyn, if the image can hold both
   servers without getting too slow.
5. README (a sentence or two on choosing a server), docstrings,
   CHANGELOG.

## Open questions

- Is `--autoLoadProjects` reliable enough on its own, or do we also need
  `solution/open` (using `eglot-csharp-solution-path-override`)?
- Should the minimum Emacs version stay 30.1, with a note that Roslyn
  needs eglot ≥ 1.20 from ELPA?
- When `auto` starts Roslyn, should eglot report which server it picked,
  for example in the mode line or a message, since the settings that
  apply differ between the two?
