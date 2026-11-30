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

;; C# extension for the eglot LSP client.  It starts csharp-ls
;; (https://github.com/razzmatazz/csharp-language-server) or Microsoft's
;; Roslyn language server, whichever `eglot-csharp-server' picks.
;;
;; Key features:
;;
;;   - Picks and starts the server for csharp-mode / csharp-ts-mode
;;   - Has Roslyn open the project's solution, or its projects
;;   - With csharp-ls:
;;     - `.cshtml' (Razor) files, via `eglot-csharp-cshtml-mode', sharing
;;       the `.cs' buffers' connection (`.cshtml' files need an
;;       `auto-mode-alist' entry to use it; see the README)
;;     - Go to definition and friends into decompiled BCL/NuGet sources,
;;       by handling csharp-ls's `csharp:/' URIs, and on from there
;;
;; Server settings go in `eglot-workspace-configuration', e.g.
;; `(:csharp (:analyzersEnabled t))' for csharp-ls.
;;
;; The `csharp:/' URI handler is modeled after eglot-java's `jdt://' handler:
;; https://github.com/yveszoundi/eglot-java/blob/main/eglot-java.el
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
  "C# language support for eglot."
  :prefix "eglot-csharp-"
  :group 'eglot
  :link '(url-link :tag "GitHub" "https://github.com/razzmatazz/eglot-csharp")
  :link '(url-link :tag "csharp-ls" "https://github.com/razzmatazz/csharp-language-server"))

(defcustom eglot-csharp-server 'auto
  "Which C# language server `eglot-csharp-mode' starts.
`auto' starts csharp-ls if it's installed, else Roslyn.  A project can
set this in `.dir-locals.el'."
  :type '(choice (const :tag "First one installed" auto)
                 (const :tag "csharp-ls" csharp-ls)
                 (const :tag "Roslyn" roslyn))
  :safe (lambda (value) (memq value '(auto csharp-ls roslyn)))
  :group 'eglot-csharp)

(defcustom eglot-csharp-server-program nil
  "Command for the server `eglot-csharp-server' picks; nil for its usual one.
A program, or a list of the program and its arguments.  With `auto',
the command is taken to be csharp-ls."
  :type '(choice (const :tag "The server's usual command" nil)
                 (string :tag "Program")
                 (repeat :tag "Program and arguments" string))
  :group 'eglot-csharp)

(defcustom eglot-csharp-solution-path-override nil
  "The `.sln'/`.slnx' file to load, for a project with more than one.
Nil lets the server pick."
  :type '(choice (const :tag "Let the server pick" nil) file)
  :group 'eglot-csharp)

(defconst eglot-csharp--metadata-cache-directory ".cache/eglot-csharp/metadata"
  "Directory for decompiled source files, relative to the project root.")

;;; Server classes

(defclass eglot-csharp--server (eglot-lsp-server) ()
  "A connection started by `eglot-csharp-mode', whichever server it runs.")

(defclass eglot-csharp--csharp-ls-server (eglot-csharp--server) ()
  "A connection to csharp-ls.")

(defclass eglot-csharp--roslyn-server (eglot-csharp--server)
  ((open-notification
    :initform nil
    :accessor eglot-csharp--open-notification
    :documentation "(METHOD PARAMS) that opens the project's solution."))
  "A connection to Microsoft's Roslyn language server.")

(defconst eglot-csharp--servers
  '((csharp-ls eglot-csharp--csharp-ls-server "csharp-ls")
    (roslyn eglot-csharp--roslyn-server "roslyn-language-server" "--stdio"))
  "(NAME CLASS PROGRAM ARGS...) for each server, in `auto' order.")

;;; Internal helpers

(defun eglot-csharp--metadata-uri-cache-file (uri)
  "Return the cache file path for a `csharp:/' URI.
The URI's basename, in `eglot-csharp--metadata-cache-directory'."
  (let* ((proj-root (project-root (project-current t)))
         (cache-dir (expand-file-name eglot-csharp--metadata-cache-directory
                                      proj-root))
         ;; Not `file-name-nondirectory', which would call this package's
         ;; `csharp:/' handler again.
         (basename  (and (string-match "/\\([^/]+\\)\\'" uri)
                         (match-string 1 uri))))
    (expand-file-name basename cache-dir)))

(defun eglot-csharp--find-server ()
  "Return this package's connection for the current project, or nil."
  (when-let* ((project (eglot--current-project))
              (servers (gethash project eglot--servers-by-project)))
    (cl-find-if (lambda (s) (cl-typep s 'eglot-csharp--server)) servers)))

(defun eglot-csharp--metadata-uri-sidecar-file (cache-file)
  "Return the file next to CACHE-FILE that records the URI it came from.
See DESIGN.md, \"Mechanism 4\"."
  (concat cache-file ".metadata-uri"))

(defun eglot-csharp--metadata-uri-for-path (path)
  "Return the `csharp:/' URI PATH was cached from, or nil."
  (let ((sidecar (eglot-csharp--metadata-uri-sidecar-file path)))
    (when (file-readable-p sidecar)
      (string-trim
       (with-temp-buffer
         (insert-file-contents sidecar)
         (buffer-string))))))

;;; `csharp:/' URI handler

(defun eglot-csharp--metadata-uri-handler (_operation &rest args)
  "Return the cache file for the `csharp:/' URI in ARGS, fetching it if needed.
Whatever _OPERATION is, the result is a plain file path that Emacs then
works with as usual; see DESIGN.md, \"Mechanism 1\"."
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
    ;; Checked on every visit, so a cache file without one gets it.
    (unless (equal uri (eglot-csharp--metadata-uri-for-path cache-file))
      (with-temp-file sidecar
        (insert uri)))
    cache-file))

;;; Server settings

(cl-defmethod eglot-initialization-options ((_server eglot-csharp--csharp-ls-server))
  "Return the csharp-ls settings this package's features need.
Settings the user puts in `eglot-workspace-configuration' arrive later
and win, key by key."
  `(:csharp (:useMetadataUris t
             :razorSupport t
             ,@(when eglot-csharp-solution-path-override
                 (list :solutionPathOverride eglot-csharp-solution-path-override)))))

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
  "Return (METHOD PARAMS) that has Roslyn open the solution under ROOT.
That's `eglot-csharp-solution-path-override', else the shallowest
solution, else every project; nil if there's none."
  (if-let* ((solution (or eglot-csharp-solution-path-override
                          (car (eglot-csharp--find-files root "\\.slnx?\\'")))))
      `(:solution/open
        (:solution ,(eglot-path-to-uri (expand-file-name solution root))))
    (when-let* ((projects (eglot-csharp--find-files root "\\.csproj\\'")))
      `(:project/open
        (:projects ,(vconcat (mapcar #'eglot-path-to-uri projects)))))))

(cl-defmethod eglot-initialization-options ((server eglot-csharp--roslyn-server))
  "Work out what SERVER should open, and send no options.
Runs in the starting buffer, so dir-locals apply."
  (setf (eglot-csharp--open-notification server)
        (eglot-csharp--roslyn-open-notification
         (project-root (eglot--project server))))
  eglot--{})

(defun eglot-csharp--roslyn-open (server)
  "Have SERVER, if a Roslyn connection, open its project's solution."
  (when-let* (((cl-typep server 'eglot-csharp--roslyn-server))
              (notification (eglot-csharp--open-notification server)))
    (jsonrpc-notify server (car notification) (cadr notification))))

;;; Transitive navigation inside decompiled/generated buffers

(defun eglot-csharp--path-to-uri (orig-fun path &rest args)
  "Around advice for `eglot-path-to-uri': keep cached sources' `csharp:/' URIs.
Returns the URI PATH was cached from, if any, else calls ORIG-FUN with
PATH and ARGS.  See DESIGN.md, \"Mechanism 4\"."
  (or (eglot-csharp--metadata-uri-for-path path)
      (apply orig-fun path args)))

(defun eglot-csharp--maybe-mark-metadata-buffer-read-only ()
  "Make the current buffer read-only if it visits a cached decompiled source."
  (when (and buffer-file-name
            (eglot-csharp--metadata-uri-for-path buffer-file-name))
    (setq buffer-read-only t)))

;;; `.cshtml' (Razor) support

(declare-function web-mode "web-mode")

;;;###autoload
(define-derived-mode eglot-csharp-cshtml-mode web-mode "Razor"
  "Major mode for ASP.NET Core Razor (`.cshtml') files.
`web-mode' under its own name, so eglot can tell these buffers apart.
Needs `web-mode' installed, and an `auto-mode-alist' entry, as the
README shows.")

;;; Minor mode

(defvar eglot-csharp-mode-map (make-sparse-keymap)
  "Keymap for `eglot-csharp-mode'.")

;;;###autoload
(define-minor-mode eglot-csharp-mode
  "Toggle C# language support via eglot.

When enabled, joins the project's running connection, if there is one,
or starts the server `eglot-csharp-server' picks.  When disabled, eglot
stops managing this buffer; the server keeps running."
  :init-value nil
  :lighter nil
  :keymap eglot-csharp-mode-map
  (if eglot-csharp-mode
      (eglot-csharp--activate)
    (eglot-csharp--deactivate)))

(defun eglot-csharp--language-id-for-mode (mode)
  "Return the LSP `languageId' for MODE: \"razor\" or \"csharp\"."
  (if (eq mode 'eglot-csharp-cshtml-mode) "razor" "csharp"))

(defun eglot-csharp--adopt-into (server)
  "Have SERVER manage the current buffer, adding its major mode if needed.
Otherwise eglot would start a second server for it; see DESIGN.md."
  (cl-pushnew (cons major-mode (eglot-csharp--language-id-for-mode major-mode))
              (eglot--languages server)
              :key #'car)
  (eglot--maybe-activate-editing-mode))

(defun eglot-csharp--executable (program)
  "Return the full path of PROGRAM, or nil if it isn't installed.
Also looks in \"~/.dotnet/tools\", often missing from a GUI Emacs's path."
  (let ((exec-path (append exec-path
                           (list (expand-file-name "~/.dotnet/tools/")))))
    (executable-find program)))

(defun eglot-csharp--contact (&rest _)
  "Return (CLASS PROGRAM ARGS...) for the server `eglot-csharp-server' picks.
A function in `eglot-server-programs', so eglot calls it for each new
connection and strips CLASS from its result."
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

(defun eglot-csharp--setup ()
  "Install the global pieces this package's connections need.
Run each time `eglot-csharp-mode' is enabled; repeating it does nothing."
  (advice-add 'eglot-path-to-uri :around #'eglot-csharp--path-to-uri)
  (add-to-list 'file-name-handler-alist
               (cons "\\`csharp:/" #'eglot-csharp--metadata-uri-handler))
  (add-hook 'eglot-connect-hook #'eglot-csharp--roslyn-open))

(defun eglot-csharp--activate ()
  "Have eglot manage the current buffer."
  (eglot-csharp--setup)
  (add-to-list 'eglot-server-programs
               (cons (list major-mode
                           :language-id (eglot-csharp--language-id-for-mode major-mode))
                     #'eglot-csharp--contact))
  (eglot-csharp--maybe-mark-metadata-buffer-read-only)
  (if-let* ((server (eglot-csharp--find-server)))
      (eglot-csharp--adopt-into server)
    (eglot-ensure)))

(defun eglot-csharp--deactivate ()
  "Stop eglot managing the current buffer, leaving the server running."
  (when eglot--managed-mode
    ;; Turning off `eglot--managed-mode' alone doesn't send didClose.
    (eglot--signal-textDocument/didClose)
    (eglot--managed-mode-off)))

(provide 'eglot-csharp)
;;; eglot-csharp.el ends here
