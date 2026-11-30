# Plan: Simplify `eglot-csharp.el`

## Goal

Shorter, easier to read code, with as few customizable options as
possible. The file is 533 lines, roughly 230 of them docstrings and
comments, and 113 of them option definitions; target is around 350.

Do this after [inert-on-load.md](inert-on-load.md), which rewrites some of
the same code.

## Customizable options

Rule: add an option only if a user asked for it or it's a convention for
this kind of package. None of the 11 options came from a user request (git
history: they arrived in the initial commit, the Razor commit and "Expose
csharp-ls tunables"), so only conventions survive.

| Option | Decision |
|---|---|
| `eglot-csharp-server-program` | **Keep.** Convention: eglot-java and eglot-fsharp both let users point at the server binary. |
| `eglot-csharp-use-metadata-uris`, `eglot-csharp-razor-support` | **Drop.** Always send `true`: the package's own features depend on them. |
| `eglot-csharp-analyzers-enabled`, `eglot-csharp-apply-formatting-options`, `eglot-csharp-locale`, `eglot-csharp-solution-path-override`, `eglot-csharp-log-level`, `eglot-csharp-debug-mode` | **Drop.** Plain pass-throughs; users set them in `eglot-workspace-configuration` (or `.dir-locals.el`), which csharp-ls reads and which wins key by key. That's how every setting reached csharp-ls before 0.29.0, so it's known to work. |
| `eglot-csharp-metadata-cache-directory` | **Drop.** Make it a `defconst`. Nobody asked to move the cache. |
| `eglot-csharp-enable-cshtml` | **Drop**, see [inert-on-load.md](inert-on-load.md): `.cshtml` opt-in becomes a documented `auto-mode-alist` line. |

Result: one option, `eglot-csharp-server-program`.
`eglot-initialization-options` returns a constant,
`(:csharp (:useMetadataUris t :razorSupport t))`, so there are no
`:json-false` values left to get wrong.

Caveat: csharp-ls 0.29.0 applies `initializationOptions` before working
out its capabilities, while workspace configuration arrives after
`initialize`. A user turning `razorSupport` off through
`eglot-workspace-configuration` may find capabilities already advertised
for Razor. Nobody has asked to turn it off; revisit if someone does. The
integration test in [csharp-ls-integration-test.md](csharp-ls-integration-test.md)
can check which settings take effect when sent late.

This is a breaking change: the six pass-throughs shipped in 0.2.0.

## Code

1. **Duplicate sidecar read.** `eglot-csharp--metadata-uri-handler`
   re-reads the sidecar by hand, without `string-trim`. Use
   `(equal uri (eglot-csharp--metadata-uri-for-path cache-file))`.
2. **Mode registration.** In `eglot-csharp--activate`, drop the `if` on
   `eglot-csharp-cshtml-mode` and always register
   `(MODE :language-id ID)`, with ID from
   `eglot-csharp--language-id-for-mode`.
3. **Stale comment.** Remove the "csharp-ls's settings go in
   `initializationOptions`" comment in `eglot-csharp--activate`, left over
   from the move.
4. **Long docstrings.** Cut `eglot-csharp--path-to-uri` (27 lines),
   `eglot-csharp--contact` (16), `eglot-csharp--adopt-into` (13),
   `eglot-csharp--metadata-uri-sidecar-file` (11) and
   `eglot-csharp--find-server` to 2–4 lines each: what it does, not why.
   Move any rationale not already in `DESIGN.md` there.

## Steps

1. Remove the options as above; simplify `eglot-initialization-options`
   and its docstring.
2. Apply code items 1–4.
3. Tests: replace the three initialization-options tests with one that
   checks the constant plist encodes through jsonrpc; add one for the
   uniform `eglot-server-programs` entry.
4. README: shrink the "Customization" table to `eglot-csharp-server-program`;
   add a short example of setting csharp-ls options through
   `eglot-workspace-configuration`; update the "Requires" paragraph, which
   says settings are read from `initializationOptions`.
5. Commentary in `eglot-csharp.el`: drop mentions of removed options.
6. `make ci`.
7. CHANGELOG (Unreleased), one line: "**Breaking:** removed the csharp-ls
   setting options; set them in `eglot-workspace-configuration` instead."
   Fold it into the existing 0.29.0 breaking line if that reads better.

## Out of scope

- The package relies on eglot internals (`eglot--languages`,
  `eglot--servers-by-project`, `eglot--current-project`,
  `eglot--maybe-activate-editing-mode`), which may break on eglot
  upgrades. The cross-mode adoption needs them; replacing them needs
  upstream eglot support.
- Shutdown on disable: see [inert-on-load.md](inert-on-load.md).
