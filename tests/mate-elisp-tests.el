;;; mate-elisp-tests.el --- Tests for the Lisp tool (docs/design-lisp-tool.md)  -*- lexical-binding: t; -*-

;;; Commentary:

;; Tests for "Lisp as mate's primary tool" (docs/design-lisp-tool.md).
;;
;; The F7 and large-canvas tests were written first (phase 1) and failed;
;; phases 2 and 3 made them pass.  Phase 4 replaced the test that pinned
;; down the cause of the F7 report (no global keys) with one of the lookup.
;;
;; Run:
;;
;;   emacs -Q --batch -L . -L tests -L /path/to/acp.el \
;;     -l tests/mate-elisp-tests.el -f ert-run-tests-batch-and-exit

;;; Code:

(require 'ert)
(require 'mate)

(defun mate-elisp-test--f7-command ()
  "Stands in for the user's F7 command, bound in the global map."
  (interactive))

(defmacro mate-elisp-test--with-global-f7 (&rest body)
  "Run BODY with <f7> bound to `mate-elisp-test--f7-command' globally.
A child of the real global map is installed and removed afterwards, so
the session's own global bindings are untouched."
  (declare (indent 0))
  `(let ((orig (current-global-map))
         (g (make-sparse-keymap)))
     (set-keymap-parent g orig)
     (define-key g (kbd "<f7>") #'mate-elisp-test--f7-command)
     (unwind-protect
         (progn (use-global-map g) ,@body)
       (use-global-map orig))))

(defmacro mate-elisp-test--with-canvas (text &rest body)
  "Run BODY in a fresh buffer named `main_v2.tex' holding TEXT."
  (declare (indent 1))
  `(let ((buf (generate-new-buffer "main_v2.tex")))
     (unwind-protect
         (with-current-buffer buf
           (insert ,text)
           (goto-char (point-min))
           ,@body)
       (kill-buffer buf))))

(defconst mate-elisp-test--f7-request
  "how can I reset the tex file to be compiled with F7? you do not need to send the content of the file, just inspect the emacs function linked with F7"
  "The request of the 2026-12-15 report, verbatim.")

(defun mate-elisp-test--big-tex (chars)
  "Return about CHARS characters of LaTeX with a marker in the middle."
  (let* ((line "Some sentence of the report, long enough to fill a line.\n")
         (n (/ chars (length line)))
         (half (/ n 2)))
    (concat (apply #'concat (make-list half line))
            "UNIQUE-MIDDLE-MARKER\n"
            (apply #'concat (make-list (- n half) line)))))

;;;; Phase 4: the cause of the F7 report, removed

(ert-deftest mate-elisp-global-f7-is-found-by-lookup-not-attached ()
  "A global F7 binding is found on demand, the global map included.
Before phase 4 a key list skipping the global map was attached to
questions that looked like key questions, so F7 never reached the model."
  (mate-elisp-test--with-global-f7
    (mate-elisp-test--with-canvas "\\section{Intro}\n"
      (should (eq (key-binding (kbd "<f7>")) #'mate-elisp-test--f7-command))
      ;; Not attached to the prompt: the model asks for it.
      (let ((p (mate--prompt (current-buffer) mate-elisp-test--f7-request)))
        (should-not (string-match-p "mate-elisp-test--f7-command\\|<keys>" p)))
      ;; Found by the lookup helper once the global map is included.
      (should (string-match-p "pass t" (mate-canvas-keys "f7")))
      (should (equal (mate-canvas-keys "<f7>" t) "<f7>  mate-elisp-test--f7-command"))
      ;; And the reverse lookup from the command.
      (should (equal (substitute-command-keys "\\[mate-elisp-test--f7-command]") "<f7>")))))

;;;; Phase 2: the ELISP block answers the F7 question

(ert-deftest mate-elisp-f7-lookup-reaches-the-model ()
  "The model looks the F7 binding up with Lisp.
The reply holds an ELISP block; mate parses it, evaluates the form in
the canvas buffer (a tier-0 lookup: no y/n) and answers with the value."
  (mate-elisp-test--with-global-f7
    (mate-elisp-test--with-canvas "\\section{Intro}\n"
      (let* ((reply "I will look the key up.\n\n<<<ELISP\n(key-binding (kbd \"<f7>\"))\nELISP>>>\n")
             (forms (mate--parse-elisp reply)))
        (should (equal forms '("(key-binding (kbd \"<f7>\"))")))
        (cl-letf (((symbol-function 'y-or-n-p)
                   (lambda (&rest _) (ert-fail "a tier-0 lookup must not ask"))))
          (let ((answer (mate--elisp-answer (current-buffer) forms 1)))
            (should (string-match-p "<elisp round=\"1\">" (plist-get answer :text)))
            (should (string-match-p
                     "<result form=\"1\">mate-elisp-test--f7-command</result>"
                     (plist-get answer :text)))))))))

(ert-deftest mate-elisp-f7-request-ends-with-the-answer ()
  "The whole F7 exchange, through `mate--finish'.
The first reply asks for the binding with an ELISP block; mate sends the
result back in the same request instead of ending it."
  (mate-elisp-test--with-global-f7
    (mate-elisp-test--with-canvas "\\section{Intro}\n"
      (let ((sent nil)
            (mate--text "<<<ELISP\n(key-binding (kbd \"<f7>\"))\nELISP>>>")
            (mate--busy t) (mate--turn 0) (mate--round 0)
            (mate--run-step 0) (mate--cancelled nil))
        (cl-letf (((symbol-function 'mate--dispatch)
                   (lambda (_canvas prompt &rest _) (setq sent prompt)))
                  ((symbol-function 'mate--say) #'ignore)
                  ((symbol-function 'y-or-n-p)
                   (lambda (&rest _) (ert-fail "a tier-0 lookup must not ask"))))
          (mate--finish (current-buffer) nil 0))
        (should sent)
        (should (string-match-p "mate-elisp-test--f7-command" sent))))))

;;;; Phase 3: the lazy canvas

(ert-deftest mate-elisp-large-canvas-not-sent-up-front ()
  "A 41k canvas is described, not sent.
Above `mate-eager-canvas-chars' the first message names the canvas and
its size; the model reads lines with Lisp only if it needs them."
  (mate-elisp-test--with-canvas (mate-elisp-test--big-tex 41000)
    (let ((p (mate--prompt (current-buffer) mate-elisp-test--f7-request)))
      (should (string-match-p "<canvas name=\"main_v2.tex\"" p))
      (should-not (string-match-p "UNIQUE-MIDDLE-MARKER" p))
      (should (< (length p) 20000)))))

(ert-deftest mate-elisp-large-canvas-does-not-ask-to-send ()
  "The 41k y/n of the report is not asked.
Nothing large is sent up front, so there is nothing to confirm."
  (mate-elisp-test--with-canvas (mate-elisp-test--big-tex 41000)
    (let ((mate--confirmed nil))
      (cl-letf (((symbol-function 'y-or-n-p)
                 (lambda (&rest _) (ert-fail "asked to send the canvas"))))
        (let ((scope (mate--make-scope (current-buffer))))
          (unwind-protect (mate--confirm-size (current-buffer) scope)
            (mate--free-scope scope)))))))

;;;; GUARD: what must not change

(ert-deftest mate-elisp-guard-small-canvas-still-sent-up-front ()
  "GUARD (passes today, must keep passing): a small canvas is sent whole."
  (mate-elisp-test--with-canvas "\\section{Intro}\nsmall-canvas-body\n"
    (should (string-match-p "small-canvas-body"
                            (mate--prompt (current-buffer) "fix the typo")))))

;;;; Phase 2: parsing

(ert-deftest mate-elisp-parse-several-forms-and-comments ()
  (should (equal (mate--parse-elisp "Why.\n<<<ELISP\n(a 1)\n  (b \"x)\")\n;; only a comment\nELISP>>>")
                 '("(a 1)" "(b \"x)\")")))
  (should (equal (mate--parse-elisp "<<<ELISP (a) ELISP>>>") '("(a)")))
  (should-not (mate--parse-elisp "No block here."))
  (should-not (mate--parse-elisp "<<<ELISP\n;; nothing\nELISP>>>")))

(ert-deftest mate-elisp-parse-unreadable-form-is-kept ()
  "An unbalanced form comes back as text; evaluating it reports the error."
  (should (equal (mate--parse-elisp "<<<ELISP\n(a 1)\n(b (c)\nELISP>>>")
                 '("(a 1)" "(b (c)"))))

(ert-deftest mate-elisp-parse-ignores-block-quoted-in-an-edit ()
  (let ((reply (concat "<<<<<<< SEARCH\nold\n=======\n<<<ELISP\n(x)\nELISP>>>\n>>>>>>> REPLACE")))
    (should-not (mate--parse-elisp reply))))

;;;; Phase 2: the policy

(ert-deftest mate-elisp-safe-p-accepts-lookups ()
  (dolist (src '("(key-binding (kbd \"<f7>\"))" "(key-binding [f7])"
                 "(documentation 'car)" "(documentation #'car)"
                 "(mate-canvas-lines 1 10)" "(list (fboundp 'x) (boundp 'y))"
                 "\"just a string\"" "42" "nil"))
    (should (mate--elisp-safe-p (car (read-from-string src))))))

(ert-deftest mate-elisp-safe-p-rejects-everything-else ()
  (dolist (src '("fill-column"                          ; a variable read
                 "(getenv \"HOME\")"                     ; not on the list
                 "(symbol-value 'x)"
                 "(funcall #'key-binding [f7])"          ; indirection
                 "(apply 'documentation '(car))"
                 "(eval '(delete-file \"x\"))"
                 "(key-binding (intern \"x\"))"          ; unsafe argument
                 "(when t (key-binding [f7]))"           ; a macro
                 "(let ((x 1)) x)"                       ; a special form
                 "(documentation (lambda () 1))"         ; a lambda argument
                 "(key-binding . [f7])"))                ; not a proper list
    (should-not (mate--elisp-safe-p (car (read-from-string src))))))

(ert-deftest mate-elisp-safe-p-survives-circular-forms ()
  (should-not (mate--elisp-safe-p (car (read-from-string "#1=(list #1#)")))))

(defmacro mate-elisp-test--answer (forms &rest answers)
  "Evaluate FORMS (strings) in a scratch canvas; y/n replies come from ANSWERS.
Return (ANSWER . ASKED-PROMPTS)."
  `(let ((replies (list ,@answers)) (asked nil))
     (cl-letf (((symbol-function 'y-or-n-p)
                (lambda (prompt &rest _) (push prompt asked) (pop replies))))
       (mate-elisp-test--with-canvas "line one\npassword: hunter2\nline three\n"
         (cons (mate--elisp-answer (current-buffer) ,forms 1) (nreverse asked))))))

(ert-deftest mate-elisp-other-forms-ask-and-can-be-declined ()
  (let* ((r (mate-elisp-test--answer '("(+ 1 2)" "(+ 3 4)") t nil))
         (text (plist-get (car r) :text)))
    (should (= 2 (length (cdr r))))
    (should (string-match-p "Run this Lisp in main_v2.tex\\? (\\+ 1 2)" (nth 0 (cdr r))))
    (should (string-match-p "<result form=\"1\">3</result>" text))
    (should (string-match-p "<error form=\"2\">the user declined" text))
    (should (= 2 (plist-get (car r) :asked)))))

(ert-deftest mate-elisp-file-changing-forms-are-refused-without-asking ()
  (let* ((r (mate-elisp-test--answer '("(delete-file \"x\")"
                                       "(progn (shell-command \"ls\"))"
                                       "(mapc #'rename-file '(\"a\"))")))
         (text (plist-get (car r) :text)))
    (should-not (cdr r))
    (should (string-match-p "<error form=\"1\">refused: delete-file" text))
    (should (string-match-p "<error form=\"2\">refused: shell-command" text))
    (should (string-match-p "<error form=\"3\">refused: rename-file" text))))

(ert-deftest mate-elisp-errors-and-unreadable-forms-go-back-to-the-ai ()
  (let ((text (plist-get (car (mate-elisp-test--answer
                               '("(mate-canvas-lines \"x\")" "(b (c)")))
                         :text)))
    (should (string-match-p "<error form=\"1\">FROM and TO must be line numbers" text))
    (should (string-match-p "<error form=\"2\">cannot read the form" text))))

(ert-deftest mate-elisp-quit-is-caught ()
  "C-g during an approved form ends that form only."
  (let ((text (plist-get (car (mate-elisp-test--answer '("(signal 'quit nil)") t)) :text)))
    (should (string-match-p "<error form=\"1\">interrupted with C-g" text))))

(ert-deftest mate-elisp-results-are-masked-and-capped ()
  (let ((text (plist-get (car (mate-elisp-test--answer '("(mate-canvas-lines 1 3)"))) :text)))
    (should (string-match-p "1: line one" text))
    (should-not (string-match-p "hunter2" text)))
  (let* ((mate-elisp-max-chars 10)
         (text (plist-get (car (mate-elisp-test--answer '("(mate-canvas-lines 1 3)"))) :text)))
    (should (string-match-p "more chars cut" text))))

;;;; Phase 2: helpers

(ert-deftest mate-elisp-canvas-lines-and-search ()
  (mate-elisp-test--with-canvas "alpha\nbeta\ngamma\nbeta again"
    (should (equal (mate-canvas-lines 2 3) "2: beta\n3: gamma"))
    (should (equal (mate-canvas-lines 4 99) "4: beta again"))
    (should (string-match-p "no such lines" (mate-canvas-lines 50 60)))
    (should (equal (mate-canvas-search "beta") "2: beta\n4: beta again"))
    (should (equal (mate-canvas-search "BETA") "(no match)"))
    (should (equal (mate-canvas-search "BETA" t) "2: beta\n4: beta again"))
    (narrow-to-region (point-min) (save-excursion (forward-line 2) (point)))
    (should (string-match-p "visible lines are 1-3" (mate-canvas-lines 4 4)))))

(ert-deftest mate-elisp-canvas-outline-and-info ()
  (mate-elisp-test--with-canvas "\\documentclass{article}\n\\section{Intro}\ntext\n\\subsection*{Data}\n"
    (should (equal (mate-canvas-outline) "2: \\section{Intro}\n4: \\subsection*{Data}"))
    (let ((info (mate-canvas-info)))
      (should (equal (plist-get info :name) "main_v2.tex"))
      (should (= (plist-get info :lines) 5))
      (should (= (plist-get info :chars) (buffer-size))))))

(ert-deftest mate-elisp-function-source ()
  (let ((src (mate-function-source 'mate--parse-elisp 5)))
    (should (string-match-p "mate\\.el, line [0-9]+:\n(defun mate--parse-elisp (reply)" src))
    (should (<= (length (split-string src "\n")) 6)))
  (should (string-match-p "built-in function written in C" (mate-function-source 'car)))
  (should (string-match-p "is not a function" (mate-function-source 'mate-elisp-test--nope))))

(ert-deftest mate-elisp-variable-refuses-secret-names ()
  (defvar mate-elisp-test--api-token "abc")
  (should (string-match-p "refused" (mate-elisp-variable 'mate-elisp-test--api-token)))
  (should (string-match-p "refused" (mate-elisp-variable 'process-environment)))
  (should (equal (mate-elisp-variable 'mate-tool-max-rounds) mate-tool-max-rounds))
  (should (string-match-p "not bound" (mate-elisp-variable 'mate-elisp-test--unbound))))

;;;; Phase 2: inside a request

(defmacro mate-elisp-test--finish (reply &rest body)
  "Run `mate--finish' on REPLY in a scratch canvas; BODY sees `sent' and `said'."
  (declare (indent 1))
  `(mate-elisp-test--with-canvas "\\section{Intro}\n"
     (let ((sent nil) (said nil)
           (mate--text ,reply) (mate--busy t) (mate--turn 0) (mate--round 0)
           (mate--run-step 0) (mate--cancelled nil) (mate--outcome nil))
       (cl-letf (((symbol-function 'mate--dispatch)
                  (lambda (_canvas prompt &rest _) (setq sent prompt)))
                 ((symbol-function 'mate--say) (lambda (s &rest _) (push s said)))
                 ((symbol-function 'mate--note) #'ignore))
         (mate--finish (current-buffer) nil round)
         ,@body))))

(ert-deftest mate-elisp-mixed-with-edits-is-not-run ()
  (let ((round 0))
    (mate-elisp-test--finish
        (concat (mate-elisp-test--block "Intro" "Introduction")
                "\n<<<ELISP\n(+ 1 2)\nELISP>>>")
      (should-not sent)
      (should (seq-some (lambda (s) (string-match-p "not done: an ELISP block cannot be mixed" s)) said))
      (should (equal (buffer-string) "\\section{Introduction}\n"))
      (should-not mate--busy))))

(ert-deftest mate-elisp-round-cap-ends-the-loop ()
  (let ((round 8) (mate-tool-max-rounds 8))
    (mate-elisp-test--finish "<<<ELISP\n(key-binding [f7])\nELISP>>>"
      (should-not sent)
      (should (seq-some (lambda (s) (string-match-p "limit of 8 ELISP rounds" s)) said))
      (should-not mate--busy))))

(ert-deftest mate-elisp-switched-off-is-ignored ()
  (let ((round 0) (mate-elisp-enabled nil))
    (mate-elisp-test--finish "<<<ELISP\n(key-binding [f7])\nELISP>>>"
      (should-not sent)
      (should-not mate--busy))))

(ert-deftest mate-elisp-last-round-footer-says-so ()
  (let ((mate-tool-max-rounds 3))
    (should (string-match-p "round 2 of at most 3" (mate--elisp-footer 2)))
    (should (string-match-p "last round" (mate--elisp-footer 3)))))

;;;; Phase 3: lazy canvas details

(defun mate-elisp-test--big-with (lines)
  "Return a canvas over `mate-eager-canvas-chars' holding LINES in its middle."
  (let ((filler (mate-elisp-test--big-tex 3000)))
    (concat filler (string-join lines "\n") "\n" filler)))

(defun mate-elisp-test--line-of (text)
  "Return the line number of the first line holding TEXT."
  (save-excursion (goto-char (point-min)) (search-forward text) (line-number-at-pos)))

(ert-deftest mate-elisp-lazy-only-without-selection-and-with-the-tool ()
  (let ((mate-eager-canvas-chars 100) (mate-elisp-enabled t) (mate-send-scope 'excerpt))
    (should (mate--lazy-p nil 1 500))
    (should-not (mate--lazy-p nil 1 100))           ; small: sent as today
    (should-not (mate--lazy-p '(5 . 9) 1 500))      ; a selection: excerpt as today
    (let ((mate-send-scope 'full)) (should-not (mate--lazy-p nil 1 500)))
    (let ((mate-elisp-enabled nil)) (should-not (mate--lazy-p nil 1 500)))))

(ert-deftest mate-elisp-lazy-stub-has-size-and-outline ()
  (mate-elisp-test--with-canvas (mate-elisp-test--big-with '("\\section{Methods}" "\\subsection{Data}"))
    (let ((scope (mate--make-scope (current-buffer))))
      (unwind-protect
          (let ((text (plist-get scope :text)))
            (should (eq (plist-get scope :kind) 'lazy))
            (should (string-match-p (format "not sent: %d characters" (buffer-size)) text))
            (should (string-match-p "Outline:\n[0-9]+: \\\\section{Methods}\n[0-9]+: \\\\subsection{Data}" text))
            (should-not (string-match-p "UNIQUE-MIDDLE-MARKER" text)))
        (mate--free-scope scope)))))

(ert-deftest mate-elisp-lazy-edit-needs-a-read-first ()
  "An edit applies only to lines the AI read in this request."
  (mate-elisp-test--with-canvas (mate-elisp-test--big-with '("TARGET line here"))
    (let ((scope (mate--make-scope (current-buffer))))
      (unwind-protect
          (progn
            (let ((r (mate--apply (current-buffer) '(("TARGET line" . "Target line")) scope)))
              (should-not (car r))
              (should (string-match-p "did not read those lines" (cadr r))))
            (mate--elisp-answer (current-buffer) '("(mate-canvas-search \"TARGET\")") 1 scope)
            (let ((r (mate--apply (current-buffer) '(("TARGET line" . "Target line")) scope)))
              (should (equal (car r) '("TARGET line")))
              (should (string-match-p "^Target line here$" (buffer-string)))))
        (mate--free-scope scope)))))

(ert-deftest mate-elisp-lazy-adjacent-reads-merge ()
  "Two reads of neighbouring lines allow an edit that spans both."
  (mate-elisp-test--with-canvas (mate-elisp-test--big-with '("first A" "second B" "third C"))
    (let ((scope (mate--make-scope (current-buffer)))
          (n (mate-elisp-test--line-of "first A")))
      (unwind-protect
          (progn
            (mate--elisp-answer (current-buffer)
                                (list (format "(mate-canvas-lines %d %d)" n n)
                                      (format "(mate-canvas-lines %d %d)" (1+ n) (+ n 2)))
                                1 scope)
            (should (= 1 (length (mate--scope-ranges scope))))
            (let ((r (mate--apply (current-buffer) '(("first A\nsecond B" . "first a\nsecond b")) scope)))
              (should (equal (car r) '("first A\nsecond B")))))
        (mate--free-scope scope)))))

(ert-deftest mate-elisp-lazy-reads-outside-a-scope-record-nothing ()
  "Helpers called outside a request, or for an eager scope, change nothing."
  (mate-elisp-test--with-canvas "short\ncanvas\n"
    (let ((scope (mate--make-scope (current-buffer))))
      (unwind-protect
          (progn
            (should (eq (plist-get scope :kind) 'full))
            (mate--elisp-answer (current-buffer) '("(mate-canvas-lines 1 2)") 1 scope)
            (should-not (plist-get scope :ranges)))
        (mate--free-scope scope)))))

(ert-deftest mate-elisp-lazy-free-scope-releases-range-markers ()
  (mate-elisp-test--with-canvas (mate-elisp-test--big-with '("TARGET"))
    (let ((scope (mate--make-scope (current-buffer))))
      (mate--elisp-answer (current-buffer) '("(mate-canvas-search \"TARGET\")") 1 scope)
      (let ((r (car (plist-get scope :ranges))))
        (should (marker-buffer (car r)))
        (mate--free-scope scope)
        (should-not (marker-buffer (car r)))
        (should-not (marker-buffer (cdr r)))))))

(ert-deftest mate-elisp-lazy-unchanged-is-said-but-stub-still-sent ()
  (mate-elisp-test--with-canvas (mate-elisp-test--big-tex 41000)
    (let* ((scope (mate--make-scope (current-buffer)))
           (mate--last-sent (list (cons (current-buffer) (mate--scope-digest scope)))))
      (unwind-protect
          (let ((p (mate--prompt (current-buffer) "x" scope)))
            (should (string-match-p "unchanged=\"true\"" p))
            (should (string-match-p "unchanged since your last request" p))
            (should (string-match-p "not sent: 41" p)))
        (mate--free-scope scope))
      ;; One changed character, same size: the digest still differs.
      (goto-char (point-max)) (delete-char -1) (insert "!")
      (let ((scope2 (mate--make-scope (current-buffer))))
        (unwind-protect
            (should-not (equal (mate--scope-digest scope2)
                               (alist-get (current-buffer) mate--last-sent)))
          (mate--free-scope scope2))))))

(ert-deftest mate-elisp-many-reads-ask-once-past-the-confirm-size ()
  "Lisp results that add up past `mate-confirm-chars' ask once per canvas."
  (let ((round 0) (mate-confirm-chars 5) (mate--confirmed nil) (mate--read-chars 0)
        (answer nil))
    (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) answer)))
      (mate-elisp-test--finish "<<<ELISP\n(mate-canvas-lines 1 1)\nELISP>>>"
        (should-not sent)
        (should (seq-some (lambda (s) (string-match-p "you declined" s)) said))
        (should-not mate--busy))
      (setq answer t)
      (mate-elisp-test--finish "<<<ELISP\n(mate-canvas-lines 1 1)\nELISP>>>"
        (should sent)
        (should (= 1 (length mate--confirmed)))))))

(defun mate-elisp-test--block (old new)
  (format "<<<<<<< SEARCH\n%s\n=======\n%s\n>>>>>>> REPLACE" old new))

(provide 'mate-elisp-tests)
;;; mate-elisp-tests.el ends here
