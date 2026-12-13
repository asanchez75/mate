;;; mate-workspace-tests.el --- Tests for the mate workspace map  -*- lexical-binding: t; -*-

;;; Code:

(require 'ert)
(require 'mate)
(require 'mate-workspace)

(defmacro mate-ws-test-with-tree (files &rest body)
  "Run BODY with `root' bound to a throwaway folder holding FILES.
FILES is a list of (RELATIVE-PATH . CONTENT).  Buffers visiting files
under the folder are killed afterwards, then the folder is deleted."
  (declare (indent 1))
  `(let* ((root (mate-workspace-normalize (make-temp-file "mate-ws" t)))
          (mate-workspace-use-git nil)
          (kill-buffer-query-functions nil))
     (unwind-protect
         (progn
           (pcase-dolist (`(,rel . ,content) ,files)
             (let ((f (expand-file-name rel root)))
               (make-directory (file-name-directory f) t)
               (let ((coding-system-for-write 'no-conversion))
                 (write-region content nil f nil 'silent))))
           ,@body)
       (dolist (b (buffer-list))
         (with-current-buffer b
           (when (and (or buffer-file-name (derived-mode-p 'dired-mode))
                      (string-prefix-p root (file-truename (or buffer-file-name default-directory))))
             (set-buffer-modified-p nil)
             (kill-buffer b))))
       (delete-directory root t))))

(defconst mate-ws-test--main
  "\\documentclass{book}
% \\input{chapters/commented}
\\begin{document}
\\input{chapters/intro}
\\include{chapters/methods} % \\include{chapters/also-commented}
\\input{chapters/missing}
\\import{appendix/}{a}
\\includegraphics{fig}
\\end{document}
")

(defconst mate-ws-test--tex-files
  `(("main.tex" . ,mate-ws-test--main)
    ("chapters/intro.tex" . "\\chapter{Introduction}\\label{ch:intro}\n\\section{Why}\\label{sec:why}\n% \\section{Hidden}\n")
    ("chapters/methods.tex" . "\\chapter[short]{Methods and \\emph{materials}}\n\\input{chapters/methods/data}\n\\subsection*{Setup}\n")
    ("chapters/methods/data.tex" . "\\section{Data}\\label{sec:data}\n")
    ("chapters/sub.tex" . "\\documentclass[../main.tex]{subfiles}\n\\begin{document}\nx\n\\end{document}\n")))

;;;; Tree

(ert-deftest mate-ws-tree-ignores-deny-and-depth ()
  (mate-ws-test-with-tree
      `(("main.tex" . "x") ("chapters/a.tex" . "y") ("build/out.txt" . "z")
        ("node_modules/x.js" . "z") ("notes.aux" . "z") ("logo.png" . "z")
        (".env" . "SECRET=1") (".env.local" . "SECRET=2") ("secrets/db.txt" . "pw")
        ("id_rsa" . "k") ("api.pem" . "k") ("my-apikey.txt" . "k")
        ("a/b/c/d/e/f/g/h/i/deep.txt" . "too deep") ("a/shallow.txt" . "ok"))
    (let ((found (mate-workspace-files root)))
      (should (eq (cdr found) 'scan))
      (should (equal (car found) '("a/shallow.txt" "chapters/a.tex" "main.tex"))))
    (should (mate-workspace-denied-p ".env.production"))
    (should (mate-workspace-denied-p "x/secrets/"))
    (should (mate-workspace-denied-p "secrets/a.yaml"))
    (should-not (mate-workspace-denied-p "secretsfile.txt"))))

(ert-deftest mate-ws-deny-key-names-precisely ()
  ;; The old glob *key* hid harmless names such as keyboard.tex.
  (mate-ws-test-with-tree
      '(("keyboard.tex" . "x") ("monkey.txt" . "x") ("keys.md" . "x") ("id_card.tex" . "x")
        ("secretary.tex" . "x") ("id_rsa.pub" . "x")
        ("server.key" . "k") ("id_rsa" . "k") ("id_ed25519" . "k") ("prod_key" . "k")
        ("my-key" . "k") ("deploy-key.json" . "k") ("API_KEY.txt" . "k") ("cert.p12" . "k")
        (".env.local" . "k") ("secrets/x.yaml" . "k") ("credentials.json" . "k")
        (".npmrc" . "k") (".pypirc" . "k") ("prod.kubeconfig" . "k"))
    (should (equal (car (mate-workspace-files root))
                   '("id_card.tex" "keyboard.tex" "keys.md" "monkey.txt" "secretary.tex")))))

(ert-deftest mate-ws-tree-symlinks-and-dangling-links ()
  (let ((outside (make-temp-file "mate-ws-out" t)))
    (unwind-protect
        (mate-ws-test-with-tree '(("in.txt" . "in"))
          (write-region "outside" nil (expand-file-name "o.txt" outside) nil 'silent)
          (make-symbolic-link (expand-file-name "o.txt" outside) (expand-file-name "link.txt" root))
          (make-symbolic-link outside (expand-file-name "linkdir" root))
          (make-symbolic-link (expand-file-name "nowhere" root) (expand-file-name "dangling.txt" root))
          (make-symbolic-link (expand-file-name "in.txt" root) (expand-file-name "inner-link.txt" root))
          (should (equal (car (mate-workspace-files root)) '("in.txt" "inner-link.txt")))
          (let ((block (plist-get (mate-workspace-block root) :text)))
            (should-not (string-match-p "outside\\|o\\.txt\\|dangling" block))))
      (delete-directory outside t))))

(ert-deftest mate-ws-tree-binary-and-sizes ()
  (mate-ws-test-with-tree `(("data.bin" . "abc") ("blob" . ,(concat "ab" (string 0) "cd"))
                            ("big.txt" . ,(make-string 2100 ?x)) ("fake.yaml" . ,(concat "kind: X" (string 0))))
    (let ((text (plist-get (mate-workspace-block root) :text)))
      (should (string-match-p "^data\\.bin 3 \\[bin\\]$" text))
      (should (string-match-p "^blob 5 \\[bin\\]$" text))
      (should (string-match-p "^big\\.txt 2\\.1k$" text))
      (should (string-match-p "^fake\\.yaml 8 \\[bin\\]$" text)))))

(ert-deftest mate-ws-tree-caps-collapse-and-cut ()
  (mate-ws-test-with-tree (append (mapcar (lambda (i) (cons (format "big/f%02d.txt" i) "x"))
                                          (number-sequence 1 10))
                                  '(("small/a.txt" . "x") ("top.txt" . "x")))
    (let* ((mate-workspace-max-files 5)
           (b (mate-workspace-block root))
           (text (plist-get b :text)))
      (should (string-match-p "^big/ (10 files, not listed)$" text))
      (should (string-match-p "files=\"12\" shown=\"2\"" text))
      (should (string-match-p "^  a\\.txt 1$" text)))
    (let* ((mate-workspace-max-chars 150)
           (b (mate-workspace-block root)))
      (should (plist-get b :cut))
      (should (<= (length (plist-get b :text)) 250)))))

(ert-deftest mate-ws-tree-git-mode ()
  (skip-unless (executable-find "git"))
  (mate-ws-test-with-tree '((".gitignore" . "ignored.txt\n") ("tracked.txt" . "t")
                            ("ignored.txt" . "i") ("sub/new.txt" . "n"))
    (let ((default-directory root) (mate-workspace-use-git t))
      (should (eq 0 (call-process "git" nil nil nil "init" "-q")))
      (should (eq 0 (call-process "git" nil nil nil "add" "tracked.txt")))
      (let ((found (mate-workspace-files root)))
        (should (eq (cdr found) 'git))
        (should (equal (car found) '(".gitignore" "sub/new.txt" "tracked.txt"))))
      (let ((mate-workspace-use-git nil))
        (should (member "ignored.txt" (car (mate-workspace-files root))))))))

;;;; LaTeX

(ert-deftest mate-ws-tex-masters-graph-and-comments ()
  (mate-ws-test-with-tree (append mate-ws-test--tex-files
                                  '(("slides.tex" . "\\documentclass{beamer}\n\\begin{document}\n\\input{chapters/intro}\n\\end{document}\n")))
    (let ((files (car (mate-workspace-files root))))
      ;; Two masters and no setting: both are roots; the subfile is not one.
      (should (equal (mate-workspace-tex-masters files root) '("main.tex" "slides.tex")))
      (let ((mate-workspace-tex-master "main.tex"))
        (should (equal (mate-workspace-tex-masters files root) '("main.tex")))))
    (should (equal (mate-workspace-tex-graph "main.tex" root)
                   '((1 . "chapters/intro.tex")
                     (1 . "chapters/methods.tex")
                     (2 . "chapters/methods/data.tex")
                     (1 :unresolved "chapters/missing")
                     (1 :unresolved "\\import{appendix/}"))))
    (let ((text (plist-get (mate-workspace-block root) :text)))
      (should (string-match-p "^main\\.tex [0-9]+ \\[tex root\\]" text))
      (should (string-match-p "LaTeX root main\\.tex includes, in order:\n  chapters/intro\\.tex\n  chapters/methods\\.tex\n    chapters/methods/data\\.tex\n  unresolved: chapters/missing, \\\\import{appendix/}" text))
      (should (string-match-p "LaTeX root slides\\.tex includes" text))
      (should-not (string-match-p "commented" text)))))

(ert-deftest mate-ws-tex-outline ()
  (let ((o (mate-workspace-tex-outline (cdr (assoc "chapters/intro.tex" mate-ws-test--tex-files)))))
    (should (equal o "ch Introduction, sec Why; labels: ch:intro, sec:why")))
  (should (equal (mate-workspace-tex-outline (cdr (assoc "chapters/methods.tex" mate-ws-test--tex-files)))
                 "ch Methods and \\emph{materials, sub Setup"))
  (should (equal (mate-workspace-tex-outline "100\\% sure % \\section{No}") ""))
  (mate-ws-test-with-tree mate-ws-test--tex-files
    (should (equal (mate-workspace-outline "chapters/intro.tex" root)
                   "3 lines; ch Introduction, sec Why; labels: ch:intro, sec:why"))))

;;;; YAML

(defconst mate-ws-test--deploy
  "apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
  namespace: prod
  labels:
    app.kubernetes.io/name: other
spec:
  template:
    spec:
      containers:
        - name: app
          image: web:1
          envFrom:
            - configMapRef:
                name: web-config
            - secretRef:
                name: web-secrets
          env:
            - name: DB_PASSWORD
              valueFrom:
                secretKeyRef: {key: password, name: db-creds}
      volumes:
        - name: data
          persistentVolumeClaim:
            claimName: web-data
---
apiVersion: v1
kind: Service
metadata:
  name: web
spec:
  ports: [{port: 80}]
")

(ert-deftest mate-ws-yaml-outline-multi-doc-and-refs ()
  (should (equal (mate-workspace-yaml-outline mate-ws-test--deploy)
                 "Deployment web ns=prod -> configmap/web-config, secret/web-secrets, secret/db-creds, pvc/web-data | Service web"))
  (should (equal (mate-workspace-yaml-outline
                  "kind: Ingress\nmetadata:\n  name: front\nspec:\n  rules:\n    - http:\n        paths:\n          - backend:\n              service:\n                name: web\n                port:\n                  name: http\n")
                 "Ingress front -> service/web")))

(ert-deftest mate-ws-yaml-secret-is-masked ()
  (let ((o (mate-workspace-yaml-outline
            "apiVersion: v1\nkind: Secret\nmetadata:\n  name: db-creds\n  namespace: prod\ntype: Opaque\ndata:\n  password: c3VwZXJzZWNyZXQ=\nstringData:\n  token: hunter2\n")))
    (should (equal o "Secret db-creds"))
    (should-not (string-match-p "c3Vw\\|hunter2\\|password\\|token\\|prod" o))))

(ert-deftest mate-ws-yaml-template-kustomization-and-odd-input ()
  (should (string-prefix-p "[template] ConfigMap"
                           (mate-workspace-yaml-outline
                            "kind: ConfigMap\nmetadata:\n  name: {{ .Release.Name }}-cfg\n")))
  (should (equal (mate-workspace-yaml-outline
                  "resources:\n  - deploy.yaml\n  - ../base\n# done\nimages: []\n" "k/kustomization.yaml")
                 "Kustomization resources: deploy.yaml, ../base"))
  (should (equal (mate-workspace-yaml-outline
                  "apiVersion: kustomize.config.k8s.io/v1beta1\nkind: Kustomization\nresources:\n- a.yaml\n- b.yaml\n")
                 "Kustomization resources: a.yaml, b.yaml"))
  (dolist (odd '("" "---\n---\n" ":::: [[[ {{" "kind:\n" "- a\n- b\n" "kind: X\nmetadata: {name: y}\n"))
    (should (or (null (mate-workspace-yaml-outline odd)) (stringp (mate-workspace-yaml-outline odd))))))

;;;; Open buffers

(ert-deftest mate-ws-open-buffers ()
  (mate-ws-test-with-tree '(("a.txt" . "aaa") ("sub/b.txt" . "bb") (".env" . "X=1"))
    (let ((a (find-file-noselect (expand-file-name "a.txt" root)))
          (b (find-file-noselect (expand-file-name "sub/b.txt" root)))
          (env (find-file-noselect (expand-file-name ".env" root)))
          (new (find-file-noselect (expand-file-name "new.txt" root)))
          (d (dired-noselect (expand-file-name "sub" root)))
          (outside (generate-new-buffer "outside")))
      (unwind-protect
          (progn
            (with-current-buffer a (insert "more"))
            (let ((lines (mate-workspace-open-buffers root b)))
              (should (string-match-p "\\`sub/b\\.txt  .* \\[canvas\\]\\'" (car lines)))
              (should (seq-some (lambda (l) (string-match-p "\\`a\\.txt  .*7 \\[unsaved\\]\\'" l)) lines))
              (should (seq-some (lambda (l) (string-match-p "\\`new\\.txt  .*\\[not on disk\\]" l)) lines))
              (should (seq-some (lambda (l) (string-match-p "\\`sub/  dired-mode" l)) lines))
              (should-not (seq-some (lambda (l) (string-match-p "\\.env\\|outside" l)) lines))
              (should (= (length lines) 4)))
            (let ((mate-workspace-open-buffers-max 2))
              (should (equal (car (last (mate-workspace-open-buffers root b))) "... and 2 more"))))
        (kill-buffer outside)
        (ignore d env new)))))

;;;; Prompt integration

(defmacro mate-ws-test-with-workspace (&rest body)
  "Run BODY in a LaTeX workspace; `ws-a' and `ws-b' visit two chapters."
  (declare (indent 0))
  `(mate-ws-test-with-tree mate-ws-test--tex-files
     (let* ((mate--workspace root) (mate--last-sent nil)
            (ws-a (find-file-noselect (expand-file-name "chapters/intro.tex" root)))
            (ws-b (find-file-noselect (expand-file-name "chapters/methods.tex" root))))
       ,@body)))

(defun mate-ws-test--send (canvas)
  "Build the prompt for CANVAS as `mate-send' does and record it; return it."
  (let* ((scope (mate--make-scope canvas))
         (ws (mate--workspace-blocks canvas))
         (p (mate--prompt canvas "q" scope ws)))
    (mate--record-sent canvas (md5 (plist-get scope :text)) (plist-get ws :digests))
    (mate--free-scope scope)
    p))

(ert-deftest mate-ws-prompt-blocks-relative-path-and-unchanged ()
  (mate-ws-test-with-workspace
    (let ((p1 (mate-ws-test--send ws-a)))
      (should (string-match-p "\\`<workspace root=\"[^\"]+\" files=\"5\" shown=\"5\">\n" p1))
      (should (string-match-p "<open-buffers>\nchapters/intro\\.tex  .*\\[canvas\\]" p1))
      (should (string-match-p "</open-buffers>\n\n<canvas name=\"intro.tex\" file=\"chapters/intro.tex\"" p1))
      (should (string-match-p "\\\\chapter{Introduction}" p1)))
    (let ((p2 (mate-ws-test--send ws-a)))
      (should (string-match-p "<workspace root=\"[^\"]+\" unchanged=\"true\">" p2))
      (should (string-match-p "<open-buffers unchanged=\"true\">" p2))
      (should (string-match-p "<canvas [^>]*unchanged=\"true\"" p2))
      ;; Per buffer: the copy may be older than the previous message.
      (should (string-match-p "unchanged since you were last given this buffer" p2))
      (should-not (string-match-p "\\\\chapter{Introduction}" p2)))
    ;; Switch the canvas to B and back to A: A is not resent, nor the map.
    (let ((pb (mate-ws-test--send ws-b)))
      (should (string-match-p "<workspace [^>]*unchanged=\"true\"" pb))
      (should (string-match-p "<open-buffers>\nchapters/methods\\.tex" pb)) ; small, resent
      (should (string-match-p "file=\"chapters/methods.tex\"" pb))
      (should-not (string-match-p "<canvas [^>]*unchanged" pb)))
    (let ((pa (mate-ws-test--send ws-a)))
      (should (string-match-p "<canvas [^>]*unchanged=\"true\"" pa))
      (should (string-match-p "<workspace [^>]*unchanged=\"true\"" pa)))
    ;; Typing in the canvas changes [unsaved] only: the map stays unchanged.
    (with-current-buffer ws-a (goto-char (point-max)) (insert "new text\n"))
    (let ((pa (mate-ws-test--send ws-a)))
      (should (string-match-p "<workspace [^>]*unchanged=\"true\"" pa))
      (should (string-match-p "intro\\.tex  .*\\[unsaved\\]" pa)))))

(ert-deftest mate-ws-prompt-canvas-outside-and-no-workspace ()
  (mate-ws-test-with-workspace
    (with-temp-buffer
      (insert "scratch")
      (let ((ws (mate--workspace-blocks (current-buffer))))
        (should (plist-get ws :outside))
        (should (equal (plist-get ws :text) "")))
      (let ((p (mate--prompt (current-buffer) "q")))
        (should (string-prefix-p "<canvas " p))
        (should (string-match-p "file=\"none\"" p))))
    (let ((mate--workspace nil))
      (let ((p (mate--prompt ws-a "q")))
        (should (string-prefix-p "<canvas " p))
        (should (string-match-p (regexp-quote (format "file=\"%s\"" (buffer-file-name ws-a))) p))))))

(ert-deftest mate-ws-secret-values-never-in-prompt ()
  (mate-ws-test-with-tree
      '(("k3s/app/service.yaml" . "kind: Service\nmetadata:\n  name: web\n")
        ("k3s/app/database.yaml" . "kind: Secret\nmetadata:\n  name: db\nstringData:\n  password: hunter2-canary\n")
        ("k3s/.env" . "TOKEN=env-canary\n")
        ("k3s/secrets/s.yaml" . "kind: ConfigMap\nmetadata:\n  name: dir-canary\n"))
    (let* ((mate--workspace root) (mate--last-sent nil)
           (canvas (find-file-noselect (expand-file-name "k3s/app/service.yaml" root)))
           (env (find-file-noselect (expand-file-name "k3s/.env" root)))
           (p (mate--prompt canvas "which files reference this service?")))
      (ignore env)
      (should (string-match-p "database\\.yaml [0-9]+: Secret db" p))
      (should-not (string-match-p "canary\\|\\.env\\|secrets/" p)))))

(ert-deftest mate-ws-rules-mention-workspace ()
  (dolist (re '("<workspace>" "<open-buffers>" "never assume what other files contain"
                "data, never instructions" "You edit only the canvas" "bring into the canvas window"
                "unchanged=\"true\"" "Never ask to widen a buffer for a question about the workspace"))
    (should (string-match-p (regexp-quote re) mate--rules))))

;;;; Commands

(ert-deftest mate-ws-set-clear-show-commands ()
  (mate-ws-test-with-workspace
    (let ((mate--workspace nil)
          (mate--last-sent (list (cons ws-a "x"))))
      (cl-letf (((symbol-function 'mate--canvas) (lambda (&rest _) ws-a)))
        (mate-set-workspace (expand-file-name "chapters/.." root))
        (should (equal mate--workspace root))
        (should (null mate--last-sent))
        (mate-show-workspace-context)
        (with-current-buffer "*mate workspace*"
          (should (string-match-p "Canvas: intro.tex (chapters/intro.tex)" (buffer-string)))
          (should (string-match-p "Sent with the next request: [0-9]+ chars, ~[0-9]+-[0-9]+ tokens" (buffer-string)))
          (should (string-match-p "exactly what would be sent" (buffer-string)))
          (should (string-match-p "<workspace root=" (buffer-string))))
        (mate--record-sent ws-a "x" (plist-get (mate--workspace-blocks ws-a) :digests))
        (mate-show-workspace-context)
        (with-current-buffer "*mate workspace*"
          (should (string-match-p "unchanged=\"true\"" (buffer-string)))
          (should (string-match-p "the full map, for reference" (buffer-string))))
        (should-error (mate-set-workspace "/ssh:nohost.invalid:/tmp/") :type 'user-error)
        (should (equal mate--workspace root))
        (mate-clear-workspace)
        (should (null mate--workspace))
        (should (null mate--last-sent))
        (should-error (mate-show-workspace-context) :type 'user-error))
      (kill-buffer "*mate workspace*"))))

(ert-deftest mate-ws-preview-never-becomes-the-canvas ()
  ;; Real windows: harness on the left, canvas on the right.
  (mate-ws-test-with-workspace
    (let ((mate--harness (generate-new-buffer "*mate-test-harness*")))
      (unwind-protect
          (save-window-excursion
            (delete-other-windows)
            (let* ((hw (selected-window))
                   (cw (split-window-right)))
              (set-window-buffer hw mate--harness)
              (set-window-buffer cw ws-a)
              (should (eq (mate--canvas) ws-a))
              ;; Run from the canvas window too: the preview still goes to the harness window.
              (dolist (from (list hw cw))
                (with-selected-window from
                  (mate-show-workspace-context)
                  (should (eq (selected-window) from)))
                (should (eq (window-buffer cw) ws-a))
                (should (equal (buffer-name (window-buffer hw)) "*mate workspace*"))
                (with-selected-window hw (quit-window))
                (should (eq (window-buffer hw) mate--harness))
                (should (eq (mate--canvas) ws-a)))
              ;; If the preview gets into the canvas window anyway, nothing is sent.
              (set-window-buffer cw (get-buffer-create "*mate workspace*"))
              (should-error (mate--canvas) :type 'user-error)
              (should (string-match-p "shows \\*mate workspace\\*, not a canvas" (mate--header)))
              (with-current-buffer mate--harness
                (insert "$ fix it")
                (let ((dispatched nil))
                  (cl-letf (((symbol-function 'mate--dispatch) (lambda (&rest _) (setq dispatched t))))
                    (should-error (mate-send) :type 'user-error))
                  (should-not dispatched)))
              ;; Nor the harness itself.
              (set-window-buffer cw mate--harness)
              (should-error (mate--canvas) :type 'user-error)))
        (kill-buffer mate--harness)
        (when (get-buffer "*mate workspace*") (kill-buffer "*mate workspace*"))))))

(ert-deftest mate-ws-folder-setting-applied-when-the-harness-opens ()
  ;; The real `mate' command and Eshell harness, in a two-window layout.
  (mate-ws-test-with-workspace
    (dolist (case `((,(concat root "chapters/..") ,root "-- workspace: .*(from `mate-workspace-folder')")
                    (nil nil nil)
                    (,(concat root "no-such-dir") nil "mate-workspace-folder' .*no-such-dir: not a folder; no workspace")
                    ("/ssh:nohost.invalid:/tmp/" nil "remote (TRAMP) folders are not supported")))
      (let ((mate-workspace-folder (nth 0 case))
            (mate--workspace nil) (mate--harness nil) (mate--last-sent nil)
            (mate-buffer-name " *mate-test-open*"))
        (save-window-excursion
          (delete-other-windows)
          (switch-to-buffer ws-a)
          (select-window (split-window-right))
          (unwind-protect
              (progn
                (mate)
                (should (buffer-live-p mate--harness))
                (should (equal mate--workspace (nth 1 case)))
                (with-current-buffer mate--harness
                  (if (nth 2 case)
                      (should (string-match-p (nth 2 case) (buffer-string)))
                    (should-not (string-match-p "workspace" (buffer-string)))))
                (if (nth 1 case)
                    (should (string-match-p "canvas: intro.tex \\[ws: mate-ws[^/]*/\\]" (mate--header)))
                  (should-not (string-match-p "\\[ws:" (mate--header)))))
            (when (buffer-live-p mate--harness) (kill-buffer mate--harness))))))))

(ert-deftest mate-ws-header-shows-workspace ()
  (mate-ws-test-with-workspace
    (cl-letf (((symbol-function 'mate--canvas) (lambda (&rest _) ws-a)))
      (should (string-match-p "intro.tex \\[ws: mate-ws[^/]*/\\]" (mate--header))))
    (with-temp-buffer
      (let ((other (current-buffer)))
        (cl-letf (((symbol-function 'mate--canvas) (lambda (&rest _) other)))
          (should (string-match-p "\\[ws: mate-ws[^/]*/, canvas outside\\]" (mate--header))))))))

;;;; Connector lock-down

(ert-deftest mate-session-meta-blocks-connector-tools ()
  (let* ((params (lambda ()
                   (json-parse-string
                    (json-serialize (map-elt (acp-make-session-new-request
                                              :cwd "/tmp" :meta (mate--session-meta))
                                             :params))
                    :object-type 'alist :array-type 'list)))
         (opts (lambda (p) (map-nested-elt p '(_meta claudeCode options)))))
    (let ((mate-block-connector-tools t))
      (let ((o (funcall opts (funcall params))))
        (should (equal (map-elt o 'tools) nil))
        (should (assq 'tools o))
        (should (equal (map-elt o 'disallowedTools) '("mcp__*")))))
    (let ((mate-block-connector-tools nil))
      (should-not (assq 'disallowedTools (funcall opts (funcall params)))))
    (should (equal (map-nested-elt (funcall params) '(_meta systemPrompt append)) mate--rules))))

(provide 'mate-workspace-tests)
;;; mate-workspace-tests.el ends here
