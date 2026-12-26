;;; bootstrap.el --- Bootstrap package.el, keyrings, and dependencies -*- lexical-binding: t; -*-

(require 'package)
(require 'seq)
(require 'subr-x)
(require 'url)
;; Let package.el upgrade built-in packages (e.g. `transient') that newer
;; dependencies such as Magit require.
(setq package-install-upgrade-built-in t)

;; `static-when' is only built in from Emacs 31; define it before any package
;; is byte-compiled so that dependencies using it expand correctly.
;; `incf' and `decf' are only built in from Emacs 31.
(require 'cl-lib)

(unless (macrop 'incf)
  (defmacro incf (place &optional delta)
    "Increment PLACE by DELTA (default 1)."
    (declare (debug (gv-place &optional form)))
    (list 'cl-incf place delta)))

(unless (macrop 'decf)
  (defmacro decf (place &optional delta)
    "Decrement PLACE by DELTA (default 1)."
    (declare (debug (gv-place &optional form)))
    (list 'cl-decf place delta)))

(unless (macrop 'static-when)
  (defmacro static-when (condition &rest body)
    "A conditional compilation macro."
    (declare (indent 1) (debug t))
    (when (eval condition lexical-binding)
      (cons 'progn body))))

(defconst elisp-ci--builtin-packages
  '("emacs" "cl-lib" "subr-x" "seq" "pcase" "bytecomp" "ert" "syntax" "faces")
  "Built-in Emacs packages that do not need external ELPA installation.")

(defun elisp-ci--parse-list (input)
  "Parse INPUT into a list of cleaned string tokens.
INPUT can be:
- A list or sequence of strings, symbols, or sub-elements.
- A string in YAML structure format (bullets `- item` or `* item`, `[a, b]`).
- A string with newline, comma, tab, or space delimiters.
- Nil (returns nil)."
  (cond
   ((null input) nil)
   ((and (sequencep input) (not (stringp input)))
    (let ((results nil))
      (seq-doseq (elem input)
        (dolist (item (elisp-ci--parse-list elem))
          (push item results)))
      (nreverse (delete-dups results))))
   ((stringp input)
    (let* ((cleaned (string-trim input)))
      (if (string-empty-p cleaned)
          nil
        (let* ((unbracketed (if (and (string-prefix-p "[" cleaned)
                                     (string-suffix-p "]" cleaned))
                                (substring cleaned 1 -1)
                              cleaned))
               (raw-lines (split-string unbracketed "[\n\r]+" t))
               (results nil))
          (dolist (line raw-lines)
            (let* ((line-no-comment (replace-regexp-in-string "#.*$" "" line))
                   (item (string-trim line-no-comment)))
              ;; Strip leading YAML bullet: '- ' or '* '
              (when (string-match "\\`[-*]\\s-+\\(.*\\)\\'" item)
                (setq item (string-trim (match-string 1 item))))
              ;; Strip single leading dash without space e.g. "-item"
              (when (and (string-prefix-p "-" item) (> (length item) 1) (not (string-prefix-p "--" item)))
                (setq item (string-trim (substring item 1))))
              ;; Split comma, space, or tab separated tokens on this line
              (dolist (tok (split-string item "[, \t]+" t))
                (let ((sub (string-trim tok)))
                  ;; Strip surrounding single or double quotes from individual token
                  (when (or (and (string-prefix-p "\"" sub) (string-suffix-p "\"" sub) (> (length sub) 1))
                            (and (string-prefix-p "'" sub) (string-suffix-p "'" sub) (> (length sub) 1)))
                    (setq sub (substring sub 1 -1)))
                  (unless (string-empty-p sub)
                    (push sub results))))))
          (nreverse (delete-dups results))))))
   ((symbolp input)
    (list (symbol-name input)))
   (t
    (list (format "%s" input)))))

(defun elisp-ci--discover-scan-dirs ()
  "Directories to scan for Package-Requires headers.
Resolved from INPUT_LOAD_PATHS/ELISP_CI_LOAD_PATHS/ELISP_LOAD_PATHS,
falling back to the current directory when unset."
  (let* ((paths-env (or (getenv "INPUT_LOAD_PATHS")
                        (getenv "ELISP_CI_LOAD_PATHS")
                        (getenv "ELISP_LOAD_PATHS")))
         (paths (or (and paths-env (elisp-ci--parse-list paths-env))
                    '("."))))
    (seq-filter #'file-directory-p (mapcar #'expand-file-name paths))))

(defun elisp-ci--discover-package-requires-specs ()
  "Extract dependency specifications from Package-Requires headers.
Scans the directories configured via `load-paths' (see
`elisp-ci--discover-scan-dirs').
Returns an alist of (PKG-NAME-STRING . MIN-VERSION-STRING-OR-NIL)."
  (let ((el-files (seq-mapcat (lambda (dir)
                                (file-expand-wildcards
                                 (expand-file-name "*.el" dir) t))
                              (elisp-ci--discover-scan-dirs)))
        (specs nil))
    (dolist (f el-files)
      (with-temp-buffer
        (insert-file-contents f)
        (goto-char (point-min))
        (when (re-search-forward "^;;;?\\s-*Package-Requires:\\s-*" nil t)
          (let* ((start (point))
                 (end (line-end-position))
                 (header-str (buffer-substring-no-properties start end))
                 (parsed (condition-case nil
                             (read header-str)
                           (error nil))))
            (dolist (item parsed)
              (let* ((name (if (listp item) (symbol-name (car item)) (symbol-name item)))
                     (ver (and (listp item) (cadr item)))
                     (ver-str (cond ((stringp ver) ver)
                                    ((listp ver) (mapconcat #'number-to-string ver "."))
                                    ((numberp ver) (number-to-string ver))
                                    (t nil))))
                (unless (member name elisp-ci--builtin-packages)
                  (let ((existing (assoc name specs)))
                    (if existing
                        (when (and ver-str
                                   (or (null (cdr existing))
                                       (condition-case nil
                                           (version-list-< (version-to-list (cdr existing))
                                                           (version-to-list ver-str))
                                         (error nil))))
                          (setcdr existing ver-str))
                      (push (cons name ver-str) specs))))))))))
    (nreverse specs)))

(defun elisp-ci--discover-package-requires ()
  "Extract dependencies from Package-Requires headers in source .el files.
Scans the directories configured via `load-paths' (see
`elisp-ci--discover-scan-dirs'), not just the current directory, so
repositories that keep sources in a subdirectory (e.g. \"lisp/\") are
still auto-discovered."
  (mapcar #'car (elisp-ci--discover-package-requires-specs)))

(defun elisp-ci--get-dependencies (&optional extra-deps)
  "Get all required dependencies.
Resolved from inputs, env vars, Package-Requires headers, and EXTRA-DEPS."
  (let* ((input-dep (getenv "INPUT_DEPENDENCIES"))
         (env-dep (or (getenv "ELISP_CI_DEPENDENCIES")
                      (getenv "ELISP_DEPENDENCIES")
                      (getenv "DEPENDENCIES")))
         (raw (cond
               ((and input-dep (not (string-empty-p (string-trim input-dep))))
                input-dep)
               ((and env-dep (not (string-empty-p (string-trim env-dep))))
                env-dep)
               (t nil)))
         (specified (when raw (elisp-ci--parse-list raw)))
         (discovered (unless specified (elisp-ci--discover-package-requires)))
         (extra (when extra-deps (elisp-ci--parse-list extra-deps)))
         (all (append (or specified discovered) extra)))
    (when all
      (message "Resolved package dependencies: %S (source: %s)"
               all
               (cond (specified "configured via input/env")
                     (discovered "auto-discovered from Package-Requires")
                     (t "extra-deps"))))
    all))

(defun elisp-ci--setup-package-dir ()
  "Configure `package-user-dir' if specified in inputs or environment."
  (let* ((dir-env (or (elisp-ci--getenv-nonempty "INPUT_CACHE_DIR")
                      (elisp-ci--getenv-nonempty "ELISP_CI_CACHE_DIR")
                      (elisp-ci--getenv-nonempty "ELISP_CACHE_DIR"))))
    (when dir-env
      (let ((expanded (expand-file-name dir-env)))
        (setq package-user-dir expanded)
        (message "Configured package-user-dir: %s" package-user-dir)))))

(defvar elisp-ci--download-retry-attempts 3
  "Maximum attempts for transient archive or keyring downloads.")

(defvar elisp-ci--download-retry-delay 1
  "Seconds to wait between transient download retries.")

(defun elisp-ci--fetch-nonempty-file (url dest &optional attempts delay)
  "Fetch URL to DEST, retrying up to ATTEMPTS times if the payload is empty.
Wait DELAY seconds between attempts.  Deletes DEST on empty or failed
downloads and signals an error if all attempts fail."
  (let ((max-attempts (max 1 (or attempts elisp-ci--download-retry-attempts)))
        (wait-secs (or delay elisp-ci--download-retry-delay))
        (attempt 0)
        (success nil)
        (last-err nil))
    (while (and (not success) (< attempt max-attempts))
      (setq attempt (1+ attempt))
      (condition-case err
          (progn
            (url-copy-file url dest t)
            (if (and (file-exists-p dest)
                     (> (or (file-attribute-size (file-attributes dest)) 0) 0))
                (setq success t)
              (when (file-exists-p dest)
                (delete-file dest))
              (setq last-err `(error ,(format "Downloaded empty file (0 bytes) from %s" url)))))
        (error
         (when (file-exists-p dest)
           (delete-file dest))
         (setq last-err err)))
      (when (and (not success) (< attempt max-attempts))
        (message "Retrying download from %s (attempt %d/%d)..." url (1+ attempt) max-attempts)
        (when (> wait-secs 0)
          (sleep-for wait-secs))))
    (unless success
      (signal (car last-err) (cdr last-err)))))

(defun elisp-ci--import-elpaish-keyring ()
  "Fetch and import ELPAish GPG public keyring for archive verification."
  (condition-case err
      (let* ((keyring-url (or (getenv "INPUT_KEYRING_URL")
                              (getenv "ELISP_CI_KEYRING_URL")
                              "https://tychoish.github.io/elpaish/elpaish-keyring.gpg"))
             (cached-file (and (boundp 'package-user-dir)
                               package-user-dir
                               (expand-file-name "elpaish-keyring.gpg" package-user-dir))))
        (if (and cached-file
                 (file-exists-p cached-file)
                 (> (or (file-attribute-size (file-attributes cached-file)) 0) 0))
            (progn
              (message "Using cached ELPAish GPG keyring from %s" cached-file)
              (when (fboundp 'package-import-keyring)
                (package-import-keyring cached-file)
                (message "Successfully imported cached ELPAish GPG keyring.")))
          (let ((temp-file (make-temp-file "elpaish-keyring" nil ".gpg")))
            (unwind-protect
                (progn
                  (message "Fetching ELPAish GPG keyring from %s..." keyring-url)
                  (elisp-ci--fetch-nonempty-file keyring-url temp-file)
                  (when (fboundp 'package-import-keyring)
                    (package-import-keyring temp-file)
                    (message "Successfully imported ELPAish GPG keyring into package.el GnuPG dir."))
                  (when cached-file
                    (make-directory (file-name-directory cached-file) t)
                    (copy-file temp-file cached-file t)))
              (when (file-exists-p temp-file)
                (delete-file temp-file))))))
    (error
     (message "Note: Could not import ELPAish GPG keyring (%s); using fallback unsigned archive entry."
              (error-message-string err)))))

(defconst elisp-ci--upstream-gnu-url "https://elpa.gnu.org/packages/"
  "Canonical upstream URL for GNU ELPA.")

(defconst elisp-ci--upstream-nongnu-url "https://elpa.nongnu.org/nongnu/"
  "Canonical upstream URL for NonGNU ELPA.")

(defconst elisp-ci--default-gnu-mirror-url "https://mirrors.ustc.edu.cn/elpa/gnu/"
  "Default fallback mirror URL for GNU ELPA.")

(defconst elisp-ci--default-nongnu-mirror-url "https://mirrors.ustc.edu.cn/elpa/nongnu/"
  "Default fallback mirror URL for NonGNU ELPA.")

(defconst elisp-ci--known-gnu-mirrors
  `(("ustc" . ,elisp-ci--default-gnu-mirror-url)
    ("tuna" . "https://mirrors.tuna.tsinghua.edu.cn/elpa/gnu/")
    ("bfsu" . "https://mirrors.bfsu.edu.cn/elpa/gnu/")
    ("upstream" . ,elisp-ci--upstream-gnu-url)
    ("none" . ,elisp-ci--upstream-gnu-url)
    ("false" . ,elisp-ci--upstream-gnu-url)
    ("off" . ,elisp-ci--upstream-gnu-url))
  "Known mirror mappings for GNU ELPA.")

(defconst elisp-ci--known-nongnu-mirrors
  `(("ustc" . ,elisp-ci--default-nongnu-mirror-url)
    ("tuna" . "https://mirrors.tuna.tsinghua.edu.cn/elpa/nongnu/")
    ("bfsu" . "https://mirrors.bfsu.edu.cn/elpa/nongnu/")
    ("upstream" . ,elisp-ci--upstream-nongnu-url)
    ("none" . ,elisp-ci--upstream-nongnu-url)
    ("false" . ,elisp-ci--upstream-nongnu-url)
    ("off" . ,elisp-ci--upstream-nongnu-url))
  "Known mirror mappings for NonGNU ELPA.")

(defun elisp-ci--getenv-nonempty (name)
  "Return trimmed value of environment variable NAME if non-empty, else nil."
  (let ((val (getenv name)))
    (and val (not (string-empty-p (string-trim val))) (string-trim val))))

(defun elisp-ci--fallback-mirrors-enabled-p ()
  "Return non-nil if archive fallback mirrors are enabled."
  (let ((val (or (elisp-ci--getenv-nonempty "INPUT_FALLBACK_MIRRORS")
                 (elisp-ci--getenv-nonempty "ELISP_CI_FALLBACK_MIRRORS")
                 (elisp-ci--getenv-nonempty "ELISP_FALLBACK_MIRRORS")
                 (elisp-ci--getenv-nonempty "FALLBACK_MIRRORS")
                 "false")))
    (not (member (downcase (string-trim val)) '("false" "off" "no" "0" "none")))))

(defun elisp-ci--resolve-archive-url (mirror-input known-mirrors default-mirror-url upstream-url)
  "Resolve archive URL from MIRROR-INPUT and KNOWN-MIRRORS.
When MIRROR-INPUT is unset or empty, use DEFAULT-MIRROR-URL if fallback mirrors
are enabled, otherwise UPSTREAM-URL."
  (let ((effective-default (if (elisp-ci--fallback-mirrors-enabled-p)
                               default-mirror-url
                             upstream-url)))
    (cond
     ((or (null mirror-input) (string-empty-p (string-trim mirror-input)))
      effective-default)
     ((assoc (downcase (string-trim mirror-input)) known-mirrors)
      (cdr (assoc (downcase (string-trim mirror-input)) known-mirrors)))
     (t
      (string-trim mirror-input)))))

(defun elisp-ci--truthy-p (val)
  "Return non-nil if VAL represents a truthy boolean string."
  (and val
       (not (member (downcase (string-trim val)) '("" "false" "off" "no" "0" "nil" "none")))))

(defun elisp-ci--elpaish-enabled-p ()
  "Return non-nil if ELPAish archive opt-in is enabled via environment."
  (or (elisp-ci--truthy-p (elisp-ci--getenv-nonempty "INPUT_INCLUDE_ELPAISH"))
      (elisp-ci--truthy-p (elisp-ci--getenv-nonempty "INPUT_ELPAISH"))
      (elisp-ci--truthy-p (elisp-ci--getenv-nonempty "ELISP_CI_INCLUDE_ELPAISH"))
      (elisp-ci--truthy-p (elisp-ci--getenv-nonempty "ELISP_CI_ELPAISH"))
      (elisp-ci--truthy-p (elisp-ci--getenv-nonempty "INCLUDE_ELPAISH"))
      (elisp-ci--truthy-p (elisp-ci--getenv-nonempty "ELPAISH"))))

(defun elisp-ci--configure-archives ()
  "Configure package archives and unsigned archives from environment."
  (let* ((opt-in-elpaish (elisp-ci--elpaish-enabled-p))
         (archive-env (or (elisp-ci--getenv-nonempty "INPUT_ARCHIVES")
                          (elisp-ci--getenv-nonempty "ELISP_CI_ARCHIVES")
                          (elisp-ci--getenv-nonempty "ELISP_ARCHIVES")))
         (base-archive-names (or (and archive-env (elisp-ci--parse-list archive-env))
                                 '("gnu" "nongnu" "melpa")))
         (archive-names (if (and opt-in-elpaish (not (member "elpaish" base-archive-names)))
                            (append base-archive-names '("elpaish"))
                          base-archive-names))
         (has-elpaish (member "elpaish" archive-names))
         (unsigned-env (or (elisp-ci--getenv-nonempty "INPUT_UNSIGNED_ARCHIVES")
                           (elisp-ci--getenv-nonempty "ELISP_CI_UNSIGNED_ARCHIVES")))
         (unsigned-names (cond
                          (unsigned-env (elisp-ci--parse-list unsigned-env))
                          (has-elpaish '("elpaish"))
                          (t nil)))
         (gnu-mirror (or (elisp-ci--getenv-nonempty "INPUT_GNU_MIRROR")
                         (elisp-ci--getenv-nonempty "ELISP_CI_GNU_MIRROR")
                         (elisp-ci--getenv-nonempty "ELISP_CI_GNU_URL")
                         (elisp-ci--getenv-nonempty "GNU_MIRROR")))
         (nongnu-mirror (or (elisp-ci--getenv-nonempty "INPUT_NONGNU_MIRROR")
                            (elisp-ci--getenv-nonempty "ELISP_CI_NONGNU_MIRROR")
                            (elisp-ci--getenv-nonempty "ELISP_CI_NONGNU_URL")
                            (elisp-ci--getenv-nonempty "NONGNU_MIRROR")))
         (gnu-url (elisp-ci--resolve-archive-url gnu-mirror
                                                 elisp-ci--known-gnu-mirrors
                                                 elisp-ci--default-gnu-mirror-url
                                                 elisp-ci--upstream-gnu-url))
         (nongnu-url (elisp-ci--resolve-archive-url nongnu-mirror
                                                   elisp-ci--known-nongnu-mirrors
                                                   elisp-ci--default-nongnu-mirror-url
                                                   elisp-ci--upstream-nongnu-url))
         (standard-map `(("gnu" . ,gnu-url)
                         ("nongnu" . ,nongnu-url)
                         ("melpa" . "https://melpa.org/packages/")
                         ("elpaish" . "https://tychoish.github.io/elpaish/snapshot/"))))
    (setq package-archives
          (delq nil
                (mapcar (lambda (item)
                          (cond
                           ((string-match "\\`\\([^=]+\\)=\\(.+\\)\\'" item)
                            (cons (string-trim (match-string 1 item))
                                  (string-trim (match-string 2 item))))
                           ((assoc item standard-map)
                            (cons item (cdr (assoc item standard-map))))
                           (t
                            (message "Warning: unknown standard archive '%s'" item)
                            nil)))
                        archive-names)))
    (setq package-unsigned-archives unsigned-names)
    (when (or (assoc "elpaish" package-archives)
              (member "elpaish" archive-names))
      (elisp-ci--import-elpaish-keyring))
    (message "Configured package-archives: %S" package-archives)
    (message "Configured package-unsigned-archives: %S" package-unsigned-archives)))

(defun elisp-ci--setup-load-paths ()
  "Add directories in INPUT_LOAD_PATHS to `load-path`."
  (let* ((paths-env (or (getenv "INPUT_LOAD_PATHS")
                        (getenv "ELISP_CI_LOAD_PATHS")
                        (getenv "ELISP_LOAD_PATHS")))
         (paths (or (and paths-env (elisp-ci--parse-list paths-env))
                    '("."))))
    (dolist (p paths)
      (let ((exp (expand-file-name p)))
        (when (file-directory-p exp)
          (add-to-list 'load-path exp)
          (message "Added to load-path: %s" exp))))))

(defun elisp-ci--parse-dep-spec (dep)
  "Parse DEP into (PKG-SYMBOL . MIN-VERSION-STRING-OR-NIL).
DEP can be a symbol, a string, or a list."
  (cond
   ((and (listp dep) (symbolp (car dep)))
    (let ((ver (cadr dep)))
      (cons (car dep)
            (cond ((stringp ver) ver)
                  ((listp ver) (mapconcat #'number-to-string ver "."))
                  ((numberp ver) (number-to-string ver))
                  (t nil)))))
   ((symbolp dep)
    (cons dep nil))
   ((stringp dep)
    (let ((trimmed (string-trim dep)))
      (cond
       ((and (string-prefix-p "(" trimmed) (string-suffix-p ")" trimmed))
        (let ((parsed (condition-case nil (read trimmed) (error nil))))
          (if (and (listp parsed) (symbolp (car parsed)))
              (elisp-ci--parse-dep-spec parsed)
            (cons (intern trimmed) nil))))
       ((string-match "\\`\\([^>=<:]+\\)[>=<:]+\\(.+\\)\\'" trimmed)
        (cons (intern (string-trim (match-string 1 trimmed)))
              (string-trim (match-string 2 trimmed))))
       (t
        (cons (intern trimmed) nil)))))
   (t
    (cons (intern (format "%s" dep)) nil))))

(defun elisp-ci--package-installed-p (pkg &optional min-version)
  "Return non-nil if PKG is installed and satisfies MIN-VERSION.
MIN-VERSION can be a version string like \"0.9.3\" or a version list."
  (let ((ver-list (cond
                   ((null min-version) nil)
                   ((listp min-version) min-version)
                   ((stringp min-version) (condition-case nil
                                              (version-to-list min-version)
                                            (error nil)))
                   (t nil))))
    (if ver-list
        (package-installed-p pkg ver-list)
      (package-installed-p pkg))))

(defun elisp-ci--transient-install-error-p (err)
  "Return non-nil if ERR indicates a transient archive or tarball error."
  (let ((sym (car err))
        (msg (error-message-string err)))
    (or (and (eq sym 'cl-assertion-failed)
             (string-match-p "tar-data-buffer" (prin1-to-string (cdr err))))
        (eq sym 'file-error)
        (string-match-p "\\(Malformed Tar header\\|Premature end of\\|Failed to download\\)" msg))))

(defun elisp-ci--install-package (pkg)
  "Install PKG from package archives.
PKG is a symbol.  If PKG is built-in or already installed at an older
version, installs from `package-archive-contents' descriptor directly.
Retries transient empty-tarball or download errors up to
`elisp-ci--download-retry-attempts' times."
  (let ((max-attempts (max 1 elisp-ci--download-retry-attempts))
        (attempt 0)
        (installed nil))
    (while (not installed)
      (setq attempt (1+ attempt))
      (condition-case err
          (let ((desc (cadr (assq pkg package-archive-contents))))
            (if desc
                (package-install desc)
              (package-install pkg))
            (setq installed t))
        (error
         (if (and (< attempt max-attempts)
                  (elisp-ci--transient-install-error-p err))
             (progn
               (message "Transient error installing %s (%s); retrying (%d/%d)..."
                        pkg (error-message-string err) (1+ attempt) max-attempts)
               (when (> elisp-ci--download-retry-delay 0)
                 (sleep-for elisp-ci--download-retry-delay)))
           (signal (car err) (cdr err))))))))

(defun elisp-ci--upgrade-transient ()
  "Install the newest `transient' and reload it before dependents compile.
Magit and friends need a `transient' newer than the one built into Emacs.
Installing it mid-session while the built-in copy is loaded makes the
byte-compiler see conflicting definitions, so upgrade and reload it first."
  (let* ((entry (cadr (assq 'transient package-archive-contents)))
         (newest (and entry (package-desc-version entry))))
    (when (and newest (not (package-installed-p 'transient newest)))
      (condition-case err
          (progn
            (message "Upgrading transient to %s..." (package-version-join newest))
            (elisp-ci--install-package 'transient)
            (when (featurep 'transient)
              (unload-feature 'transient t))
            (require 'transient))
        (error (message "Warning: could not upgrade transient: %s"
                        (error-message-string err)))))))

(defun elisp-ci--install-dependencies (&optional extra-deps)
  "Install required dependencies.
Resolved from inputs, env vars, Package-Requires, and EXTRA-DEPS."
  (package-initialize)
  (let* ((dep-items (elisp-ci--get-dependencies extra-deps))
         (req-specs (elisp-ci--discover-package-requires-specs))
         (resolved-specs
          (delete-dups
           (mapcar (lambda (item)
                     (let* ((spec (elisp-ci--parse-dep-spec item))
                            (pkg (car spec))
                            (ver (or (cdr spec)
                                     (cdr (assoc (symbol-name pkg) req-specs)))))
                       (cons pkg ver)))
                   dep-items))))
    (when resolved-specs
      (let ((uninstalled
             (seq-filter (lambda (spec)
                           (not (elisp-ci--package-installed-p (car spec) (cdr spec))))
                         resolved-specs)))
        (when uninstalled
          (message "Refreshing package archive contents...")
          (package-refresh-contents)
          (elisp-ci--upgrade-transient)
          (dolist (spec uninstalled)
            (let ((pkg (car spec))
                  (min-ver (cdr spec)))
              (unless (elisp-ci--package-installed-p pkg min-ver)
                (if min-ver
                    (message "Installing dependency: %s (>= %s)" pkg min-ver)
                  (message "Installing dependency: %s" pkg))
                (elisp-ci--install-package pkg)))))))))

(defun elisp-ci--find-test-files (&optional pattern-override)
  "Find test files matching pattern in INPUT_TEST_FILES or PATTERN-OVERRIDE."
  (let* ((pattern-input (or pattern-override
                            (getenv "INPUT_TEST_FILES")
                            (getenv "ELISP_CI_TEST_FILES")
                            "test/test-*.el"))
         (patterns (elisp-ci--parse-list pattern-input))
         (matched nil))
    (dolist (pat patterns)
      (let ((files (file-expand-wildcards pat t)))
        (setq matched (append matched files))))
    (delete-dups matched)))

;; Execute standard bootstrapping
(elisp-ci--setup-package-dir)
(elisp-ci--configure-archives)
(elisp-ci--setup-load-paths)
(unless (string-equal (or (getenv "INPUT_RUNNER")
                          (getenv "ELISP_CI_RUNNER"))
                      "elpaish")
  (elisp-ci--install-dependencies))

(provide 'bootstrap)
;;; bootstrap.el ends here
