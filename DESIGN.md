# Design

This document describes the internal mechanisms `eglot-csharp` uses to
run a C# language server under eglot: picking the server, sending its
settings, opening Roslyn's solution, sharing one connection between `.cs` and
`.cshtml` buffers, and integrating `csharp-ls`'s decompiled/generated document
support (`csharp:/` URIs). It's aimed at contributors; end users should read
[README.md](README.md).

Two servers are supported: `csharp-ls` and Microsoft's Roslyn language server
(see [plans/multiple-servers.md](plans/multiple-servers.md)). The `csharp:/`
mechanisms (1, 4 and 5 below) only ever see `csharp-ls` URIs; Roslyn returns
plain `file://` paths for decompiled sources.

Nothing happens when the package is loaded. `eglot-csharp--setup` installs the
global pieces (the `csharp:/` handler, the `eglot-path-to-uri` advice and the
`eglot-connect-hook` entry) the first time `eglot-csharp-mode` is enabled; see
[plans/inert-on-load.md](plans/inert-on-load.md).

For the historical investigation that led to the transitive-navigation
mechanism below, see [plans/transitive-metadata-navigation.md](plans/transitive-metadata-navigation.md).

## Choosing the server

`eglot-csharp--activate` registers the buffer's major mode in
`eglot-server-programs` with `eglot-csharp--contact` as its contact function.
eglot calls that function on every connection attempt, so changes to
`eglot-csharp-server` and `eglot-csharp-server-program`, including dir-local
ones, apply to the next connection. It returns `(CLASS PROGRAM ARGS...)` from
`eglot-csharp--server-command`, which looks the choice up in
`eglot-csharp--servers`; `auto` takes the first server whose program is found
on `exec-path` or in `~/.dotnet/tools`. eglot strips the leading class only
from a contact function's result, not from a literal entry that contains a
function, so the class has to come back from the function.

Each connection is an instance of `eglot-csharp--csharp-ls-server` or
`eglot-csharp--roslyn-server`, both subclasses of `eglot-csharp--server`.
Server-specific behaviour hangs off the subclass; the base class lets
`eglot-csharp--find-server` tell this package's connection apart from any
other server eglot runs for the same project.

## `.cshtml` buffers share the project's connection

eglot fixes a connection's managed major modes when it starts, so a project's
first `.cshtml` buffer, opened after its `.cs` buffers started a server (or the
other way round), would get a second server process, and edits would go to
only one of them. `eglot-csharp--activate` instead finds the project's running
`eglot-csharp--server` and, through `eglot-csharp--adopt-into`, adds the
buffer's major mode with its language ID (`"razor"` for
`eglot-csharp-cshtml-mode`, `"csharp"` otherwise) to the connection's
`eglot--languages` and turns on `eglot--managed-mode`. Only when no such
connection exists does it call `eglot-ensure`. See
[plans/cshtml-razor-support.md](plans/cshtml-razor-support.md).

Turning `eglot-csharp-mode` off sends `didClose` for the buffer and turns off
`eglot--managed-mode`, leaving the server running for the project's other
buffers.

## Background: `csharp:/` metadata URIs

When `csharp.useMetadataUris` is enabled, `csharp-ls` returns `csharp:/` URIs
(instead of ordinary `file://` URIs) for symbols that live outside the
user's own source — i.e. in compiled BCL/NuGet assemblies, or in
source-generated files:

```
csharp:/<project.csproj>/decompiled/<Symbol>.cs
csharp:/<project.csproj>/generated/<HintName>
```

