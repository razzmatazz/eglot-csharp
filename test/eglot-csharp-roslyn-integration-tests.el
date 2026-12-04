;;; eglot-csharp-roslyn-integration-tests.el --- Tests against a real Roslyn  -*- lexical-binding: t; -*-

;; Assisted-by: Claude:claude-opus-5-5

;;; Commentary:

;; Runs eglot-csharp against Microsoft's Roslyn language server on the
;; Razor Pages app in test/fixtures/hello, checking that:
;;
;;   - we open the solution ourselves, wherever it is, or the projects
;;     when there's none, and `eglot-csharp-solution-path-override' picks
;;     between several;
;;   - pull diagnostics reach flymake;
;;   - go to definition reaches decompiled sources, whose buffers join
;;     the same connection and navigate on from there;
;;   - go to implementation reaches source-generated code.
;;
;; Roslyn reloads a project after restoring it only once the client
;; reports `obj/project.assets.json' changed, which eglot doesn't, so each
;; test restores its copy of the fixture first, as a user's checkout
;; would be after a build.
;;
;; Needs the .NET SDK and roslyn-language-server, which the Dockerfile's
;; `roslyn' stage adds:
;;   make roslyn-image integration-roslyn
;;
;; The fixture and helpers are shared with the csharp-ls tests, in
;; test/eglot-csharp-itest-common.el.

;;; Code:

(require 'eglot-csharp-itest-common
         (expand-file-name "eglot-csharp-itest-common"
                           (file-name-directory (or load-file-name buffer-file-name))))
