;;; mate-workspace.el --- Workspace map for mate: tree, outlines, open buffers  -*- lexical-binding: t; -*-

;;; Commentary:

;; Helpers that describe a folder the user chose (the workspace) to the
;; AI, read-only: a file tree with sizes, one-line outlines of LaTeX and
;; Kubernetes YAML files, the LaTeX include order, and the buffers open
;; under the folder.  Nothing here edits, moves or sends anything; mate.el
;; decides what goes into the prompt.  This file does not require mate.
;;
;; Safety rules kept here: names matching `mate-workspace-deny' are never
;; listed nor outlined; symlinks that lead out of the folder are dropped;
;; a Kubernetes Secret is outlined by kind and name only; outlines never
;; contain values, only kinds, names, headings and labels.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)

(defgroup mate-workspace nil
  "The folder whose map mate sends to the AI as read-only context."
  :group 'mate
  :prefix "mate-workspace-")

(defcustom mate-workspace-use-git t
  "Inside a git work tree, list files with git (honours .gitignore).
Nil: always walk the folder."
  :type 'boolean)

(defcustom mate-workspace-ignore-dirs
  '(".git" "node_modules" ".terraform" "build" "dist" "_minted" ".venv"
    "__pycache__" ".cache" ".svn" ".hg" ".idea" "auto")
  "Directory names (globs) that are never descended into nor listed."
  :type '(repeat string))

(defcustom mate-workspace-ignore-files
  '("*.aux" "*.log" "*.pdf" "*.o" "*.synctex.gz" "*.fls" "*.fdb_latexmk" "*.bbl"
    "*.blg" "*.toc" "*.out" "*.lof" "*.lot" "*.nav" "*.snm" "*.bcf" "*.run.xml"
    "*.elc" "*.pyc" "*.png" "*.jpg" "*.jpeg" "*.gif" "*.bmp" "*.ico" "*.webp"
    "*.tif" "*.tiff" "*.eps" "*.zip" "*.tar" "*.gz" "*.tgz" "*.bz2" "*.xz"
    "*.7z" "*.rar" "*.jar" "*~" "#*#" ".#*" ".DS_Store")
  "File name globs left out of the tree (build output, images, archives)."
  :type '(repeat string))

(defcustom mate-workspace-deny
  '(".env" ".env*" "*.pem" "*.key" "*_key" "*-key" "*_key.*" "*-key.*"
    "*apikey*" "*api_key*" "*api-key*" "id_rsa*" "id_dsa*" "id_ecdsa*" "id_ed25519*"
    "*.kubeconfig" "kubeconfig" "secrets/" ".ssh/" ".gnupg/" ".aws/" ".kube/"
    "*.p12" "*.pfx" "*.jks" "*.keystore" ".netrc" ".npmrc" ".pypirc" ".authinfo*"
    ".pgpass" "*credential*" "*.gpg" "*.age" "*.tfstate" "*.tfstate.*" "*.tfvars")
  "Names that are never listed nor outlined (case ignored).
A glob without a slash matches any component of the path; one ending in
\"/\" matches directory names only.  Kubernetes Secrets are also
masked by content, whatever their file name.  \"key\" is matched only as
a separate word or a key file type, so names such as keyboard.tex stay
listed; \"secret\" only as a folder, since a Secret manifest is masked
by content and secretary.tex is harmless."
  :type '(repeat string))

(defcustom mate-workspace-max-files 300
  "Most files listed one by one; beyond it the biggest folders are collapsed."
  :type 'integer)

(defcustom mate-workspace-max-depth 8
  "Folders deeper than this many levels below the root are not listed."
  :type 'integer)

(defcustom mate-workspace-max-chars 24000
  "Most characters of the <workspace> block (tree plus outlines).
Above it the outlines are left out; if the tree alone is bigger it is cut."
  :type 'integer)

(defcustom mate-workspace-open-buffers-max 60
  "Most entries of the <open-buffers> block."
  :type 'integer)

(defcustom mate-workspace-outline-max-bytes 200000
  "Files larger than this get no outline (they are still listed)."
  :type 'integer)

(defcustom mate-workspace-tex-master nil
  "The LaTeX master file, relative to the workspace root, or nil.
Nil: every file with \\documentclass and \\begin{document} is treated as
a root of its own include order; mate never guesses one."
  :type '(choice (const :tag "Detect" nil) string))

(defcustom mate-workspace-binary-extensions
  '("so" "a" "bin" "exe" "dll" "class" "dylib" "woff" "woff2" "ttf" "otf"
    "mp3" "mp4" "wav" "ogg" "sqlite" "db" "dat" "iso" "dmg" "pyo" "wasm")
  "Extensions always treated as binary (listed with [bin], never read)."
  :type '(repeat string))

;;;; Paths and filters

(defun mate-workspace-normalize (dir)
  "Return DIR as a true directory name with a trailing slash."
  (file-name-as-directory (file-truename (expand-file-name dir))))

(defvar mate-workspace--glob-cache nil
  "Alist (GLOBS . REGEXP) of glob lists already turned into one regexp.
Keys are compared with `eq'.")

