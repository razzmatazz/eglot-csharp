;;; eglot-csharp-integration-tests.el --- Tests against a real csharp-ls  -*- lexical-binding: t; -*-

;; Assisted-by: Claude:claude-opus-5-5

;;; Commentary:

;; Runs eglot-csharp against a real csharp-ls on the Razor Pages app in
;; test/fixtures/hello, to check what the unit suite can't:
;;
;;   - csharp-ls loads the solution and reports the settings we sent as
;;     its effective configuration (`$/csharp/debugInfo'), including the
;;     solution path and analyzers when sent only through
;;     `eglot-workspace-configuration';
;;   - go to definition reaches decompiled sources, and goes on from
;;     inside them (the `csharp:/' handler and `eglot-path-to-uri' advice),
;;     and opening them leaves the project's own code bound as before;
;;   - a `.cshtml' buffer shares the `.cs' buffers' connection and
;;     navigates into C#.
;;
;; Needs the .NET 11 SDK and csharp-ls 0.29.0, which the Dockerfile's
;; `integration' stage adds:
;;   make integration-image integration
;;
;; Each test works on a fresh copy of the fixture under a git repository,
;; as project.el needs one to see `Pages/' as part of the same project.
;; New cases can use `eglot-csharp-itest--with-fixture' and
;; `eglot-csharp-itest--visit'.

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

(defvar eglot-csharp-itest--connect-timeout 15
  "Seconds to wait for eglot to connect to csharp-ls.")

(defvar eglot-csharp-itest--load-timeout 120
  "Seconds to wait for csharp-ls to load the solution.")

(defvar eglot-csharp-itest--loaded nil
  "Non-nil once csharp-ls has reported the solution loaded.")

(cl-defmethod eglot-handle-notification :before
  ((_server eglot-csharp--server) (_method (eql $/progress)) &key value
   &allow-other-keys)
  "Note when csharp-ls's load progress, reported in VALUE, ends."
  (when (equal (plist-get value :kind) "end")
    (setq eglot-csharp-itest--loaded t)))

(defvar eglot-csharp-itest--solutions nil
  "Solution files csharp-ls has reported loaded, most recent first.")

(cl-defmethod eglot-handle-notification :before
  ((_server eglot-csharp--server) (_method (eql window/logMessage)) &key message
   &allow-other-keys)
  "Note which solution csharp-ls's MESSAGE reports loaded."
  (when (string-match "Finished loading solution \"\\(.*\\)\"" message)
    (push (match-string 1 message) eglot-csharp-itest--solutions)))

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
configuration would.  Shuts down the servers, kills the buffers and
deletes the copy afterwards."
  (declare (indent 1))
  `(let* ((,dir (file-name-as-directory (make-temp-file "eglot-csharp-itest" t)))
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

(ert-deftest eglot-csharp-itest-settings-reach-server ()
  "csharp-ls's effective configuration has the settings we sent."
  (eglot-csharp-itest--with-fixture dir
    (let ((eglot-csharp-debug-mode t)  ; `$/csharp/debugInfo' needs it
          (eglot-csharp-log-level "debug")
          (eglot-csharp-analyzers-enabled t)
          (eglot-csharp-locale "de")
          (eglot-csharp-solution-path-override (expand-file-name "Hello.sln" dir)))
      (eglot-csharp-itest--visit dir "Program.cs")
      (let ((config (plist-get (jsonrpc-request (eglot-current-server)
                                                :$/csharp/debugInfo nil)
                               :config)))
        (should (equal (plist-get config :logLevel) "debug"))
        (should (eq (plist-get config :analyzersEnabled) t))
        (should (equal (plist-get config :locale) "de"))
        (should (equal (plist-get config :solutionPathOverride)
                       (expand-file-name "Hello.sln" dir)))
        (should (eq (plist-get config :useMetadataUris) t))
        (should (eq (plist-get config :razorSupport) t))))))

(ert-deftest eglot-csharp-itest-workspace-configuration-settings ()
  "Settings that steer loading also work from `eglot-workspace-configuration'.
That reaches csharp-ls after `initialize', so this tells whether those
settings could move there from `initializationOptions'."
  (eglot-csharp-itest--with-fixture dir
    (let* ((alt (expand-file-name "Alt.sln" dir))
           (eglot-csharp-debug-mode t)  ; `$/csharp/debugInfo' needs it
           (eglot-workspace-configuration
            `(:csharp (:solutionPathOverride ,alt :analyzersEnabled t))))
      (copy-file (expand-file-name "Hello.sln" dir) alt)
      (eglot-csharp-itest--visit dir "Program.cs")
      (eglot-csharp-itest--wait "Alt.sln to load" eglot-csharp-itest--load-timeout
                                (lambda () (member alt eglot-csharp-itest--solutions)))
      (let ((config (plist-get (jsonrpc-request (eglot-current-server)
                                                :$/csharp/debugInfo nil)
                               :config)))
        (should (equal (plist-get config :solutionPathOverride) alt))
        (should (eq (plist-get config :analyzersEnabled) t))))))

