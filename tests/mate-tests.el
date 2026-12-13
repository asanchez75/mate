;;; mate-tests.el --- Tests for mate  -*- lexical-binding: t; -*-

;;; Code:

(require 'ert)
(require 'mate)

;; The tests open and kill Eshell buffers; Eshell would read and rewrite
;; the user's own history files under `user-emacs-directory'.
(setq eshell-history-file-name nil eshell-last-dir-ring-file-name nil)

(defmacro mate-test-with-buffer (text &rest body)
  "Run BODY in a fresh, undo-enabled buffer named `canvas' holding TEXT."
  (declare (indent 1))
  `(let ((buf (generate-new-buffer "canvas")))
     (unwind-protect
         (with-current-buffer buf
           (buffer-enable-undo)
           (insert ,text)
           (setq buffer-undo-list nil)
           ,@body)
       (kill-buffer buf))))

(defun mate-test--block (old new)
  (format "<<<<<<< SEARCH\n%s\n=======\n%s\n>>>>>>> REPLACE" old new))

(ert-deftest mate-parse-blocks ()
  (let ((reply (concat "Fixed it.\n\n"
                       (mate-test--block "a\nb" "A\nB") "\n\nand\n\n"
                       (mate-test--block "x" "") "\n")))
    (should (equal (mate--parse reply) '(("a\nb" . "A\nB") ("x" . ""))))))

(ert-deftest mate-parse-none-and-malformed ()
  (should (null (mate--parse "Just an answer.")))
  (should (null (mate--parse "<<<<<<< SEARCH\nx\n=======\ny\n"))))

(ert-deftest mate-apply-unique ()
  (mate-test-with-buffer "- Fridya\n- budjet\n- Monday\n"
    (let ((r (mate--apply (current-buffer) '(("Fridya" . "Friday") ("budjet" . "budget")))))
      (should (equal (car r) '("Fridya" "budjet")))
      (should (null (cdr r)))
      (should (equal (buffer-string) "- Friday\n- budget\n- Monday\n")))))

(ert-deftest mate-apply-skips-missing-and-ambiguous ()
  (mate-test-with-buffer "aa bb aa"
    (let ((r (mate--apply (current-buffer) '(("zz" . "x") ("aa" . "x") ("" . "x") ("bb" . "BB")))))
      (should (equal (car r) '("bb")))
      (should (= (length (cdr r)) 3))
      (should (string-match-p "not found" (nth 0 (cdr r))))
      (should (string-match-p "2 places" (nth 1 (cdr r))))
      (should (string-match-p "empty" (nth 2 (cdr r))))
      (should (equal (buffer-string) "aa BB aa")))))

(ert-deftest mate-apply-respects-hand-edit ()
  "The AI read `world'; the user then changed it by hand."
  (mate-test-with-buffer "hello there"
    (let ((r (mate--apply (current-buffer) '(("world" . "moon")))))
      (should (null (car r)))
      (should (equal (buffer-string) "hello there")))))

(ert-deftest mate-apply-read-only-is-skipped-not-fatal ()
  (mate-test-with-buffer "keep"
    (setq buffer-read-only t)
    (let ((r (mate--apply (current-buffer) '(("keep" . "lose")))))
      (should (null (car r)))
      (should (string-match-p "read-only" (car (cdr r))))
      (should (equal (buffer-string) "keep")))))

(ert-deftest mate-apply-is-one-undo-step ()
  (mate-test-with-buffer "one two three"
    (let ((before (buffer-string)))
      (mate--apply (current-buffer) '(("one" . "1") ("two" . "2") ("three" . "3")))
      (should (equal (buffer-string) "1 2 3"))
      ;; The command loop adds this boundary before `C-/'; batch Emacs has none.
      (undo-boundary)
      (let ((last-command nil)) (undo))
      (should (equal (buffer-string) before)))))

(ert-deftest mate-apply-respects-narrowing ()
  "Hidden text is neither sent nor edited."
  (mate-test-with-buffer "alpha beta gamma"
    (narrow-to-region 1 6)
    (let ((r (mate--apply (current-buffer) '(("gamma" . "GAMMA") ("alpha" . "ALPHA")))))
      (should (equal (car r) '("alpha")))
      (should (= 1 (length (cdr r)))))
    (widen)
    (should (equal (buffer-string) "ALPHA beta gamma"))))

(ert-deftest mate-prompt-contains-canvas-and-request ()
  (mate-test-with-buffer "some text"
    (let ((p (mate--prompt (current-buffer) "fix it")))
      (should (string-match-p "<canvas name=\"canvas" p))
      (should (string-match-p "some text" p))
      (should (string-suffix-p "fix it" p)))))

(ert-deftest mate-prompt-refuses-large-canvas ()
  (mate-test-with-buffer (make-string 20 ?x)
    (let ((mate-max-chars 10))
      (should-error (mate--prompt (current-buffer) "x") :type 'user-error))))

(ert-deftest mate-summary-reports-skips-and-malformed ()
  (let* ((reply (concat "Done.\n" (mate-test--block "a" "b")))
         (ok (mate--summary reply (mate--parse reply) '(("a") . nil)))
         (bad (mate--summary reply (mate--parse reply) '(nil . ("text not found: \"a\""))))
         (mal (mate--summary "<<<<<<< SEARCH\nx" nil '(nil . nil)))
         (none (mate--summary "Just talk." nil '(nil . nil))))
    (should (string-match-p "applied 1 edit;" (car (nth 1 ok))))
    (should (string-match-p "SKIPPED 1" (car (nth 1 bad))))
    (should (string-match-p "text not found" (car (nth 2 bad))))
    (should (string-match-p "no complete block" (car (nth 1 mal))))
    (should (equal (car (car none)) "ai> Just talk."))
    (should (equal (car (nth 1 none)) "-- no edits"))))

(ert-deftest mate-canvas-is-the-only-other-window ()
  (let ((other (generate-new-buffer "other")))
    (unwind-protect
        (save-window-excursion
          (delete-other-windows)
          (let ((self (selected-window)))
            (should-error (mate--canvas self) :type 'user-error)
            (let ((w2 (split-window-right)))
              (set-window-buffer w2 other)
              (should (eq (mate--canvas self) other))
              (let ((w3 (split-window w2 nil 'below)))
                (set-window-buffer w3 (current-buffer))
                (should-error (mate--canvas self) :type 'user-error)))))
      (kill-buffer other))))

;;;; RUN blocks: parsing, allowed commands, checks, execution

(defun mate-test--run (json)
  (format "Text.\n<<<RUN %s RUN>>>\n" json))

(ert-deftest mate-parse-run ()
  (should (null (mate--parse-run "Just text.")))
  (let ((r (mate--parse-run
            (mate-test--run
             "{\"command\": \"dired-do-rename\", \"file\": \"a.txt\", \"answers\": [\"b.txt\"]}"))))
    (should (car r))
    (should (equal (plist-get (cdr r) :command) "dired-do-rename"))
    (should (equal (plist-get (cdr r) :file) "a.txt"))
    (should (equal (plist-get (cdr r) :answers) '("b.txt"))))
  (let ((r (mate--parse-run
            (mate-test--run "{\"command\": \"save-buffer\", \"file\": null, \"answers\": []}"))))
    (should (car r))
    (should (null (plist-get (cdr r) :file)))
    (should (null (plist-get (cdr r) :extra))))
  (should-not (car (mate--parse-run (mate-test--run "{not json}"))))
  (should-not (car (mate--parse-run (mate-test--run "{\"answers\": []}"))))
  (should-not (car (mate--parse-run
                    (mate-test--run "{\"command\": \"x\", \"answers\": [1]}"))))
  (should-not (car (mate--parse-run "<<<RUN {\"command\": \"x\"}")))
  (let ((r (mate--parse-run
            (concat (mate-test--run "{\"command\": \"a\"}")
                    (mate-test--run "{\"command\": \"b\"}")))))
    (should (equal (plist-get (cdr r) :command) "a"))
    (should (plist-get (cdr r) :extra))))

(ert-deftest mate-summary-hides-run-block-and-no-edits-line ()
  (let ((lines (mate--summary
                (mate-test--run "{\"command\": \"save-buffer\"}") nil '(nil . nil))))
    (should (equal (mapcar #'car lines) '("ai> Text.")))))

(ert-deftest mate-prompt-names-file-and-modes ()
  (mate-test-with-buffer "hi"
    (text-mode)
    (visual-line-mode 1)
    (setq buffer-file-name "/tmp/some-file.txt")
    (let ((p (mate--prompt (current-buffer) "x")))
      (should (string-match-p "file=\"/tmp/some-file.txt\"" p))
      (should (string-match-p "mode=\"text-mode\"" p))
      (should (string-match-p "minor-modes=\"[^\"]*visual-line-mode" p)))
    (set-buffer-modified-p nil)
    (setq buffer-file-name nil)))

(ert-deftest mate-mode-chain ()
  (should (equal (mate--mode-chain 'emacs-lisp-mode)
                 (list 'emacs-lisp-mode 'lisp-data-mode 'prog-mode))))

(defmacro mate-test-with-dir (&rest body)
  "Run BODY with `dir' bound to a temp directory holding a.txt, b.txt, notes.md."
  (declare (indent 0))
  `(let* ((dir (file-name-as-directory (make-temp-file "ecanvas" t)))
          (trash (file-name-as-directory (make-temp-file "ecanvas-trash" t)))
          (trash-directory trash)
          (kill-buffer-query-functions nil))
     (unwind-protect
         (progn
           (write-region "tiny\n" nil (concat dir "a.txt") nil 'silent)
           (write-region "bbbb\n" nil (concat dir "b.txt") nil 'silent)
           (write-region "nnnn\n" nil (concat dir "notes.md") nil 'silent)
           ,@body)
       (ignore-errors (kill-buffer (get-buffer (file-name-nondirectory (directory-file-name dir)))))
       (delete-directory dir t)
       (delete-directory trash t))))

(defun mate-test--run-plist (cmd file answers)
  (list :command cmd :file file :answers answers))

(ert-deftest mate-allowed-commands-strict ()
  (mate-test-with-dir
    (let ((buf (dired-noselect dir)))
      (unwind-protect
          (let ((allowed (mate--allowed-commands buf)))
            (should (memq 'dired-do-rename allowed))
            (should (memq 'dired-create-directory allowed))
            (should (memq 'shell-command allowed))
            (should-not (memq 'eval-expression allowed))
            (should-not (memq 'save-buffer allowed)))
        (kill-buffer buf)))))

(ert-deftest mate-allowed-commands-file-and-minor-modes ()
  (mate-test-with-buffer "x"
    (text-mode)
    (visual-line-mode 1)
    (let ((allowed (mate--allowed-commands (current-buffer))))
      (should (memq 'visual-line-mode allowed))
      (should-not (memq 'save-buffer allowed))
      (should (memq 'shell-command allowed)))
    (setq buffer-file-name "/tmp/x.txt")
    (let ((allowed (mate--allowed-commands (current-buffer))))
      (should (memq 'rename-visited-file allowed))
      (should (memq 'save-buffer allowed)))
    (set-buffer-modified-p nil)
    (setq buffer-file-name nil)))

(ert-deftest mate-check-run ()
  (mate-test-with-dir
    (let ((buf (dired-noselect dir)))
      (unwind-protect
          (let ((ok (lambda (cmd file) (mate--check-run
                                        buf (mate-test--run-plist cmd file nil)))))
            (should (null (funcall ok "dired-do-rename" "a.txt")))
            (should (null (funcall ok "dired-do-rename" ".")))
            (should (string-match-p "not in the directory listing" (funcall ok "dired-do-rename" "nope.txt")))
            (should (string-match-p "not in the directory listing" (funcall ok "dired-do-rename" "../x")))
            (should (string-match-p "not a known Emacs command" (funcall ok "no-such-command-xyz" nil)))
            (should (string-match-p "not a known Emacs command" (funcall ok "dired-get-filename" nil)))
            (should (string-match-p "not a command of this buffer" (funcall ok "eval-expression" nil)))
            (let ((mate-command-scope 'any))
              (should (null (funcall ok "eval-expression" nil))))
            (with-temp-buffer
              (setq-local mate-command-scope 'any)
              (should (string-match-p "only applies to a Dired"
                                      (mate--check-run
                                       (current-buffer)
                                       (mate-test--run-plist "save-buffer" "a.txt" nil))))))
        (kill-buffer buf)))))

(defun mate-test--execute (buf cmd file answers &optional confirm)
  "Execute CMD in Dired BUF; CONFIRM (default t) is the user's answer."
  (cl-letf (((symbol-function 'mate--confirm) (lambda (&rest _) (if (eq confirm 'no) nil t))))
    (let ((run (mate-test--run-plist cmd file answers)))
      (if (mate--confirm (intern cmd) file)
          (mate--execute buf run)
        (cons "declined" 'shadow)))))

(ert-deftest mate-execute-rename-mkdir-copy ()
  (mate-test-with-dir
    (let ((buf (dired-noselect dir)))
      (unwind-protect
          (progn
            (should (eq (cdr (mate-test--execute buf "dired-do-rename" "a.txt" '("alpha.txt")))
                        'success))
            (should (file-exists-p (concat dir "alpha.txt")))
            (should-not (file-exists-p (concat dir "a.txt")))
            (should (eq (cdr (mate-test--execute buf "dired-create-directory" nil '("box")))
                        'success))
            (should (file-directory-p (concat dir "box")))
            (should (eq (cdr (mate-test--execute buf "dired-do-copy" "b.txt" '("box/")))
                        'success))
            (should (file-exists-p (concat dir "box/b.txt")))
            (should (file-exists-p (concat dir "b.txt"))))
        (kill-buffer buf)))))

(ert-deftest mate-execute-delete-goes-to-trash ()
  (mate-test-with-dir
    (let ((buf (dired-noselect dir))
          (delete-by-moving-to-trash nil))
      (unwind-protect
          (progn
            (should (eq (cdr (mate-test--execute buf "dired-do-delete" "notes.md" '("yes")))
                        'success))
            (should-not (file-exists-p (concat dir "notes.md")))
            (should (directory-files trash nil "notes")))
        (kill-buffer buf)))))

(ert-deftest mate-execute-declined-runs-nothing ()
  (mate-test-with-dir
    (let ((buf (dired-noselect dir)))
      (unwind-protect
          (progn
            (mate-test--execute buf "dired-do-delete" "notes.md" '("yes") 'no)
            (should (file-exists-p (concat dir "notes.md"))))
        (kill-buffer buf)))))

(ert-deftest mate-execute-missing-and-unused-answers ()
  (mate-test-with-dir
    (let ((buf (dired-noselect dir)))
      (unwind-protect
          (progn
            (let ((r (mate-test--execute buf "dired-do-rename" "a.txt" nil)))
              (should (eq (cdr r) 'error))
              (should (string-match-p "more input than the AI gave" (car r)))
              (should (file-exists-p (concat dir "a.txt"))))
            (let ((r (mate-test--execute buf "dired-do-rename" "a.txt" '("z.txt" "extra"))))
              (should (eq (cdr r) 'success))
              (should (string-match-p "1 of the AI's answers were not used" (car r))))
            (dolist (pair mate--answered-prompts)
              (should-not (advice-member-p (cdr pair) (car pair)))))
        (kill-buffer buf)))))

(ert-deftest mate-execute-shell-command-whole-folder ()
  (mate-test-with-dir
    (let ((buf (dired-noselect dir)))
      (unwind-protect
          (progn
            (should (null (mate--check-run
                           buf (mate-test--run-plist "shell-command" nil '("ls")))))
            (let ((r (mate-test--execute buf "shell-command" nil '("ls"))))
              (should (eq (cdr r) 'success))
              (with-current-buffer "*Shell Command Output*"
                (should (string-match-p "a.txt" (buffer-string)))
                (should (string-match-p "notes.md" (buffer-string))))))
        (kill-buffer buf)))))

(ert-deftest mate-execute-refuses-vanished-file ()
  (mate-test-with-dir
    (let ((buf (dired-noselect dir)))
      (unwind-protect
          (progn
            (delete-file (concat dir "a.txt"))
            (with-current-buffer buf (revert-buffer))
            (let ((r (mate-test--execute buf "dired-do-rename" "a.txt" '("x"))))
              (should (eq (cdr r) 'error))
              (should (string-match-p "no longer in the listing" (car r)))))
        (kill-buffer buf)))))

(ert-deftest mate-execute-file-buffer-rename ()
  (mate-test-with-dir
    (let ((buf (find-file-noselect (concat dir "a.txt"))))
      (unwind-protect
          (progn
            (should (null (mate--check-run
                           buf (mate-test--run-plist "rename-visited-file" nil '("renamed.txt")))))
            (should (eq (cdr (mate-test--execute buf "rename-visited-file" nil '("renamed.txt")))
                        'success))
            (should (file-exists-p (concat dir "renamed.txt")))
            (should-not (file-exists-p (concat dir "a.txt")))
            (should (equal (buffer-file-name buf) (concat dir "renamed.txt"))))
        (kill-buffer buf)))))

(ert-deftest mate-history-browse ()
  (with-temp-buffer
    (setq-local mate--history nil)
    (insert "$ ")
    (cl-letf (((symbol-function 'eshell-bol) (lambda () (goto-char 3))))
      (let ((input (lambda () (buffer-substring-no-properties 3 (point-max)))))
        (mate--remember "first")
        (mate--remember "second")
        (mate--remember "second")
        (should (equal mate--history '("second" "first")))
        (insert "draft")
        (mate-previous-input)
        (should (equal (funcall input) "second"))
        (mate-previous-input)
        (should (equal (funcall input) "first"))
        (mate-previous-input)
        (should (equal (funcall input) "first"))
        (mate-next-input)
        (should (equal (funcall input) "second"))
        (mate-next-input)
        (should (equal (funcall input) "draft"))
        (mate-next-input)
        (should (equal (funcall input) "draft"))))))

(ert-deftest mate-prompt-includes-selection ()
  (mate-test-with-buffer "alpha beta gamma"
    (should-not (string-match-p "<selection>" (mate--prompt (current-buffer) "x")))
    (set-mark 7)
    (goto-char 11)
    (setq mark-active t)
    (should (equal (mate--selection (current-buffer)) '(7 . 11)))
    (let ((p (mate--prompt (current-buffer) "upcase it")))
      (should (string-match-p "<selection>\nbeta\n</selection>\n\nupcase it\\'" p)))
    (setq mark-active nil)
    (should-not (mate--selection (current-buffer)))))

(defvar evil-visual-beginning)
(defvar evil-visual-end)

(ert-deftest mate-selection-uses-evil-visual-markers ()
  ;; What a mouse click into the harness leaves behind: the canvas is
  ;; still in visual state (and highlighted), but the mark is inactive
  ;; and point sits elsewhere.  Evil's markers are what is shown.
  (mate-test-with-buffer "one\ntwo\nthree\nfour\n"
    (set-mark 1)
    (goto-char 15)
    (setq mark-active nil)
    (setq-local evil-visual-beginning (copy-marker 5))
    (setq-local evil-visual-end (copy-marker 15))
    (cl-letf (((symbol-function 'evil-visual-state-p) (lambda (&rest _) t)))
      (should (equal (mate--selection (current-buffer)) '(5 . 15)))
      (should (string-match-p "<selection>\ntwo\nthree\n\n</selection>"
                              (mate--prompt (current-buffer) "x"))))
    ;; Out of visual state the stale markers are ignored.
    (cl-letf (((symbol-function 'evil-visual-state-p) (lambda (&rest _) nil)))
      (should-not (mate--selection (current-buffer))))))

(ert-deftest mate-selection-real-evil-visual-line ()
  (skip-unless (require 'evil nil t))
  (mate-test-with-buffer "one\ntwo\nthree\nfour\n"
    (switch-to-buffer (current-buffer))
    (evil-local-mode 1)
    (goto-char 5)
    (evil-visual-line)
    (evil-next-line)
    (evil-visual-refresh)
    ;; Simulate leaving the window by a mouse click.
    (setq mark-active nil)
    (goto-char 15)
    (should (equal (mate--selection (current-buffer)) '(5 . 15)))))

(ert-deftest mate-refresh-canvas-only-for-magit ()
  (let (calls)
    (cl-letf (((symbol-function 'magit-refresh) (lambda () (push 'refreshed calls))))
      (with-temp-buffer (mate--refresh-canvas))
      (should-not calls)
      (with-temp-buffer
        (define-derived-mode mate-test-magit-mode special-mode "x")
        (put 'mate-test-magit-mode 'derived-mode-parent 'magit-mode)
        (mate-test-magit-mode)
        (mate--refresh-canvas)
        (should (equal calls '(refreshed)))))))

(ert-deftest mate-key-list-and-question-prompt ()
  (let ((map (make-sparse-keymap)) (inner (make-sparse-keymap)))
    (define-key map (kbd "M") #'forward-word)
    (define-key inner (kbd "a") #'backward-word)
    (define-key map (kbd "x") inner)
    (mate-test-with-buffer "text"
      (use-local-map map)
      (let ((keys (mate--key-list (current-buffer))))
        (should (string-match-p "^M  forward-word$" keys))
        (should (string-match-p "^x a  backward-word$" keys)))
      (should (string-match-p "<keys>\n[^<]*M  forward-word"
                              (mate--prompt (current-buffer) "which key adds a remote?")))
      (should-not (string-match-p "<keys>" (mate--prompt (current-buffer) "fix the typo")))
      (let ((mate-max-key-chars 5))
        (should (string-suffix-p "..." (mate--key-list (current-buffer))))))))

(ert-deftest mate-layout-lines-reads-transient-layout ()
  (let ((layout [2 nil ([transient-column (:description "Args")
                         ((transient-switch :key "-f" :description "Fetch after add"
                                            :argument "-f" :command transient:x:-f))]
                        [transient-column nil
                         ((transient-suffix :key "a" :description "Add" :command my-add)
                          (transient-suffix :key "r" :command my-rename))])]))
    (should (equal (mate--layout-lines layout)
                   '("-f  Fetch after add  (-f)" "a  Add  [my-add]" "r  [my-rename]")))))

(ert-deftest mate-layout-lines-reads-older-transient-layout ()
  ;; Emacs 29's built-in Transient stores suffixes as (LEVEL CLASS PLIST).
  (let ((layout '([1 transient-columns nil
                   ([1 transient-column (:description "Actions")
                    ((1 transient-suffix (:key "a" :description "Add" :command my-add))
                     (1 transient-switch (:key "-f" :description "Fetch" :argument "--fetch"
                                               :command transient:m:--fetch)))])])))
    (should (equal (mate--layout-lines layout)
                   '("a  Add  [my-add]" "-f  Fetch  (--fetch)")))))

(ert-deftest mate-menu-ranking-uses-stems-and-whole-words ()
  (should (equal (mate--question-words "which key amends the last commit")
                 '("amend" "last" "commit")))
  (should (> (mate--menu-score '("amend") '("a  Amend  [m-amend]"))
             (mate--menu-score '("amend") '("a  Amendment  [m-x]"))))
  (should (= 0 (mate--menu-score '("zzz") '("a  Add  [m-add]")))))

(ert-deftest mate-relevant-menus-from-real-transient ()
  (skip-unless (and (require 'transient nil t) (fboundp 'transient-define-prefix)))
  ;; `eval': the macro must not be expanded before `transient' is loaded.
  (eval '(transient-define-prefix mate-test-menu ()
           "Test menu."
           [["Actions" ("a" "Add a remote" mate-test-add)
             ("r" "Rename it" mate-test-rename)]])
        t)
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "M") #'mate-test-menu)
    (mate-test-with-buffer "x"
      (use-local-map map)
      (let ((m (mate--relevant-menus (current-buffer) "which key adds a remote")))
        (should (string-match-p "== mate-test-menu (open with `M`)" m))
        (should (string-match-p "a  Add a remote  \\[mate-test-add\\]" m)))
      (should (string-empty-p (mate--relevant-menus (current-buffer) "zzzz qqqq"))))))

;;;; Markdown tables in replies

(defconst mate-test--table
  "| # | Command | Key |\n|---|---|---|\n| 1 | `dired-find-file` | `RET` |\n| 10 | **up** | ^ |")

(ert-deftest mate-tables-align-columns-and-strip-markers ()
  (let ((out (mate--render-tables mate-test--table 80)))
    (should (equal (split-string out "\n")
                   '(" #  │ Command         │ Key"
                     "────┼─────────────────┼────"
                     " 1  │ dired-find-file │ RET"
                     " 10 │ up              │ ^")))
    (should (eq (get-text-property (string-search "dired" out) 'face out)
                'font-lock-constant-face))
    (should (memq 'bold (ensure-list (get-text-property 1 'face out))))))

(ert-deftest mate-tables-wide-characters-and-alignment ()
  (should (equal (split-string
                  (mate--render-tables "| Ñame | Été | 日本 |\n|:--|:-:|--:|\n| ñañaña | é | x |" 80)
                  "\n")
                 '(" Ñame   │ Été │ 日本"
                   "────────┼─────┼─────"
                   " ñañaña │  é  │    x"))))

(ert-deftest mate-tables-wrap-cells-to-width ()
  (let* ((text "| k | what |\n|---|---|\n| a | one two three four five six |\n| b | x |")
         (lines (split-string (mate--render-tables text 20) "\n")))
    (should (seq-every-p (lambda (l) (<= (string-width l) 20)) lines))
    (should (equal (car lines) " k │ what"))
    (should (member " a │ one two three" lines))
    (should (member "   │ four five six" lines))
    ;; Header rule, then a rule between rows because one wraps.
    (should (= 2 (seq-count (lambda (l) (string-prefix-p "─" l)) lines)))))

(ert-deftest mate-tables-malformed-are-left-alone ()
  (dolist (text '("| a | b |\n| 1 | 2 |"              ; no separator row
                  "| a | b |\n|---|---|\n| 1 |"       ; ragged
                  "| a | b |\n|---|---|"              ; no body
                  "| a | b |\n|-x-|---|\n| 1 | 2 |"   ; bad separator
                  "```\n| a | b |\n|---|---|\n| 1 | 2 |\n```" ; code fence
                  "Plain text, no table.\n- a bullet\n**bold** and `code`\n"
                  "|"))
    (should (equal (mate--render-tables text 40) text))))

(ert-deftest mate-tables-escaped-and-code-pipes-and-empty-cells ()
  (should (equal (split-string
                  (mate--render-tables "| a | b |\n|---|---|\n| x \\| y | `p|q` |\n|  | z |" 80)
                  "\n")
                 '(" a     │ b" "───────┼────" " x | y │ p|q" "       │ z"))))

(ert-deftest mate-tables-two-tables-and-end-without-newline ()
  (let ((out (mate--render-tables
              (concat "Intro\n" mate-test--table "\n\nMiddle\n" mate-test--table) 80)))
    (should (= 2 (seq-count (lambda (l) (string-prefix-p "────┼" l)) (split-string out "\n"))))
    (should (string-prefix-p "Intro\n #  │" out))
    (should (string-match-p "\n\nMiddle\n #  │" out))
    (should (string-suffix-p " 10 │ up              │ ^" out))))

(ert-deftest mate-summary-renders-tables-only-for-display ()
  (let* ((reply (concat mate-test--table "\n" (mate-test--block "a" "b")))
         (lines (mate--summary reply (mate--parse reply) '(("a") . nil))))
    (should (string-prefix-p "ai>\n #  │ Command" (car (car lines))))
    ;; The edit itself is untouched.
    (should (equal (mate--parse reply) '(("a" . "b"))))))

(ert-deftest mate-reports-name-the-canvas ()
  (let* ((reply "Done.\n<<<<<<< SEARCH\na\n=======\nb\n>>>>>>> REPLACE")
         (named (mate--summary reply (mate--parse reply) '(("a") . nil) "test.org"))
         (plain (mate--summary reply (mate--parse reply) '(("a") . nil))))
    (should (string-match-p "applied 1 edit in test.org;" (car (car (last named)))))
    (should (string-match-p "applied 1 edit; C-/" (car (car (last plain))))))
  (with-temp-buffer
    (rename-buffer "magit: test")
    (let ((run '(:command "shell-command" :file nil :answers ("ls"))))
      (should (string-match-p "in magit: test" (mate--describe-run run (current-buffer))))
      (should-not (string-match-p "in magit: test" (mate--describe-run run))))
    (let (asked)
      (cl-letf (((symbol-function 'y-or-n-p) (lambda (p) (setq asked p) nil)))
        (mate--confirm 'shell-command nil (current-buffer)))
      (should (string-match-p "Run `shell-command' in magit: test (" asked)))))

;;;; Excerpts, scope, size

(defun mate-test--lines (n &optional prefix)
  "Return N numbered lines `PREFIX 1' ... as one string."
  (mapconcat (lambda (i) (format "%s %d" (or prefix "line") i)) (number-sequence 1 n) "\n"))

(defun mate-test--select-text (text)
  "Make TEXT in the current buffer the active region."
  (goto-char (point-min))
  (search-forward text)
  (set-mark (match-beginning 0))
  (goto-char (match-end 0))
  (setq mark-active t))

(ert-deftest mate-scope-excerpt-around-selection ()
  (mate-test-with-buffer (concat (mate-test--lines 100) "\n")
    (mate-test--select-text "line 50")
    (let* ((mate-context-lines 3)
           (scope (mate--make-scope (current-buffer)))
           (text (plist-get scope :text)))
      (should (eq (plist-get scope :kind) 'excerpt))
      (should (string-prefix-p "[... 46 lines omitted ...]\nline 47\nline 48" text))
      (should (string-match-p "line 53\n\\[\\.\\.\\. 47 lines omitted \\.\\.\\.\\]\\'" text))
      (should (equal (plist-get scope :lines) "lines 47-53 of 101"))
      (mate--free-scope scope))))

(ert-deftest mate-scope-whole-buffer-when-context-covers-it ()
  (mate-test-with-buffer (concat (mate-test--lines 10) "\n")
    (mate-test--select-text "line 5")
    (let ((scope (mate--make-scope (current-buffer))))
      (should (eq (plist-get scope :kind) 'full))
      (should-not (string-match-p "omitted" (plist-get scope :text)))
      (should (plist-get scope :sel-beg))
      (mate--free-scope scope))))

(ert-deftest mate-scope-character-cap-for-long-lines ()
  (let ((long (make-string 5000 ?x)))
    (mate-test-with-buffer (mapconcat #'identity (list long long "TARGET line" long long) "\n")
      (mate-test--select-text "TARGET")
      (let* ((mate-context-chars 100)
             (scope (mate--make-scope (current-buffer)))
             (text (plist-get scope :text)))
        (should (< (length text) 400))
        (should (string-match-p "TARGET" text))
        (mate--free-scope scope)))))

(ert-deftest mate-scope-send-full-switch-and-no-selection ()
  (mate-test-with-buffer (concat (mate-test--lines 100) "\n")
    (mate-test--select-text "line 50")
    (let ((mate-send-scope 'full))
      (let ((scope (mate--make-scope (current-buffer))))
        (should (eq (plist-get scope :kind) 'full))
        (should (string-match-p "line 1\n" (plist-get scope :text)))
        (should (string-match-p "<selection>" (mate--prompt (current-buffer) "x" scope)))))
    (setq mark-active nil)
    (should (eq (plist-get (mate--make-scope (current-buffer)) :kind) 'full))))

(ert-deftest mate-scope-narrowed-sends-only-visible-text ()
  (mate-test-with-buffer (concat (mate-test--lines 20) "\n")
    (goto-char (point-min)) (forward-line 4)
    (let ((a (point))) (forward-line 3) (narrow-to-region a (point)))
    (let* ((scope (mate--make-scope (current-buffer)))
           (p (mate--prompt (current-buffer) "x" scope)))
      (should (eq (plist-get scope :kind) 'narrowed))
      (should (string-match-p "scope=\"narrowed: lines 5-8 of 21\"" p))
      (should-not (string-match-p "line 1\n" p))
      (should (string-match-p "line 6" p)))))

(ert-deftest mate-apply-in-scope-unique-even-if-duplicated-outside ()
  (mate-test-with-buffer (concat "return nil;\n" (mate-test--lines 30) "\nreturn nil;\n")
    (mate-test--select-text "line 15")
    (let* ((mate-context-lines 2)
           (scope (mate--make-scope (current-buffer))))
      ;; Whole buffer: the text occurs twice.  In scope: not at all.
      (should (equal (cdr (mate--apply (current-buffer) '(("return nil;" . "x")) scope))
                     '("text found only outside what the AI was shown (deselect to send the whole canvas): \"return nil;\"")))
      (let ((r (mate--apply (current-buffer) '(("line 14\nline 15" . "L14\nL15")) scope)))
        (should (equal (car r) '("line 14\nline 15")))
        (should (= mate--outside-count 1)))
      (mate--free-scope scope))))

(ert-deftest mate-hints-name-the-remedy-for-each-scope-kind ()
  ;; Real use: the AI told the user to widen a buffer that was not narrowed.
  (dolist (re '("for \"excerpt\" ask the user to deselect"
                "for \"narrowed\" ask the user to widen the buffer"
                "Never suggest widening for an excerpt"
                "with scope=\"full\" you already see the whole buffer"))
    (should (string-match-p (regexp-quote re) mate--rules)))
  (let ((hint (lambda (scope)
                (car (cdr (mate--apply (current-buffer) '(("line 1\n" . "x")) scope))))))
    (mate-test-with-buffer (concat (mate-test--lines 30) "\n")
      ;; Excerpt: deselect.
      (mate-test--select-text "line 25")
      (let* ((mate-context-lines 2) (scope (mate--make-scope (current-buffer))))
        (should (eq (plist-get scope :kind) 'excerpt))
        (should (string-match-p "(deselect to send the whole canvas)" (funcall hint scope)))
        (should-not (string-match-p "widen" (funcall hint scope)))
        (mate--free-scope scope))
      (setq mark-active nil)
      ;; Narrowed, with and without a scope: widen.
      (goto-char (point-min)) (forward-line 10)
      (narrow-to-region (point) (point-max))
      (let ((scope (mate--make-scope (current-buffer))))
        (should (eq (plist-get scope :kind) 'narrowed))
        (should (string-match-p "(widen the buffer first)" (funcall hint scope)))
        (mate--free-scope scope))
      (should (string-match-p "(widen the buffer first)" (funcall hint nil)))
      (widen)
      ;; Full: the text is found, so no hint at all.
      (let ((scope (mate--make-scope (current-buffer))))
        (should (eq (plist-get scope :kind) 'full))
        (should (null (cdr (mate--apply (current-buffer) '(("line 1\n" . "line one\n")) scope))))
        (mate--free-scope scope)))))

(ert-deftest mate-apply-whole-line-search-inside-excerpt-and-counts-outside ()
  (mate-test-with-buffer "alpha budget beta\nsecond line\nthird line\n"
    (mate-test--select-text "budget")
    (let ((scope (mate--make-scope (current-buffer))))
      ;; SEARCH widened to the whole line: allowed, but reported as outside the selection.
      (let ((r (mate--apply (current-buffer) '(("alpha budget beta" . "alpha BUDGET beta")) scope)))
        (should (equal (car r) '("alpha budget beta")))
        (should (= mate--outside-count 1)))
      (let ((r (mate--apply (current-buffer) '(("BUDGET" . "Budget")) scope)))
        (should (car r))
        (should (= mate--outside-count 0)))
      (mate--free-scope scope))))

(ert-deftest mate-apply-refuses-omission-marker-in-replacement ()
  (mate-test-with-buffer "one two three"
    (let ((r (mate--apply (current-buffer) '(("two" . "[... 5 lines omitted ...]")))))
      (should (null (car r)))
      (should (string-match-p "omission marker" (car (cdr r))))
      (should (equal (buffer-string) "one two three")))))

(ert-deftest mate-scope-markers-follow-edits-at-the-end ()
  (mate-test-with-buffer "aaa bbb ccc"
    (let ((scope (mate--make-scope (current-buffer))))
      (mate--apply (current-buffer) '(("ccc" . "CCCCCC")) scope)
      (should (= (marker-position (plist-get scope :end)) (point-max)))
      (let ((r (mate--apply (current-buffer) '(("CCCCCC" . "z")) scope)))
        (should (car r)))
      (mate--free-scope scope))))

(ert-deftest mate-prompt-unchanged-canvas-notice ()
  (mate-test-with-buffer "same text here"
    (let* ((scope (mate--make-scope (current-buffer)))
           (first (mate--prompt (current-buffer) "x" scope)))
      (should (string-match-p "same text here" first))
      (should-not (string-match-p "unchanged=" first))
      ;; `mate--last-sent' is an alist per buffer since the workspace stage.
      (let ((mate--last-sent (list (cons (current-buffer) (md5 (plist-get scope :text))))))
        (let ((again (mate--prompt (current-buffer) "y" scope)))
          (should (string-match-p "unchanged=\"true\"" again))
          (should-not (string-match-p "same text here" again))))
      (mate--free-scope scope))))

(ert-deftest mate-confirm-size-asks-once-and-can-decline ()
  (mate-test-with-buffer (make-string 300 ?x)
    (let ((mate-confirm-chars 100) (mate--confirmed nil) (asked 0) (answer t))
      (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) (cl-incf asked) answer)))
        (let ((scope (mate--make-scope (current-buffer))))
          (mate--confirm-size (current-buffer) scope)
          (mate--confirm-size (current-buffer) scope)
          (should (= asked 1))
          (setq mate--confirmed nil answer nil)
          (should-error (mate--confirm-size (current-buffer) scope) :type 'user-error)
          (mate--free-scope scope))))))

(ert-deftest mate-size-note-and-summary-outside-line ()
  (should (equal (mate--size-note 900) "900 chars"))
  (should (equal (mate--size-note 12000) "12k chars, ~3k-4k tokens"))
  (let ((lines (mate--summary "Ok.\n<<<<<<< SEARCH\na\n=======\nb\n>>>>>>> REPLACE"
                              '(("a" . "b")) '(("a") . nil) "n.txt" 1)))
    (should (seq-some (lambda (l) (string-match-p "was outside your selection" (car l))) lines))))

(ert-deftest mate-prompt-limit-applies-to-what-is-sent ()
  (mate-test-with-buffer (concat (mate-test--lines 20000) "\n")
    (let ((mate-max-chars 50000))
      (should-error (mate--prompt (current-buffer) "x") :type 'user-error)
      (mate-test--select-text "line 10000")
      (let* ((scope (mate--make-scope (current-buffer)))
             (p (mate--prompt (current-buffer) "x" scope)))
        (should (< (length p) 5000))
        (mate--free-scope scope)))))

;;;; Empty canvas (empty SEARCH)

(defconst mate-test--empty-reply
  (concat "tl;dr: a minimal article that inputs toc.tex and hola.tex.\n\n"
          "<<<<<<< SEARCH\n=======\n\\documentclass{article}\n\\begin{document}\n"
          "\\input{toc}\n\\input{hola}\n\\end{document}\n>>>>>>> REPLACE\n")
  "The reply the AI gave for an empty main.tex in a real session.")

(defun mate-test--finish (canvas reply)
  "Run `mate--finish' for REPLY on CANVAS; return the harness text."
  (let ((mate--harness (generate-new-buffer " harness")) (mate--text reply))
    (unwind-protect
        (progn (mate--finish canvas (mate--make-scope canvas))
               (with-current-buffer mate--harness (buffer-string)))
      (kill-buffer mate--harness))))

(ert-deftest mate-parse-empty-search-both-forms ()
  (should (equal (mate--parse "<<<<<<< SEARCH\n=======\nX\n>>>>>>> REPLACE") '(("" . "X"))))
  (should (equal (mate--parse "<<<<<<< SEARCH\n\n=======\nX\n>>>>>>> REPLACE") '(("" . "X"))))
  ;; An empty search first must not swallow the next block.
  (should (equal (mate--parse (concat "<<<<<<< SEARCH\n=======\nX\n>>>>>>> REPLACE\nand\n"
                                      (mate-test--block "a\nb" "") "\n"
                                      (mate-test--block "\nc" "C")))
                 '(("" . "X") ("a\nb" . "") ("\nc" . "C")))))

(ert-deftest mate-apply-empty-search-fills-empty-canvas-once ()
  (mate-test-with-buffer ""
    (let* ((scope (mate--make-scope (current-buffer)))
           (r (mate--apply (current-buffer) '(("" . "hello\n") ("" . "again")) scope)))
      (should (equal (car r) '("")))
      (should (equal (cdr r) '("empty search text: the empty canvas was already filled by an earlier block")))
      (should (equal (buffer-string) "hello\n"))
      ;; The scope grew with the text, so a later edit in it still works.
      (should (= (marker-position (plist-get scope :beg)) 1))
      (should (= (marker-position (plist-get scope :end)) (point-max)))
      (should (equal (car (mate--apply (current-buffer) '(("hello" . "Hi")) scope)) '("hello")))
      (should (equal (buffer-string) "Hi\n"))
      (mate--free-scope scope))))

(ert-deftest mate-apply-empty-search-refused-in-non-empty-canvas ()
  (dolist (text '("x" "\n" "  "))
    (mate-test-with-buffer text
      (let ((r (mate--apply (current-buffer) '(("" . "new")))))
        (should (null (car r)))
        (should (equal (cdr r) '("empty search text: only allowed in an empty canvas")))
        (should (equal (buffer-string) text)))))
  ;; Narrowed to nothing is not empty: the hidden text counts.
  (mate-test-with-buffer "hidden"
    (narrow-to-region 1 1)
    (should (null (car (mate--apply (current-buffer) '(("" . "new"))))))
    (widen)
    (should (equal (buffer-string) "hidden"))))

(ert-deftest mate-apply-empty-canvas-is-one-undo-step ()
  (mate-test-with-buffer ""
    (mate--apply (current-buffer) '(("" . "a\nb\n")))
    (should (equal (buffer-string) "a\nb\n"))
    (undo-boundary)
    (let ((last-command nil)) (undo))
    (should (equal (buffer-string) ""))))

(ert-deftest mate-finish-fills-empty-canvas-and-reports ()
  (mate-test-with-buffer ""
    (let ((out (mate-test--finish (current-buffer) mate-test--empty-reply)))
      (should (string-prefix-p "\\documentclass{article}\n" (buffer-string)))
      (should (string-match-p "\\\\input{hola}" (buffer-string)))
      (should (string-match-p "ai> tl;dr" out))
      (should (string-match-p "-- applied 1 edit in canvas" out))
      (should-not (string-match-p "SEARCH\\|no complete block" out)))))

(ert-deftest mate-finish-warns-on-unreadable-block-only ()
  (mate-test-with-buffer "keep"
    ;; Missing =======: nothing parsed, so say so.
    (let ((out (mate-test--finish (current-buffer)
                                  "Here.\n<<<<<<< SEARCH\nkeep\nchanged\n>>>>>>> REPLACE")))
      (should (string-match-p "no complete block; nothing applied" out))
      (should (equal (buffer-string) "keep")))
    (should (string-match-p "no complete block"
                            (car (car (last (mate--summary "x\n>>>>>>> REPLACE" nil '(nil))))))))
  (mate-test-with-buffer "keep"
    (let ((out (mate-test--finish (current-buffer)
                                  (concat "Here.\n" (mate-test--block "keep" "kept")))))
      (should (string-match-p "applied 1 edit" out))
      (should-not (string-match-p "no complete block" out))
      (should (equal (buffer-string) "kept")))))

(ert-deftest mate-rules-teach-empty-canvas-form ()
  (should (string-match-p "canvas is empty" mate--rules))
  (should (string-match-p "<<<<<<< SEARCH directly followed by =======" mate--rules))
  (should (string-match-p "must never be empty" mate--rules)))

;;;; Sending from the prompt

(defmacro mate-test-with-harness (&rest body)
  "Run BODY in a real Eshell harness whose canvas is a small buffer.
`mate--dispatch' is stubbed: the prompts it got are in `sent', newest first."
  (declare (indent 0))
  `(mate-test-with-buffer "canvas text\n"
     (let* ((canvas (current-buffer)) (sent nil)
            (mate--workspace nil) (mate--busy nil) (mate--last-sent nil)
            (mate--harness (let ((eshell-buffer-name " *mate-test-harness*")
                                 (eshell-banner-message ""))
                             (save-window-excursion (eshell t)))))
       (unwind-protect
           (cl-letf (((symbol-function 'mate--canvas) (lambda (&rest _) canvas))
                     ((symbol-function 'mate--dispatch)
                      (lambda (_c prompt &optional scope)
                        (push prompt sent) (mate--free-scope scope))))
             (with-current-buffer mate--harness
               (goto-char (point-max))
               ,@body))
         (kill-buffer mate--harness)))))

(defun mate-test--input ()
  "Return the text typed after the prompt."
  (buffer-substring-no-properties (mate--input-start) (point-max)))

(ert-deftest mate-send-single-line ()
  (mate-test-with-harness
    (insert "fix it")
    (mate-send)
    (should (= (length sent) 1))
    (should (string-suffix-p "\n\nfix it" (car sent)))
    (should (equal (mate-test--input) ""))
    (should (string-match-p "^you> fix it   \\[canvas: canvas" (buffer-string)))
    (should (string-match-p "\\$ \\'" (buffer-string)))
    (should (equal mate--history '("fix it")))))

(ert-deftest mate-send-input-ending-with-newline ()
  ;; Real use: RET did nothing, silently, when the input ended with "\n".
  (mate-test-with-harness
    (insert "Reply OK\n")
    (mate-send)
    (should (= (length sent) 1))
    (should (string-suffix-p "\n\nReply OK" (car sent)))
    (should (equal (mate-test--input) ""))
    (should (string-match-p "^you> Reply OK   \\[" (buffer-string)))))

(ert-deftest mate-send-multi-line-input-whole ()
  (mate-test-with-harness
    (insert "line one\nline two")
    (mate-send)
    (should (= (length sent) 1))
    (should (string-suffix-p "\n\nline one\nline two" (car sent)))
    (should (equal (mate-test--input) ""))
    ;; The echo stays on one line; the history keeps the newlines.
    (should (string-match-p "^you> line one line two   \\[" (buffer-string)))
    (should (equal mate--history '("line one\nline two")))))

(ert-deftest mate-send-empty-input-says-so ()
  (mate-test-with-harness
    (insert "  \n")
    (let ((before (buffer-string)) said)
      (cl-letf (((symbol-function 'message)
                 (lambda (fmt &rest args) (setq said (apply #'format fmt args)))))
        (mate-send))
      (should (null sent))
      (should (equal said "Nothing to send"))
      (should (equal (buffer-string) before)))))

(ert-deftest mate-send-after-earlier-output ()
  (mate-test-with-harness
    (mate--say "ai> an earlier answer\nover two lines")
    (insert "first")
    (mate-send)
    (mate--say "ai> done")
    (goto-char (point-max))
    (insert "second\nmore\n")
    (mate-send)
    (should (= (length sent) 2))
    (should (string-suffix-p "\n\nsecond\nmore" (car sent)))
    (should (equal (mate-test--input) ""))
    (should (string-match-p "you> first   \\[.*\nai> done\nyou> second more   \\["
                            (buffer-string)))))

(ert-deftest mate-say-goes-above-a-multi-line-draft ()
  (mate-test-with-harness
    (insert "draft one\ndraft two")
    (mate--say "ai> late reply")
    (should (equal (mate-test--input) "draft one\ndraft two"))
    (should (string-match-p "ai> late reply\n[^\n]*\\$ draft one\ndraft two\\'"
                            (buffer-string)))))

(ert-deftest mate-history-keys-in-a-multi-line-draft ()
  ;; Up browses from the input's first line, Down from its last line;
  ;; on other lines of the draft they move the cursor.
  (mate-test-with-harness
    (mate--remember "old request")
    (insert "one\ntwo\nthree")
    (let ((line (lambda () (buffer-substring-no-properties (line-beginning-position) (line-end-position)))))
      (forward-line -1)                 ; on "two"
      (mate-previous-input)
      (should (equal (funcall line) (concat (buffer-substring-no-properties
                                             (line-beginning-position) (mate--input-start))
                                            "one")))
      (should (equal (mate-test--input) "one\ntwo\nthree"))
      (forward-line 1)                  ; back on "two"
      (mate-next-input)
      (should (equal (funcall line) "three"))
      (should (equal (mate-test--input) "one\ntwo\nthree"))
      ;; Last line: Down browses (nothing newer: the draft stays).
      (let (said)
        (cl-letf (((symbol-function 'message)
                   (lambda (fmt &rest args) (setq said (apply #'format fmt args)))))
          (mate-next-input))
        (should (equal said "End of history")))
      ;; First line: Up recalls the history; Down from there brings the draft back.
      (goto-char (mate--input-start))
      (mate-previous-input)
      (should (equal (mate-test--input) "old request"))
      (mate-next-input)
      (should (equal (mate-test--input) "one\ntwo\nthree"))
      ;; Above the prompt, Up and Down still move the cursor.
      (goto-char (point-min))
      (mate-next-input)
      (should (= (line-number-at-pos) 2))
      (should (equal (mate-test--input) "one\ntwo\nthree")))))

(ert-deftest mate-history-keys-win-over-eshell-history ()
  ;; Live in emacs -Q: Eshell's history mode, loaded after mate, took <up>.
  (let ((mate--harness nil) (mate--workspace nil) (mate-workspace-folder nil)
        (mate-buffer-name " *mate-test-keys*")
        (canvas (generate-new-buffer "canvas")))
    (save-window-excursion
      (delete-other-windows)
      (switch-to-buffer canvas)
      (select-window (split-window-right))
      (unwind-protect
          (progn
            (mate)
            (with-current-buffer mate--harness
              (pcase-dolist (`(,key . ,cmd) '(("<up>" . mate-previous-input) ("M-p" . mate-previous-input)
                                              ("<down>" . mate-next-input) ("M-n" . mate-next-input)
                                              ("RET" . mate-send)))
                (should (eq (key-binding (kbd key)) cmd)))))
        (when (buffer-live-p mate--harness) (kill-buffer mate--harness))
        (kill-buffer canvas)))))

(ert-deftest mate-history-keys-single-line-unchanged ()
  (mate-test-with-harness
    (mate--remember "old request")
    (insert "draft")
    (backward-char 2)                   ; anywhere on the one input line
    (mate-previous-input)
    (should (equal (mate-test--input) "old request"))
    (mate-next-input)
    (should (equal (mate-test--input) "draft"))))

(provide 'mate-tests)
;;; mate-tests.el ends here
