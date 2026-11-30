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
released. In 0.2.0 and 0.2.1 the `.cshtml` entry was added at load, not
on install, and `eglot-csharp-cshtml-mode` wasn't autoloaded.
`eglot-csharp-enable-cshtml` itself shipped in 0.2.0, so removing it is a
breaking change. A user who still sets it just sets an unused variable,
which is harmless.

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
the server running:

```elisp
(when eglot--managed-mode
  (eglot--signal-textDocument/didClose)
  (eglot--managed-mode-off))
```

- **Send `didClose` first.** Turning off `eglot--managed-mode` doesn't send
  it; eglot only sends it from `kill-buffer-hook` and `before-revert-hook`.
  Without it, csharp-ls keeps the document open with the last content it
  got, and the buffer's later edits never reach it.
- **No public API.** eglot (checked 1.24.31, Emacs 31.1; both functions
  also exist in Emacs 30.2's) has no public way to detach one
  buffer, so use the internals above. This file already relies on
  `eglot--languages`, `eglot--servers-by-project` and
  `eglot--maybe-activate-editing-mode`.
- **Autoshutdown.** With `eglot-autoshutdown` set, eglot stops the server
  as soon as no buffer is managed, so disabling the mode in the last
  buffer still stops it. `M-x eglot-shutdown` stops it on demand.
- **Re-attachment.** A revert or major-mode change runs
  `eglot--maybe-activate-editing-mode` from `after-change-major-mode-hook`,
  which re-attaches the buffer to a running server for its mode whatever
  `eglot-csharp-mode` says. Accept this; it's eglot's normal behaviour.
- **Pending `eglot-ensure`.** If the server hasn't started yet,
  `eglot-ensure`'s deferred connect is a local closure on
  `post-command-hook` that can't be removed. Disabling in the same command
  is rare enough to ignore.

## Steps

Run the integration suite (`make integration`) before step 1 for a
baseline, and after each of steps 1–3.

1. Move the handler registration into `eglot-csharp--setup`; update its
   docstring, the comment above the old form, and the "see the
   installation form below" reference in
   `eglot-csharp--metadata-uri-handler`'s docstring. Unit test: the
   handler is absent after `require` and present after calling
   `eglot-csharp--setup` (enabling the mode would call `eglot-ensure`).
2. Remove `eglot-csharp-enable-cshtml` as above; update the
   `eglot-csharp-cshtml-mode` docstring. The integration test
   `eglot-csharp-itest-cshtml-shares-connection` relies on the autoloaded
   entry, so `eglot-csharp-itest--with-fixture` must add the
   `auto-mode-alist` line itself, as a user would. A unit test for "no
   `.cshtml` entry" can't use `require`, which never runs autoload
   cookies: generate the autoloads into a temp file with
   `loaddefs-generate` and check that, or skip it.
3. Change `eglot-csharp--deactivate` as in step 3 of the design and fix
   its docstring. Integration test: two buffers on one server; disabling
   the mode in one leaves the other managed and the server alive, and
   `didClose` is sent for the first (record it by advising
   `jsonrpc-notify`, not by reading the events buffer).
4. README: line 120's "automatically associated", the opt-out paragraph
   (lines 134–135) and the options-table row; show the `auto-mode-alist`
   line and note it needs `web-mode`; say that `M-x eglot-shutdown` stops
   the server, and that with `eglot-autoshutdown` disabling the mode in
   the last buffer stops it. Commentary in `eglot-csharp.el`: reword
   lines 38–41, which are still true, to say `.cshtml` needs opting in,
   and fix Usage, which says `(require 'eglot-csharp)` alone activates
   the mode "via the mode hook" though nothing adds that hook.
5. CHANGELOG (Unreleased), one line each:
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
  other working, and the events buffer shows `didClose` for the first.