(ert-deftest eglot-csharp-itest-navigate-into-decompiled-sources ()
  "Go to definition reaches decompiled sources, and on from there."
  (eglot-csharp-itest--with-fixture dir
    (eglot-csharp-itest--visit dir "Program.cs")
    (let ((server (eglot-current-server)))
      (with-current-buffer (eglot-csharp-itest--find-definition "Console")
        (should (string-suffix-p "/System.Console.cs" buffer-file-name))
        (should buffer-read-only)
        (should (eq (eglot-current-server) server))
        ;; The `eglot-path-to-uri' advice.  csharp-ls 0.29.0 also resolves
        ;; the definition below from the cache file's `file://' URI, so
        ;; navigating alone wouldn't catch its loss.
        (should (string-prefix-p
                 "csharp:/" (plist-get (eglot--TextDocumentIdentifier) :uri)))
        ;; A signature, not the doc comments' `cref's.
        (with-current-buffer (eglot-csharp-itest--find-definition
                              "static \\(TextWriter\\)")
          (should (string-suffix-p "TextWriter.cs" buffer-file-name))
          (should buffer-read-only)
          (should (looking-at-p "TextWriter")))))))

(ert-deftest eglot-csharp-itest-decompiled-source-stays-out-of-project ()
  "Opening decompiled source doesn't make it part of the project.
Without the `eglot-path-to-uri' advice, csharp-ls adds the cache file,
which sits under the project root, to the project as source, and the
project's own code then binds to that copy."
  (eglot-csharp-itest--with-fixture dir
    (eglot-csharp-itest--visit dir "Program.cs")
    (let ((program (current-buffer)))
      (eglot-csharp-itest--find-definition "Console")
      (with-current-buffer program
        (goto-char (point-min))
        (search-forward "Console")
        (backward-char 2)
        (let ((locations (jsonrpc-request (eglot-current-server)
                                          :textDocument/definition
                                          (eglot--TextDocumentPositionParams))))
          (should (string-prefix-p "csharp:/"
                                   (plist-get (aref locations 0) :uri))))))))

(ert-deftest eglot-csharp-itest-cshtml-shares-connection ()
  "A `.cshtml' buffer joins the `.cs' buffers' server and navigates from it."
  (skip-unless (require 'web-mode nil t))
  (eglot-csharp-itest--with-fixture dir
    (eglot-csharp-itest--visit dir "Program.cs")
    (let ((server (eglot-current-server)))
      (eglot-csharp-itest--visit dir "Pages/Index.cshtml")
      (should (eq major-mode 'eglot-csharp-cshtml-mode))
      (should (eq (eglot-current-server) server))
      (should (equal (eglot-csharp-itest--servers) (list server)))
      (with-current-buffer (eglot-csharp-itest--find-definition "Greeting")
        (should (equal buffer-file-name
                       (expand-file-name "Pages/Index.cshtml.cs" dir)))
        (should (looking-at-p "Greeting"))))))

(ert-deftest eglot-csharp-itest-disable-detaches-only-this-buffer ()
  "Disabling the mode in one buffer leaves the server and other buffers alone."
  (eglot-csharp-itest--with-fixture dir
    (let (closed)
      (eglot-csharp-itest--visit dir "Program.cs")
      (let ((server (eglot-current-server))
            (program (current-buffer))
            (uri (plist-get (eglot--TextDocumentIdentifier) :uri)))
        (eglot-csharp-itest--visit dir "Pages/Index.cshtml.cs")
        (let ((other (current-buffer))
              (record (lambda (_conn method &optional params)
                        (when (eq method :textDocument/didClose)
                          (push (plist-get (plist-get params :textDocument) :uri)
                                closed)))))
          (advice-add 'jsonrpc-notify :before record)
          (unwind-protect
              (with-current-buffer program
                (eglot-csharp-mode -1))
            (advice-remove 'jsonrpc-notify record))
          (should (equal closed (list uri)))
          (with-current-buffer program
            (should-not (eglot-managed-p)))
          (with-current-buffer other
            (should (eq (eglot-current-server) server)))
          (should (jsonrpc-running-p server)))))))

(provide 'eglot-csharp-integration-tests)
;;; eglot-csharp-integration-tests.el ends here
