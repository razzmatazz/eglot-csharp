;;; eglot-csharp-itest-common.el --- Shared code for the integration tests  -*- lexical-binding: t; -*-

;; Assisted-by: Claude:claude-opus-5-5

;;; Commentary:

;; Helpers shared by the integration tests against real servers:
;; test/eglot-csharp-integration-tests.el (csharp-ls) and
;; test/eglot-csharp-roslyn-integration-tests.el (Roslyn).  Each test
;; works on a fresh copy of the Razor Pages app in test/fixtures/hello,
;; under a git repository, as project.el needs one to see `Pages/' as
;; part of the same project.
;;
;; A test file sets `eglot-csharp-itest--server' to the server it tests,
;; and sets `eglot-csharp-itest--loaded' and pushes to
;; `eglot-csharp-itest--solutions' from that server's notifications, as
;; servers report loading differently.  The two files run in separate
;; Emacs processes, so they don't overwrite each other's setting.

;;; Code:

(require 'ert)
(require 'eglot)
(require 'xref)
;; Loaded up front so `csharp-mode-hook' is special wherever
;; `eglot-csharp-itest--with-fixture' binds it.
(require 'csharp-mode)
(require 'eglot-csharp)

(defconst eglot-csharp-itest--fixture
  (expand-file-name "fixtures/hello/"
                    (file-name-directory (or load-file-name buffer-file-name)))
  "The fixture solution, copied for each test.")

(defvar eglot-csharp-itest--server 'csharp-ls
  "The `eglot-csharp-server' the tests run against.")

(defvar eglot-csharp-itest--connect-timeout 15
  "Seconds to wait for eglot to connect to the server.")

(defvar eglot-csharp-itest--load-timeout 120
  "Seconds to wait for the server to load the solution.")

(defvar eglot-csharp-itest--loaded nil
  "Non-nil once the server has reported the solution loaded.")

(defvar eglot-csharp-itest--solutions nil
  "Solution files the server has reported loading, most recent first.")

(defun eglot-csharp-itest--wait (what timeout pred)
  "Wait up to TIMEOUT seconds until PRED returns non-nil, or fail the test.
WHAT names the condition in the failure message."
  (let ((deadline (+ (float-time) timeout)))
    (while (and (not (funcall pred)) (< (float-time) deadline))
      (accept-process-output nil 0.1))
    (unless (funcall pred)
      (ert-fail (format "Timed out after %ss waiting for %s" timeout what)))))

(defmacro eglot-csharp-itest--with-fixture (dir &rest body)
  "Run BODY with DIR bound to a fresh copy of the fixture.
`eglot-csharp-mode' is enabled from the major-mode hooks, as a user's
configuration would, for `eglot-csharp-itest--server'.  Shuts down the
servers, kills the buffers and deletes the copy afterwards."
  (declare (indent 1))
  `(let* ((,dir (file-name-as-directory (make-temp-file "eglot-csharp-itest" t)))
          (eglot-csharp-server eglot-csharp-itest--server)
          (csharp-mode-hook '(eglot-csharp-mode))
          (eglot-csharp-cshtml-mode-hook '(eglot-csharp-mode))
          (auto-mode-alist (cons '("\\.cshtml\\'" . eglot-csharp-cshtml-mode)
                                 auto-mode-alist))
          (eglot-csharp-itest--loaded nil)
          (eglot-csharp-itest--solutions nil)
          ;; Navigating saves the known projects, by default in a
          ;; directory the container doesn't have.
          (project-list-file (expand-file-name "projects.eld" ,dir)))
     (unwind-protect
         (progn
           (copy-directory eglot-csharp-itest--fixture ,dir nil nil t)
           (let ((default-directory ,dir))
             (call-process "git" nil nil nil "init" "-q"))
           ,@body)
       (dolist (server (eglot-csharp-itest--servers))
         (ignore-errors (eglot-shutdown server)))
       (dolist (buf (buffer-list))
         (when (string-prefix-p ,dir (or (buffer-file-name buf) ""))
           (kill-buffer buf)))
       (delete-directory ,dir t))))

(defun eglot-csharp-itest--servers ()
  "Return all running eglot servers."
  (let (servers)
    (maphash (lambda (_project ss) (setq servers (append ss servers)))
             eglot--servers-by-project)
    servers))

(defun eglot-csharp-itest--visit (dir file)
  "Visit FILE in DIR and wait until eglot manages it and the solution is loaded."
  (find-file (expand-file-name file dir))
  ;; `eglot-ensure' connects from `post-command-hook', which batch never runs.
  (run-hooks 'post-command-hook)
  (eglot-csharp-itest--wait "the connection" eglot-csharp-itest--connect-timeout
                            #'eglot-current-server)
  (eglot-csharp-itest--wait "the solution to load" eglot-csharp-itest--load-timeout
                            (lambda () eglot-csharp-itest--loaded)))

(defun eglot-csharp-itest--find-definition (needle)
  "Go to the definition of what the first match for NEEDLE names.
NEEDLE is a regexp; its group 1, or else the whole match, is the
identifier.  Return the buffer xref lands in."
  (goto-char (point-min))
  (re-search-forward needle)
  (goto-char (1+ (or (match-beginning 1) (match-beginning 0))))
  (condition-case err
      (xref-find-definitions
       (xref-backend-identifier-at-point (xref-find-backend)))
    (user-error
     (ert-fail (list (error-message-string err)
                     :needle needle :file buffer-file-name
                     :line (string-trim (thing-at-point 'line t))
                     :uri (plist-get (eglot--TextDocumentIdentifier) :uri)))))
  (current-buffer))

(provide 'eglot-csharp-itest-common)
;;; eglot-csharp-itest-common.el ends here
