;;; eglot-csharp-tests.el --- ERT tests for eglot-csharp.el  -*- lexical-binding: t; -*-

;; Assisted-by: Claude:claude-opus-5-5

;;; Commentary:

;; Minimal starter test suite for eglot-csharp.el.  Run via:
;;   eask test ert test/eglot-csharp-tests.el
;; or, via the Docker-based harness (see README.md's "Development" section):
;;   make test
;;
;; These are deliberately limited to pure, in-process logic that needs no
;; running `csharp-ls' (or even a live eglot connection) — the
;; `eglot-server-programs' / `eglot--guess-contact' resolution logic and the
;; initialization options builder.  This suite is a starting
;; scaffold, not full coverage; see the "TODO" comments below for the
;; obvious next things to add once there's a strategy for exercising a real
;; (or stubbed) `eglot-csharp--server' connection in CI.

;;; Code:

(require 'ert)
(require 'eglot)
(require 'eglot-csharp)
(require 'cl-lib)

;;; eglot-csharp--language-id-for-mode

(ert-deftest eglot-csharp-test-language-id-for-cshtml-mode ()
  "cshtml mode maps to the \"razor\" languageId."
  (should (equal (eglot-csharp--language-id-for-mode 'eglot-csharp-cshtml-mode)
                 "razor")))

(ert-deftest eglot-csharp-test-language-id-for-csharp-modes ()
  "csharp-mode and csharp-ts-mode both map to the \"csharp\" languageId."
  (should (equal (eglot-csharp--language-id-for-mode 'csharp-mode) "csharp"))
  (should (equal (eglot-csharp--language-id-for-mode 'csharp-ts-mode) "csharp")))

;;; eglot-csharp--contact

(defmacro eglot-csharp-test--with-installed (programs &rest body)
  "Run BODY as if only PROGRAMS were installed, each at /bin/PROGRAM."
  (declare (indent 1))
  `(cl-letf (((symbol-function 'eglot-csharp--executable)
              (lambda (program)
                (and (member program ,programs) (concat "/bin/" program)))))
     ,@body))

(ert-deftest eglot-csharp-test-contact-shape ()
  "eglot-csharp--contact returns (CLASS . PROGRAM-LIST), not a nested list.

Regression test for the contact-function shape bug described in
plans/cshtml-razor-support.md (\"Correction: contact-function shape\") —
see that section for the full trace of why the naive, obvious-looking
shape is broken."
  (let ((eglot-csharp-server 'auto)
        (eglot-csharp-server-program "csharp-ls"))
    (should (equal (eglot-csharp--contact)
                   '(eglot-csharp--csharp-ls-server "csharp-ls")))))

(ert-deftest eglot-csharp-test-contact-respects-customized-server-program ()
  "eglot-csharp--contact re-reads eglot-csharp-server-program on every call."
  (let ((eglot-csharp-server 'auto)
        (eglot-csharp-server-program "/opt/bin/csharp-ls"))
    (should (equal (eglot-csharp--contact)
                   '(eglot-csharp--csharp-ls-server "/opt/bin/csharp-ls"))))
  (let ((eglot-csharp-server 'roslyn)
        (eglot-csharp-server-program '("/opt/roslyn" "--stdio" "--logLevel" "Debug")))
    (should (equal (eglot-csharp--contact)
                   '(eglot-csharp--roslyn-server
                     "/opt/roslyn" "--stdio" "--logLevel" "Debug")))))

(ert-deftest eglot-csharp-test-auto-prefers-csharp-ls ()
  "`auto' starts csharp-ls when both servers are installed."
  (let ((eglot-csharp-server 'auto)
        (eglot-csharp-server-program nil))
    (eglot-csharp-test--with-installed '("csharp-ls" "roslyn-language-server")
      (should (equal (eglot-csharp--contact)
                     '(eglot-csharp--csharp-ls-server "/bin/csharp-ls"))))))

(ert-deftest eglot-csharp-test-auto-falls-back-to-roslyn ()
  "`auto' starts Roslyn when only Roslyn is installed."
  (let ((eglot-csharp-server 'auto)
        (eglot-csharp-server-program nil))
    (eglot-csharp-test--with-installed '("roslyn-language-server")
      (should (equal (eglot-csharp--contact)
                     '(eglot-csharp--roslyn-server
                       "/bin/roslyn-language-server" "--stdio"))))))

(ert-deftest eglot-csharp-test-auto-without-servers ()
  "`auto' with no server installed says how to install one."
  (let ((eglot-csharp-server 'auto)
        (eglot-csharp-server-program nil))
    (eglot-csharp-test--with-installed '()
      (should (string-match-p
               "install csharp-ls"
               (cadr (should-error (eglot-csharp--contact) :type 'user-error)))))))

(ert-deftest eglot-csharp-test-explicit-server-not-installed ()
  "A server picked by name runs by its bare name when not found.
Eglot then reports the missing program itself."
  (let ((eglot-csharp-server 'roslyn)
        (eglot-csharp-server-program nil))
    (eglot-csharp-test--with-installed '("csharp-ls")
      (should (equal (eglot-csharp--contact)
                     '(eglot-csharp--roslyn-server
                       "roslyn-language-server" "--stdio"))))))

(ert-deftest eglot-csharp-test-executable-looks-in-dotnet-tools ()
  "Servers installed with `dotnet tool install -g' are found off `exec-path'."
  (let* ((home (file-name-as-directory (make-temp-file "eglot-csharp-home" t)))
         (tools (expand-file-name ".dotnet/tools/" home))
         (process-environment (cons (concat "HOME=" home) process-environment))
         (exec-path nil))
    (unwind-protect
        (let ((program (expand-file-name "csharp-ls" tools)))
          (make-directory tools t)
          (write-region "" nil program)
          (set-file-modes program #o755)
          (should (equal (eglot-csharp--executable "csharp-ls") program)))
      (delete-directory home t))))

(ert-deftest eglot-csharp-test-server-is-safe-local ()
  "A project can pick its server in `.dir-locals.el'."
  (should (safe-local-variable-p 'eglot-csharp-server 'roslyn))
  (should-not (safe-local-variable-p 'eglot-csharp-server 'rm-rf)))

;;; eglot-initialization-options

(defmacro eglot-csharp-test--with-server (var &rest body)
  "Run BODY with VAR bound to a real `eglot-csharp--csharp-ls-server'.

The instance is backed by a throwaway pipe process rather than an actual
`csharp-ls', so nothing external is spawned; the process and any buffers
created alongside it are cleaned up afterwards."
  (declare (indent 1))
  `(let* ((before (buffer-list))
          (proc (make-pipe-process :name "eglot-csharp-test" :noquery t)))
     (unwind-protect
         (let ((,var (make-instance 'eglot-csharp--csharp-ls-server :process proc)))
           ,@body)
       (delete-process proc)
       (dolist (buf (buffer-list))
         (unless (memq buf before)
           (kill-buffer buf))))))

(ert-deftest eglot-csharp-test-leaves-workspace-configuration-alone ()
  "Loading eglot-csharp leaves `eglot-workspace-configuration' to the user.

Regression test: it used to install its own function as the global
default, discarding a user's plist."
  (should (null (default-value 'eglot-workspace-configuration))))

(ert-deftest eglot-csharp-test-initialization-options-encode-false ()
  "Disabled boolean settings serialize as JSON false via jsonrpc.

Regression test: these used to be sent as `:false', which
`jsonrpc--json-encode' (`json-serialize' with `:false-object :json-false')
rejects with `wrong-type-argument', so the whole `:csharp' section never
reached csharp-ls.  See CONTRIBUTING.md."
  (eglot-csharp-test--with-server server
    (let ((eglot-csharp-use-metadata-uris nil)
          (eglot-csharp-razor-support nil)
          (eglot-csharp-analyzers-enabled nil)
          (eglot-csharp-apply-formatting-options nil))
      (should (equal (jsonrpc--json-encode
                      (eglot-initialization-options server))
                     (concat "{\"csharp\":{\"useMetadataUris\":false,"
                             "\"razorSupport\":false,"
                             "\"analyzersEnabled\":false,"
                             "\"applyFormattingOptions\":false}}"))))))

(ert-deftest eglot-csharp-test-initialization-options-optional-settings ()
  "String settings are omitted when nil and included when set."
  (eglot-csharp-test--with-server server
    (let ((eglot-csharp-locale nil)
          (eglot-csharp-solution-path-override nil)
          (eglot-csharp-log-level nil))
      (let ((section (plist-get (eglot-initialization-options server)
                                :csharp)))
        (should-not (plist-member section :locale))
        (should-not (plist-member section :solutionPathOverride))
        (should-not (plist-member section :logLevel))))
    (let ((eglot-csharp-locale "en-US")
          (eglot-csharp-solution-path-override "/src/Foo.sln")
          (eglot-csharp-log-level "debug"))
      (let ((section (plist-get (eglot-initialization-options server)
                                :csharp)))
        (should (equal (plist-get section :locale) "en-US"))
        (should (equal (plist-get section :solutionPathOverride) "/src/Foo.sln"))
        (should (equal (plist-get section :logLevel) "debug"))))))

;;; Roslyn: opening the solution

(defmacro eglot-csharp-test--with-tree (dir files &rest body)
  "Run BODY with DIR bound to a temporary directory holding empty FILES."
  (declare (indent 2))
  `(let ((,dir (file-name-as-directory (make-temp-file "eglot-csharp-tree" t))))
     (unwind-protect
         (progn
           (dolist (file ,files)
             (let ((path (expand-file-name file ,dir)))
               (make-directory (file-name-directory path) t)
               (write-region "" nil path)))
           ,@body)
       (delete-directory ,dir t))))

(ert-deftest eglot-csharp-test-roslyn-opens-shallowest-solution ()
  "Roslyn opens the solution nearest the root, ignoring `bin' and `obj'."
  (eglot-csharp-test--with-tree dir '("obj/Stale.sln" "src/deep/Deep.sln"
                                      "src/App.slnx" "src/App.csproj")
    (let ((eglot-csharp-solution-path-override nil))
      (should (equal (eglot-csharp--roslyn-open-notification dir)
                     `(:solution/open
                       (:solution ,(eglot-path-to-uri
                                    (expand-file-name "src/App.slnx" dir)))))))))

(ert-deftest eglot-csharp-test-roslyn-opens-solution-override ()
  "`eglot-csharp-solution-path-override' wins, relative to the root."
  (eglot-csharp-test--with-tree dir '("App.sln" "Other.sln")
    (let ((eglot-csharp-solution-path-override "Other.sln"))
      (should (equal (eglot-csharp--roslyn-open-notification dir)
                     `(:solution/open
                       (:solution ,(eglot-path-to-uri
                                    (expand-file-name "Other.sln" dir)))))))))

(ert-deftest eglot-csharp-test-roslyn-opens-projects-without-solution ()
  "Without a solution, Roslyn opens every project."
  (eglot-csharp-test--with-tree dir '("b/B.csproj" "a/A.csproj" "bin/X.csproj")
    (let ((eglot-csharp-solution-path-override nil))
      (should (equal (eglot-csharp--roslyn-open-notification dir)
                     `(:project/open
                       (:projects ,(vector
                                    (eglot-path-to-uri (expand-file-name "a/A.csproj" dir))
                                    (eglot-path-to-uri (expand-file-name "b/B.csproj" dir))))))))
    (eglot-csharp-test--with-tree dir '("README.md")
      (let ((eglot-csharp-solution-path-override nil))
        (should-not (eglot-csharp--roslyn-open-notification dir))))))

(ert-deftest eglot-csharp-test-roslyn-sends-no-options ()
  "Roslyn gets empty `initializationOptions', so its own auto-loading stays off."
  (eglot-csharp-test--with-tree dir '("App.sln")
    (let* ((proc (make-pipe-process :name "eglot-csharp-test" :noquery t))
           (server (make-instance 'eglot-csharp--roslyn-server :process proc))
           (eglot-csharp-solution-path-override nil))
      (unwind-protect
          (progn
            (setf (eglot--project server) (cons 'transient dir))
            (should (equal (jsonrpc--json-encode
                            (eglot-initialization-options server))
                           "{}"))
            (should (eq (car (eglot-csharp--open-notification server))
                        :solution/open)))
        (delete-process proc)))))

;;; eglot-csharp-cshtml-mode

(ert-deftest eglot-csharp-test-cshtml-mode-derives-from-web-mode ()
  "eglot-csharp-cshtml-mode is a thin web-mode derivative."
  (skip-unless (require 'web-mode nil t))
  (with-temp-buffer
    (eglot-csharp-cshtml-mode)
    (should (derived-mode-p 'web-mode))))

;;; Inert on load

(ert-deftest eglot-csharp-test-handler-installed-on-setup ()
  "The `csharp:/' handler is added by `eglot-csharp--setup', not by loading."
  (let ((entry (cons "\\`csharp:/" #'eglot-csharp--metadata-uri-handler))
        (file-name-handler-alist
         (seq-remove (lambda (e) (eq (cdr e) #'eglot-csharp--metadata-uri-handler))
                     file-name-handler-alist)))
    (load "eglot-csharp" nil t)
    (should-not (member entry file-name-handler-alist))
    (unwind-protect
        (progn
          (eglot-csharp--setup)
          (should (member entry file-name-handler-alist)))
      (advice-remove 'eglot-path-to-uri #'eglot-csharp--path-to-uri))))

(ert-deftest eglot-csharp-test-autoloads-leave-auto-mode-alist-alone ()
  "The package's autoloads don't claim any file extension."
  (let ((dir (file-name-as-directory (make-temp-file "eglot-csharp-autoloads" t))))
    (unwind-protect
        (let ((output (expand-file-name "autoloads.el" dir)))
          (copy-file (locate-library "eglot-csharp.el") dir)
          (loaddefs-generate dir output)
          (with-temp-buffer
            (insert-file-contents output)
            (should (search-forward "eglot-csharp-cshtml-mode" nil t))
            (goto-char (point-min))
            ;; The quoted symbol, as a form would have it; the mode's
            ;; docstring names the variable too.
            (should-not (search-forward "'auto-mode-alist" nil t))))
      (delete-directory dir t))))

(provide 'eglot-csharp-tests)
;;; eglot-csharp-tests.el ends here