(defvar mate-workspace--deny-cache nil
  "Alist (DENY-LIST . (PLAIN-GLOBS . FOLDER-GLOBS)), keys compared with `eq'.")

(defun mate-workspace--match-any (name globs)
  "Non-nil if NAME matches one of GLOBS (case ignored)."
  (when globs
    (let ((re (or (cdr (assq globs mate-workspace--glob-cache))
                  (let ((r (mapconcat (lambda (g) (concat "\\(?:" (wildcard-to-regexp g) "\\)"))
                                      globs "\\|")))
                    (push (cons globs r) mate-workspace--glob-cache)
                    r)))
          (case-fold-search t))
      (string-match-p re name))))

(defun mate-workspace-denied-p (rel)
  "Non-nil if the relative path REL is hidden by `mate-workspace-deny'.
REL ends with a slash when it names a directory."
  (let* ((dirp (string-suffix-p "/" rel))
         (parts (split-string rel "/" t))
         (dirs (if dirp parts (butlast parts)))
         (split (or (cdr (assq mate-workspace-deny mate-workspace--deny-cache))
                    (let ((v (cons (seq-remove (lambda (g) (string-suffix-p "/" g)) mate-workspace-deny)
                                   (mapcar (lambda (g) (string-remove-suffix "/" g))
                                           (seq-filter (lambda (g) (string-suffix-p "/" g))
                                                       mate-workspace-deny)))))
                      (push (cons mate-workspace-deny v) mate-workspace--deny-cache)
                      v)))
         (plain (car split))
         (dir-globs (cdr split)))
    (or (seq-some (lambda (p) (mate-workspace--match-any p plain)) parts)
        (seq-some (lambda (d) (mate-workspace--match-any d dir-globs)) dirs))))

(defun mate-workspace--skip-dir-p (rel)
  "Non-nil if the directory REL (relative, no trailing slash) is not walked."
  (let ((parts (split-string rel "/" t)))
    (or (seq-some (lambda (p) (mate-workspace--match-any p mate-workspace-ignore-dirs)) parts)
        (mate-workspace-denied-p (concat rel "/"))
        (>= (length parts) mate-workspace-max-depth))))

(defun mate-workspace--inside-p (file root)
  "Non-nil if FILE, symlinks resolved, lies inside the true directory ROOT.
ROOT must be a true name ending in a slash."
  (let ((true (ignore-errors (file-truename file))))
    (and true (string-prefix-p root true))))

