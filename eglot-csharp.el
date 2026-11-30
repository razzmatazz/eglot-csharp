;;; eglot-csharp.el --- C# extension for the eglot LSP client  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Saulius Menkevičius

;; Version: 0.2.1
;; Author: Saulius Menkevičius <sauliusmenkevicius@fastmail.com>
;; Assisted-by: Claude:claude-sonnet-4-6
;; Assisted-by: Claude:claude-sonnet-5
;; Assisted-by: Claude:claude-opus-5-5
;; Maintainer: Saulius Menkevičius <sauliusmenkevicius@fastmail.com>
;; URL: https://github.com/razzmatazz/eglot-csharp
;; Keywords: convenience, languages, csharp, dotnet
;; Package-Requires: ((emacs "30.1") (eglot "1.16") (jsonrpc "1.0.0"))

;; This file is NOT part of GNU Emacs.

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; C# extension for the eglot LSP client, built around csharp-language-server
;; (csharp-ls): https://github.com/razzmatazz/csharp-language-server
;;
;; Key features:
;;
;;   - Registers csharp-ls as the eglot server for csharp-mode / csharp-ts-mode
;;   - Registers csharp-ls for `.cshtml' (Razor) files too, via a thin
;;     `web-mode'-derived `eglot-csharp-cshtml-mode', sharing the same
;;     connection as a project's .cs buffers rather than starting a second,
;;     redundant csharp-ls process (`.cshtml' files need an
;;     `auto-mode-alist' entry to use it; see the README)
;;   - Enables `useMetadataUris' so that go-to-definition, go-to-implementation,
;;     and find-references all navigate into decompiled BCL/NuGet sources
;;   - Enables `razorSupport' so that `.cshtml' documents get diagnostics,
;;     hover, completion, and navigation from csharp-ls
;;   - Handles `csharp:/' URIs returned by csharp-ls by fetching the decompiled
;;     source via `csharp/metadata' and caching it to disk as a regular file
;;
;; csharp-ls receives its settings through `initializationOptions', which
;; it reads from 0.29.0 on; older versions ignore them.
;;
;; The `csharp:/' URI handler is modeled after eglot-java's `jdt://' handler:
;; https://github.com/yveszoundi/eglot-java/blob/main/eglot-java.el
;; Both write decompiled source to a per-project cache directory and return
;; the on-disk path so Emacs opens it as a normal file.
;;
;; Usage:
;;
;;   (add-hook 'csharp-mode-hook #'eglot-csharp-mode)
;;   (add-hook 'csharp-ts-mode-hook #'eglot-csharp-mode)
;;
;;   Then open any .cs file in a project that has a .sln or .csproj.
;;   Loading the package alone changes nothing.
;;
;; Or activate manually:
;;
;;   M-x eglot-csharp-mode
;;
;; Sample minimal configuration (use-package):
;;
;;   (use-package eglot-csharp
;;     :hook ((csharp-mode csharp-ts-mode) . eglot-csharp-mode))

;;; Code:

(require 'eglot)
(require 'jsonrpc)
(require 'project)
(require 'seq)
(require 'subr-x)
(require 'cl-lib)
(require 'eieio)

;;; Customization

(defgroup eglot-csharp nil
  "C# language support for eglot via csharp-language-server."
  :prefix "eglot-csharp-"
  :group 'eglot
  :link '(url-link :tag "GitHub" "https://github.com/razzmatazz/eglot-csharp")
  :link '(url-link :tag "csharp-ls" "https://github.com/razzmatazz/csharp-language-server"))

(defcustom eglot-csharp-server 'auto
  "Which C# language server `eglot-csharp-mode' starts.

`auto' starts the first one installed, trying csharp-ls, then Roslyn,
on the variable `exec-path' and in \"~/.dotnet/tools\".  `csharp-ls' is
csharp-language-server; `roslyn' is Microsoft's Roslyn language server
\(`dotnet tool install -g roslyn-language-server --prerelease').

Read when a connection starts, so a project can pick its server in
`.dir-locals.el'."
  :type '(choice (const :tag "First one installed" auto)
                 (const :tag "csharp-ls" csharp-ls)
                 (const :tag "Roslyn" roslyn))
  :safe (lambda (value) (memq value '(auto csharp-ls roslyn)))
  :group 'eglot-csharp)

(defcustom eglot-csharp-server-program nil
  "Command that starts the server `eglot-csharp-server' picks.

A program name or path, or a list of the program and its arguments.
Nil runs that server's usual command.  With `eglot-csharp-server' set
to `auto', a command given here is taken to be csharp-ls."
  :type '(choice (const :tag "The server's usual command" nil)
                 (string :tag "Program")
                 (repeat :tag "Program and arguments" string))
  :group 'eglot-csharp)

(defcustom eglot-csharp-use-metadata-uris t
  "When non-nil, ask csharp-ls to return `csharp:/' URIs for metadata symbols.
This enables go-to-definition, go-to-implementation, and find-references to
navigate into decompiled BCL and NuGet sources.  Requires csharp-ls ≥ 0.21."
  :type 'boolean
  :group 'eglot-csharp)

(defcustom eglot-csharp-metadata-cache-directory ".cache/eglot-csharp/metadata"
  "Directory for caching decompiled source files, relative to the project root.
Each decompiled file is cached here as a plain .cs file so Emacs can open it
without special handling on subsequent visits."
  :type 'string
  :group 'eglot-csharp)

(defcustom eglot-csharp-razor-support t
  "Enable csharp-ls's Razor (`.cshtml') document support.

When non-nil, ask csharp-ls to enable Razor (`.cshtml') document support
via the `csharp.razorSupport' setting.  Requires csharp-ls with Razor
support (see csharp-ls's docs/features.md)."
  :type 'boolean
  :group 'eglot-csharp)

(defcustom eglot-csharp-analyzers-enabled nil
  "Enable csharp-ls's Roslyn analyzers as part of diagnostics.

When non-nil, ask csharp-ls to run Roslyn analyzers (e.g. IDE style rules,
third-party NuGet analyzers) as part of diagnostics via the
`csharp.analyzersEnabled' setting.  Increases diagnostic latency and CPU
usage; csharp-ls itself defaults this setting to `false'."
  :type 'boolean
  :group 'eglot-csharp)

(defcustom eglot-csharp-apply-formatting-options nil
  "Ask csharp-ls to use client-supplied formatting options.

When non-nil, ask csharp-ls to use formatting options supplied by the
client (which may override `.editorconfig' values) via the
`csharp.applyFormattingOptions' setting.  csharp-ls itself defaults this
setting to `false'."
  :type 'boolean
  :group 'eglot-csharp)

(defcustom eglot-csharp-locale nil
  "Locale to ask csharp-ls to use for diagnostics/messages.

Nil leaves it unset (csharp-ls then follows `DOTNET_CLI_UI_LANGUAGE' or the
system locale).  Set via the `csharp.locale' setting, e.g. \"en-US\" or
\"de\"."
  :type '(choice (const :tag "Unset (csharp-ls default)" nil) string)
  :group 'eglot-csharp)

(defcustom eglot-csharp-solution-path-override nil
  "Path to a specific `.sln'/`.slnx' file to ask csharp-ls to load.

Nil lets csharp-ls pick automatically.  Useful when a workspace contains
more than one solution file.  Set via the `csharp.solutionPathOverride'
setting."
  :type '(choice (const :tag "Unset (csharp-ls default)" nil) file)
  :group 'eglot-csharp)

(defcustom eglot-csharp-log-level nil
  "Log level to ask csharp-ls to use for `$/logTrace' output.

Nil leaves it unset (csharp-ls then defaults to \"info\").  Set via the
`csharp.logLevel' setting; one of \"trace\", \"debug\", \"info\",
\"warning\", \"error\"."
  :type '(choice (const :tag "Unset (csharp-ls default: info)" nil)
                 (const "trace") (const "debug") (const "info")
                 (const "warning") (const "error"))
  :group 'eglot-csharp)

(defcustom eglot-csharp-debug-mode nil
  "Ask csharp-ls to log periodic request-queue statistics (debug mode).

When non-nil, enables this via the `csharp.debug.debugMode' setting.
csharp-ls itself defaults this setting to `false'."
  :type 'boolean
  :group 'eglot-csharp)

;;; Server class

(defclass eglot-csharp--server (eglot-lsp-server) ()
  "`eglot-lsp-server' subclass identifying this package's own connections.

Tags connections started by `eglot-csharp-mode', whichever server they
run and whichever major mode(s) they currently manage.  Lets
`eglot-csharp--find-server' distinguish \"our\" server from any other,
unrelated LSP server that might be registered for the same project (e.g. an
HTML/CSS language server also managing `web-mode' buffers).")

(defclass eglot-csharp--csharp-ls-server (eglot-csharp--server) ()
  "A connection to csharp-ls.")

(defclass eglot-csharp--roslyn-server (eglot-csharp--server)
  ((open-notification
    :initform nil
    :accessor eglot-csharp--open-notification
    :documentation "(METHOD . PARAMS) that opens the project's solution."))
  "A connection to Microsoft's Roslyn language server.")

(defconst eglot-csharp--servers
  '((csharp-ls eglot-csharp--csharp-ls-server "csharp-ls")
    (roslyn eglot-csharp--roslyn-server "roslyn-language-server" "--stdio"))
  "The servers `eglot-csharp-server' can pick, in `auto' order.
Each entry is (NAME CLASS PROGRAM ARGS...): the connection class and the
server's usual command.")

;;; Internal helpers

(defun eglot-csharp--metadata-uri-cache-file (uri)
  "Return the cache file path for a `csharp:/' URI.

Example:
  csharp:/.../project1.csproj/decompiled/System.Console.cs
  -> <project-root>/.cache/eglot-csharp/metadata/System.Console.cs

Uses `string-match' rather than `file-name-nondirectory' to extract the
basename, so that `file-name-handler-alist' is not triggered recursively
on the `csharp:/' URI itself.  This mirrors how eglot-java parses `jdt://'
URIs with `string-match' rather than path functions."
  (let* ((proj-root (project-root (project-current t)))
         (cache-dir (expand-file-name eglot-csharp-metadata-cache-directory
                                      proj-root))
         (basename  (and (string-match "/\\([^/]+\\)\\'" uri)
                         (match-string 1 uri))))
    (expand-file-name basename cache-dir)))

(defun eglot-csharp--find-server ()
  "Return the active `eglot-csharp--server' for the current project, or nil.

Filters by the `eglot-csharp--server' class (see above) so that, if some
other unrelated LSP server also happens to be registered for the current
project (e.g. a JSON or HTML language server), it isn't mistaken for the
csharp-ls connection this package manages."
  (when-let* ((project (eglot--current-project))
              (servers (gethash project eglot--servers-by-project)))
    (cl-find-if (lambda (s) (cl-typep s 'eglot-csharp--server)) servers)))

(defun eglot-csharp--metadata-uri-sidecar-file (cache-file)
  "Return the sidecar file path recording CACHE-FILE's originating URI.

csharp-ls tracks decompiled/generated documents purely by their `csharp:/'
URI (see `csharp/metadata'); it has no notion of the on-disk cache file
eglot-csharp writes them to.  We record the original URI here so that LSP
requests concerning CACHE-FILE can later be addressed using that URI again
\(see `eglot-csharp--path-to-uri'), instead of a meaningless `file://' URI
derived from CACHE-FILE.  This mirrors `lsp-csharp--cls-before-file-open'
in lsp-mode's csharp-ls client, which uses the same `.metadata-uri' sidecar
convention."
  (concat cache-file ".metadata-uri"))

(defun eglot-csharp--metadata-uri-for-path (path)
  "Return the metadata URI PATH was cached from, or nil.

Looks up the `.metadata-uri' sidecar written by
`eglot-csharp--metadata-uri-handler' next to PATH (see
`eglot-csharp--metadata-uri-sidecar-file').  Returns nil for ordinary
project files, which have no such sidecar."
  (let ((sidecar (eglot-csharp--metadata-uri-sidecar-file path)))
    (when (file-readable-p sidecar)
      (string-trim
       (with-temp-buffer
         (insert-file-contents sidecar)
         (buffer-string))))))

;;; `csharp:/' URI handler

(defun eglot-csharp--metadata-uri-handler (_operation &rest args)
  "Handle file operations for `csharp:/' URIs.

Fetches decompiled source via the `csharp/metadata' LSP extension method,
writes it to a per-project cache file, and returns that file path so Emacs
opens it as a normal file.  ARGS' car is the `csharp:/' URI itself; the
rest, like _OPERATION, are ignored — this handler always does the same
thing regardless of which `file-name-handler-alist' operation dispatched
to it (see `eglot-csharp--setup' for why).

Modeled after eglot-java's `eglot-java--jdt-uri-handler':
https://github.com/yveszoundi/eglot-java/blob/main/eglot-java.el"
  (let* ((uri        (car args))
         (cache-file (eglot-csharp--metadata-uri-cache-file uri))
         (sidecar    (eglot-csharp--metadata-uri-sidecar-file cache-file)))
    (unless (file-readable-p cache-file)
      (let* ((server   (or (eglot-csharp--find-server)
                           (user-error
                            "Eglot-csharp: no active server for %s" uri)))
             (response (jsonrpc-request server
                         :csharp/metadata
                         `(:textDocument (:uri ,uri))))
             (source   (or (plist-get response :source)
                           (user-error
                            "Eglot-csharp: csharp/metadata returned no source for %s" uri))))
        (make-directory (file-name-directory cache-file) t)
        (with-temp-file cache-file
          (insert source))))
    ;; Record the originating `csharp:/' URI next to the cached source, so
    ;; that `eglot-csharp--metadata-uri-for-path' can later re-associate a
    ;; buffer visiting this file with it.  Written unconditionally (not just
    ;; on first fetch) so a cache file left over from an older version of
    ;; this package without a sidecar self-heals on next access.
    (unless (and (file-readable-p sidecar)
                (equal uri (with-temp-buffer
                            (insert-file-contents sidecar)
                            (buffer-string))))
      (with-temp-file sidecar
        (insert uri)))
    cache-file))

;;; Server settings

(cl-defmethod eglot-initialization-options ((_server eglot-csharp--csharp-ls-server))
  "Return csharp-ls's settings, sent in the `initialize' request.

csharp-ls reads them from `initializationOptions' in the same
`(:csharp (...))' shape as its workspace configuration, from 0.29.0 on.
Sending them here, rather than through `eglot-workspace-configuration',
leaves that variable to the user: a `:csharp' section the user sets
there is pulled by csharp-ls after `initialize' and wins, key by key.

`eglot-csharp-use-metadata-uris'/`eglot-csharp-razor-support'/
`eglot-csharp-analyzers-enabled'/`eglot-csharp-apply-formatting-options' are
always sent as an explicit t or `:json-false', since each has a well-defined
on/off default of its own.  `eglot-csharp-locale'/
`eglot-csharp-solution-path-override'/`eglot-csharp-log-level' are, instead,
omitted from the plist entirely when nil (their \"unset\" state), letting
csharp-ls fall back to its own default (system locale, auto-detected
solution, \"info\" respectively).

eglot calls this in the buffer that starts the connection, so a project's
`.dir-locals.el' can override any of these options for that project."
  `(:csharp (:useMetadataUris ,(if eglot-csharp-use-metadata-uris t :json-false)
             :razorSupport ,(if eglot-csharp-razor-support t :json-false)
             :analyzersEnabled ,(if eglot-csharp-analyzers-enabled t :json-false)
             :applyFormattingOptions ,(if eglot-csharp-apply-formatting-options
                                           t
                                         :json-false)
             ,@(when eglot-csharp-locale
                 (list :locale eglot-csharp-locale))
             ,@(when eglot-csharp-solution-path-override
                 (list :solutionPathOverride eglot-csharp-solution-path-override))
             ,@(when eglot-csharp-log-level
                 (list :logLevel eglot-csharp-log-level))
             ,@(when eglot-csharp-debug-mode
                 (list :debug (list :debugMode t))))))

;;; Roslyn: opening the solution

(defun eglot-csharp--find-files (root regexp)
  "Return files under ROOT matching REGEXP, shallowest first.
Skips hidden directories and `bin', `obj' and `node_modules'."
  (sort (directory-files-recursively
         root regexp nil
         (lambda (dir)
           (not (string-match-p "\\`\\(?:\\..*\\|bin\\|obj\\|node_modules\\)\\'"
                                (file-name-nondirectory dir)))))
        (lambda (a b)
          (let ((da (cl-count ?/ a)) (db (cl-count ?/ b)))
            (if (= da db) (string< a b) (< da db))))))

(defun eglot-csharp--roslyn-open-notification (root)
  "Return (METHOD . PARAMS) that has Roslyn open the solution under ROOT.

Opens `eglot-csharp-solution-path-override' if set, else the
shallowest `.sln'/`.slnx' under ROOT, else every `.csproj' under it.
Nil if there's none of these.  Roslyn's own `--autoLoadProjects'
handles only a single solution at ROOT; see plans/multiple-servers.md."
  (if-let* ((solution (or eglot-csharp-solution-path-override
                          (car (eglot-csharp--find-files root "\\.slnx?\\'")))))
      `(:solution/open
        (:solution ,(eglot-path-to-uri (expand-file-name solution root))))
    (when-let* ((projects (eglot-csharp--find-files root "\\.csproj\\'")))
      `(:project/open
        (:projects ,(vconcat (mapcar #'eglot-path-to-uri projects)))))))

(cl-defmethod eglot-initialization-options ((server eglot-csharp--roslyn-server))
  "Work out what SERVER should open, and send no options.

Done here, in the buffer that starts the connection, so a project's
`.dir-locals.el' can set `eglot-csharp-solution-path-override'.
`eglot-csharp--roslyn-open' sends it once the connection is up."
  (setf (eglot-csharp--open-notification server)
        (eglot-csharp--roslyn-open-notification
         (project-root (eglot--project server))))
  eglot--{})

(defun eglot-csharp--roslyn-open (server)
  "Have SERVER, if a Roslyn connection, open its project's solution.
Run from `eglot-connect-hook'."
  (when-let* (((cl-typep server 'eglot-csharp--roslyn-server))
              (notification (eglot-csharp--open-notification server)))
    (jsonrpc-notify server (car notification) (cadr notification))))

;;; Transitive navigation inside decompiled/generated buffers

(defun eglot-csharp--path-to-uri (orig-fun path &rest args)
  "Around advice for `eglot-path-to-uri' preserving metadata URIs.

ORIG-FUN is the original `eglot-path-to-uri', called with PATH and ARGS.
If PATH is a cache file written out by `eglot-csharp--metadata-uri-handler'
\(i.e. decompiled BCL/NuGet source or a source-generated file fetched via
`csharp/metadata'), return the `csharp:/' URI it was cached from instead of
calling ORIG-FUN (which would derive a `file://' URI from PATH).

`eglot--TextDocumentIdentifier' — the sole place eglot computes the URI
sent to the server for a buffer — always routes through `eglot-path-to-uri'
\(including every time it is recomputed, e.g. `eglot--signal-textDocument/
didOpen' unconditionally resets the per-buffer cache before reopening\), so
advising it here is sufficient to make every LSP request concerning such a
buffer address it by its original metadata URI.

This matters because csharp-ls tracks decompiled/generated documents
solely by that `csharp:/' URI (see `workspaceFolder' and
`workspaceFolderDocumentDetails' in csharp-language-server); a request
addressed by the cache file's `file://' URI matches nothing server-side and
silently returns no result — breaking navigation performed *from within*
such a buffer (e.g. go-to-definition on a parameter type appearing in a
decompiled method signature).

Does nothing for ordinary project source files, since no sidecar file
exists next to them; ORIG-FUN is called as usual in that case."
  (or (eglot-csharp--metadata-uri-for-path path)
      (apply orig-fun path args)))

(defun eglot-csharp--maybe-mark-metadata-buffer-read-only ()
  "Make the current buffer read-only if it is visiting cached metadata source.

Decompiled/generated sources (see `eglot-csharp--metadata-uri-handler')
have no meaningful save target, and editing them would desync the buffer
from the URI the server thinks it is serving (see
`eglot-csharp--path-to-uri'), so mark them read-only.  Does nothing for
ordinary project source files."
  (when (and buffer-file-name
            (eglot-csharp--metadata-uri-for-path buffer-file-name))
    (setq buffer-read-only t)))

;;; `.cshtml' (Razor) support

(declare-function web-mode "web-mode")

;;;###autoload
(define-derived-mode eglot-csharp-cshtml-mode web-mode "Razor"
  "Major mode for ASP.NET Core Razor (`.cshtml') files.

A thin wrapper around `web-mode' (which already auto-detects the Razor
\"engine\" from the `.cshtml' extension for fontification purposes) whose
only job is to give `.cshtml' buffers a distinct major-mode symbol that
`eglot-server-programs' can key on, without affecting other `web-mode'
buffers (`.html', `.php', `.vue', ...) that have nothing to do with C#.

`web-mode' itself is not a dependency of this package — it must be
installed separately to use this mode.  The package doesn't claim
`.cshtml' files itself: add an `auto-mode-alist' entry for them, as the
README shows.")

;;; Minor mode

(defvar eglot-csharp-mode-map (make-sparse-keymap)
  "Keymap for `eglot-csharp-mode'.")

;;;###autoload
(define-minor-mode eglot-csharp-mode
  "Toggle C# language support via eglot and csharp-ls.

When enabled:
  - Registers csharp-ls as the eglot server for the current major mode
  - Configures `useMetadataUris' so that go-to-definition and friends
    navigate into decompiled BCL/NuGet sources via `csharp:/' URIs
  - Configures `razorSupport' so that `.cshtml' buffers get diagnostics,
    hover, completion, and navigation
  - Starts (or reconnects) the eglot session — or, if a csharp-ls
    connection is already managing this project under a different major
    mode (e.g. `.cs' vs `.cshtml'), adopts this buffer into it instead of
    starting a redundant second connection"
  :init-value nil
  :lighter nil
  :keymap eglot-csharp-mode-map
  (if eglot-csharp-mode
      (eglot-csharp--activate)
    (eglot-csharp--deactivate)))

(defun eglot-csharp--language-id-for-mode (mode)
  "Return the LSP `languageId' string to use for MODE.

Used both when registering MODE with `eglot-server-programs' in
`eglot-csharp--activate' and when adopting a buffer into an
already-running server in `eglot-csharp--adopt-into'.  `eglot-server-programs'
would otherwise default to a language ID derived from MODE's name (stripping
a trailing `-mode'/`-ts-mode'), which is correct for `csharp-mode' and
`csharp-ts-mode' (\"csharp\") but wrong for `eglot-csharp-cshtml-mode'; the
latter needs \"razor\" to match csharp-ls's `razorCsharpDocumentFilter'."
  (if (eq mode 'eglot-csharp-cshtml-mode) "razor" "csharp"))

(defun eglot-csharp--adopt-into (server)
  "Add the current buffer's major mode to SERVER's managed languages.

Also activates `eglot--managed-mode' against SERVER, without starting a
new connection.  Used when the current buffer's major mode isn't yet
among an already-running project SERVER's managed languages — e.g. a
project's first `.cshtml' buffer is opened after its `.cs' buffers already
started a server, or vice versa.  Without this, eglot would start a
second, redundant csharp-ls process for the same project (since a running
server's managed languages are fixed at connect time and eglot has no
built-in notion of \"this other connection would do just as well\"),
which would desync in-memory edits between the two connections.  See
plans/cshtml-razor-support.md for the full rationale."
  (cl-pushnew (cons major-mode (eglot-csharp--language-id-for-mode major-mode))
              (eglot--languages server)
              :key #'car)
  (eglot--maybe-activate-editing-mode))

(defun eglot-csharp--executable (program)
  "Return the full path of PROGRAM, or nil if it isn't installed.
Looks on the variable `exec-path', then in \"~/.dotnet/tools\", where
`dotnet tool install -g' puts servers and which a GUI Emacs's path
often lacks."
  (let ((exec-path (append exec-path
                           (list (expand-file-name "~/.dotnet/tools/")))))
    (executable-find program)))

(defun eglot-csharp--server-command ()
  "Return (CLASS PROGRAM ARGS...) for the server `eglot-csharp-server' picks.
See `eglot-csharp-server' and `eglot-csharp-server-program'."
  (let* ((name (if (and (eq eglot-csharp-server 'auto)
                        eglot-csharp-server-program)
                   'csharp-ls
                 eglot-csharp-server))
         (entry (if (eq name 'auto)
                    (or (seq-find (lambda (e) (eglot-csharp--executable (nth 2 e)))
                                  eglot-csharp--servers)
                        (user-error
                         "No C# language server found; install csharp-ls (%s) \
or roslyn-language-server (%s)"
                         "dotnet tool install -g csharp-ls"
                         "dotnet tool install -g roslyn-language-server --prerelease"))
                  (or (assq name eglot-csharp--servers)
                      (user-error "Unknown `eglot-csharp-server': %S" name)))))
    (cons (nth 1 entry)
          (cond ((stringp eglot-csharp-server-program)
                 (list eglot-csharp-server-program))
                (eglot-csharp-server-program)
                (t (cons (or (eglot-csharp--executable (nth 2 entry))
                             (nth 2 entry))
                         (nthcdr 3 entry)))))))

(defun eglot-csharp--contact (&rest _)
  "Contact function for `eglot-server-programs' entries this package registers.

Used by `eglot-csharp--activate' (see `eglot-csharp-mode').  Returns the
command for the server `eglot-csharp-server' picks, with its connection
class (see `eglot-csharp--server-command') — evaluated fresh on every
connection attempt (per eglot's contract for function-valued CONTACTs, see
`eglot--guess-contact') rather than a literal list snapshotted once at
`add-to-list' time, so that customizing `eglot-csharp-server' and
`eglot-csharp-server-program' at runtime, or per project, is respected.

Must return `(CLASS . PROGRAM-LIST)'-shaped data as a *function result*
here, not as the literal `eglot-server-programs' entry itself: eglot only
strips a leading class symbol from the value returned after funcalling a
function-valued CONTACT (see the `class' binding in
`eglot--guess-contact'), not from a literal list that merely *contains* a
function among its elements."
  (eglot-csharp--server-command))

(defun eglot-csharp--setup ()
  "Install what this package's connections need, once.

Done when `eglot-csharp-mode' is first enabled rather than at load time;
each form is a no-op when what it adds is already there.

The `csharp:/' handler is global, not tied to a buffer's minor mode,
because eglot may resolve `csharp:/' URIs at any time while csharp-ls
runs.  Those URIs come only from a server this mode started, so the
handler is always in place before the first one arrives."
  (advice-add 'eglot-path-to-uri :around #'eglot-csharp--path-to-uri)
  (add-to-list 'file-name-handler-alist
               (cons "\\`csharp:/" #'eglot-csharp--metadata-uri-handler))
  (add-hook 'eglot-connect-hook #'eglot-csharp--roslyn-open))

(defun eglot-csharp--activate ()
  "Set up csharp-ls and start eglot for the current buffer."
  (eglot-csharp--setup)
  ;; Register the server program for the active major mode, tagged with
  ;; `eglot-csharp--server' (see `eglot-csharp--find-server') and, for
  ;; `eglot-csharp-cshtml-mode', an explicit `:language-id'.
  (add-to-list 'eglot-server-programs
               (cons (if (eq major-mode 'eglot-csharp-cshtml-mode)
                         (list major-mode
                               :language-id (eglot-csharp--language-id-for-mode major-mode))
                       major-mode)
                     #'eglot-csharp--contact))
  ;; csharp-ls's settings go in `initializationOptions', see the
  ;; `eglot-initialization-options' method above.
  ;; Cached decompiled/generated source buffers aren't meant to be edited.
  (eglot-csharp--maybe-mark-metadata-buffer-read-only)
  ;; If csharp-ls is already managing this project (e.g. reached via a `.cs'
  ;; buffer while this one is `.cshtml', or vice versa), share that
  ;; connection instead of starting a redundant second one.  Otherwise
  ;; start (or reconnect) normally.
  (if-let* ((server (eglot-csharp--find-server)))
      (eglot-csharp--adopt-into server)
    (eglot-ensure)))

(defun eglot-csharp--deactivate ()
  "Stop eglot managing the current buffer, leaving the server running.

Other buffers sharing the server stay managed.  `eglot-shutdown' stops
the server; with `eglot-autoshutdown', eglot stops it when its last
buffer is detached."
  (when eglot--managed-mode
    ;; Turning off `eglot--managed-mode' doesn't send didClose, without
    ;; which csharp-ls would keep the buffer's last content it got.
    (eglot--signal-textDocument/didClose)
    (eglot--managed-mode-off)))

(provide 'eglot-csharp)
;;; eglot-csharp.el ends here