(require 'flymake)

(setq eglot-csharp-itest--server 'roslyn)

(cl-defmethod eglot-handle-notification :before
  ((_server eglot-csharp--roslyn-server)
   (_method (eql workspace/projectInitializationComplete)) &rest _)
  "Note that Roslyn has loaded what we asked it to open."
  (setq eglot-csharp-itest--loaded t))

(cl-defmethod eglot-handle-notification :before
  ((_server eglot-csharp--roslyn-server) (_method (eql window/logMessage))
   &key message &allow-other-keys)
  "Note which solution Roslyn's MESSAGE reports loading."
  (when (string-match "Loading \\(.*\\.slnx?\\)\\.\\.\\." message)
    (push (match-string 1 message) eglot-csharp-itest--solutions)))

(defun eglot-csharp-roslyn-itest--restore (dir)
  "Restore the fixture's project under DIR, offline from the image's cache."
  (let ((project (car (directory-files-recursively dir "\\.csproj\\'"))))
    (unless (zerop (call-process "dotnet" nil nil nil "restore" project))
      (ert-fail (format "dotnet restore %s failed" project)))))

(defun eglot-csharp-roslyn-itest--move-into (dir subdir)
  "Move the fixture's files in DIR into SUBDIR of it."
  (let ((target (expand-file-name subdir dir)))
    (make-directory target)
    (dolist (file (directory-files dir nil "\\`[^.]"))
      (unless (member file (list subdir "projects.eld"))
        (rename-file (expand-file-name file dir) (expand-file-name file target))))))

(defun eglot-csharp-roslyn-itest--defines-in-metadata (needle)
  "Assert NEEDLE's definition is decompiled source, and return its buffer."
  (with-current-buffer (eglot-csharp-itest--find-definition needle)
    (should (string-match-p "/MetadataAsSource/" buffer-file-name))
    (should (looking-at-p needle))
    (current-buffer)))

(ert-deftest eglot-csharp-roslyn-itest-opens-solution ()
  "The root's solution is opened, and ASP.NET Core resolves in it."
  (eglot-csharp-itest--with-fixture dir
    (eglot-csharp-roslyn-itest--restore dir)
    (eglot-csharp-itest--visit dir "Program.cs")
    (should (cl-typep (eglot-current-server) 'eglot-csharp--roslyn-server))
    (should (equal eglot-csharp-itest--solutions
                   (list (expand-file-name "Hello.sln" dir))))
    (eglot-csharp-roslyn-itest--defines-in-metadata "WebApplication")))

(ert-deftest eglot-csharp-roslyn-itest-opens-solution-in-subdirectory ()
  "A solution below the root is opened too.
Roslyn's own `--autoLoadProjects' would load nothing here."
  (eglot-csharp-itest--with-fixture dir
    (eglot-csharp-roslyn-itest--move-into dir "src")
    (eglot-csharp-roslyn-itest--restore dir)
    (eglot-csharp-itest--visit dir "src/Program.cs")
    (should (equal eglot-csharp-itest--solutions
                   (list (expand-file-name "src/Hello.sln" dir))))
    (eglot-csharp-roslyn-itest--defines-in-metadata "WebApplication")))

(ert-deftest eglot-csharp-roslyn-itest-solution-path-override ()
  "`eglot-csharp-solution-path-override' picks between several solutions."
  (eglot-csharp-itest--with-fixture dir
    (let ((alt (expand-file-name "Alt.sln" dir)))
      (copy-file (expand-file-name "Hello.sln" dir) alt)
      (eglot-csharp-roslyn-itest--restore dir)
      (let ((eglot-csharp-solution-path-override alt))
        (eglot-csharp-itest--visit dir "Program.cs"))
      (should (equal eglot-csharp-itest--solutions (list alt))))))

(ert-deftest eglot-csharp-roslyn-itest-opens-projects-without-solution ()
  "Without a solution, the projects are opened."
  (eglot-csharp-itest--with-fixture dir
    (delete-file (expand-file-name "Hello.sln" dir))
    (eglot-csharp-roslyn-itest--restore dir)
    (eglot-csharp-itest--visit dir "Program.cs")
    (should-not eglot-csharp-itest--solutions)
    (eglot-csharp-roslyn-itest--defines-in-metadata "WebApplication")))

(ert-deftest eglot-csharp-roslyn-itest-diagnostics ()
  "Roslyn's pull diagnostics reach flymake."
  (skip-unless (fboundp 'eglot--flymake-pull))  ; eglot 1.20+
  (eglot-csharp-itest--with-fixture dir
    (eglot-csharp-roslyn-itest--restore dir)
    (eglot-csharp-itest--visit dir "Program.cs")
    (goto-char (point-max))
    (insert "\nint bad = \"oops\";\n")
    ;; Sent from an idle timer otherwise, which batch never runs.
    (eglot--signal-textDocument/didChange)
    (eglot-csharp-itest--wait
     "CS0029" 30
     (lambda ()
       (flymake-start)
       (accept-process-output nil 0.5)
       (seq-find (lambda (d) (string-match-p "CS0029" (flymake-diagnostic-text d)))
                 (flymake-diagnostics))))))

(ert-deftest eglot-csharp-roslyn-itest-navigate-into-decompiled-sources ()
  "Go to definition reaches decompiled sources."
  (eglot-csharp-itest--with-fixture dir
    (eglot-csharp-roslyn-itest--restore dir)
    (eglot-csharp-itest--visit dir "Program.cs")
    (with-current-buffer (eglot-csharp-roslyn-itest--defines-in-metadata "Console")
      (should (string-suffix-p "/Console.cs" buffer-file-name)))))

(ert-deftest eglot-csharp-roslyn-itest-decompiled-source-shares-connection ()
  "Decompiled source joins the connection that found it, and navigates on.
The files sit outside the project, so eglot would start a second Roslyn
for them, which has nothing loaded."
  (eglot-csharp-itest--with-fixture dir
    (eglot-csharp-roslyn-itest--restore dir)
    (eglot-csharp-itest--visit dir "Program.cs")
    (let ((server (eglot-current-server)))
      (with-current-buffer (eglot-csharp-roslyn-itest--defines-in-metadata "Console")
        ;; Where `eglot-ensure' would connect a second server.
        (run-hooks 'post-command-hook)
        (should (eq (eglot-current-server) server))
        (should (equal (eglot-csharp-itest--servers) (list server)))
        ;; A signature, not the doc comments' `cref's.
        (with-current-buffer (eglot-csharp-itest--find-definition
                              "static \\(TextWriter\\)")
          (should (string-match-p "/MetadataAsSource/" buffer-file-name))
          (should (looking-at-p "TextWriter")))))))

(ert-deftest eglot-csharp-roslyn-itest-navigate-into-source-generated-code ()
  "Go to implementation reaches source-generated code, read-only."
  (eglot-csharp-itest--with-fixture dir
    (eglot-csharp-roslyn-itest--restore dir)
    (eglot-csharp-itest--source-generated dir)))

(provide 'eglot-csharp-roslyn-integration-tests)
;;; eglot-csharp-roslyn-integration-tests.el ends here