These are returned from `textDocument/definition` and friends. The actual
source text for such a URI is fetched via the custom `csharp/metadata` LSP
request (see `csharp-language-server`'s
[docs/features.md](https://github.com/razzmatazz/csharp-language-server/blob/main/docs/features.md)).

Crucially, **`csharp-ls` tracks decompiled/generated documents solely by
this URI string** — not by any path on disk. Internally, the server matches
incoming request URIs against a workspace folder by checking whether the
URI starts with either the workspace folder's own URI or its
metadata-URI base (`workspaceFolder` in `Lsp/Workspace.fs`), and resolves a
specific document by parsing `(projectFilePath, symbolName)` straight out
of the URI string and looking it up in an in-memory table
(`workspaceFolderDocumentDetails` in `Lsp/WorkspaceFolder.fs`) that's
populated the first time `csharp/metadata` is called for that URI. There is
no filesystem access on the server side for these documents at all.

This has a direct consequence for the client: **any LSP request concerning
a decompiled/generated document must be addressed with the exact same
`csharp:/...` URI it was discovered with** — a `file://` URI pointing at
wherever the client happened to cache the source text is meaningless to the
server and will resolve to nothing.

## Mechanism 1: the `csharp:/` file-name-handler

Emacs (and eglot, as of ≥ 1.16) leaves URIs it doesn't recognize as
`file://` untouched, and expects `file-name-handler-alist` to be the
extension point for handling them
([bug#58790](https://debbugs.gnu.org/cgi/bugreport.cgi?bug=58790)). This is
the same mechanism [eglot-java](https://github.com/yveszoundi/eglot-java)
uses for `jdt://` URIs.

`eglot-csharp` registers `eglot-csharp--metadata-uri-handler` for any
filename matching `\`csharp:/` in `file-name-handler-alist`, from
`eglot-csharp--setup` when `eglot-csharp-mode` is first enabled. It stays
global rather than tied to the minor mode, since eglot may resolve `csharp:/`
URIs from any buffer at any time; they only come from a server the mode
started, so the handler is always in place first:

```elisp
(add-to-list 'file-name-handler-alist
             (cons "\\`csharp:/" #'eglot-csharp--metadata-uri-handler))
```

The handler is intentionally *operation-agnostic* — it ignores the
`_operation` argument (`expand-file-name`, `file-exists-p`,
`insert-file-contents`, ...) and always does the same thing: resolve the
`csharp:/...` string to a concrete on-disk cache file path (fetching and
writing it first, if necessary) and return that path.

This works because `find-file`/`find-file-noselect` always calls
`expand-file-name` on the target *first*. That call is dispatched to our
handler, which returns a plain, real path that no longer matches
`\`csharp:/`. Every subsequent file operation Emacs performs while opening
the buffer therefore bypasses the handler entirely and proceeds as normal
disk I/O against the cache file. Emacs never has to understand the
`csharp:/` scheme beyond that single dispatch.

### Cache file placement

`eglot-csharp--metadata-uri-cache-file` maps a URI to
`<project-root>/<eglot-csharp-metadata-cache-directory>/<basename>`, e.g.:

```
csharp:/.../project1.csproj/decompiled/System.Console.cs
  -> <project-root>/.cache/eglot-csharp/metadata/System.Console.cs
```

It deliberately uses `string-match` rather than `file-name-nondirectory` to
pull out the basename, so that `file-name-handler-alist` isn't triggered
recursively while parsing the `csharp:/` URI itself.

> **Known limitation:** the cache key is the URI's basename only — the
> project/assembly path components are discarded. Two distinct decompiled
> types that happen to share a basename across different projects would
> collide. Not yet addressed.

## Mechanism 2: server settings

An `eglot-initialization-options` method on `eglot-csharp--csharp-ls-server`
sends the `eglot-csharp-*` options to csharp-ls as `(:csharp (...))` in
`initialize`'s `initializationOptions`, which csharp-ls reads from 0.29.0 on.
eglot calls it in the buffer that starts the connection, so dir-local values of
the options apply.

Roslyn's method sends an empty object, which leaves Roslyn's own project
auto-loading off (see Mechanism 3). Roslyn asks for its settings through
`workspace/configuration`; eglot answers from `eglot-workspace-configuration`,
or `null`, and Roslyn's defaults apply.

Up to 0.2.x the package instead installed its own function as the global
default of `eglot-workspace-configuration`: it had to be global, because eglot
evaluates that variable in a temp buffer, where a `setq-local` is never seen.
But the variable is one slot shared with the user and other servers, so a
user's plist there was discarded, setting it after load dropped our section,
and a project's `.dir-locals.el` replaced it wholesale. The method touches no
global state; csharp-ls still pulls the user's `csharp` section after
`initialize`, and its keys win.

## Mechanism 3: opening Roslyn's solution

Roslyn loads nothing until told to. Its `--autoLoadProjects` only handles a
single `.sln`/`.slnx` at the workspace root; its fallback that collects
`*.csproj` files reports success but loads nothing in the build tested (see
the spike results in [plans/multiple-servers.md](plans/multiple-servers.md)).
So the package opens the solution itself:

1. Roslyn's `eglot-initialization-options` method, which eglot calls in the
   buffer starting the connection, works out what to open with
   `eglot-csharp--roslyn-open-notification` and stores it in the connection's
   `open-notification` slot: `solution/open` for
   `eglot-csharp-solution-path-override` if set, else for the shallowest
   `.sln`/`.slnx` under the project root, else `project/open` with every
   `.csproj` under it. The search skips hidden directories, `bin`, `obj` and
   `node_modules`. Working it out there lets a project's `.dir-locals.el` set
   the override.
2. `eglot-csharp--roslyn-open`, on `eglot-connect-hook`, sends that
   notification once the connection is up.

Roslyn doesn't recover from a project that wasn't restored before it opened:
it restores, then waits for a file-change event for
`obj/project.assets.json` that eglot never sends. The README tells users to
restore first.

## Mechanism 4: transitive navigation via the `.metadata-uri` sidecar

Mechanism 1 gets the *first* navigation into a decompiled/generated symbol
working: `xref-find-definitions` on, say, `Console.WriteLine` opens a
buffer visiting the cache file. But per the "Background" section above,
every *subsequent* LSP request for that buffer must still be addressed by
the original `csharp:/...` URI — and once the buffer is visiting a real
on-disk file, eglot has no reason to know that.

eglot computes the URI it sends to the server for a buffer via
`eglot-path-to-uri`, called from the single low-level chokepoint
`eglot--TextDocumentIdentifier`:

```elisp
(defun eglot--TextDocumentIdentifier ()
  (unless eglot--TextDocumentIdentifier-cache
    (let ((truename (file-truename (or buffer-file-name ...))))
      (setq eglot--TextDocumentIdentifier-cache
            `(,truename . (:uri ,(eglot-path-to-uri truename :truenamep t))))))
  (cdr eglot--TextDocumentIdentifier-cache))
```

Note the result is cached in the buffer-local
`eglot--TextDocumentIdentifier-cache` — but that cache is **not stable**:
`eglot--signal-textDocument/didOpen` unconditionally resets it to `nil`
right before every `didOpen`, forcing a fresh recomputation via
`eglot-path-to-uri`. (An earlier version of this mechanism tried presetting
that cache directly, mirroring `lsp-mode`'s `lsp-buffer-uri`; it didn't
stick, for exactly this reason — see
[plans/transitive-metadata-navigation.md](plans/transitive-metadata-navigation.md)
for the full account.)

Because `eglot-path-to-uri` is the one function *every* recomputation path
goes through, `eglot-csharp` instead:

1. Writes a **sidecar file** `<cache-file>.metadata-uri` next to each cache
   file, containing the original `csharp:/...` URI text, whenever
   `eglot-csharp--metadata-uri-handler` runs (whether serving a fresh fetch
   or an already-cached file, so a cache left over from an older version of
   this package without a sidecar self-heals on next access).

2. Installs `eglot-csharp--path-to-uri` as `:around` advice on
   `eglot-path-to-uri`, from `eglot-csharp--setup` when `eglot-csharp-mode`
   is first enabled (it only matters once csharp-ls is running; for any path
   without a sidecar, Roslyn's included, it defers to eglot):

   ```elisp
   (defun eglot-csharp--path-to-uri (orig-fun path &rest args)
     (or (eglot-csharp--metadata-uri-for-path path)
         (apply orig-fun path args)))

   (advice-add 'eglot-path-to-uri :around #'eglot-csharp--path-to-uri)
   ```

   `eglot-csharp--metadata-uri-for-path` looks up `path`'s `.metadata-uri`
   sidecar and returns its contents verbatim if present; otherwise the
   advice defers to eglot's normal `file://` derivation. This makes the fix
   immune to *how many times*, or from *which code path*, eglot ends up
   recomputing the identifier — every recomputation lands back on
   `eglot-path-to-uri`.

`textDocument/didOpen`/`didClose` notifications sent with these URIs are
harmless no-ops server-side: `csharp-language-server`'s
`didOpenCsharpFile`/`didCloseCsharpFile` look the document up and, finding
it typed as `DecompiledDocument`/`GeneratedDocument` rather than
`UserDocument`, take a no-op branch.

## Mechanism 5: read-only metadata buffers

`eglot-csharp--maybe-mark-metadata-buffer-read-only`, run from
`eglot-csharp--activate`, marks a buffer read-only whenever
`eglot-csharp--metadata-uri-for-path` finds a sidecar for its
`buffer-file-name`. Decompiled/generated sources have no meaningful save
target, and edits would desync the buffer's contents from the URI the
server still thinks it's serving (the server, not the client, owns the
"true" source of a decompiled/generated document).

## Summary of moving parts

| Piece | Purpose |
|---|---|
| `eglot-csharp--contact` and the server subclasses | Start the server `eglot-csharp-server` picks, re-read on every connection |
| Adoption into the running connection | Keep `.cs` and `.cshtml` buffers of one project on one server |
| `solution/open` / `project/open` from `eglot-connect-hook` | Have Roslyn load the project's solution |
| `file-name-handler-alist` entry for `\`csharp:/` | Get the *first* `find-file` on a metadata URI to open a real, cached file |
| `<cache-file>.metadata-uri` sidecar | Remember which `csharp:/...` URI a cache file was fetched from |
| `:around` advice on `eglot-path-to-uri` | Make *every* later LSP request for that buffer re-address it by the original URI, however many times eglot recomputes it |
| `eglot-initialization-options` → `csharp.useMetadataUris` | Ask the server to hand out `csharp:/` URIs in the first place |
| Read-only marking | Prevent edits that would desync the buffer from server state |
