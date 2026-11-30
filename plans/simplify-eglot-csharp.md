# Plan: Simplify `eglot-csharp.el`

## Goal

Shorter, easier to read code, with as few customizable options as
possible. The file is 637 lines, many of them docstrings and comments,
and about 115 of them option definitions; target is around 480.

Do this after [inert-on-load.md](inert-on-load.md) and
[multiple-servers.md](multiple-servers.md), which rewrote some of the
same code.

## Customizable options

Rule: add an option only if a user asked for it, it's a convention for
this kind of package, or the package itself acts on it. None of the 12
options came from a user request (git history: they arrived in the
initial commit, the Razor commit, "Expose csharp-ls tunables" and the
Roslyn commit).

| Option | Decision |
|---|---|
| `eglot-csharp-server` | **Keep.** Convention: eglot-python-preset picks its server with one such option, and it's how users choose between csharp-ls and Roslyn. |
| `eglot-csharp-server-program` | **Keep.** Convention: eglot-java and eglot-fsharp both let users point at the server binary. |
| `eglot-csharp-solution-path-override` | **Keep.** No longer a plain pass-through: `eglot-csharp--roslyn-open-notification` uses it to pick the solution Roslyn opens, so it's the one setting that works for both servers. Still sent to csharp-ls as `solutionPathOverride`. |
| `eglot-csharp-use-metadata-uris`, `eglot-csharp-razor-support` | **Drop.** Always send `true`: the package's own features depend on them. |
| `eglot-csharp-analyzers-enabled`, `eglot-csharp-apply-formatting-options`, `eglot-csharp-locale`, `eglot-csharp-log-level`, `eglot-csharp-debug-mode` | **Drop.** Plain csharp-ls pass-throughs; users set them in `eglot-workspace-configuration` (or `.dir-locals.el`), which csharp-ls reads and which wins key by key, the same way Roslyn users already set Roslyn's. The integration test `eglot-csharp-itest-workspace-configuration-settings` shows `analyzersEnabled` takes effect when sent only that way. |
| `eglot-csharp-metadata-cache-directory` | **Drop.** Make it a `defconst`. Nobody asked to move the cache. |

Result: three options, `eglot-csharp-server`,
`eglot-csharp-server-program` and `eglot-csharp-solution-path-override`.
The csharp-ls `eglot-initialization-options` method returns
`(:csharp (:useMetadataUris t :razorSupport t))`, plus
`:solutionPathOverride` when set, so there are no `:json-false` values
left to get wrong. The Roslyn method is unchanged.

Caveat: csharp-ls 0.29.0 applies `initializationOptions` before working
out its capabilities, while workspace configuration arrives after
`initialize`. A user turning `razorSupport` off through
`eglot-workspace-configuration` may find capabilities already advertised
for Razor. Nobody has asked to turn it off, and it is untested; revisit if
someone does.

This is a breaking change: the five pass-throughs shipped in 0.2.0.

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
4. **Contact wrapper.** `eglot-csharp--contact` only calls
   `eglot-csharp--server-command`. Fold the latter's body into it, or
   register `eglot-csharp--server-command` directly with a `&rest _`
   arglist; the unit tests call `eglot-csharp--contact`.
5. **Long docstrings.** Cut `eglot-csharp--path-to-uri` (26 lines),
   `eglot-csharp--contact` (18), `eglot-csharp--adopt-into` (13),
   `eglot-csharp-cshtml-mode` (13), `eglot-csharp--metadata-uri-sidecar-file`
   (11), `eglot-csharp--metadata-uri-handler` (11),
   `eglot-csharp--language-id-for-mode` (10, simpler after item 2),
   `eglot-csharp--metadata-uri-cache-file` (10), `eglot-csharp--setup` (9),
   the `eglot-csharp--server` class (7) and `eglot-csharp--find-server`
   to 2–4 lines each: what it does, not why. Move any rationale not
   already in `DESIGN.md` there.
6. **csharp-ls-only wording.** The `eglot-csharp-mode` docstring ("via
   eglot and csharp-ls", "Registers csharp-ls"), the `defgroup` docstring
   and the Commentary still describe a csharp-ls-only package. Say "the
   chosen server", and keep csharp-ls-specific features (`csharp:/` URIs,
   Razor) marked as such.

