# Plan: Make the Package Inert Until Asked

## Goal

Installing or loading eglot-csharp should change nothing until the user
enables `eglot-csharp-mode` or opts in to `.cshtml` support, and disabling
the mode in a buffer should affect only that buffer.

## Background

MELPA's `CONTRIBUTING.org` defers to the Emacs Lisp coding conventions,
which say: "Simply loading a package should not change Emacs's editing
behavior. Include a command or commands to enable and disable the
feature." The conventions call this mandatory for files with `defcustom`s,
even if it needs an incompatible change.

What `eglot-csharp.el` changes today:

| Change | When | Verdict |
|---|---|---|
| `.cshtml` → `eglot-csharp-cshtml-mode` in `auto-mode-alist` (autoloaded form, plus `eglot-csharp-enable-cshtml`'s `:set` and `:initialize`) | On install, through autoloads | Breach: opt-out, and fails to open `.cshtml` files without `web-mode` |
| `csharp:/` handler in `file-name-handler-alist` | On load | Minor: global state at load |
| `eglot-path-to-uri` advice | First `eglot-csharp-mode` enable | OK |
| `eglot-server-programs` entry | `eglot-csharp-mode` enable | OK |
| `eglot-initialization-options` method | On load, our class only | OK |

Other packages are looser: eglot-java registers its `jdt://` handler at
load, and eglot-fsharp adds to `eglot-server-programs` at load. Neither
claims a file extension on install.

## Design

### 1. Register the `csharp:/` handler on first enable

Move the `add-to-list 'file-name-handler-alist` form into
`eglot-csharp--setup`, next to the advice. This is safe: `csharp:/` URIs
come only from a server `eglot-csharp-mode` started, so the mode is on
before any such URI reaches Emacs. `add-to-list` is idempotent, as is
`advice-add`.

Edge case: a cached metadata file visited directly in a new session (e.g.
from `recentf`) doesn't go through the handler, since it's a plain
`file://` path, so it's unaffected.

### 2. Make `.cshtml` opt-in

- Drop the autoloaded `unless … add-to-list 'auto-mode-alist` form.
- Remove `eglot-csharp-enable-cshtml` and its `:set` function
  `eglot-csharp--set-enable-cshtml`.
- README: show the `auto-mode-alist` line and note it needs `web-mode`.

This partly reverts `8c96b55` (autoloaded `.cshtml`), which hasn't been
released. `eglot-csharp-enable-cshtml` itself shipped in 0.2.0, so
removing it is a breaking change.

Decision: remove `eglot-csharp-enable-cshtml` altogether (see the options
rule in [simplify-eglot-csharp.md](simplify-eglot-csharp.md)). README
documents the opt-in as the usual line for a major mode:
`(add-to-list 'auto-mode-alist '("\\.cshtml\\'" . eglot-csharp-cshtml-mode))`.
The mode stays autoloaded, so this works before the package loads.

### 3. Disabling the mode detaches only the current buffer

Today `eglot-csharp--deactivate` calls `eglot-shutdown`, which stops the
server every `.cs` and `.cshtml` buffer in the project shares, and
`ignore-errors` hides any failure. The conventions ask for a command to
enable and disable the feature; disabling it in one buffer shouldn't stop
it everywhere.

Instead, turn off eglot management in the current buffer only and leave
the server running. eglot stops the server itself when its last managed
buffer is killed, if `eglot-autoshutdown` is set; `M-x eglot-shutdown`
stops it on demand. Check what eglot 1.16+ offers for this and prefer a
public API over `eglot--managed-mode-off`.

## Steps

1. Move the handler registration into `eglot-csharp--setup`; update its
   docstring and the comment above the old form.
2. Remove `eglot-csharp-enable-cshtml` as above; update the
   `eglot-csharp-cshtml-mode` docstring.
3. Update tests: the handler is absent after `require` and present after
   enabling the mode; no `.cshtml` entry in `auto-mode-alist` after
   `require`.
4. Change `eglot-csharp--deactivate` as in step 3 of the design. Test:
   two buffers on one server (pipe-backed, as in the existing tests);
   disabling the mode in one leaves the other managed and the server
   alive.
5. README: options table default, `.cshtml` section, features list; say
   that `M-x eglot-shutdown` stops the server.
6. CHANGELOG (Unreleased), one line each:
   - "**Breaking:** `.cshtml` files are no longer claimed automatically;
     see README to opt in."
   - "Disabling `eglot-csharp-mode` in a buffer no longer stops the
     project's server."

## Verification

- `emacs -Q` with the package installed: opening a `.cshtml` file uses
  whatever mode it used before; `file-name-handler-alist` has no
  `csharp:/` entry.
- After adding the `auto-mode-alist` line and enabling the mode: `.cshtml` opens in
  `eglot-csharp-cshtml-mode`, and go-to-definition into a BCL type still
  opens decompiled source.
- With two project buffers open, disabling the mode in one leaves the
  other working.
