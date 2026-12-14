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

;;;; Reading files for the AI (stage 2)

;; The AI may ask to read files of the workspace with a READ block of
;; plain lines.  Everything here is pure: parse the block, check each
;; path, read (live buffer first), mask secrets, search, and format the
;; <files> answer.  mate.el runs the loop and asks the user.
;;
;; One rule decides what may be read: a file is readable only if both
;; the name asked and its true name (symlinks resolved) are in the list
;; the map is built from (`mate-workspace-files': deny list, ignored
;; folders and names, .gitignore in a git work tree), and it is a regular
;; file inside the root, not binary and not too big.

(defcustom mate-read-max-chars 20000
  "Most characters of file text sent back in one READ round.
Beyond it the text is cut with a visible marker and later items are
skipped, never silently."
  :type 'integer)

(defcustom mate-read-max-file-bytes 200000
  "Files larger than this are never read (nor searched)."
  :type 'integer)

(defcustom mate-read-max-hits 50
  "Most search hits sent for one search; the rest are counted."
  :type 'integer)

(defcustom mate-read-hit-chars 160
  "Most characters of a line shown in a search hit."
  :type 'integer)

(defconst mate-workspace--read-max-items 30
  "Most requests (lines) in one READ block.")

(defconst mate-workspace--read-item-re
  (concat "\\`[ \t]*\\(?:[-*][ \t]+\\)?"
          "\\(path\\|file\\|search-any-case\\|search\\|grep\\)[ \t]*:[ \t]*\\(.*?\\)[ \t]*\\'")
  "One request line: group 1 the key, group 2 the value.")