## Steps

1. Remove the options as above; simplify the csharp-ls
   `eglot-initialization-options` and its docstring.
2. Apply code items 1–6.
3. Unit tests: replace `eglot-csharp-test-initialization-options-encode-false`
   and `-optional-settings` with one that checks the plist encodes
   through jsonrpc, with and without `solutionPathOverride`; keep
   `-leaves-workspace-configuration-alone` and the Roslyn tests; add one
   for the uniform `eglot-server-programs` entry.
4. Integration tests: `eglot-csharp-itest-settings-reach-server` and
   `-workspace-configuration-settings` let-bind removed options, which
   would then bind lexicals and do nothing. Move their settings, except
   `solutionPathOverride`, into `eglot-workspace-configuration`. Both
   need `debugMode` for `$/csharp/debugInfo`; check it takes effect when
   sent late, and if not, find another way to read the effective
   configuration. Update the file's Commentary. The Roslyn integration
   tests use only `eglot-csharp-solution-path-override` and need no
   change.
5. README: shrink the "Customization" table to the three options; rewrite
   the paragraph under it (`customize-group`, `.dir-locals.el`) into a
   short example of setting csharp-ls options through
   `eglot-workspace-configuration`; update the csharp-ls bullet under
   "Requires", which says it reads the Customization settings from
   `initializationOptions`, and the Roslyn bullet ("only
   `eglot-csharp-solution-path-override` applies to it") if it no longer
   reads as an exception; and the testing section's mention of "the
   `initializationOptions` plist".
6. DESIGN.md "Mechanism 2": the method sends a constant plus the
   solution path, not the `eglot-csharp-*` options; user settings go
   through `eglot-workspace-configuration`. Update the cache path line,
   which names `eglot-csharp-metadata-cache-directory`.
7. Commentary in `eglot-csharp.el`: drop mentions of removed options
   (with code item 6).
8. `make ci`, then both integration suites (csharp-ls and Roslyn).
9. CHANGELOG (Unreleased): fold into the existing 0.29.0 breaking line,
   which now says settings go in `initializationOptions` and would
   contradict the change, e.g. "**Breaking:** require csharp-ls 0.29.0+;
   removed the csharp-ls setting options, set them in
   `eglot-workspace-configuration` instead."

## To discuss when implementing

Suggestions from checking this plan against the code; settle each before
or during the work.

- **Solution path option.** Keeping `eglot-csharp-solution-path-override`
  is the proposal above. The alternative is to drop it and have Roslyn
  read `:csharp :solutionPathOverride` from `eglot-workspace-configuration`,
  which is fewer options but a csharp-ls-named key steering Roslyn.
- **Cache location.** The integration test plan found that a cache
  outside the project root would stop a leaked `file://` URI from
  pulling decompiled files into the project. Keep
  `.cache/eglot-csharp/metadata` under the root, or move it out (e.g.
  under `user-emacs-directory`, keyed by project)? Moving it is a
  separate CHANGELOG line.
- **`debugMode` sent late.** The integration tests need it for
  `$/csharp/debugInfo`. If csharp-ls ignores it from workspace
  configuration, either keep it in `initializationOptions` for tests
  only (e.g. a test-bound internal variable), or read the configuration
  some other way.
- **`razorSupport` sent late.** Add an integration case that turns it off
  through `eglot-workspace-configuration`, to replace the caveat's guess
  with a finding, or leave it until someone asks.
- **Docstring rationale.** Which of the cut docstring text is worth
  moving to `DESIGN.md`, and which is already there or can go.
- **CHANGELOG wording.** One folded breaking line, or a separate line for
  the removed options.

## Out of scope

- The package relies on eglot internals (`eglot--languages`,
  `eglot--servers-by-project`, `eglot--current-project`, `eglot--project`, `eglot--{}`,
  `eglot--maybe-activate-editing-mode`, `eglot--managed-mode`,
  `eglot--managed-mode-off`, `eglot--signal-textDocument/didClose`),
  which may break on eglot upgrades. Adoption across modes and detaching
  a single buffer need them; replacing them needs upstream eglot support.
- Roslyn's open work (adopting `MetadataAsSource` buffers,
  `roslyn-source-generated://` URIs), left in multiple-servers.md's
  step 4.
