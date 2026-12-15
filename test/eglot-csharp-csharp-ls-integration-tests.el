;;; eglot-csharp-csharp-ls-integration-tests.el --- Tests against a real csharp-ls  -*- lexical-binding: t; -*-

;; Assisted-by: Claude:claude-opus-5-5

;;; Commentary:

;; Runs eglot-csharp against a real csharp-ls on the Razor Pages app in
;; test/fixtures/hello, to check what the unit suite can't:
;;
;;   - csharp-ls reports, as its effective configuration
;;     (`$/csharp/debugInfo'), the settings the package sends and those
;;     the user sets in `eglot-workspace-configuration', including the
;;     solution path from either;
;;   - go to definition reaches decompiled sources, and goes on from
;;     inside them (the `csharp:/' handler and `eglot-path-to-uri' advice),
;;     and opening them leaves the project's own code bound as before;
;;   - go to implementation reaches source-generated code;
;;   - a `.cshtml' buffer shares the `.cs' buffers' connection and
;;     navigates into C#;
;;   - typing `>' in `.cshtml' closes the tag once, also with web-mode's
;;     own auto-closing on, and semantic tokens colour `.cs' and
;;     `.cshtml' buffers, leaving web-mode's faces.
;;
;; Needs the .NET 11 SDK and csharp-ls 0.30.0, which the Dockerfile's
;; `csharp-ls' stage adds:
;;   make csharp-ls-image integration-csharp-ls
;;
;; The fixture and helpers are shared with the Roslyn tests, in
;; test/eglot-csharp-itest-common.el.  New cases can use
;; `eglot-csharp-itest--with-fixture' and `eglot-csharp-itest--visit'.

;;; Code:

(require 'eglot-csharp-itest-common
         (expand-file-name "eglot-csharp-itest-common"
                           (file-name-directory (or load-file-name buffer-file-name))))

(setq eglot-csharp-itest--server 'csharp-ls)

(cl-defmethod eglot-handle-notification :before
  ((_server eglot-csharp--csharp-ls-server) (_method (eql $/progress)) &key value
   &allow-other-keys)
  "Note when csharp-ls's load progress, reported in VALUE, ends."
  (when (equal (plist-get value :kind) "end")
    (setq eglot-csharp-itest--loaded t)))

(cl-defmethod eglot-handle-notification :before
  ((_server eglot-csharp--csharp-ls-server) (_method (eql window/logMessage))
   &key message &allow-other-keys)
  "Note which solution csharp-ls's MESSAGE reports loaded."
  (when (string-match "Finished loading solution \"\\(.*\\)\"" message)
    (push (match-string 1 message) eglot-csharp-itest--solutions)))

(ert-deftest eglot-csharp-csharp-ls-itest-settings-reach-server ()
  "csharp-ls's effective configuration has the package's and the user's settings."
  (eglot-csharp-itest--with-fixture dir
    (let ((eglot-csharp-solution-path-override (expand-file-name "Hello.sln" dir))
          (eglot-workspace-configuration
           '(:csharp (:debug (:debugMode t)  ; `$/csharp/debugInfo' needs it
                      :logLevel "debug" :analyzersEnabled t :locale "de"))))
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

(ert-deftest eglot-csharp-csharp-ls-itest-workspace-configuration-settings ()
  "Settings that steer loading also work from `eglot-workspace-configuration'.
That reaches csharp-ls after `initialize'."
  (eglot-csharp-itest--with-fixture dir
    (let* ((alt (expand-file-name "Alt.sln" dir))
           (eglot-workspace-configuration
            `(:csharp (:solutionPathOverride ,alt :analyzersEnabled t
                       :debug (:debugMode t)))))
      (copy-file (expand-file-name "Hello.sln" dir) alt)
      (eglot-csharp-itest--visit dir "Program.cs")
      (eglot-csharp-itest--wait "Alt.sln to load" eglot-csharp-itest--load-timeout
                                (lambda () (member alt eglot-csharp-itest--solutions)))
      (let ((config (plist-get (jsonrpc-request (eglot-current-server)
                                                :$/csharp/debugInfo nil)
                               :config)))
        (should (equal (plist-get config :solutionPathOverride) alt))
        (should (eq (plist-get config :analyzersEnabled) t))))))

