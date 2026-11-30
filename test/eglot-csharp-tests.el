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

(ert-deftest eglot-csharp-test-contact-shape ()
  "eglot-csharp--contact returns (CLASS . PROGRAM-LIST), not a nested list.

Regression test for the contact-function shape bug described in
plans/cshtml-razor-support.md (\"Correction: contact-function shape\") —
see that section for the full trace of why the naive, obvious-looking
shape is broken."
  (let ((eglot-csharp-server-program "csharp-ls"))
    (should (equal (eglot-csharp--contact) '(eglot-csharp--server "csharp-ls")))))

(ert-deftest eglot-csharp-test-contact-respects-customized-server-program ()
  "eglot-csharp--contact re-reads eglot-csharp-server-program on every call."
  (let ((eglot-csharp-server-program "/opt/bin/csharp-ls"))
    (should (equal (eglot-csharp--contact)
                   '(eglot-csharp--server "/opt/bin/csharp-ls")))))

;;; eglot-initialization-options

(defmacro eglot-csharp-test--with-server (var &rest body)
  "Run BODY with VAR bound to a real `eglot-csharp--server' instance.

The instance is backed by a throwaway pipe process rather than an actual
`csharp-ls', so nothing external is spawned; the process and any buffers
created alongside it are cleaned up afterwards."
  (declare (indent 1))
  `(let* ((before (buffer-list))
          (proc (make-pipe-process :name "eglot-csharp-test" :noquery t)))
     (unwind-protect
         (let ((,var (make-instance 'eglot-csharp--server :process proc)))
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