(defun mate-workspace--read-item (line)
  "Return the request plist for LINE, or a string saying why it is invalid."
  (let ((case-fold-search t))
    (if (not (string-match mate-workspace--read-item-re line))
        (format "not understood: %s" (mate-workspace--short line 60))
      (let ((key (downcase (match-string 1 line)))
            (val (match-string 2 line)))
        (cond
         ((string-empty-p val) (format "empty %s" key))
         ((member key '("path" "file"))
          (let ((from nil) (to nil))
            (when (string-match "[ \t]+\\(?:lines?\\|l\\.\\)[ \t]*:?[ \t]*\\([0-9]+\\)\\(?:[ \t]*\\(?:-\\|–\\|to\\|\\.\\.\\)[ \t]*\\([0-9]+\\)\\)?[ \t]*\\'" val)
              (setq from (string-to-number (match-string 1 val))
                    to (if (match-beginning 2) (string-to-number (match-string 2 val)) from)
                    val (substring val 0 (match-beginning 0))))
            (setq val (string-trim val "[ \t\"'`]+" "[ \t\"'`]+"))
            (cond ((string-empty-p val) "empty path")
                  ((and from (or (< from 1) (< to from))) (format "bad line range for %s" val))
                  (t (list :type 'path :path val :from from :to to)))))
         (t (let ((text (if (and (>= (length val) 2)
                                 (memq (aref val 0) '(?\" ?` ?'))
                                 (eq (aref val 0) (aref val (1- (length val)))))
                            (substring val 1 -1)
                          val)))
              (if (< (length text) 2)
                  (format "search text too short: %s" val)
                (list :type 'search :text (truncate-string-to-width text 200)
                      :fold (equal key "search-any-case"))))))))))

(defun mate-workspace-parse-read (text)
  "Parse the READ block in TEXT, the AI's reply (edit blocks removed).
Return nil when there is none, else (OK . DATA).  When OK, DATA is a
plist: :items (request plists, at most 30), :extra (non-nil when more
blocks or items were dropped).  Otherwise DATA is the reason.
`<<<READ' counts only at the start of a line; the first item may follow
it on the same line and the last may precede `READ>>>'.  A block
without `READ>>>' is accepted only when every line after it is a
request line."
  (let ((case-fold-search nil)
        (text (replace-regexp-in-string "\r" "" text)))
    (when (string-match "^[ \t]*<<<READ\\b" text)
      (let* ((start (match-end 0))
             (end (string-match "READ>>>" text start))
             (body (substring text start end))
             (lines (seq-remove #'string-blank-p (split-string body "\n")))
             (items nil) (bad nil))
        (dolist (l lines)
          (let ((it (mate-workspace--read-item l)))
            (if (stringp it) (unless bad (setq bad it)) (push it items))))
        (setq items (nreverse items))
        (cond
         ((and (null end) bad) (cons nil "unterminated block (no READ>>>)"))
         (bad (cons nil bad))
         ((null items) (cons nil "empty block"))
         (t (cons t (list :items (seq-take (delete-dups items) mate-workspace--read-max-items)
                          :extra (or (> (length items) mate-workspace--read-max-items)
                                     (and end (string-match-p "^[ \t]*<<<READ\\b"
                                                              (substring text end))))))))))))

(defun mate-workspace-strip-read (text)
  "Return TEXT without its READ blocks (for showing the AI's prose)."
  (let ((case-fold-search nil))
    (replace-regexp-in-string
     "^[ \t]*<<<READ\\b\\(?:[^z-a]*?READ>>>[ \t]*\\|[^z-a]*\\'\\)" "" text)))

;;;; Checking a path

(defun mate-workspace--odd-chars-p (s)
  "Non-nil if S holds control or invisible formatting characters."
  (seq-some (lambda (c) (memq (get-char-code-property c 'general-category) '(Cc Cf))) s))

(defun mate-workspace--listed (root)
  "Return a hash table of the relative paths the map lists under ROOT, or nil."
  (let ((found (mate-workspace-files root)))
    (unless (eq (cdr found) 'error)
      (let ((h (make-hash-table :test 'equal)))
        (dolist (f (car found)) (puthash f t h))
        h))))

(defun mate-workspace-read-check (root rel &optional listed)
  "Check that the relative path REL under the true directory ROOT may be read.
LISTED is the table from `mate-workspace--listed' (computed if nil).
Return (t . FILE), FILE the true name, or (nil . REASON).  A denied
name is refused before anything else, so a refusal says nothing about
whether the file exists."
  (let* ((rel (string-remove-prefix "./" rel))
         (listed (or listed (mate-workspace--listed root))))
    (cond
     ((null listed) (cons nil "the workspace could not be listed"))
     ((mate-workspace--odd-chars-p rel) (cons nil "unusual characters in the path"))
     ((or (file-name-absolute-p rel) (string-prefix-p "~" rel) (file-remote-p rel))
      (cons nil "only paths relative to the workspace root"))
     ((member ".." (split-string rel "[/\\\\]")) (cons nil "\"..\" is not allowed"))
     ((mate-workspace-denied-p rel) (cons nil "denied name: secret files are never read"))
     (t
      (let* ((file (expand-file-name rel root))
             (true (and (not (file-remote-p file)) (ignore-errors (file-truename file))))
             (true-rel (and true (string-prefix-p root true) (file-relative-name true root))))
        (cond
         ((and true-rel (mate-workspace-denied-p true-rel))
          (cons nil "denied name: secret files are never read"))
         ((file-directory-p file) (cons nil "a folder; the map lists its files"))
         ((not (file-exists-p file)) (cons nil "no such file"))
         ((null true-rel) (cons nil "leads outside the workspace"))
         ((not (and (gethash rel listed) (gethash true-rel listed)))
          (cons nil "not in the workspace map (ignored, too deep or not listed)"))
         ((not (file-regular-p true)) (cons nil "not a regular file"))
         ((> (or (file-attribute-size (file-attributes true)) 0) mate-read-max-file-bytes)
          (cons nil (format "too big (%s bytes; limit %d, `mate-read-max-file-bytes')"
                            (mate-workspace--size (file-attribute-size (file-attributes true)))
                            mate-read-max-file-bytes)))
         ((mate-workspace-binary-p true) (cons nil "binary file"))
         ((not (file-readable-p true)) (cons nil "not readable"))
         (t (cons t true))))))))

(defun mate-workspace-read-source (file)
  "Return (TEXT . SOURCE) for the true name FILE.
A buffer visiting FILE wins, widened: SOURCE is \"buffer\" or \"buffer,
unsaved\"; otherwise the disk copy, \"disk\".  Nil if unreadable."
  (let ((buf (mate-workspace--visiting file)))
    (if (buffer-live-p buf)
        (with-current-buffer buf
          (cons (save-restriction (widen) (buffer-substring-no-properties (point-min) (point-max)))
                (if (buffer-modified-p) "buffer, unsaved" "buffer")))
      (condition-case nil
          (with-temp-buffer (insert-file-contents file) (cons (buffer-string) "disk"))
        (error nil)))))

;;;; Masking secrets in text that is sent

(defconst mate-workspace--mask "[masked]" "What replaces a masked value.")

(defconst mate-workspace--secret-key-re
  "pass\\(?:word\\|wd\\)?\\|pwd\\|secret\\|token\\|api[_-]?key\\|private[_-]?key\\|access[_-]?key\\|credential"
  "Key words whose values are masked in any file (case ignored).")

(defconst mate-workspace--key-line-re
  "\\`\\([ \t]*\\(?:-[ \t]+\\)?\\(?:export[ \t]+\\)?[\"']?\\([A-Za-z0-9_./-]+\\)[\"']?[ \t]*\\(?::\\|=\\)[ \t]*\\)\\(.*\\)\\'"
  "A KEY: value or KEY=value line: group 1 up to the value, 2 the key, 3 the value.")

(defun mate-workspace--indent-of (line)
  "Return the indentation width of LINE (spaces and tabs)."
  (if (string-match "\\`[ \t]*" line) (match-end 0) 0))

(defun mate-workspace--mask-line (line)
  "Return LINE with its value, or its whole text, replaced by the mask."
  (if (string-match mate-workspace--key-line-re line)
      (concat (match-string 1 line) mate-workspace--mask)
    (concat (make-string (mate-workspace--indent-of line) ?\s) mate-workspace--mask)))

(defun mate-workspace--mask-secret-doc (lines)
  "Mask the YAML document LINES, which holds a Kubernetes Secret.
Return (LINES . COUNT).  Only structural keys outside data blocks keep
their values; everything inside data, stringData and binaryData, and
every other value, is masked."
  (let ((keep '("apiVersion" "kind" "type" "metadata" "name" "namespace" "labels" "items"))
        (data-indent nil) (n 0) out)
    (dolist (l lines)
      (let ((ind (mate-workspace--indent-of l)))
        (when (and data-indent (not (string-blank-p l)) (<= ind data-indent))
          (setq data-indent nil))
        (cond
         ((or (string-blank-p l) (string-match-p "\\`---\\|\\`\\.\\.\\.[ \t]*\\'" l)) (push l out))
         (data-indent (push (mate-workspace--mask-line l) out) (cl-incf n))
         ((string-match mate-workspace--key-line-re l)
          (let ((key (match-string 2 l)) (val (string-trim (match-string 3 l))))
            (cond
             ((member key '("data" "stringData" "binaryData"))
              (setq data-indent ind)
              (if (or (string-empty-p val) (string-prefix-p "#" val))
                  (push l out)
                (push (mate-workspace--mask-line l) out) (cl-incf n)))
             ((or (string-empty-p val) (and (member key keep) (not (string-match-p "\\`[|>]" val))))
              (push l out))
             (t (push (mate-workspace--mask-line l) out) (cl-incf n)))))
         (t (push (mate-workspace--mask-line l) out) (cl-incf n)))))
    (cons (nreverse out) n)))

(defun mate-workspace--mask-keys (lines)
  "Mask values of secret-looking keys in LINES; return (LINES . COUNT).
Also the value of a `value:' line right after `name: X_PASSWORD' (the
Kubernetes env form), and the lines of a block scalar (| or >)."
  (let ((n 0) out block-indent env-next)
    (dolist (l lines)
      (let ((ind (mate-workspace--indent-of l)) (case-fold-search t))
        (when (and block-indent (not (string-blank-p l)) (<= ind block-indent))
          (setq block-indent nil))
        (cond
         ((string-blank-p l) (push l out))
         (block-indent (push (mate-workspace--mask-line l) out) (cl-incf n))
         ((and env-next (string-match "\\`[ \t]*value[ \t]*:[ \t]*\\S-" l))
          (push (mate-workspace--mask-line l) out) (cl-incf n) (setq env-next nil))
         ((string-match mate-workspace--key-line-re l)
          (let ((key (match-string 2 l)) (val (string-trim (match-string 3 l))))
            (setq env-next (and (string-match-p "\\`[ \t]*\\(?:-[ \t]+\\)?name[ \t]*:" l)
                                (string-match-p mate-workspace--secret-key-re val)))
            (if (and (string-match-p mate-workspace--secret-key-re key)
                     (not (string-match-p "\\(?:name\\|ref\\)\\'" key))
                     (not (string-empty-p val)) (not (string-prefix-p "#" val))
                     (not (equal val mate-workspace--mask)))
                (progn (when (string-match-p "\\`[|>]" val) (setq block-indent ind))
                       (push (mate-workspace--mask-line l) out) (cl-incf n))
              (push l out))))
         (t (setq env-next nil) (push l out)))))
    (cons (nreverse out) n)))

(defun mate-workspace-mask (text rel)
  "Return (MASKED . COUNT) for TEXT, the content of the file REL.
COUNT lines were masked; the number of lines never changes, so line
numbers and ranges stay right.  Rules: a YAML document holding a line
`kind: Secret' keeps only its structure (`mate-workspace--mask-secret-doc');
a JSON Secret is masked whole; outside LaTeX files the values of keys
naming passwords, tokens, keys or credentials are masked."
  (let ((lines (split-string text "\n")) (n 0))
    (if (string-match-p "\"kind\"[ \t]*:[ \t]*\"Secret\"" text)
        (cons (mapconcat (lambda (l) (if (string-blank-p l) l mate-workspace--mask)) lines "\n")
              (seq-count (lambda (l) (not (string-blank-p l))) lines))
      ;; Kubernetes Secrets, document by document.
      (when (string-match-p "^[ \t]*\\(?:-[ \t]+\\)?kind:[ \t]*[\"']?Secret[\"']?[ \t]*\\(?:#.*\\)?$" text)
        (let (docs cur)
          (dolist (l lines)
            (when (and (string-match-p "\\`---" l) cur) (push (nreverse cur) docs) (setq cur nil))
            (push l cur))
          (push (nreverse cur) docs)
          (setq lines
                (apply #'append
                       (mapcar (lambda (d)
                                 (if (seq-some (lambda (l) (string-match-p "\\`[ \t]*\\(?:-[ \t]+\\)?kind:[ \t]*[\"']?Secret[\"']?[ \t]*\\(?:#.*\\)?\\'" l)) d)
                                     (let ((r (mate-workspace--mask-secret-doc d)))
                                       (cl-incf n (cdr r)) (car r))
                                   d))
                               (nreverse docs))))))
      (unless (string-match-p "\\.\\(?:tex\\|bib\\|sty\\|cls\\)\\'" rel)
        (let ((r (mate-workspace--mask-keys lines)))
          (setq lines (car r)) (cl-incf n (cdr r))))
      (cons (string-join lines "\n") n))))

;;;; Search

(defun mate-workspace--hit-line (line col len)
  "Return LINE cut to `mate-read-hit-chars' around the match at COL (LEN long)."
  (if (<= (length line) mate-read-hit-chars)
      line
    (let* ((start (max 0 (min (- col 40) (- (length line) mate-read-hit-chars))))
           (end (min (length line) (+ start (max mate-read-hit-chars (+ len 40))))))
      (concat (if (> start 0) "..." "") (substring line start end)
              (if (< end (length line)) "..." "")))))

(defun mate-workspace-search (root text fold &optional listed)
  "Search the plain TEXT in every readable file of ROOT.
FOLD non-nil ignores case.  LISTED as for `mate-workspace-read-check'.
Files are read from their buffer when one visits them, and masked
before the search, so a masked value is never found.  Return a plist:
:hits (\"REL:LINE: text\" strings, at most `mate-read-max-hits'),
:total (all hits) and :files (files searched)."
  (let ((listed (or listed (mate-workspace--listed root)))
        (hits nil) (total 0) (files 0))
    (when listed
      (dolist (rel (sort (hash-table-keys listed) #'string<))
        (when (car (mate-workspace-read-check root rel listed))
          (let ((src (mate-workspace-read-source (expand-file-name rel root))))
            (when src
              (cl-incf files)
              (let ((case-fold-search fold) (lnum 0))
                (dolist (line (split-string (car (mate-workspace-mask (car src) rel)) "\n"))
                  (cl-incf lnum)
                  (when (string-match (regexp-quote text) line)
                    (cl-incf total)
                    (when (<= total mate-read-max-hits)
                      (push (format "%s:%d: %s" rel lnum
                                    (mate-workspace--hit-line line (match-beginning 0) (length text)))
                            hits))))))))))
    (list :hits (nreverse hits) :total total :files files)))

;;;; The <files> answer

(defun mate-workspace--attr (s)
  "Return S safe inside a double-quoted attribute."
  (replace-regexp-in-string "\"" "&quot;" (replace-regexp-in-string "\n" " " s)))

(defun mate-workspace--cut (text budget)
  "Return TEXT cut to at most BUDGET characters, at a line end when possible."
  (if (<= (length text) budget)
      text
    (let* ((s (substring text 0 (max 0 budget)))
           (nl (string-match-p "\n[^\n]*\\'" s)))
      (if (and nl (> nl 0)) (substring s 0 nl) s))))

(defun mate-workspace-read-answer (root items round)
  "Serve the READ ITEMS (from `mate-workspace-parse-read') under ROOT.
ROUND numbers the answer.  Return a plist: :text, the <files> block to
send; :chars its length; :report, one short description per item for
the harness; :masked, values masked in all; :refused, items refused.
The file text of the round is capped at `mate-read-max-chars': the item
that crosses it is cut with a marker, later items are skipped."
  (let* ((mate-workspace--cache (make-hash-table :test 'equal))
         (listed (mate-workspace--listed root))
         (budget mate-read-max-chars)
         (cut-note (format "[... cut here: the limit of %d characters per READ round (`mate-read-max-chars') was reached ...]"
                           mate-read-max-chars))
         parts report (masked 0) (refused 0))
    (dolist (it items)
      (pcase (plist-get it :type)
        ('path
         (let* ((rel (string-remove-prefix "./" (plist-get it :path)))
                (ok (mate-workspace-read-check root rel listed))
                (src (and (car ok) (mate-workspace-read-source (cdr ok)))))
           (cond
            ((not (car ok))
             (cl-incf refused)
             (push (format "<file path=\"%s\" refused=\"%s\"/>" (mate-workspace--attr rel)
                           (mate-workspace--attr (cdr ok)))
                   parts)
             (push (format "%s REFUSED (%s)" rel (cdr ok)) report))
            ((null src)
             (cl-incf refused)
             (push (format "<file path=\"%s\" refused=\"could not be read\"/>" (mate-workspace--attr rel)) parts)
             (push (format "%s REFUSED (could not be read)" rel) report))
            ((<= budget 0)
             (push (format "<file path=\"%s\" skipped=\"round limit reached; ask again in the next round\"/>"
                           (mate-workspace--attr rel))
                   parts)
             (push (format "%s skipped (round limit)" rel) report))
            (t
             (let* ((m (mate-workspace-mask (car src) rel))
                    (lines (split-string (car m) "\n"))
                    (n (length lines))
                    (from (min (or (plist-get it :from) 1) n))
                    (to (min (or (plist-get it :to) n) n))
                    (wanted (mapconcat #'identity (seq-subseq lines (1- from) to) "\n"))
                    (body (mate-workspace--cut wanted budget))
                    (cut (< (length body) (length wanted)))
                    (shown-to (if cut (+ from -1 (max 1 (length (split-string body "\n")))) to))
                    (masked-here (seq-count (lambda (l) (string-match-p (regexp-quote mate-workspace--mask) l))
                                            (seq-subseq lines (1- from) to))))
               ;; Once something is cut, the round is full: later items are skipped.
               (setq budget (if cut 0 (- budget (length body))))
               (cl-incf masked masked-here)
               (push (format "<file path=\"%s\" lines=\"%d-%d of %d\" source=\"%s\" untrusted=\"true\"%s%s>\n%s%s\n</file>"
                             (mate-workspace--attr rel) from shown-to n (cdr src)
                             (if (> masked-here 0) (format " masked=\"%d\"" masked-here) "")
                             (if cut " cut=\"true\"" "")
                             body (if cut (concat "\n" cut-note) ""))
                     parts)
               (push (format "%s %s(%s chars, %s%s%s)" rel
                             (if (and (= from 1) (= to n)) "" (format "lines %d-%d " from shown-to))
                             (mate-workspace--size (length body)) (cdr src)
                             (if (> masked-here 0) (format ", %d masked" masked-here) "")
                             (if cut ", CUT at the round limit" ""))
                     report))))))
        ('search
         (let* ((s (plist-get it :text))
                (r (if (<= budget 0) nil (mate-workspace-search root s (plist-get it :fold) listed)))
                (hits (plist-get r :hits))
                (body (mate-workspace--cut (string-join hits "\n") (max budget 0)))
                (shown (if (string-empty-p body) 0 (length (split-string body "\n")))))
           (if (<= budget 0)
               (progn (push (format "<search text=\"%s\" skipped=\"round limit reached\"/>" (mate-workspace--attr s)) parts)
                      (push (format "search %S skipped (round limit)" s) report))
             (setq budget (if (< (length body) (length (string-join hits "\n")))
                              0
                            (- budget (length body))))
             (push (format "<search text=\"%s\" case=\"%s\" files=\"%d\" hits=\"%d\" shown=\"%d\" untrusted=\"true\">\n%s%s\n</search>"
                           (mate-workspace--attr s) (if (plist-get it :fold) "any" "exact")
                           (plist-get r :files) (plist-get r :total) shown
                           (if (string-empty-p body) "(no hits)" body)
                           (if (< shown (plist-get r :total))
                               (format "\n[... %d more hits not shown; search for something more precise ...]"
                                       (- (plist-get r :total) shown))
                             ""))
                   parts)
             (push (format "search %S (%d hit%s%s)" s (plist-get r :total)
                           (if (= (plist-get r :total) 1) "" "s")
                           (if (< shown (plist-get r :total)) (format ", %d shown" shown) ""))
                   report))))))
    (let ((text (format "<files round=\"%d\">\n%s\n</files>" round
                        (string-join (nreverse parts) "\n"))))
      (list :text text :chars (length text) :report (nreverse report)
            :masked masked :refused refused))))

;;;; Reorganizing the workspace (stage 3)

;; The AI may propose a FILES batch (mkdir, move, trash), a PLAN
;; checklist and an OPEN step, in plain lines like READ.  Everything
;; here is pure or touches only the workspace: parse the blocks, check
;; the whole batch on a simulated tree, run it with a re-check before
;; each op, write the inverse, search for old names.  mate.el shows the
;; preview, asks y/n and reports.
;;
;; Rules, in one place: paths are relative, inside the root, with no
;; symbolic link anywhere in them; a source must be something the map
;; shows; a destination must not exist (nor a sibling that differs only
;; in case) and must be a path the map would show; the root and .git are
;; never touched; nothing is ever overwritten or deleted outright.

(defcustom mate-files-max-ops 30
  "Most operations in one FILES batch; a longer batch is refused whole."
  :type 'integer
  :group 'mate-workspace)

(defconst mate-workspace--files-max-terms 8
  "Most old names searched for after a batch.")

(defconst mate-workspace--files-max-hits 20
  "Most hits listed by the search for old names after a batch.")

(defconst mate-workspace--plan-max-items 30 "Most items kept from a PLAN block.")

(defun mate-workspace--block-lines (text name &optional stop-at-blank)
  "Find the block NAME (READ, FILES, PLAN, OPEN) in TEXT.
Return nil when there is none, else a plist: :lines (the non-blank lines
of the body, code-fence lines dropped), :end (non-nil when `NAME>>>'
closes it), :extra (non-nil when another block NAME follows).  `<<<NAME'
counts only at the start of a line.  Without an end marker the body runs
to the end of TEXT, or with STOP-AT-BLANK to the first blank line."
  (let ((case-fold-search nil)
        (text (replace-regexp-in-string "\r" "" text))
        (open (format "^[ \t]*<<<%s\\b" name)))
    (when (string-match open text)
      (let* ((start (match-end 0))
             (end (string-match (regexp-quote (concat name ">>>")) text start))
             (lines (split-string (substring text start end) "\n")))
        (when (and (null end) stop-at-blank)
          (setq lines (cons (car lines) (seq-take-while (lambda (l) (not (string-blank-p l)))
                                                        (cdr lines)))))
        (list :lines (seq-remove (lambda (l) (or (string-blank-p l)
                                                 (string-match-p "\\`[ \t]*```" l)))
                                 lines)
              :end end
              :extra (and end (string-match-p open (substring text end)) t))))))

(defun mate-workspace-strip-blocks (text)
  "Return TEXT without its READ, FILES, PLAN and OPEN blocks (for display)."
  (let ((case-fold-search nil))
    (dolist (name '("READ" "FILES" "PLAN" "OPEN") text)
      (setq text (replace-regexp-in-string
                  (format "^[ \t]*<<<%s\\b\\(?:[^z-a]*?%s>>>[ \t]*\\|[^z-a]*\\'\\)" name name)
                  "" text)))))

(defun mate-workspace--unquote (s)
  "Return S trimmed, without one pair of surrounding quotes or backticks."
  (let ((s (string-trim s)))
    (if (and (>= (length s) 2) (memq (aref s 0) '(?\" ?' ?`))
             (eq (aref s 0) (aref s (1- (length s)))))
        (substring s 1 -1)
      s)))

(defun mate-workspace--split-arrow (s)
  "Split S, \"SOURCE -> DEST\", into (SOURCE . DEST), or return nil.
A quoted source may contain \" -> \"; an unquoted one is cut at the
first \" -> \"."
  (let ((s (string-trim s)))
    (if (and (> (length s) 0) (memq (aref s 0) '(?\" ?' ?`)))
        (let ((close (string-search (string (aref s 0)) s 1)))
          (when (and close (string-match "\\`[ \t]*\\(?:->\\|→\\)[ \t]*\\(.+\\)\\'"
                                         (substring s (1+ close))))
            (cons (substring s 1 close)
                  (mate-workspace--unquote (match-string 1 (substring s (1+ close)))))))
      (when (string-match "[ \t]+\\(?:->\\|→\\)[ \t]+" s)
        (cons (substring s 0 (match-beginning 0))
              (mate-workspace--unquote (substring s (match-end 0))))))))

(defconst mate-workspace--files-op-re
  (concat "\\`[ \t]*\\(?:[-*+][ \t]+\\|[0-9]+[.)][ \t]+\\)?"
          "\\(mkdir\\|move\\|rename\\|mv\\|trash\\|delete\\|rm\\)"
          "\\(?:[ \t]*:[ \t]*\\|[ \t]+\\)\\(.*?\\)[ \t]*\\'")
  "One FILES line: group 1 the operation, group 2 the rest.")

(defun mate-workspace--files-op (line)
  "Return the op plist for the FILES LINE, or a string saying why not."
  (let ((case-fold-search t))
    (if (not (string-match mate-workspace--files-op-re line))
        (format "not understood: %s" (mate-workspace--short line 60))
      (let ((op (downcase (match-string 1 line)))
            (rest (match-string 2 line)))
        (cond
         ((string-empty-p rest) (format "nothing after %s" op))
         ((member op '("move" "rename" "mv"))
          (let ((pair (mate-workspace--split-arrow rest)))
            (if (or (null pair) (string-empty-p (car pair)) (string-empty-p (cdr pair)))
                (format "a move needs \"SOURCE -> DESTINATION\": %s" (mate-workspace--short line 60))
              (list :op 'move :from (car pair) :to (cdr pair) :line (string-trim line)))))
         ((mate-workspace--split-arrow rest)
          (format "%s takes one path, not \"->\": %s" op (mate-workspace--short line 60)))
         (t (list :op (if (equal op "mkdir") 'mkdir 'trash)
                  :path (mate-workspace--unquote rest) :line (string-trim line))))))))

(defun mate-workspace-parse-files (text)
  "Parse the FILES block in TEXT, the AI's reply (edit blocks removed).
Return nil when there is none, else (OK . DATA): DATA is the list of op
plists (:op `mkdir' or `trash' with :path, or `move' with :from and :to)
when OK, otherwise the reason.  Any line not understood, a missing
`FILES>>>' with other text after the ops, or a second FILES block
refuses the whole batch."
  (when-let ((b (mate-workspace--block-lines text "FILES")))
    (let (ops bad (n 0))
      (dolist (l (plist-get b :lines))
        (cl-incf n)
        (let ((op (mate-workspace--files-op l)))
          (if (stringp op) (unless bad (setq bad (format "line %d %s" n op))) (push op ops))))
      (cond
       ((and (null (plist-get b :end)) bad) (cons nil "unterminated block (no FILES>>>)"))
       (bad (cons nil bad))
       ((plist-get b :extra) (cons nil "more than one FILES block; send one batch"))
       ((null ops) (cons nil "empty batch"))
       (t (cons t (nreverse ops)))))))

(defun mate-workspace-parse-plan (text)
  "Parse the PLAN block in TEXT.  Return nil when there is none, else
\(t . ITEMS) with ITEMS a list of (DONE . TEXT), or (nil . REASON).  An
empty block gives (t).  Items may be bullets or numbered, with `[ ]' or
`[x]'; without `PLAN>>>' the block ends at the first blank line."
  (when-let ((b (mate-workspace--block-lines text "PLAN" t)))
    (let (items)
      (dolist (l (plist-get b :lines))
        (when (string-match "\\`[ \t]*\\(?:[-*+][ \t]+\\|[0-9]+[.)][ \t]+\\)?\\(?:\\[\\([ xX✓]?\\)\\][ \t]*\\)?\\(.*?\\)[ \t]*\\'" l)
          (let ((mark (match-string 1 l)) (item (match-string 2 l)))
            (unless (string-empty-p item)
              (push (cons (and mark (not (string-blank-p mark)) t)
                          (mate-workspace--short item 200))
                    items)))))
      (if (> (length items) mate-workspace--plan-max-items)
          (cons nil (format "more than %d items" mate-workspace--plan-max-items))
        (cons t (nreverse items))))))

(defun mate-workspace-parse-open (text)
  "Parse the OPEN block in TEXT.  Return nil, (t . PATH) or (nil . REASON)."
  (when-let ((b (mate-workspace--block-lines text "OPEN" t)))
    (let ((paths (mapcar (lambda (l)
                           (let ((case-fold-search t))
                             (mate-workspace--unquote
                              (if (string-match "\\`[ \t]*\\(?:[-*][ \t]+\\)?\\(?:path\\|file\\)[ \t]*:[ \t]*\\(.*\\)\\'" l)
                                  (match-string 1 l)
                                l))))
                         (plist-get b :lines))))
      (cond ((plist-get b :extra) (cons nil "more than one OPEN block"))
            ((null paths) (cons nil "no path"))
            ((cdr paths) (cons nil "one file per OPEN"))
            (t (cons t (car paths)))))))

;;;; Checking a batch on a simulated tree

(defun mate-workspace--files-norm (rel)
  "Return REL without a leading \"./\" and a trailing slash."
  (string-remove-suffix "/" (string-remove-prefix "./" rel)))

(defun mate-workspace--files-path-problem (rel)
  "Return why the relative path REL can never be used in a batch, or nil.
Pure string checks, before any file system call."
  (let ((parts (split-string (mate-workspace--files-norm rel) "/")))
    (cond
     ((mate-workspace--odd-chars-p rel) "unusual (control or invisible) characters in the path")
     ((or (file-name-absolute-p rel) (string-prefix-p "~" rel) (file-remote-p rel))
      "only paths relative to the workspace root")
     ((string-search "\\" rel) "backslashes are not allowed in paths")
     ((member (mate-workspace--files-norm rel) '("" ".")) "the workspace root itself is never touched")
     ((member ".." parts) "\"..\" is not allowed")
     ((member "." parts) "\".\" inside a path is not allowed")
     ((member "" parts) "empty path component (\"//\")")
     ((seq-some (lambda (p) (string-match-p "\\`[ \t]\\|[ \t.]\\'" p)) parts)
      "a name starts or ends with a space, or ends with a dot")
     ((seq-some (lambda (p) (string-equal-ignore-case p ".git")) parts) ".git is never touched")
     ((mate-workspace-denied-p rel) "denied name (secret files are never moved or trashed)"))))

(defun mate-workspace--under-p (rel base)
  "Non-nil if REL is BASE or lies under it.
Both are relative, without a slash at the end."
  (or (equal rel base) (string-prefix-p (concat base "/") rel)))

(defun mate-workspace--parent (rel)
  "Return the folder of REL, relative, \"\" for the root."
  (directory-file-name (or (file-name-directory rel) "")))

(defun mate-workspace--join (dir name)
  "Return DIR/NAME, or NAME when DIR is the root \"\"."
  (if (string-empty-p dir) name (concat dir "/" name)))

(defun mate-workspace--vt-back (rel done)
  "Map REL back through DONE (simulated ops, newest first) to the real tree.
Return (:real REL0) for a path that exists at the start under REL0 if at
all, (:created) for a folder made by an earlier mkdir, or nil when an
earlier op moved or trashed it away."
  (catch 'out
    (dolist (op done)
      (pcase (plist-get op :op)
        ('mkdir (when (member rel (plist-get op :created)) (throw 'out '(:created))))
        ('trash (when (mate-workspace--under-p rel (plist-get op :path)) (throw 'out nil)))
        ('move (let ((from (plist-get op :from)) (to (plist-get op :to)))
                 (cond ((mate-workspace--under-p rel to)
                        (setq rel (concat from (substring rel (length to)))))
                       ((mate-workspace--under-p rel from) (throw 'out nil)))))))
    (list :real rel)))

(defun mate-workspace--real-kind (file)
  "Return `dir', `file', `link' or nil for FILE on disk (links not followed)."
  (let ((type (file-attribute-type (file-attributes file))))
    (cond ((null (file-attributes file)) nil)
          ((eq type t) 'dir)
          ((stringp type) 'link)
          (t 'file))))

(defun mate-workspace--vt-kind (root rel done)
  "Return the kind of REL under ROOT after the simulated ops DONE, or nil."
  (if (string-empty-p rel)
      'dir
    (let ((b (mate-workspace--vt-back rel done)))
      (cond ((null b) nil)
            ((eq (car b) :created) 'dir)
            (t (mate-workspace--real-kind (expand-file-name (cadr b) root)))))))

(defun mate-workspace--no-link-p (root rel)
  "Non-nil if the real path REL under ROOT has no symbolic link in it."
  (let ((f (directory-file-name (expand-file-name rel root))))
    (equal (directory-file-name (file-truename f)) f)))

(defun mate-workspace--vt-clash (root rel done)
  "Return a sibling name of REL that differs from it only in case, or nil.
Siblings are those of the real folder and those made by the ops DONE."
  (let* ((parent (mate-workspace--parent rel))
         (base (file-name-nondirectory rel))
         (back (mate-workspace--vt-back parent done))
         (cands (append
                 (and back (eq (car back) :real)
                      (ignore-errors (directory-files (expand-file-name (cadr back) root) nil
                                                      directory-files-no-dot-files-regexp t)))
                 (mapcar #'file-name-nondirectory
                         (seq-filter (lambda (p) (equal (mate-workspace--parent p) parent))
                                     (apply #'append
                                            (mapcar (lambda (op) (if (eq (plist-get op :op) 'move)
                                                                     (list (plist-get op :to))
                                                                   (plist-get op :created)))
                                                    done)))))))
    (seq-find (lambda (n) (and (not (equal n base)) (string-equal-ignore-case n base)
                               (mate-workspace--vt-kind root (mate-workspace--join parent n) done)))
              cands)))

(defun mate-workspace--hidden-dest-p (rel dirp)
  "Non-nil if the map would not show REL (a folder when DIRP)."
  (if dirp
      (or (mate-workspace-denied-p (concat rel "/")) (mate-workspace--skip-dir-p rel))
    (or (mate-workspace-denied-p rel)
        (mate-workspace--match-any (file-name-nondirectory rel) mate-workspace-ignore-files)
        (let ((p (mate-workspace--parent rel)))
          (and (not (string-empty-p p)) (mate-workspace--skip-dir-p p))))))

(defun mate-workspace--dir-stats (root rel listed)
  "Return (FILES HIDDEN GIT) for the real folder REL under ROOT.
FILES counts the files under it, HIDDEN those the map does not list
\(LISTED), GIT is non-nil when it holds a .git."
  (let ((files 0) (hidden 0) (git nil))
    (dolist (f (directory-files-recursively
                (expand-file-name rel root) "" t
                (lambda (d) (not (string-equal-ignore-case (file-name-nondirectory d) ".git")))))
      (let ((r (file-relative-name f root)))
        (cond ((string-equal-ignore-case (file-name-nondirectory f) ".git") (setq git t))
              ((eq (mate-workspace--real-kind f) 'dir))
              ;; Emacs's own lock files of modified buffers.
              ((string-prefix-p ".#" (file-name-nondirectory f)))
              (t (cl-incf files) (unless (gethash r listed) (cl-incf hidden))))))
    (list files hidden git)))

(defun mate-workspace--buffers-under (file)
  "Return the live buffers visiting FILE or a file under it (true names)."
  (seq-filter (lambda (b)
                (let ((true (buffer-local-value 'buffer-file-truename b)))
                  (and true (let ((true (expand-file-name true)))
                              (or (equal true file) (string-prefix-p (file-name-as-directory file) true))))))
              (buffer-list)))

(defun mate-workspace--visible-source (root rel kind listed)
  "Return why the real path REL (of KIND) under ROOT is no valid source.
A valid source is one the user could see in the map; nil if valid."
  (pcase kind
    ('link "a symbolic link; move or trash it by hand")
    ('file (unless (gethash rel listed)
             "not in the workspace map (ignored, denied, too deep or not listed)"))
    ('dir (cond ((mate-workspace--skip-dir-p rel) "a folder the map does not show (ignored, denied or too deep)")
                ((or (seq-some (lambda (f) (string-prefix-p (concat rel "/") f)) (hash-table-keys listed))
                     (null (directory-files (expand-file-name rel root) nil directory-files-no-dot-files-regexp t)))
                 nil)
                (t "a folder holding no file the map shows")))))

(defun mate-workspace--check-source (root rel done listed op)
  "Check the source REL of OP against the simulated tree DONE.
Return (KIND . INFO) where INFO is a plist (:files :hidden :real), or a
reason string."
  (let* ((kind (mate-workspace--vt-kind root rel done))
         (back (mate-workspace--vt-back rel done))
         (real (and (eq (car back) :real) (cadr back))))
    (cond
     ((null kind) "no such file or folder (at this point of the batch)")
     ((and real (not (mate-workspace--no-link-p root real)))
      "the path goes through a symbolic link")
     ((and real (mate-workspace-denied-p real)) "denied name (secret files are never moved or trashed)")
     ((and real (mate-workspace--visible-source root real kind listed)))
     ((and (eq op 'trash) (null real)) "made earlier in this batch; leave it out instead")
     (t
      (let ((stats (and real (eq kind 'dir) (mate-workspace--dir-stats root real listed))))
        (cond
         ((nth 2 stats) "holds a .git folder (a repository); move it by hand")
         ((and (eq op 'trash) real
               (seq-some #'buffer-modified-p
                         (mate-workspace--buffers-under (expand-file-name real root))))
          "a buffer visiting it has unsaved edits; save or revert it first")
         ((and (eq op 'trash) stats (> (nth 1 stats) 0))
          (format "holds %d file%s the map does not show (ignored or denied); trash it by hand"
                  (nth 1 stats) (if (= (nth 1 stats) 1) "" "s")))
         (t (cons kind (list :files (car stats) :hidden (nth 1 stats) :real real)))))))))

(defun mate-workspace--check-dest (root rel done dirp)
  "Check that REL (a folder when DIRP) may be created after the ops DONE.
Return nil or the reason."
  (let* ((parent (mate-workspace--parent rel))
         (pback (mate-workspace--vt-back parent done))
         (clash nil))
    (cond
     ((mate-workspace--vt-kind root rel done) (format "%s already exists" rel))
     ((setq clash (mate-workspace--vt-clash root rel done))
      (format "case-only clash with existing %s" (mate-workspace--join parent clash)))
     ((mate-workspace--hidden-dest-p rel dirp)
      "the map would not show it (denied or ignored name, or too deep)")
     ((eq (mate-workspace--vt-kind root parent done) 'link)
      (format "the folder %s is a symbolic link" parent))
     ((not (eq (mate-workspace--vt-kind root parent done) 'dir))
      (format "the folder %s does not exist (put a mkdir before this op)"
              (if (string-empty-p parent) "." parent)))
     ((and (eq (car pback) :real) (not (mate-workspace--no-link-p root (cadr pback))))
      (format "the folder %s goes through a symbolic link" parent))
     ((get-file-buffer (expand-file-name rel root))
      "a buffer already visits that path (an unsaved new file?)"))))

(defun mate-workspace--device (root rel)
  "Return the device number of the real path REL under ROOT.
For a path that does not exist, that of its nearest existing folder."
  (let ((f (directory-file-name (expand-file-name rel root))))
    (while (and (not (file-exists-p f)) (not (equal f (directory-file-name root))))
      (setq f (directory-file-name (file-name-directory f))))
    (file-attribute-device-number (file-attributes f))))

(defun mate-workspace--non-ascii-p (s)
  "Non-nil if S holds a character outside ASCII."
  (string-match-p "[^[:ascii:]]" s))

(defun mate-workspace--check-op (root op done listed)
  "Check OP after the simulated ops DONE; return the resolved op or a reason."
  (pcase (plist-get op :op)
    ('mkdir
     (let* ((p (mate-workspace--files-norm (plist-get op :path)))
            (why (mate-workspace--files-path-problem (plist-get op :path)))
            (kind (and (not why) (mate-workspace--vt-kind root p done))))
       (cond
        (why why)
        ((eq kind 'dir) (list :op 'mkdir :path p :created nil :noop t))
        (kind (format "%s exists and is not a folder" p))
        (t (let ((created (list p)) (top (mate-workspace--parent p)) (bad nil))
             (while (and (not (string-empty-p top)) (null (mate-workspace--vt-kind root top done)))
               (push top created)
               (setq top (mate-workspace--parent top)))
             (setq bad (and (not (eq (mate-workspace--vt-kind root top done) 'dir))
                            (format "%s exists and is not a folder" top)))
             (or bad
                 ;; Each new folder is checked against its parent as made by
                 ;; this op, so the parents of a deep mkdir must be simulated.
                 (let ((sim done) (bad2 nil))
                   (dolist (c created)
                     (unless bad2
                       (setq bad2 (mate-workspace--check-dest root c sim t))
                       (push (list :op 'mkdir :created (list c)) sim)))
                   (or bad2 (list :op 'mkdir :path p :created created)))))))))
    ('move
     (let* ((raw-to (plist-get op :to))
            (from (mate-workspace--files-norm (plist-get op :from)))
            (to (mate-workspace--files-norm
                 (if (string-suffix-p "/" raw-to)
                     (concat raw-to (file-name-nondirectory from))
                   raw-to)))
            (why (or (mate-workspace--files-path-problem (plist-get op :from))
                     (mate-workspace--files-path-problem raw-to)))
            (src (and (not why) (mate-workspace--check-source root from done listed 'move))))
       (cond
        (why why)
        ((stringp src) (format "%s: %s" from src))
        ((mate-workspace--under-p to from) "a folder cannot be moved into itself")
        ((let ((d (mate-workspace--check-dest root to done (eq (car src) 'dir))))
           (and d (format "destination %s" d))))
        ((not (equal (mate-workspace--device root (or (plist-get (cdr src) :real) from))
                     (mate-workspace--device
                      root (let ((b (mate-workspace--vt-back (mate-workspace--parent to) done)))
                             (if (eq (car b) :real) (cadr b) "")))))
         "source and destination are on different file systems; move it by hand")
        (t (let ((real (plist-get (cdr src) :real)))
             (list :op 'move :from from :to to :kind (car src)
                   :files (plist-get (cdr src) :files) :hidden (plist-get (cdr src) :hidden)
                   :open (and real (length (mate-workspace--buffers-under (expand-file-name real root))))
                   :unsaved (and real (seq-some #'buffer-modified-p
                                                (mate-workspace--buffers-under (expand-file-name real root)))
                                 t)
                   :non-ascii (mate-workspace--non-ascii-p to)))))))
    ('trash
     (let* ((p (mate-workspace--files-norm (plist-get op :path)))
            (why (mate-workspace--files-path-problem (plist-get op :path)))
            (src (and (not why) (mate-workspace--check-source root p done listed 'trash))))
       (cond
        (why why)
        ((stringp src) (format "%s: %s" p src))
        (t (let ((real (plist-get (cdr src) :real)))
             (list :op 'trash :path p :kind (car src) :files (plist-get (cdr src) :files)
                   :open (length (mate-workspace--buffers-under (expand-file-name real root)))))))))))

(defun mate-workspace-files-check (root ops)
  "Check the whole batch OPS (from `mate-workspace-parse-files') under ROOT.
ROOT is the true workspace folder.  The ops are simulated in order, so a
later op sees what earlier ones did.  Return (t . RESOLVED), the ops with
full relative paths and facts for the preview (:kind, :files, :hidden,
:open, :unsaved, :created, :noop), or (nil . PROBLEMS), one line per
problem.  Nothing on disk is changed."
  (let* ((listed (mate-workspace--listed root))
         (done nil) (problems nil) (n 0))
    (cond
     ((null listed) (cons nil (list "the workspace could not be listed")))
     ((> (length ops) mate-files-max-ops)
      (cons nil (list (format "too many operations (%d; the limit is %d, `mate-files-max-ops')"
                              (length ops) mate-files-max-ops))))
     (t
      (dolist (op ops)
        (cl-incf n)
        (let ((r (mate-workspace--check-op root op done listed)))
          (if (stringp r)
              (push (format "op %d (%s): %s" n (plist-get op :line) r) problems)
            (push r done))))
      (if problems (cons nil (nreverse problems)) (cons t (reverse done)))))))

;;;; Running a batch

(defun mate-workspace--recheck (root op)
  "Check OP again on the real disk right before it runs.
Return nil, or the reason it must not run."
  (let ((exp (lambda (rel) (directory-file-name (expand-file-name rel root)))))
    (pcase (plist-get op :op)
      ('mkdir
       (cond ((plist-get op :noop)
              (unless (eq (mate-workspace--real-kind (funcall exp (plist-get op :path))) 'dir)
                "the folder is gone"))
             ((mate-workspace--real-kind (funcall exp (car (plist-get op :created))))
              (format "%s appeared meanwhile" (car (plist-get op :created))))
             ((let ((top (mate-workspace--parent (car (plist-get op :created)))))
                (or (not (eq (mate-workspace--real-kind (funcall exp top)) 'dir))
                    (not (mate-workspace--no-link-p root top))))
              "its parent folder changed meanwhile")))
      ('move
       (let* ((from (plist-get op :from)) (to (plist-get op :to))
              (parent (mate-workspace--parent to)))
         (cond ((not (eq (mate-workspace--real-kind (funcall exp from)) (plist-get op :kind)))
                (format "%s is gone or changed meanwhile" from))
               ((not (mate-workspace--no-link-p root from)) "the source path now goes through a symbolic link")
               ((mate-workspace--real-kind (funcall exp to)) (format "%s appeared meanwhile" to))
               ((mate-workspace--vt-clash root to nil) "a name differing only in case appeared meanwhile")
               ((not (mate-workspace--no-link-p root parent)) "the destination folder now goes through a symbolic link")
               ((not (eq (mate-workspace--real-kind (funcall exp parent)) 'dir))
                (format "the folder %s is gone" (if (string-empty-p parent) "." parent)))
               ((mate-workspace--under-p to from) "a folder cannot be moved into itself"))))
      ('trash
       (let ((p (plist-get op :path)))
         (cond ((not (eq (mate-workspace--real-kind (funcall exp p)) (plist-get op :kind)))
                (format "%s is gone or changed meanwhile" p))
               ((not (mate-workspace--no-link-p root p)) "the path now goes through a symbolic link")
               ((seq-some #'buffer-modified-p (mate-workspace--buffers-under (funcall exp p)))
                "a buffer visiting it now has unsaved edits")))))))

(defvar dired-vc-rename-file)
(defvar dired-create-destination-dirs)
(declare-function dired-rename-file "dired-aux")

(defun mate-workspace--move (root from to)
  "Move FROM to TO (relative to ROOT), never overwriting; buffers follow."
  (require 'dired-aux)
  (let* ((src (directory-file-name (expand-file-name from root)))
         (dst (directory-file-name (expand-file-name to root)))
         (follow (mapcar (lambda (b)
                           (cons b (concat dst (substring (expand-file-name
                                                           (buffer-local-value 'buffer-file-truename b))
                                                          (length src)))))
                         (mate-workspace--buffers-under src))))
    (let ((dired-vc-rename-file nil) (dired-create-destination-dirs nil))
      (dired-rename-file src dst nil))
    ;; Buffers opened through another name (a symlinked home, say) are
    ;; not found by `dired-rename-file'; move them too, edits kept.
    (pcase-dolist (`(,b . ,new) follow)
      (when (and (buffer-live-p b) (not (equal (buffer-local-value 'buffer-file-name b) new)))
        (with-current-buffer b
          (let ((mod (buffer-modified-p)))
            (set-visited-file-name new t t)
            (set-buffer-modified-p mod)))))))

(defun mate-workspace-files-run (root ops)
  "Run the resolved OPS (`mate-workspace-files-check') under ROOT, in order.
Each op is checked again on the real disk right before it runs; the
first failure stops the batch.  Moves use `dired-rename-file' (buffers
follow, edits kept, never overwriting); trash uses `move-file-to-trash'.
Return a plist: :done (ops run), :failed (OP . REASON) or nil, :left
\(ops not run)."
  (let ((left ops) done failed)
    (while (and left (not failed))
      (let* ((op (pop left))
             (why (mate-workspace--recheck root op)))
        (if why
            (setq failed (cons op why))
          (condition-case err
              (progn
                (pcase (plist-get op :op)
                  ('mkdir (unless (plist-get op :noop)
                            (make-directory (expand-file-name (plist-get op :path) root) t)))
                  ('move (mate-workspace--move root (plist-get op :from) (plist-get op :to)))
                  ('trash (let ((delete-by-moving-to-trash t))
                            (move-file-to-trash
                             (directory-file-name (expand-file-name (plist-get op :path) root))))))
                (push op done))
            (error (setq failed (cons op (error-message-string err))))))))
    (list :done (nreverse done) :failed failed :left (if failed left nil))))

(defun mate-workspace-files-describe (op)
  "Return a one-line description of the resolved OP for previews and reports."
  (let ((folder (lambda (o) (if (eq (plist-get o :kind) 'dir)
                                (format "  (folder, %d file%s%s)" (or (plist-get o :files) 0)
                                        (if (eql (plist-get o :files) 1) "" "s")
                                        (if (and (plist-get o :hidden) (> (plist-get o :hidden) 0))
                                            (format ", +%d the map does not show" (plist-get o :hidden))
                                          ""))
                              "")))
        (marks (lambda (&rest m) (let ((m (delq nil m))) (if m (format "  [%s]" (string-join m ", ")) "")))))
    (pcase (plist-get op :op)
      ('mkdir (format "mkdir  %s/%s" (plist-get op :path)
                      (if (plist-get op :noop) "  (exists already: nothing to do)" "")))
      ('move (format "move   %s -> %s%s%s" (plist-get op :from) (plist-get op :to) (funcall folder op)
                     (funcall marks
                              (and (plist-get op :open) (> (plist-get op :open) 0)
                                   (format "%d open buffer%s follow%s" (plist-get op :open)
                                           (if (= (plist-get op :open) 1) "" "s")
                                           (if (= (plist-get op :open) 1) "s" "")))
                              (and (plist-get op :unsaved) "unsaved edits follow")
                              (and (plist-get op :non-ascii) "non-ASCII name: check it"))))
      ('trash (format "trash  %s%s%s" (plist-get op :path) (funcall folder op)
                      (funcall marks (and (plist-get op :open) (> (plist-get op :open) 0)
                                          (format "%d open buffer%s stay%s open" (plist-get op :open)
                                                  (if (= (plist-get op :open) 1) "" "s")
                                                  (if (= (plist-get op :open) 1) "s" "")))))))))

(defun mate-workspace-files-inverse (root done)
  "Return shell lines that undo the ops DONE (in the order they ran) under ROOT.
The first line changes to ROOT; the others undo the newest op first."
  (let ((q #'shell-quote-argument) lines)
    (dolist (op done)
      (pcase (plist-get op :op)
        ('mkdir (dolist (c (plist-get op :created))
                  (push (format "rmdir -- %s" (funcall q c)) lines)))
        ('move (push (format "mv -n -- %s %s" (funcall q (plist-get op :to)) (funcall q (plist-get op :from)))
                     lines))
        ('trash (push (format "# restore %s from the trash (it was moved there, not deleted)"
                              (plist-get op :path))
                      lines))))
    (when lines
      (cons (format "cd %s" (funcall q (directory-file-name root))) lines))))

(defun mate-workspace-files-terms (done)
  "Return the old names worth searching for after the ops DONE.
For each moved or trashed path: its relative path without extension
\(how LaTeX includes name files) when it has a folder part, and its base
name when that has an extension and at least 5 characters; a folder by
its relative path when that has at least 5 characters."
  (let (terms)
    (dolist (op done)
      (let ((p (or (plist-get op :from) (and (eq (plist-get op :op) 'trash) (plist-get op :path)))))
        (when p
          (if (eq (plist-get op :kind) 'dir)
              (when (>= (length p) 5) (push p terms))
            (when (string-search "/" p) (push (file-name-sans-extension p) terms))
            (let ((base (file-name-nondirectory p)))
              (when (and (file-name-extension base) (>= (length base) 5))
                (push base terms)))))))
    (seq-take (delete-dups (nreverse terms)) mate-workspace--files-max-terms)))

(defun mate-workspace-files-mentions (root done)
  "Search the workspace ROOT for the old names of the ops DONE.
Return (HITS . TOTAL): \"path:LINE: text\" lines (masked, at most
`mate-workspace--files-max-hits', each once) and the number of hits."
  (let ((listed (mate-workspace--listed root)) (hits nil) (total 0))
    (dolist (term (mate-workspace-files-terms done))
      (let ((r (mate-workspace-search root term nil listed)))
        (dolist (h (plist-get r :hits))
          (unless (member h hits)
            (cl-incf total)
            (push h hits)))))
    (cons (seq-take (nreverse hits) mate-workspace--files-max-hits) total)))

(defun mate-workspace-open-check (root rel)
  "Check that REL may be opened in the canvas window; ROOT is the workspace.
Return (t . (FILE . NEW)), FILE the absolute name and NEW non-nil for a
file that does not exist yet (its folder must exist), or (nil . REASON)."
  (let* ((norm (mate-workspace--files-norm rel))
         (why (mate-workspace--files-path-problem rel))
         (file (expand-file-name norm root)))
    (cond
     (why (cons nil why))
     ((file-exists-p file)
      (let ((ok (let ((mate-read-max-file-bytes most-positive-fixnum))
                  (mate-workspace-read-check root norm))))
        (if (car ok) (cons t (cons file nil)) ok)))
     ((mate-workspace--real-kind file) (cons nil "a dangling link"))
     ((not (eq (mate-workspace--real-kind (expand-file-name (mate-workspace--parent norm) root)) 'dir))
      (cons nil "no such file, and its folder does not exist"))
     ((not (mate-workspace--no-link-p root (mate-workspace--parent norm)))
      (cons nil "its folder goes through a symbolic link"))
     ((mate-workspace--hidden-dest-p norm nil)
      (cons nil "the map would not show it (denied or ignored name, or too deep)"))
     (t (cons t (cons file t))))))

(provide 'mate-workspace)
;;; mate-workspace.el ends here
