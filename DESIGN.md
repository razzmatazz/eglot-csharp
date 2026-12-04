# Design

This document describes how `eglot-csharp` works inside. It's aimed at
contributors; end users should read [README.md](README.md).

The package supports two servers, csharp-ls and Roslyn. The `csharp:/`
mechanisms below are csharp-ls only; Roslyn returns plain file paths.

Loading the package changes nothing. The global pieces are installed by
`eglot-csharp--setup` the first time `eglot-csharp-mode` is turned on.

For the historical investigation that led to the transitive-navigation
mechanism below, see [plans/transitive-metadata-navigation.md](plans/transitive-metadata-navigation.md).

## Choosing the server

`eglot-csharp--contact` is registered in `eglot-server-programs` as a
function, so eglot calls it for each new connection and picks up the current
`eglot-csharp-server` and `eglot-csharp-server-program`, dir-locals included.
It returns the connection class along with the command:
`eglot-csharp--csharp-ls-server` or `eglot-csharp--roslyn-server`. Both
inherit from `eglot-csharp--server`, which is how the package finds its own
connection among others in the same project.

## `.cshtml` buffers share the project's connection

eglot would start a second server for a `.cshtml` buffer in a project whose
`.cs` buffers already have one (and the other way round). Instead,
`eglot-csharp--adopt-into` adds the buffer's mode to the running connection.
See [plans/cshtml-razor-support.md](plans/cshtml-razor-support.md).

Turning the mode off detaches only that buffer; the server keeps running.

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
`eglot-csharp--setup`. It's global, not per buffer, since eglot may resolve
`csharp:/` URIs from any buffer:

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
`<project-root>/<eglot-csharp--metadata-cache-directory>/<basename>`, e.g.:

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
sends csharp-ls the settings the package's features need, `useMetadataUris` and
`razorSupport`, plus `eglot-csharp-solution-path-override` if set, in
`initialize`'s `initializationOptions` (read from csharp-ls 0.29.0 on). Every
other setting is the user's, in `eglot-workspace-configuration`.

Roslyn gets no options. Users set its settings in
`eglot-workspace-configuration`.

Up to 0.2.x the package instead installed its own function as the global
default of `eglot-workspace-configuration`: it had to be global, because eglot
evaluates that variable in a temp buffer, where a `setq-local` is never seen.
But the variable is one slot shared with the user and other servers, so a
user's plist there was discarded, setting it after load dropped our section,
and a project's `.dir-locals.el` replaced it wholesale. The method touches no
global state; csharp-ls still pulls the user's `csharp` section after
`initialize`, and its keys win.

## Mechanism 3: opening Roslyn's solution

Roslyn's own project loading is unreliable (see
[plans/multiple-servers.md](plans/multiple-servers.md)), so the package tells
it what to open. When the connection starts, it picks
`eglot-csharp-solution-path-override`, else the shallowest `.sln`/`.slnx`,
else every `.csproj`, and sends `solution/open` or `project/open` from
`eglot-connect-hook`.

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
   is first enabled (it only matters once csharp-ls is running):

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

## Mechanism 6: Roslyn's decompiled and generated sources

Roslyn writes decompiled sources to plain files under `MetadataAsSource`,
outside the project, so eglot would start a second Roslyn for them.
`eglot-csharp--find-server` instead returns the connection eglot recorded
in `eglot--servers-by-xrefed-file` when it navigated there, and
`eglot-csharp--adopt-into` attaches the buffer to it. Its
`roslyn-source-generated://` URIs go through Mechanisms 1 and 4, fetched
with `workspace/textDocumentContent` instead of `csharp/metadata`. See
[plans/multiple-servers.md](plans/multiple-servers.md).

## Summary of moving parts

| Piece | Purpose |
|---|---|
| `eglot-csharp--contact` | Start the server `eglot-csharp-server` picks |
| `eglot-csharp--adopt-into` | Keep a project's `.cs` and `.cshtml` buffers, and Roslyn's decompiled ones, on one server |
| `solution/open` from `eglot-connect-hook` | Have Roslyn load the project |
| `file-name-handler-alist` entry for `\`csharp:/` and `roslyn-source-generated://` | Get the *first* `find-file` on a metadata URI to open a real, cached file |
| `<cache-file>.metadata-uri` sidecar | Remember which `csharp:/...` URI a cache file was fetched from |
| `:around` advice on `eglot-path-to-uri` | Make *every* later LSP request for that buffer re-address it by the original URI, however many times eglot recomputes it |
| `eglot-initialization-options` → `csharp.useMetadataUris` | Ask the server to hand out `csharp:/` URIs in the first place |
| Read-only marking | Prevent edits that would desync the buffer from server state |
