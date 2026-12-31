;;; test-action-scripts.el --- Tests for action scripts -*- lexical-binding: t; -*-

(require 'cl-lib)
(require 'ert)
(add-to-list 'load-path
             (expand-file-name "../scripts"
                               (file-name-directory
                                (or load-file-name buffer-file-name))))
(require 'bootstrap)

(ert-deftest action-scripts/parse-list-plain ()
  "Test plain space and comma separated lists."
  (should (equal (elisp-ci--parse-list "foo bar,baz qux") '("foo" "bar" "baz" "qux")))
  (should (null (elisp-ci--parse-list "")))
  (should (null (elisp-ci--parse-list nil))))

(ert-deftest action-scripts/parse-list-yaml-bullets ()
  "Test multiline YAML lists with bullet syntax (- and *)."
  (let ((yaml-input "- compat\n- transient\n- llama")
        (indented-yaml "  - compat\n  - transient\n  - llama")
        (star-input "* compat\n* transient\n* llama")
        (commented-yaml "- compat # elpa pkg\n- transient # needed"))
    (should (equal (elisp-ci--parse-list yaml-input) '("compat" "transient" "llama")))
    (should (equal (elisp-ci--parse-list indented-yaml) '("compat" "transient" "llama")))
    (should (equal (elisp-ci--parse-list star-input) '("compat" "transient" "llama")))
    (should (equal (elisp-ci--parse-list commented-yaml) '("compat" "transient")))))

(ert-deftest action-scripts/parse-list-yaml-array-and-quotes ()
  "Test YAML/JSON bracket arrays and quoted items."
  (let ((bracket-input "[\"compat\", \"transient\"]")
        (unquoted-bracket "[compat, transient]")
        (quoted-yaml "- 'compat'\n- \"transient\""))
    (should (equal (elisp-ci--parse-list bracket-input) '("compat" "transient")))
    (should (equal (elisp-ci--parse-list unquoted-bracket) '("compat" "transient")))
    (should (equal (elisp-ci--parse-list quoted-yaml) '("compat" "transient")))))

(ert-deftest action-scripts/parse-list-elisp-lists-and-structures ()
  "Test Elisp lists of strings, symbols, and sequences."
  (should (equal (elisp-ci--parse-list '("compat" "transient")) '("compat" "transient")))
  (should (equal (elisp-ci--parse-list '("compat transient" "llama")) '("compat" "transient" "llama")))
  (should (equal (elisp-ci--parse-list '(compat transient)) '("compat" "transient")))
  (should (equal (elisp-ci--parse-list '["compat" "transient"]) '("compat" "transient")))
  (should (equal (elisp-ci--parse-list '("- compat" "- transient")) '("compat" "transient"))))

(ert-deftest action-scripts/discover-package-requires ()
  "Test automatic discovery of dependencies from Package-Requires header."
  (let ((deps (elisp-ci--discover-package-requires)))
    ;; In this repository, fixture-pkg.el or others might have headers
    (message "Discovered root deps: %S" deps)
    (should (listp deps))))

(ert-deftest action-scripts/get-dependencies-env-override ()
  "Test overriding dependencies via ELISP_CI_DEPENDENCIES environment variable."
  (let ((process-environment (cons "ELISP_CI_DEPENDENCIES=transient llama" process-environment)))
    (should (equal (elisp-ci--get-dependencies) '("transient" "llama")))))

(ert-deftest action-scripts/resolve-archive-url-shortcuts ()
  "Test resolving archive mirror shortcuts and arbitrary URLs."
  (should (equal (elisp-ci--resolve-archive-url "ustc" elisp-ci--known-gnu-mirrors
                                                elisp-ci--default-gnu-mirror-url
                                                elisp-ci--upstream-gnu-url)
                 "https://mirrors.ustc.edu.cn/elpa/gnu/"))
  (should (equal (elisp-ci--resolve-archive-url "TUNA" elisp-ci--known-gnu-mirrors
                                                elisp-ci--default-gnu-mirror-url
                                                elisp-ci--upstream-gnu-url)
                 "https://mirrors.tuna.tsinghua.edu.cn/elpa/gnu/"))
  (should (equal (elisp-ci--resolve-archive-url "https://custom.org/elpa/" elisp-ci--known-gnu-mirrors
                                                elisp-ci--default-gnu-mirror-url
                                                elisp-ci--upstream-gnu-url)
                 "https://custom.org/elpa/"))
  ;; Canonical archive resolution when unset or empty.
  (let ((process-environment (cons "INPUT_FALLBACK_MIRRORS=false" process-environment)))
  (should (equal (elisp-ci--resolve-archive-url "" elisp-ci--known-gnu-mirrors
                                                elisp-ci--default-gnu-mirror-url
                                                elisp-ci--upstream-gnu-url)
                 "https://elpa.gnu.org/packages/"))
  (should (equal (elisp-ci--resolve-archive-url nil elisp-ci--known-gnu-mirrors
                                                elisp-ci--default-gnu-mirror-url
                                                elisp-ci--upstream-gnu-url)
                 "https://elpa.gnu.org/packages/"))
  (should (equal (elisp-ci--resolve-archive-url nil elisp-ci--known-nongnu-mirrors
                                                elisp-ci--default-nongnu-mirror-url
                                                elisp-ci--upstream-nongnu-url)
                 "https://elpa.nongnu.org/nongnu/")))
  ;; Explicit opt-outs via keyword
  (should (equal (elisp-ci--resolve-archive-url "upstream" elisp-ci--known-gnu-mirrors
                                                elisp-ci--default-gnu-mirror-url
                                                elisp-ci--upstream-gnu-url)
                 "https://elpa.gnu.org/packages/"))
  (should (equal (elisp-ci--resolve-archive-url "none" elisp-ci--known-gnu-mirrors
                                                elisp-ci--default-gnu-mirror-url
                                                elisp-ci--upstream-gnu-url)
                 "https://elpa.gnu.org/packages/"))
  ;; Fallback mirrors remain available by explicit opt-in.
  (let ((process-environment (cons "INPUT_FALLBACK_MIRRORS=true" process-environment)))
    (should (equal (elisp-ci--resolve-archive-url nil elisp-ci--known-gnu-mirrors
                                                  elisp-ci--default-gnu-mirror-url
                                                  elisp-ci--upstream-gnu-url)
                   "https://mirrors.ustc.edu.cn/elpa/gnu/")))
  ;; Global opt-out via INPUT_FALLBACK_MIRRORS=false
  (let ((process-environment (cons "INPUT_FALLBACK_MIRRORS=false" process-environment)))
    (should (equal (elisp-ci--resolve-archive-url nil elisp-ci--known-gnu-mirrors
                                                  elisp-ci--default-gnu-mirror-url
                                                  elisp-ci--upstream-gnu-url)
                   "https://elpa.gnu.org/packages/"))))

(ert-deftest action-scripts/configure-archives-gnu-mirror-env ()
  "Test setting GNU ELPA mirror via environment variable."
  (let ((orig-archives (copy-alist package-archives))
        (process-environment (cons "INPUT_GNU_MIRROR=ustc" process-environment)))
    (unwind-protect
        (progn
          (elisp-ci--configure-archives)
          (should (equal (cdr (assoc "gnu" package-archives)) "https://mirrors.ustc.edu.cn/elpa/gnu/")))
      (setq package-archives orig-archives))))

(ert-deftest action-scripts/configure-archives-custom-key-value ()
  "Test name=url syntax in archives list."
  (let ((orig-archives (copy-alist package-archives))
        (process-environment (cons "INPUT_ARCHIVES=gnu=https://mirror.example.com/gnu/ melpa" process-environment)))
    (unwind-protect
        (progn
          (elisp-ci--configure-archives)
          (should (equal (cdr (assoc "gnu" package-archives)) "https://mirror.example.com/gnu/"))
          (should (equal (cdr (assoc "melpa" package-archives)) "https://melpa.org/packages/"))
          (should (null (assoc "nongnu" package-archives))))
      (setq package-archives orig-archives))))

(ert-deftest action-scripts/configure-archives-empty-input-falls-back-to-job-env ()
  "Test that empty INPUT_GNU_MIRROR falls back to ELISP_CI_GNU_MIRROR."
  (let ((orig-archives (copy-alist package-archives))
        (process-environment (cons "INPUT_GNU_MIRROR="
                                     (cons "ELISP_CI_GNU_MIRROR=ustc" process-environment))))
    (unwind-protect
        (progn
          (elisp-ci--configure-archives)
          (should (equal (cdr (assoc "gnu" package-archives)) "https://mirrors.ustc.edu.cn/elpa/gnu/")))
      (setq package-archives orig-archives))))

(ert-deftest action-scripts/configure-archives-default-excludes-elpaish ()
  "Test that default archive configuration does not include ELPAish."
  (let ((orig-archives (copy-alist package-archives))
        (orig-unsigned (copy-sequence package-unsigned-archives))
        (process-environment (cons "INPUT_ELPAISH=false"
                                   (cons "INPUT_INCLUDE_ELPAISH=false"
                                         (cons "INPUT_ARCHIVES=" process-environment)))))
    (unwind-protect
        (progn
          (elisp-ci--configure-archives)
          (should (assoc "gnu" package-archives))
          (should (assoc "nongnu" package-archives))
          (should (assoc "melpa" package-archives))
          (should (null (assoc "elpaish" package-archives)))
          (should (null (member "elpaish" package-unsigned-archives))))
      (setq package-archives orig-archives)
      (setq package-unsigned-archives orig-unsigned))))

(ert-deftest action-scripts/configure-archives-opt-in-elpaish ()
  "Test that setting INPUT_ELPAISH=true includes ELPAish repository."
  (let ((orig-archives (copy-alist package-archives))
        (orig-unsigned (copy-sequence package-unsigned-archives))
        (process-environment (cons "INPUT_ELPAISH=true"
                                   (cons "INPUT_INCLUDE_ELPAISH=false"
                                         (cons "INPUT_ARCHIVES=" process-environment)))))
    (unwind-protect
        (progn
          (elisp-ci--configure-archives)
          (should (equal (cdr (assoc "elpaish" package-archives)) "https://tychoish.github.io/elpaish/snapshot/"))
          (should (member "elpaish" package-unsigned-archives)))
      (setq package-archives orig-archives)
      (setq package-unsigned-archives orig-unsigned))))

(ert-deftest action-scripts/configure-archives-opt-in-include-elpaish ()
  "Test that setting INPUT_INCLUDE_ELPAISH=true includes ELPAish repository."
  (let ((orig-archives (copy-alist package-archives))
        (orig-unsigned (copy-sequence package-unsigned-archives))
        (process-environment (cons "INPUT_INCLUDE_ELPAISH=true"
                                   (cons "INPUT_ELPAISH=false"
                                         (cons "INPUT_ARCHIVES=" process-environment)))))
    (unwind-protect
        (progn
          (elisp-ci--configure-archives)
          (should (equal (cdr (assoc "elpaish" package-archives)) "https://tychoish.github.io/elpaish/snapshot/"))
          (should (member "elpaish" package-unsigned-archives)))
      (setq package-archives orig-archives)
      (setq package-unsigned-archives orig-unsigned))))

(ert-deftest action-scripts/setup-package-dir-env ()
  "Test configuring package-user-dir via environment variables."
  (let* ((orig-dir package-user-dir)
         (temp-cache (make-temp-file "elisp-cache-test" t))
         (process-environment (cons (format "INPUT_CACHE_DIR=%s" temp-cache) process-environment)))
    (unwind-protect
        (progn
          (elisp-ci--setup-package-dir)
          (should (equal package-user-dir (expand-file-name temp-cache))))
      (setq package-user-dir orig-dir)
      (delete-directory temp-cache t))))

(ert-deftest action-scripts/import-elpaish-keyring-cached ()
  "Test importing cached ELPAish GPG keyring without downloading."
  (let* ((orig-dir package-user-dir)
         (temp-cache (make-temp-file "elpaish-cache-test" t))
         (cached-keyring (expand-file-name "elpaish-keyring.gpg" temp-cache))
         (called-url-copy nil)
         (called-import-keyring nil))
    (unwind-protect
        (progn
          (setq package-user-dir temp-cache)
          ;; Create a dummy non-empty keyring file without triggering epa-file
          (let ((file-name-handler-alist nil))
            (with-temp-file cached-keyring
              (insert "dummy-gpg-data")))
          (cl-letf (((symbol-function 'url-copy-file)
                     (lambda (&rest _args) (setq called-url-copy t)))
                    ((symbol-function 'package-import-keyring)
                     (lambda (_f) (setq called-import-keyring t))))
            (elisp-ci--import-elpaish-keyring)
            (should (null called-url-copy))
            (should called-import-keyring)))
      (setq package-user-dir orig-dir)
      (delete-directory temp-cache t))))

(defvar elisp-ci--test-file-loaded)
(defvar elisp-ci--test-eval-result)
(declare-function elisp-ci-action-path "run-eval")

(defun elisp-ci--resolve-run-eval-path ()
  "Resolve the absolute path to scripts/run-eval.el."
  (or (locate-library "run-eval")
      (let* ((this-dir (file-name-directory (or load-file-name
                                                buffer-file-name
                                                default-directory)))
             (from-test (expand-file-name "../scripts/run-eval.el" this-dir)))
        (and (file-exists-p from-test) from-test))
      (let ((from-root (expand-file-name "scripts/run-eval.el" default-directory)))
        (and (file-exists-p from-root) from-root))
      (error "Could not resolve scripts/run-eval.el")))

(ert-deftest action-scripts/eval-inline-and-file ()
  "Test batch evaluation runner for both inline expressions and file loading."
  (let* ((tmp-dir (make-temp-file "elisp-ci-eval-test-" t))
         (script-file (expand-file-name "fixture-script.el" tmp-dir))
         (run-eval-path (elisp-ci--resolve-run-eval-path)))
    (with-temp-file script-file
      (insert ";;; -*- lexical-binding: t; -*-\n(setq elisp-ci--test-file-loaded 100)\n"))
    (unwind-protect
        (let* ((process-environment
                (append (list (concat "INPUT_ACTION_PATH=" tmp-dir)
                              "INPUT_FILE=fixture-script.el"
                              "INPUT_EVAL=(setq elisp-ci--test-eval-result (+ elisp-ci--test-file-loaded 42))")
                        process-environment)))
          (load run-eval-path nil t)
          (should (equal elisp-ci--test-file-loaded 100))
          (should (equal elisp-ci--test-eval-result 142)))
      (delete-directory tmp-dir t))))

(ert-deftest action-scripts/eval-inline-multiple-forms ()
  "Test implicit progn wrapping for multiple top-level inline expressions."
  (let ((run-eval-path (elisp-ci--resolve-run-eval-path)))
    (setq elisp-ci--test-eval-result nil)
    (let ((process-environment
           (cons "INPUT_EVAL=(setq elisp-ci--test-eval-result 10)\n(setq elisp-ci--test-eval-result (+ elisp-ci--test-eval-result 32))\n;; trailing comment"
                 process-environment)))
      (load run-eval-path nil t)
      (should (equal elisp-ci--test-eval-result 42)))))

(ert-deftest action-scripts/eval-action-path-resolution ()
  "Test container path remapping and default directory fallback in elisp-ci-action-path."
  (let ((run-eval-path (elisp-ci--resolve-run-eval-path)))
    (require 'run-eval run-eval-path)
    (let ((process-environment (cons "INPUT_ACTION_PATH=/tmp" process-environment)))
      (should (equal (elisp-ci-action-path) (expand-file-name "/tmp"))))
    (let ((process-environment (cons "INPUT_ACTION_PATH=" process-environment)))
      (should (equal (elisp-ci-action-path) (expand-file-name default-directory))))))

(ert-deftest action-scripts/parse-dep-spec ()
  "Test parsing dependency specifications into (pkg . min-version)."
  (should (equal (elisp-ci--parse-dep-spec 'transient) '(transient . nil)))
  (should (equal (elisp-ci--parse-dep-spec "transient") '(transient . nil)))
  (should (equal (elisp-ci--parse-dep-spec "transient>=0.9.3") '(transient . "0.9.3")))
  (should (equal (elisp-ci--parse-dep-spec "transient:0.9.3") '(transient . "0.9.3")))
  (should (equal (elisp-ci--parse-dep-spec "(transient \"0.9.3\")") '(transient . "0.9.3")))
  (should (equal (elisp-ci--parse-dep-spec '(transient "0.9.3")) '(transient . "0.9.3")))
  (should (equal (elisp-ci--parse-dep-spec '(transient (0 9 3))) '(transient . "0.9.3"))))

(ert-deftest action-scripts/package-installed-p ()
  "Test checking package installation with optional version constraints."
  (should (elisp-ci--package-installed-p 'emacs "26.1"))
  (should-not (elisp-ci--package-installed-p 'nonexistent-test-pkg-xyz))
  (should-not (elisp-ci--package-installed-p 'emacs "999.0")))

(ert-deftest action-scripts/discover-package-requires-specs ()
  "Test extracting dependency specs with versions from Package-Requires header."
  (let* ((tmp-dir (make-temp-file "elisp-ci-pkg-req-test" t))
         (pkg-file (expand-file-name "test-pkg.el" tmp-dir)))
    (with-temp-file pkg-file
      (insert ";;; test-pkg.el --- test -*- lexical-binding: t; -*-\n"
              ";;; Package-Requires: ((emacs \"29.4\") (transient \"0.9.3\") (foo \"1.0\"))\n"
              "(provide 'test-pkg)\n"))
    (unwind-protect
        (let ((process-environment (cons (format "INPUT_LOAD_PATHS=%s" tmp-dir) process-environment)))
          (let ((specs (elisp-ci--discover-package-requires-specs))
                (deps (elisp-ci--discover-package-requires)))
            (should (equal (cdr (assoc "transient" specs)) "0.9.3"))
            (should (equal (cdr (assoc "foo" specs)) "1.0"))
            (should (null (assoc "emacs" specs)))
            (should (member "transient" deps))
            (should (member "foo" deps))
            (should-not (member "emacs" deps))))
      (delete-directory tmp-dir t))))

(ert-deftest action-scripts/install-dependencies-refreshes-stale-descriptors ()
  "Refresh cached metadata before selecting a package descriptor."
  (let* ((stale (package-desc-create :name 'org-docsgen :version '(1 0)))
         (fresh (package-desc-create :name 'org-docsgen :version '(2 0)))
         (package-archive-contents `((org-docsgen ,stale)))
         (refresh-count 0)
         (installed nil))
    (cl-letf (((symbol-function 'package-initialize) #'ignore)
              ((symbol-function 'elisp-ci--get-dependencies)
               (lambda (&optional _extra) '("org-docsgen")))
              ((symbol-function 'elisp-ci--discover-package-requires-specs)
               (lambda () nil))
              ((symbol-function 'package-installed-p)
               (lambda (&rest _args) nil))
              ((symbol-function 'package-refresh-contents)
               (lambda ()
                 (cl-incf refresh-count)
                 (setq package-archive-contents `((org-docsgen ,fresh)))))
              ((symbol-function 'package-install)
               (lambda (descriptor &rest _args)
                 (push descriptor installed))))
      (elisp-ci--install-dependencies)
      (should (= refresh-count 1))
      (should (equal installed (list fresh))))))

(ert-deftest action-scripts/install-dependencies-refreshes-once ()
  "Refresh once for multiple missing packages, even with cached metadata."
  (let ((package-archive-contents '((first cached) (second cached)))
        (refresh-count 0)
        (installed nil))
    (cl-letf (((symbol-function 'package-initialize) #'ignore)
              ((symbol-function 'elisp-ci--get-dependencies)
               (lambda (&optional _extra) '("first" "second")))
              ((symbol-function 'elisp-ci--discover-package-requires-specs)
               (lambda () nil))
              ((symbol-function 'package-installed-p)
               (lambda (&rest _args) nil))
              ((symbol-function 'package-refresh-contents)
               (lambda () (cl-incf refresh-count)))
              ((symbol-function 'elisp-ci--install-package)
               (lambda (package) (push package installed))))
      (elisp-ci--install-dependencies)
      (should (= refresh-count 1))
      (should (equal (nreverse installed) '(first second))))))

(ert-deftest action-scripts/install-dependencies-skips-satisfied-requirements ()
  "Avoid refreshing or installing when version requirements are satisfied."
  (let ((package-archive-contents nil)
        (checked-versions nil))
    (cl-letf (((symbol-function 'package-initialize) #'ignore)
              ((symbol-function 'elisp-ci--get-dependencies)
               (lambda (&optional _extra) '("org-docsgen>=1.0")))
              ((symbol-function 'elisp-ci--discover-package-requires-specs)
               (lambda () nil))
              ((symbol-function 'package-installed-p)
               (lambda (package &optional version)
                 (should (eq package 'org-docsgen))
                 (push version checked-versions)
                 t))
              ((symbol-function 'package-refresh-contents)
               (lambda () (ert-fail "Unexpected archive refresh")))
              ((symbol-function 'package-install)
               (lambda (&rest _args) (ert-fail "Unexpected installation"))))
      (elisp-ci--install-dependencies)
      (should (equal checked-versions '((1 0)))))))

(ert-deftest action-scripts/import-elpaish-keyring-retries-and-rejects-empty ()
  "Reject 0-byte keyring downloads and retry transient empty responses."
  (let* ((orig-dir package-user-dir)
         (temp-cache (make-temp-file "elpaish-empty-test" t))
         (cached-keyring (expand-file-name "elpaish-keyring.gpg" temp-cache))
         (elisp-ci--download-retry-attempts 2)
         (elisp-ci--download-retry-delay 0)
         (attempts 0)
         (imported nil))
    (unwind-protect
        (progn
          (setq package-user-dir temp-cache)
          ;; All attempts return 0 bytes -> cached file must not be written.
          (cl-letf (((symbol-function 'url-copy-file)
                     (lambda (_url dest &rest _args)
                       (cl-incf attempts)
                       (let ((file-name-handler-alist nil))
                         (with-temp-file dest))))
                    ((symbol-function 'package-import-keyring)
                     (lambda (_f) (setq imported t))))
            (elisp-ci--import-elpaish-keyring)
            (should (= attempts 2))
            (should-not imported)
            (should-not (file-exists-p cached-keyring)))
          ;; First attempt returns 0 bytes, second succeeds -> imports and caches.
          (setq attempts 0)
          (cl-letf (((symbol-function 'url-copy-file)
                     (lambda (_url dest &rest _args)
                       (cl-incf attempts)
                       (let ((file-name-handler-alist nil))
                         (with-temp-file dest
                           (when (= attempts 2)
                             (insert "valid-keyring-bytes"))))))
                    ((symbol-function 'package-import-keyring)
                     (lambda (_f) (setq imported t))))
            (elisp-ci--import-elpaish-keyring)
            (should (= attempts 2))
            (should imported)
            (should (file-exists-p cached-keyring))))
      (setq package-user-dir orig-dir)
      (delete-directory temp-cache t))))

(ert-deftest action-scripts/install-package-retries-transient-errors ()
  "Retry transient tar-data-buffer failures, but fail fast on other errors."
  (let ((package-archive-contents '((annotated-completing-read dummy-desc)))
        (elisp-ci--download-retry-attempts 3)
        (elisp-ci--download-retry-delay 0)
        (attempts 0))
    (cl-letf (((symbol-function 'package-install)
               (lambda (_pkg &rest _args)
                 (cl-incf attempts)
                 (when (< attempts 3)
                   (signal 'cl-assertion-failed
                           '((or (= (buffer-size tar-data-buffer) (buffer-size))
                                 (eq tar-data-swapped
                                     (> (buffer-size tar-data-buffer) (buffer-size))))))))))
      (elisp-ci--install-package 'annotated-completing-read)
      (should (= attempts 3)))
    (setq attempts 0)
    (cl-letf (((symbol-function 'package-install)
               (lambda (_pkg &rest _args)
                 (cl-incf attempts)
                 (error "Package is unavailable"))))
      (should-error (elisp-ci--install-package 'annotated-completing-read) :type 'error)
      (should (= attempts 1)))))

(provide 'test-action-scripts)
;;; test-action-scripts.el ends here