(defun mate-workspace--keep-p (rel root)
  "Non-nil if the file REL under ROOT belongs in the tree."
  (let ((dir (file-name-directory rel))
        (file (expand-file-name rel root)))
    (and (not (and dir (mate-workspace--skip-dir-p (directory-file-name dir))))
         (not (mate-workspace--match-any (file-name-nondirectory rel) mate-workspace-ignore-files))
         (not (mate-workspace-denied-p rel))
         (file-regular-p file)          ; follows links; a dangling link is nil
         ;; The walk never enters a symlinked folder, and git does not
         ;; list files beyond one, so only a link as the file itself (or
         ;; a "..") can lead out; `file-truename' is slow, so only then.
         (or (and (not (file-symlink-p file)) (not (string-match-p "\\.\\./" rel)))
             (mate-workspace--inside-p file root)))))

;;;; Listing files

(defun mate-workspace--git-p (root)
  "Non-nil if ROOT is inside a git work tree and git should be used."
  (and mate-workspace-use-git
       (executable-find "git")
       (with-temp-buffer
         (let ((default-directory root))
           (and (eq 0 (ignore-errors
                        (call-process "git" nil '(t nil) nil "rev-parse" "--is-inside-work-tree")))
                (string-prefix-p "true" (buffer-string)))))))

(defun mate-workspace--git-files (root)
  "Return the files git lists under ROOT (tracked and untracked, not ignored)."
  (with-temp-buffer
    (let ((default-directory root))
      (when (eq 0 (ignore-errors
                    (call-process "git" nil '(t nil) nil
                                  "ls-files" "-co" "--exclude-standard" "-z")))
        (split-string (buffer-string) "\0" t)))))

(defun mate-workspace--walk-files (root)
  "Return the files under ROOT, not descending into skipped folders or symlinks."
  (mapcar (lambda (f) (file-relative-name f root))
          (directory-files-recursively
           root "" nil
           (lambda (dir)
             (and (file-accessible-directory-p dir)
                  (not (mate-workspace--skip-dir-p (file-relative-name dir root))))))))

(defun mate-workspace-files (root)
  "Return (FILES . HOW) for the true directory ROOT.
FILES are the relative paths to list, sorted; HOW is `git', `scan' or
`error' (then FILES is nil)."
  (condition-case nil
      (let* ((git (mate-workspace--git-p root))
             (raw (if git (mate-workspace--git-files root) (mate-workspace--walk-files root))))
        (cons (sort (seq-filter (lambda (rel) (mate-workspace--keep-p rel root))
                                (delete-dups raw))
                    #'string<)
              (if git 'git 'scan)))
    (error (cons nil 'error))))

(defun mate-workspace-binary-p (file)
  "Non-nil if FILE looks binary: a known extension or a NUL byte early on."
  (or (member (downcase (or (file-name-extension file) "")) mate-workspace-binary-extensions)
      (condition-case nil
          (with-temp-buffer
            (set-buffer-multibyte nil)
            (insert-file-contents-literally file nil 0 4096)
            (goto-char (point-min))
            (search-forward "\0" nil t))
        (error nil))))

(defun mate-workspace--size (n)
  "Return the size N in bytes in a compact form: 512, 2.1k, 1.3M."
  (let ((f (lambda (x unit) (replace-regexp-in-string "\\.0\\([kM]\\)" "\\1" (format "%.1f%s" x unit)))))
    (cond ((null n) "?")
          ((< n 1000) (number-to-string n))
          ((< n 1000000) (funcall f (/ n 1000.0) "k"))
          (t (funcall f (/ n 1000000.0) "M")))))

;;;; Reading text for outlines

(defvar mate-workspace--cache nil
  "While a map is built: a hash table of texts read and buffers visiting.
Nil otherwise (then nothing is cached).")

(defmacro mate-workspace--cached (key &rest body)
  "Return the value cached under KEY, or compute it with BODY and cache it."
  (declare (indent 1))
  `(if (not mate-workspace--cache)
       (progn ,@body)
     (let ((v (gethash ,key mate-workspace--cache 'none)))
       (if (not (eq v 'none)) v
         (puthash ,key (progn ,@body) mate-workspace--cache)))))

(defun mate-workspace--visiting (file)
  "Return the live buffer visiting FILE (a true name), or nil.
Like `find-buffer-visiting', but while a map is built one table of the
buffers' true names serves every lookup."
  (if (not mate-workspace--cache)
      (find-buffer-visiting file)
    (let ((table (mate-workspace--cached :buffers
                   (let ((h (make-hash-table :test 'equal)))
                     (dolist (b (buffer-list))
                       (when-let ((true (buffer-local-value 'buffer-file-truename b)))
                         (puthash (expand-file-name true) b h)))
                     h))))
      (let ((b (gethash file table)))
        (and (buffer-live-p b) b)))))

(defun mate-workspace--text (file)
  "Return the text of FILE for outlines, or nil (unreadable or too big).
A buffer visiting FILE wins over the disk copy, so unsaved edits show."
  (mate-workspace--cached (cons :text file)
    (mate-workspace--text-1 file)))

(defun mate-workspace--text-1 (file)
  "Read FILE for `mate-workspace--text'."
  (let ((buf (mate-workspace--visiting file)))
    (if (buffer-live-p buf)
        (with-current-buffer buf
          (and (<= (buffer-size) mate-workspace-outline-max-bytes)
               (save-restriction (widen) (buffer-substring-no-properties (point-min) (point-max)))))
      (let ((size (file-attribute-size (file-attributes file))))
        (when (and size (<= size mate-workspace-outline-max-bytes) (file-readable-p file))
          (condition-case nil
              (with-temp-buffer (insert-file-contents file) (buffer-string))
            (error nil)))))))

(defun mate-workspace--disk-lines (file)
  "Return the number of lines of FILE as saved, or nil.
Taken from the disk copy, or from an unmodified buffer, so that typing in
a buffer does not change the map (and make it be resent)."
  (let ((buf (mate-workspace--visiting file)))
    (if (and (buffer-live-p buf) (not (buffer-modified-p buf)))
        (with-current-buffer buf (save-restriction (widen) (count-lines (point-min) (point-max))))
      (let ((size (file-attribute-size (file-attributes file))))
        (when (and size (<= size mate-workspace-outline-max-bytes))
          (condition-case nil
              (with-temp-buffer (insert-file-contents file) (count-lines (point-min) (point-max)))
            (error nil)))))))

(defun mate-workspace--short (s n)
  "Return S on one line, at most N characters."
  (truncate-string-to-width (string-trim (replace-regexp-in-string "[ \t\n]+" " " s)) n nil nil "..."))

(defun mate-workspace--list (items n)
  "Join ITEMS with \", \", at most N of them, then \"+K more\"."
  (let ((items (delete-dups (copy-sequence items))))
    (concat (string-join (seq-take items n) ", ")
            (if (> (length items) n) (format " +%d more" (- (length items) n)) ""))))

;;;; LaTeX

(defun mate-workspace--tex-strip-comments (text)
  "Return TEXT without LaTeX comments (an unescaped % to the end of line)."
  (replace-regexp-in-string "\\(^\\|[^\\]\\)%.*$" "\\1" text))

(defconst mate-workspace--tex-include-re
  "\\\\\\(input\\|include\\|subfile\\|import\\|subimport\\)\\*?[ \t]*{\\([^}\n]*\\)}"
  "Matches an include command; group 1 is its name, group 2 its first argument.")

(defun mate-workspace-tex-includes (text)
  "Return the includes of the LaTeX TEXT in order, as (COMMAND . ARGUMENT)."
  (let ((s (mate-workspace--tex-strip-comments text)) (pos 0) out)
    (while (string-match mate-workspace--tex-include-re s pos)
      (push (cons (match-string 1 s) (string-trim (match-string 2 s))) out)
      (setq pos (match-end 0)))
    (nreverse out)))

(defun mate-workspace-tex-master-p (text)
  "Non-nil if TEXT is a LaTeX master: \\documentclass and \\begin{document}.
A subfile (class `subfiles') is not a master."
  (let ((s (mate-workspace--tex-strip-comments text)))
    (and (string-match-p "\\\\documentclass" s)
         (string-match-p "\\\\begin[ \t]*{document}" s)
         (not (string-match-p "\\\\documentclass[ \t]*\\(\\[[^]]*\\]\\)?[ \t]*{subfiles}" s)))))

(defun mate-workspace--tex-resolve (arg master-dir root)
  "Return the relative path ARG resolves to from MASTER-DIR under ROOT, or nil.
As LaTeX does, \".tex\" is added when the name as given is not a file."
  (let* ((f (expand-file-name arg master-dir))
         (hit (cond ((file-regular-p f) f)
                    ((file-regular-p (concat f ".tex")) (concat f ".tex")))))
    (when (and hit (mate-workspace--inside-p hit root))
      (let ((rel (file-relative-name hit root)))
        (unless (mate-workspace-denied-p rel) rel)))))

(defun mate-workspace-tex-graph (master root)
  "Return the include order of the master file MASTER (relative) under ROOT.
A list of (DEPTH . REL) in document order, MASTER excluded, and
unresolved entries as (DEPTH . (:unresolved TEXT))."
  (let ((seen (make-hash-table :test 'equal))
        (master-dir (file-name-directory (expand-file-name master root)))
        out)
    (puthash master t seen)
    (cl-labels ((walk (rel depth)
                  (when (< depth 20)
                    (dolist (inc (mate-workspace-tex-includes
                                  (or (mate-workspace--text (expand-file-name rel root)) "")))
                      (let ((cmd (car inc)) (arg (cdr inc)))
                        (if (member cmd '("import" "subimport"))
                            (push (cons depth (list :unresolved (format "\\%s{%s}" cmd arg))) out)
                          (let ((hit (mate-workspace--tex-resolve arg master-dir root)))
                            (cond ((null hit) (push (cons depth (list :unresolved arg)) out))
                                  ((gethash hit seen))
                                  (t (puthash hit t seen)
                                     (push (cons depth hit) out)
                                     (walk hit (1+ depth)))))))))))
      (walk master 1))
    (nreverse out)))

(defun mate-workspace-tex-masters (files root)
  "Return the LaTeX master files among FILES (relative) under ROOT.
`mate-workspace-tex-master' wins when set."
  (if mate-workspace-tex-master
      (list mate-workspace-tex-master)
    (seq-filter (lambda (rel)
                  (and (string-suffix-p ".tex" rel)
                       (let ((text (mate-workspace--text (expand-file-name rel root))))
                         (and text (mate-workspace-tex-master-p text)))))
                files)))

(defun mate-workspace--tex-order-text (masters root)
  "Return the include-order lines for MASTERS under ROOT."
  (mapconcat
   (lambda (m)
     (if (not (file-regular-p (expand-file-name m root)))
         (format "LaTeX root %s: not found" m)
       (let* ((graph (mate-workspace-tex-graph m root))
              (bad (delq nil (mapcar (lambda (e) (and (consp (cdr e)) (plist-get (cdr e) :unresolved)))
                                     graph))))
         (concat (format "LaTeX root %s includes, in order:" m)
                 (mapconcat (lambda (e)
                              (if (consp (cdr e)) ""
                                (format "\n%s%s" (make-string (* 2 (car e)) ?\s) (cdr e))))
                            graph "")
                 (if bad (format "\n  unresolved: %s" (mate-workspace--list bad 10)) "")))))
   masters "\n"))

(defun mate-workspace-tex-outline (text)
  "Return a one-line outline of the LaTeX TEXT: headings and labels."
  (let ((s (mate-workspace--tex-strip-comments text)) (pos 0) heads labels)
    (while (string-match "\\\\\\(part\\|chapter\\|section\\|subsection\\)\\*?[ \t]*\\(?:\\[[^]\n]*\\]\\)?[ \t]*{\\([^}\n]*\\)}"
                         s pos)
      (push (format "%s %s"
                    (pcase (match-string 1 s)
                      ("part" "part") ("chapter" "ch") ("section" "sec") (_ "sub"))
                    (mate-workspace--short (match-string 2 s) 40))
            heads)
      (setq pos (match-end 0)))
    (setq pos 0)
    (while (string-match "\\\\label[ \t]*{\\([^}\n]*\\)}" s pos)
      (push (match-string 1 s) labels)
      (setq pos (match-end 0)))
    (string-join (delq nil (list (and heads (mate-workspace--list (nreverse heads) 15))
                                 (and labels (concat "labels: " (mate-workspace--list (nreverse labels) 15)))))
                 "; ")))

;;;; Kubernetes YAML

(defun mate-workspace--yaml-value (s)
  "Return the YAML scalar S without quotes."
  (string-trim s "[ \t\"']+" "[ \t\"']+"))

(defun mate-workspace--indent (line)
  "Return the indentation of LINE, a list dash counted as space."
  (if (string-match "\\`[ \t-]*" line) (match-end 0) 0))

(defun mate-workspace--yaml-meta (lines key)
  "Return metadata KEY (name or namespace) from the document LINES, or nil."
  (let ((rest (cdr (seq-drop-while (lambda (l) (not (string-match-p "\\`metadata:[ \t]*\\'" l)))
                                   lines)))
        (re (format "\\`[ \t]*%s:[ \t]*\\([^#\n]+\\)" key))
        ind)
    (catch 'found
      (dolist (l rest)
        (cond ((string-match-p "\\`[ \t]*\\(#.*\\)?\\'" l))
              ((not (string-match-p "\\`[ \t]" l)) (throw 'found nil))
              (t (unless ind (setq ind (mate-workspace--indent l)))
                 (when (and (= (mate-workspace--indent l) ind) (string-match re l))
                   (throw 'found (mate-workspace--yaml-value (match-string 1 l)))))))
      nil)))

(defconst mate-workspace--ref-kinds
  '(("configMapRef" . "configmap") ("configMapKeyRef" . "configmap") ("configMap" . "configmap")
    ("secretRef" . "secret") ("secretKeyRef" . "secret") ("secret" . "secret")
    ("secretName" . "secret") ("persistentVolumeClaim" . "pvc") ("claimName" . "pvc")
    ("service" . "service") ("serviceName" . "service"))
  "Reference keys found in manifests, and the kind of object they name.")

(defun mate-workspace--yaml-refs (lines)
  "Return \"kind/name\" references found in the document LINES."
  (let (refs)
    (while lines
      (let ((l (pop lines)))
        (cond
         ;; key:            (a block follows)
         ((string-match "\\`[ \t-]*\\(configMapRef\\|configMapKeyRef\\|configMap\\|secretRef\\|secretKeyRef\\|secret\\|persistentVolumeClaim\\|service\\):[ \t]*\\(#.*\\)?\\'" l)
          (let ((kind (cdr (assoc (match-string 1 l) mate-workspace--ref-kinds)))
                (ind (mate-workspace--indent l)))
            (cl-loop for nl in lines
                     while (or (string-blank-p nl) (> (mate-workspace--indent nl) ind))
                     when (string-match "\\`[ \t-]*\\(name\\|secretName\\|claimName\\):[ \t]*\\([^#\n]+\\)" nl)
                     return (push (format "%s/%s" kind (mate-workspace--yaml-value (match-string 2 nl))) refs))))
         ;; key: {name: x, key: y}
         ((string-match "\\`[ \t-]*\\(configMapRef\\|configMapKeyRef\\|secretRef\\|secretKeyRef\\|service\\):[ \t]*{[^}]*\\bname:[ \t]*\\([^,}]+\\)" l)
          (push (format "%s/%s" (cdr (assoc (match-string 1 l) mate-workspace--ref-kinds))
                        (mate-workspace--yaml-value (match-string 2 l)))
                refs))
         ;; serviceName: x, claimName: x, secretName: x
         ((string-match "\\`[ \t-]*\\(serviceName\\|claimName\\|secretName\\):[ \t]*\\([^#\n{]+\\)" l)
          (push (format "%s/%s" (cdr (assoc (match-string 1 l) mate-workspace--ref-kinds))
                        (mate-workspace--yaml-value (match-string 2 l)))
                refs)))))
    (seq-remove (lambda (r) (string-suffix-p "/" r)) (delete-dups (nreverse refs)))))

(defun mate-workspace--yaml-list (lines key)
  "Return the items of the top-level list KEY in the document LINES."
  (let ((rest (cdr (seq-drop-while (lambda (l) (not (string-match-p (format "\\`%s:[ \t]*\\'" key) l)))
                                   lines))))
    (cl-loop for l in rest
             until (and (not (string-blank-p l)) (not (string-match-p "\\`[ \t]*[-#]" l))
                        (not (string-prefix-p " " l)))
             when (string-match "\\`[ \t]*-[ \t]+\\([^#\n]+\\)" l)
             collect (mate-workspace--yaml-value (match-string 1 l)))))

(defun mate-workspace--yaml-doc (doc)
  "Return the outline of one YAML document DOC, or nil."
  (let* ((lines (split-string doc "\n"))
         (kind (seq-some (lambda (l) (and (string-match "\\`kind:[ \t]*\\([^#\n]+\\)" l)
                                          (mate-workspace--yaml-value (match-string 1 l))))
                         lines))
         (name (mate-workspace--yaml-meta lines "name")))
    (cond
     ((null kind) nil)
     ;; Never more than kind and name for a Secret: its data are values.
     ((string= kind "Secret") (format "Secret %s" (or name "?")))
     ((string= kind "Kustomization")
      (let ((res (mate-workspace--yaml-list lines "resources")))
        (concat "Kustomization" (if res (format " resources: %s" (mate-workspace--list res 20)) ""))))
     (t (let ((ns (mate-workspace--yaml-meta lines "namespace"))
              (refs (mate-workspace--yaml-refs lines)))
          (concat kind (if name (concat " " name) "")
                  (if ns (format " ns=%s" ns) "")
                  (if refs (format " -> %s" (mate-workspace--list refs 10)) "")))))))

(defun mate-workspace-yaml-outline (text &optional file)
  "Return a one-line outline of the Kubernetes YAML TEXT, or nil.
FILE names the file (a kustomization file without `kind' is recognised).
Never signals an error; odd input gives nil."
  (condition-case nil
      (let* ((docs (split-string text "^---.*$" t))
             (template (string-match-p "{{" text))
             (outs (delq nil (mapcar #'mate-workspace--yaml-doc docs))))
        (when (and (null outs) file
                   (string-match-p "\\`kustomization\\.ya?ml\\'" (file-name-nondirectory file)))
          (let ((res (mate-workspace--yaml-list (split-string text "\n") "resources")))
            (setq outs (list (concat "Kustomization"
                                     (if res (format " resources: %s" (mate-workspace--list res 20)) ""))))))
        (when outs
          (mate-workspace--short (concat (if template "[template] " "") (string-join outs " | ")) 300)))
    (error nil)))

;;;; The <workspace> block

(defun mate-workspace-outline (rel root)
  "Return the one-line outline of the file REL under ROOT, or nil."
  (let ((file (expand-file-name rel root)))
    (condition-case nil
        (cond
         ((string-match-p "\\.tex\\'" rel)
          (when-let ((text (mate-workspace--text file)))
            (let ((o (mate-workspace-tex-outline text))
                  (n (mate-workspace--disk-lines file)))
              (string-join (delq nil (list (and n (format "%d lines" n))
                                           (and (not (string-empty-p o)) o)))
                           "; "))))
         ((string-match-p "\\.ya?ml\\'" rel)
          (when-let ((text (mate-workspace--text file)))
            (mate-workspace-yaml-outline text rel))))
      (error nil))))

(defun mate-workspace--collapse (files)
  "Return (SHOWN . COLLAPSED) for FILES within `mate-workspace-max-files'.
COLLAPSED is an alist (DIR . COUNT) of folders shown as one line, biggest
first; SHOWN the files still listed one by one."
  (let ((groups (seq-group-by (lambda (f) (or (file-name-directory f) "")) files))
        (total (length files))
        collapsed)
    (while (and (> total mate-workspace-max-files)
                (seq-some (lambda (g) (not (string-empty-p (car g)))) groups))
      (let ((big (car (sort (seq-remove (lambda (g) (string-empty-p (car g))) groups)
                            (lambda (a b) (> (length (cdr a)) (length (cdr b))))))))
        (push (cons (car big) (length (cdr big))) collapsed)
        (setq total (- total (length (cdr big)) -1)
              groups (delq big groups))))
    (cons (sort (apply #'append (mapcar #'cdr groups)) #'string<) collapsed)))

(defun mate-workspace--tree-lines (shown collapsed root outlines)
  "Return the tree lines for SHOWN files and COLLAPSED folders under ROOT.
With OUTLINES non-nil, add each file's outline after its size."
  (let* ((dirs (sort (delete-dups (append (mapcar (lambda (f) (or (file-name-directory f) "")) shown)
                                          (mapcar #'car collapsed)))
                     #'string<))
         (masters (and outlines (mate-workspace-tex-masters shown root)))
         lines)
    (dolist (d dirs)
      (let ((n (cdr (assoc d collapsed))))
        (cond
         (n (push (format "%s (%d files, not listed)" d n) lines))
         (t (unless (string-empty-p d) (push d lines))
            (dolist (f (seq-filter (lambda (f) (equal (or (file-name-directory f) "") d)) shown))
              (let* ((file (expand-file-name f root))
                     (bin (mate-workspace-binary-p file))
                     (o (and outlines (not bin) (mate-workspace-outline f root))))
                (push (format "%s%s %s%s%s%s"
                              (if (string-empty-p d) "" "  ")
                              (file-name-nondirectory f)
                              (mate-workspace--size (file-attribute-size (file-attributes file)))
                              (if bin " [bin]" "")
                              (if (member f masters) " [tex root]" "")
                              (if (and o (not (string-empty-p o))) (concat ": " o) ""))
                      lines)))))))
    (let ((order (and masters (mate-workspace--tex-order-text masters root))))
      (append (nreverse lines) (and order (list "" order))))))

(defun mate-workspace-block (root &optional label)
  "Return the <workspace> block for the true directory ROOT, as a plist.
:text is the block; :files the number of files found; :shown the number
listed one by one; :how `git', `scan' or `error'; :cut is non-nil when
outlines were left out or the tree was cut to `mate-workspace-max-chars'.
LABEL is shown as the root (default: ROOT abbreviated)."
  (let* ((mate-workspace--cache (make-hash-table :test 'equal))
         (found (mate-workspace-files root))
         (files (car found))
         (split (mate-workspace--collapse files))
         (shown (car split))
         (wrap (lambda (body cut)
                 (format "<workspace root=\"%s\" files=\"%d\" shown=\"%d\"%s>\n%s\n</workspace>"
                         (or label (abbreviate-file-name root)) (length files) (length shown)
                         (if cut (format " cut=\"%s\"" cut) "")
                         body)))
         (body (string-join (mate-workspace--tree-lines shown (cdr split) root t) "\n"))
         (cut nil))
    (when (> (length (funcall wrap body nil)) mate-workspace-max-chars)
      (setq body (string-join (mate-workspace--tree-lines shown (cdr split) root nil) "\n")
            cut "outlines left out (size cap)"))
    (when (> (length (funcall wrap body cut)) mate-workspace-max-chars)
      (setq body (concat (substring body 0 (max 0 (- mate-workspace-max-chars 300)))
                         "\n[... tree cut at the size cap ...]")
            cut "tree cut (size cap)"))
    (when (eq (cdr found) 'error)
      (setq body "(the folder could not be listed)"))
    (list :text (funcall wrap (if (string-empty-p body) "(no files)" body) cut)
          :files (length files) :shown (length shown) :how (cdr found) :cut cut)))

;;;; The <open-buffers> block

(defun mate-workspace-open-buffers (root &optional canvas)
  "Return the lines describing buffers open under the true directory ROOT.
File buffers and Dired buffers count; remote ones and denied names are
skipped.  CANVAS, if one of them, is first and marked [canvas]."
  (let (entries)
    (dolist (buf (buffer-list))
      (with-current-buffer buf
        (let* ((file buffer-file-name)
               (dired (and (null file) (derived-mode-p 'dired-mode)
                           (stringp default-directory) default-directory))
               (path (or file dired)))
          (when (and path (not (file-remote-p path)))
            (let ((true (ignore-errors (file-truename path))))
              (when (and true (ignore-errors (file-in-directory-p true root)))
                (let ((rel (if dired
                               (let ((r (file-relative-name (file-name-as-directory true) root)))
                                 (if (equal r "./") "./" (file-name-as-directory r)))
                             (file-relative-name true root))))
                  (unless (and (not (equal rel "./")) (mate-workspace-denied-p rel))
                    (push (list (eq buf canvas) rel
                                (format "%s  %s %s%s%s%s" rel major-mode
                                        (mate-workspace--size (buffer-size))
                                        (if (eq buf canvas) " [canvas]" "")
                                        (if (and file (buffer-modified-p)) " [unsaved]" "")
                                        (if (and file (not (file-exists-p file))) " [not on disk]" "")))
                          entries)))))))))
    (setq entries (sort entries (lambda (a b) (cond ((car a) t) ((car b) nil)
                                                    (t (string< (nth 1 a) (nth 1 b)))))))
    (let ((lines (mapcar (lambda (e) (nth 2 e)) entries)))
      (if (> (length lines) mate-workspace-open-buffers-max)
          (append (seq-take lines mate-workspace-open-buffers-max)
                  (list (format "... and %d more" (- (length lines) mate-workspace-open-buffers-max))))
        lines))))

(defun mate-workspace-open-buffers-block (root &optional canvas)
  "Return the <open-buffers> block for ROOT, CANVAS marked."
  (let ((lines (mate-workspace-open-buffers root canvas)))
    (format "<open-buffers>\n%s\n</open-buffers>"
            (if lines (string-join lines "\n") "(none)"))))

(provide 'mate-workspace)
;;; mate-workspace.el ends here