(ert-deftest eglot-csharp-csharp-ls-itest-navigate-into-decompiled-sources ()
  "Go to definition reaches decompiled sources, and on from there."
  (eglot-csharp-itest--with-fixture dir
    (eglot-csharp-itest--visit dir "Program.cs")
    (let ((server (eglot-current-server)))
      (with-current-buffer (eglot-csharp-itest--find-definition "Console")
        (should (string-suffix-p "/System.Console.cs" buffer-file-name))
        (should buffer-read-only)
        (should (eq (eglot-current-server) server))
        ;; The `eglot-path-to-uri' advice.  csharp-ls 0.30.0 also resolves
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

(ert-deftest eglot-csharp-csharp-ls-itest-decompiled-source-stays-out-of-project ()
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

(ert-deftest eglot-csharp-csharp-ls-itest-navigate-into-source-generated-code ()
  "Go to implementation reaches source-generated code, read-only.
Needs csharp-ls 0.30.0; 0.29.0 returns only the declaration."
  (eglot-csharp-itest--with-fixture dir
    (eglot-csharp-itest--source-generated dir)))

(ert-deftest eglot-csharp-csharp-ls-itest-cshtml-shares-connection ()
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

(ert-deftest eglot-csharp-csharp-ls-itest-disable-detaches-only-this-buffer ()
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

;;; `.cshtml': closing tags and semantic tokens

(defvar web-mode-enable-auto-closing)
(defvar web-mode-auto-close-style)

(defun eglot-csharp-csharp-ls-itest--type-start-tag (dir &optional auto-close-style)
  "Type `<div>' on a new line of DIR's Index.cshtml; return that line.
With AUTO-CLOSE-STYLE, web-mode's auto-closing is on in that style
too, as it is by default in a graphical Emacs, with style 1."
  (eglot-csharp-itest--visit dir "Pages/Index.cshtml")
  (setq-local web-mode-enable-auto-closing (and auto-close-style t))
  (when auto-close-style
    (setq-local web-mode-auto-close-style auto-close-style))
  (goto-char (point-max))
  (insert "\n<div")
  ;; Through the command loop, so web-mode's `post-command-hook' runs.
  (execute-kbd-macro ">")
  (string-trim (thing-at-point 'line t)))

(ert-deftest eglot-csharp-csharp-ls-itest-cshtml-closes-tag ()
  "Typing `>' after a start tag in `.cshtml' adds its end tag."
  (skip-unless (require 'web-mode nil t))
  (eglot-csharp-itest--with-fixture dir
    (should (equal (eglot-csharp-csharp-ls-itest--type-start-tag dir)
                   "<div></div>"))
    (should (looking-at-p "</div>"))))

(ert-deftest eglot-csharp-csharp-ls-itest-cshtml-closes-tag-once-web-mode-style-1 ()
  "The end tag isn't doubled with web-mode's auto-closing in style 1."
  (skip-unless (require 'web-mode nil t))
  (eglot-csharp-itest--with-fixture dir
    (should (equal (eglot-csharp-csharp-ls-itest--type-start-tag dir 1)
                   "<div></div>"))))

(ert-deftest eglot-csharp-csharp-ls-itest-cshtml-closes-tag-once-web-mode-style-2 ()
  "The end tag isn't doubled with web-mode's auto-closing in style 2.
That style closes tags on `>', as csharp-ls does."
  (skip-unless (require 'web-mode nil t))
  (eglot-csharp-itest--with-fixture dir
    (should (equal (eglot-csharp-csharp-ls-itest--type-start-tag dir 2)
                   "<div></div>"))))

(defun eglot-csharp-csharp-ls-itest--semantic-faces (needle)
  "Return the `eglot-semantic-' faces on the first match for NEEDLE.
Fontifies the buffer until the server's tokens arrive, or fails."
  (goto-char (point-min))
  (re-search-forward needle)
  (let* ((pos (match-beginning 0))
         (faces (lambda ()
                  (seq-filter (lambda (f)
                                (string-prefix-p "eglot-semantic-"
                                                 (symbol-name f)))
                              (ensure-list (get-text-property pos 'face))))))
    ;; Batch Emacs has no font-lock-mode or jit-lock, so fontify by hand
    ;; until a response has come back and repainted.
    (ignore-errors
      (eglot-csharp-itest--wait
       "semantic tokens" 30
       (lambda ()
         (font-lock-fontify-region (point-min) (point-max))
         (funcall faces))))
    (funcall faces)))

(ert-deftest eglot-csharp-csharp-ls-itest-cs-semantic-tokens ()
  "A `.cs' buffer gets csharp-ls's semantic token faces.
The control for the `.cshtml' test below."
  (skip-unless (fboundp 'eglot-semantic-tokens-mode))
  (eglot-csharp-itest--with-fixture dir
    (eglot-csharp-itest--visit dir "Program.cs")
    (should eglot-semantic-tokens-mode)
    (should (eglot-csharp-csharp-ls-itest--semantic-faces "Console"))))

(ert-deftest eglot-csharp-csharp-ls-itest-cshtml-semantic-tokens ()
  "A `.cshtml' buffer gets semantic token faces and keeps web-mode's."
  (skip-unless (and (fboundp 'eglot-semantic-tokens-mode)
                    (require 'web-mode nil t)))
  (eglot-csharp-itest--with-fixture dir
    (eglot-csharp-itest--visit dir "Pages/Index.cshtml")
    (should eglot-semantic-tokens-mode)
    (let ((tag-faces (lambda ()
                       ;; web-mode paints `font-lock-face', which Emacs
                       ;; shows only where there's no `face'.
                       (goto-char (point-min))
                       (search-forward "<p")
                       (ensure-list (or (get-text-property (1- (point)) 'face)
                                        (get-text-property (1- (point))
                                                           'font-lock-face))))))
      ;; web-mode's own faces first, so a failure below is the tokens'.
      (eglot-semantic-tokens-mode -1)
      (font-lock-fontify-region (point-min) (point-max))
      (should (memq 'web-mode-html-tag-face (funcall tag-faces)))
      (eglot-semantic-tokens-mode 1)
      (should (eglot-csharp-csharp-ls-itest--semantic-faces "Greeting"))
      (should (memq 'web-mode-html-tag-face (funcall tag-faces))))))

(provide 'eglot-csharp-csharp-ls-integration-tests)
;;; eglot-csharp-csharp-ls-integration-tests.el ends here
