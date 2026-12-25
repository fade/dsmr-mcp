;;;; tests/scaffold/project-scaffold-test.lisp
;;;; SPDX-License-Identifier: AGPL-3.0-or-later
;;;;
;;;; Zebra tests for the project-scaffold verb (VERB-22).
;;;; Covers: validator accept/reject, manifest rendering, e2e
;;;; load-system smoke, write-jail rejection, debris-free failure.

;; Package evolution guard
(eval-when (:compile-toplevel :load-toplevel :execute)
  (let ((pkg (find-package '#:dsmr-mcp/tests/scaffold/project-scaffold-test)))
    (when pkg
      (sb-ext:without-package-locks (delete-package pkg)))))

(defpackage #:dsmr-mcp/tests/scaffold/project-scaffold-test
  (:use #:cl #:zebra)
  (:import-from #:dsmr-mcp/src/project-scaffold-core
                #:validate-project-name
                #:validate-destination
                #:validate-text-field
                #:render-template
                #:plan-scaffold
                #:agent-prompt-exclude-patterns
                #:invalid-argument-error
                #:invalid-argument-field
                #:invalid-argument-reason)
  (:import-from #:dsmr-mcp/src/project-shape
                #:make-shape-item)
  (:import-from #:dsmr-mcp/src/project-scaffold
                #:write-scaffold)
  (:import-from #:dsmr-mcp/src/tools/project-scaffold
                #:project-scaffold-tool)
  (:import-from #:dsmr-mcp/src/tools/base
                #:tool-handle)
  (:import-from #:dsmr-mcp/src/state
                #:make-session)
  (:import-from #:dsmr-mcp/src/project-shape-catalog
                #:*shape-catalog*
                #:apparatus-paths-for-profile
                #:catalog-item
                #:runtime-local-paths)
  (:import-from #:dsmr-mcp/src/project-exclude
                #:*exclude-template-path*
                #:repair-repo-exclude)
  (:import-from #:dsmr-mcp/src/project-doctor
                #:%exclude-patterns)
  (:import-from #:dsmr-mcp/tests/support/fs-fixture
                #:with-temp-project-root)
  (:import-from #:alexandria
                #:read-file-into-string))

(in-package #:dsmr-mcp/tests/scaffold/project-scaffold-test)

;;; --- project-name validation ------------------------------------------------

(define-test project-name-accepts-valid-names
  "validate-project-name passes well-formed names through."
  (true (validate-project-name "my-proj"))
  (true (validate-project-name "a"))
  (true (validate-project-name "foo123"))
  (true (validate-project-name "foo-bar-baz")))

(define-test project-name-rejects-leading-digit
  "validate-project-name rejects names starting with a digit."
  (fail (validate-project-name "9bad") 'invalid-argument-error))

(define-test project-name-rejects-uppercase
  "validate-project-name rejects names containing uppercase letters."
  (fail (validate-project-name "Has-Caps") 'invalid-argument-error))

(define-test project-name-rejects-overlong
  "validate-project-name rejects names longer than 64 characters."
  (fail (validate-project-name (make-string 65 :initial-element #\a))
        'invalid-argument-error))

(define-test project-name-rejects-non-string
  "validate-project-name rejects non-string input."
  (fail (validate-project-name :keyword) 'invalid-argument-error))

;;; --- destination validation -------------------------------------------------

(define-test destination-accepts-relative-path
  "validate-destination accepts a plain relative directory name."
  (true (validate-destination "scaffolds"))
  (true (validate-destination "work/samples")))

(define-test destination-rejects-absolute-path
  "validate-destination rejects a leading-slash (absolute) path (T-11-01)."
  (fail (validate-destination "/tmp/foo") 'invalid-argument-error))

(define-test destination-rejects-dotdot-segment
  "validate-destination rejects any path segment that is '..' (T-11-01)."
  (fail (validate-destination "../outside") 'invalid-argument-error)
  (fail (validate-destination "scaffolds/../..") 'invalid-argument-error))

;;; --- text-field validation --------------------------------------------------

(define-test text-field-accepts-normal-string
  "validate-text-field passes an ordinary single-line string."
  (true (validate-text-field "author" "Ada Lovelace"))
  (true (validate-text-field "description" "")))

(define-test text-field-rejects-newline
  "validate-text-field rejects a value containing a newline (T-11-04)."
  (fail (validate-text-field "author" (format nil "Ada~%Lovelace"))
        'invalid-argument-error))

(define-test text-field-rejects-carriage-return
  "validate-text-field rejects a value containing a carriage return (T-11-04)."
  (fail (validate-text-field "description" (format nil "foo~Abar" #\Return))
        'invalid-argument-error))

;;; --- manifest rendering (via plan-scaffold) ---------------------------------

(define-test scaffold-manifest-no-unresolved-placeholders
  "scaffold manifest renders every {{key}} — no unresolved placeholders remain."
  (let ((manifest (plan-scaffold :name "test-proj"
                                 :description "A test project"
                                 :author "Test Author"
                                 :license "AGPL-3.0-or-later"
                                 :copyright "Test Author"
                                 :year "2026"
                                 :destination "scaffolds")))
    (dolist (entry manifest)
      (false (search "{{" (cdr entry))
             (format nil "Unresolved placeholder found in ~A" (car entry))))))

(define-test scaffold-default-license-spdx-header
  "Scaffold emits AGPL-3.0-or-later SPDX header for the default license."
  (let ((manifest (plan-scaffold :name "agpl-proj"
                                 :description "AGPL test"
                                 :author "Tester"
                                 :license "AGPL-3.0-or-later"
                                 :copyright "Tester"
                                 :year "2026"
                                 :destination "scaffolds")))
    (let ((asd (cdr (assoc "agpl-proj.asd" manifest :test #'string=))))
      (true asd ".asd entry not found in manifest")
      (true (search "SPDX-License-Identifier: AGPL-3.0-or-later" asd)
            ".asd does not contain AGPL SPDX header"))))

(define-test scaffold-mit-license-spdx-header
  "Scaffold emits MIT SPDX header when license MIT is passed."
  (let ((manifest (plan-scaffold :name "mit-proj"
                                 :description "MIT test"
                                 :author "Tester"
                                 :license "MIT"
                                 :copyright "Tester"
                                 :year "2026"
                                 :destination "scaffolds")))
    (let ((asd (cdr (assoc "mit-proj.asd" manifest :test #'string=))))
      (true asd ".asd entry not found in manifest")
      (true (search "SPDX-License-Identifier: MIT" asd)
            ".asd does not contain MIT SPDX header"))))

(define-test scaffold-manifest-is-string-alist
  "plan-scaffold returns an alist of (relative-path . content) string pairs."
  (let ((manifest (plan-scaffold :name "alist-proj"
                                 :description "alist test"
                                 :author "Tester"
                                 :license "MIT"
                                 :copyright "Tester"
                                 :year "2026"
                                 :destination "scaffolds")))
    (true (consp manifest) "manifest is not a cons")
    (dolist (entry manifest)
      (true (consp entry) "entry is not a cons")
      (true (stringp (car entry)) "key is not a string")
      (true (stringp (cdr entry)) "content is not a string"))))

(define-test scaffold-manifest-covers-required-files
  "Scaffold manifest covers the required D-17 files."
  (let* ((manifest (plan-scaffold :name "full-proj"
                                  :description "full test"
                                  :author "Tester"
                                  :license "MIT"
                                  :copyright "Tester"
                                  :year "2026"
                                  :destination "scaffolds"))
         (keys (mapcar #'car manifest)))
    (true (find "full-proj.asd" keys :test #'string=) ".asd missing")
    (true (find "src/main.lisp" keys :test #'string=) "src/main.lisp missing")
    (true (find "AGENTS.md" keys :test #'string=) "AGENTS.md missing")
    (true (find "CLAUDE.md" keys :test #'string=) "CLAUDE.md missing")
    (true (find "README.md" keys :test #'string=) "README.md missing")
    (true (find ".gitignore" keys :test #'string=) ".gitignore missing")
    (true (find "prompts/repl-driven-development.md" keys :test #'string=)
          "prompts/repl-driven-development.md missing (D-12: self-contained prompt)")
    (true (find "LICENSE" keys :test #'string=) "LICENSE missing")
    (true (find ".mallet.lisp" keys :test #'string=) ".mallet.lisp missing")
    (true (find "scripts/lint-lisp.sh" keys :test #'string=)
          "scripts/lint-lisp.sh missing")))

(define-test scaffold-copies-prompt-into-tree
  "The scaffold bakes the dsmr-discipline prompt into the project itself (D-12),
so the generated CLAUDE.md/AGENTS.md @-include resolves locally with no
parent-pointing path."
  (let* ((manifest (plan-scaffold :name "promptful"
                                  :description "prompt test"
                                  :author "Tester"
                                  :license "AGPL-3.0-or-later"
                                  :copyright "Tester"
                                  :year "2026"
                                  :destination "scaffolds"))
         (prompt (cdr (assoc "prompts/repl-driven-development.md" manifest
                             :test #'string=)))
         (claude (cdr (assoc "CLAUDE.md" manifest :test #'string=))))
    (true prompt "prompt entry missing from manifest")
    ;; The copied prompt carries the dsmr biases, not a bare stub.
    (true (search "DSMR biases" prompt) "prompt missing the conventions section")
    (false (search "{{name}}" prompt) "prompt has an unrendered placeholder")
    ;; CLAUDE.md points at the project-local prompt, never a parent path.
    (true (search "@prompts/repl-driven-development.md" claude)
          "CLAUDE.md @-include is not project-local")
    (false (search ".." claude) "CLAUDE.md still contains a parent-pointing path")))

;;; --- write-scaffold: outside-root jail rejection (T-11-02) ------------------

(define-test write-scaffold-rejects-outside-root-destination
  "write-scaffold with a '..' destination signals an error and leaves no .tmp-* debris."
  (with-temp-project-root (session root)
    (handler-case
        (progn
          (write-scaffold :session-root root
                          :name "jail-test"
                          :description "jail test"
                          :author "Tester"
                          :license "MIT"
                          :copyright "Tester"
                          :year "2026"
                          :destination "../outside")
          ;; Should not reach here
          (fail "write-scaffold should have signaled an error"))
      (error ()
        ;; Error was raised — now verify no debris under root
        (let* ((root-entries (uiop:subdirectories root))
               (tmp-dirs (remove-if-not
                          (lambda (p)
                            (let ((seg (car (last (pathname-directory p)))))
                              (and (stringp seg)
                                   (uiop:string-prefix-p ".tmp-" seg))))
                          root-entries)))
          (true (null tmp-dirs)
                (format nil "Debris found: ~S" tmp-dirs)))))))

;;; --- e2e: write-scaffold + load-system + smoke test (success criterion 1) ---

(define-test scaffold-e2e-load-and-smoke
  "A fresh scaffold load-systems clean AND its Zebra smoke test passes."
  (with-temp-project-root (session root)
    (let* ((result (write-scaffold :session-root root
                                   :name "e2e-smoke"
                                   :description "e2e smoke test project"
                                   :author "Test"
                                   :license "MIT"
                                   :copyright "Test"
                                   :year "2026"
                                   :destination "scaffolds"))
           (target-dir (getf result :target-dir))
           (asd-path   (merge-pathnames "e2e-smoke.asd" target-dir)))
      (true target-dir "write-scaffold did not return :target-dir")
      (true (uiop:directory-exists-p target-dir)
            "scaffold target directory was not created")
      (true (probe-file asd-path) "generated .asd not found")
      ;; The project is self-contained: the prompt the agent docs @-include is
      ;; written into the tree, no session-root stub required (D-12).
      (true (probe-file (merge-pathnames "prompts/repl-driven-development.md"
                                         target-dir))
            "generated project is missing its own prompts/ copy")
      (asdf:load-asd asd-path)
      (unwind-protect
           (progn
             (asdf:load-system "e2e-smoke")
             (asdf:load-system "e2e-smoke/tests")
             (let* ((pkg (find-package (string-upcase "e2e-smoke/tests/main-test")))
                    (run-result (when pkg
                                  (uiop:symbol-call :zebra :test pkg))))
               (true pkg "generated test package not loaded")
               (when run-result
                 (false (uiop:symbol-call :zebra :results-with-status
                                          :failed run-result)
                        "generated smoke test reported failures"))))
        (ignore-errors (asdf:clear-system "e2e-smoke/tests/main-test"))
        (ignore-errors (asdf:clear-system "e2e-smoke/tests"))
        (ignore-errors (asdf:clear-system "e2e-smoke"))))))

;;; --- the emitted project runs the way its own docs say it does -------------

(defun %executable-file-p (path)
  "True when PATH carries the execute bit for this process."
  (zerop (nth-value 2 (uiop:run-program (list "test" "-x" (namestring path))
                                        :ignore-error-status t))))

(define-test scaffold-emits-runnable-scripts
  "The scripts the generated README and CLAUDE.md tell a person to run come out
executable, and ordinary files do not."
  (with-temp-project-root (session root)
    (let* ((result (write-scaffold :session-root root
                                   :name "runnable-proj"
                                   :description "runnable scripts test"
                                   :author "Tester"
                                   :license "MIT"
                                   :copyright "Tester"
                                   :year "2026"
                                   :destination "scaffolds"))
           (target-dir (getf result :target-dir)))
      (dolist (script '("build.sh" "scripts/dev-boot.sh" "scripts/lint-lisp.sh"))
        (let ((path (merge-pathnames script target-dir)))
          (true (probe-file path) (format nil "~A was not emitted" script))
          (true (%executable-file-p path)
                (format nil "~A is not executable, so the emitted docs that ~
tell a person to run it fail on their first step" script))))
      ;; The control: an execute bit granted to every file would pass the
      ;; checks above while saying nothing.
      (false (%executable-file-p (merge-pathnames "README.md" target-dir))
             "README.md came out executable")
      (ignore-errors (asdf:clear-system "runnable-proj")))))

(define-test scaffold-reports-how-the-new-system-is-found
  "The scaffold reports how its system can be found, with one of the two answers
it gives."
  (with-temp-project-root (session root)
    (let ((result (write-scaffold :session-root root
                                  :name "registered-proj"
                                  :description "registration test"
                                  :author "Tester"
                                  :license "MIT"
                                  :copyright "Tester"
                                  :year "2026"
                                  :destination "scaffolds")))
      (true (member (getf result :registration) '(:source-registry :unregistered))
            "write-scaffold did not report how the system can be found: ~S"
            (getf result :registration)))))

(define-test scaffold-no-debris-on-failure
  "A failed scaffold leaves no .tmp-* debris in the session root (T-11-03)."
  (with-temp-project-root (session root)
    (ignore-errors
      ;; Name validation will fail — unwind-protect must clean up temp dir.
      (write-scaffold :session-root root
                      :name "BadName"
                      :description "d"
                      :author "a"
                      :license "MIT"
                      :copyright "a"
                      :year "2026"
                      :destination "scaffolds"))
    ;; Verify no .tmp- prefix dirs remain
    (let* ((scaffolds-dir (merge-pathnames "scaffolds/" root))
           (tmp-dirs (when (uiop:directory-exists-p scaffolds-dir)
                       (remove-if-not
                        (lambda (p)
                          (let ((seg (car (last (pathname-directory p)))))
                            (and (stringp seg)
                                 (uiop:string-prefix-p ".tmp-" seg))))
                        (uiop:subdirectories scaffolds-dir)))))
      (true (null tmp-dirs)
            (format nil "Debris found after failed scaffold: ~S" tmp-dirs)))))

;;; --- the verb reports the lint gate -------------------------------------------

(defun %call-scaffold (root &rest kvs)
  "Dispatch the project-scaffold verb rooted at ROOT with KVS as its arguments.
Returns the result payload hash-table."
  (let ((args (make-hash-table :test 'equal)))
    (loop for (k v) on kvs by #'cddr do (setf (gethash k args) v))
    (gethash "result"
             (tool-handle (make-instance 'project-scaffold-tool
                                         :session (make-session :id "scaffold-verb-test"
                                                                :project-root root))
                          "req-scaffold" args))))

(defun %content-text (payload)
  "Return the text of the first content object in PAYLOAD."
  (gethash "text" (aref (gethash "content" payload) 0)))

(define-test the-verb-reports-the-gate-it-installed
  "Outside any repository the verb reports the gate created, with its path."
  (with-temp-project-root (session root)
    (let* ((payload (%call-scaffold root "name" "verb-gate-proj" "license" "MIT"))
           (gate (gethash "gate_hook" payload)))
      (true (hash-table-p gate) "the result has no gate_hook object")
      (is string= "created" (gethash "action_taken" gate))
      (true (stringp (gethash "path" gate)) "the installed gate has no path")
      (true (hash-table-p (gethash "wiring" gate)) "the gate reports no wiring")
      (true (search "Installed the lint gate" (%content-text payload))
            "the content does not say the lint gate was installed")
      (asdf:clear-system "verb-gate-proj"))))

(define-test the-verb-says-why-no-gate-was-installed
  "With init_git false the verb reports the gate not installed, and why."
  (with-temp-project-root (session root)
    (let* ((payload (%call-scaffold root "name" "verb-nogate-proj" "init_git" nil))
           (gate (gethash "gate_hook" payload)))
      (true (hash-table-p gate) "the result has no gate_hook object")
      (is string= "not-installed" (gethash "action_taken" gate))
      (true (stringp (gethash "reason" gate)) "the result does not say why")
      (false (gethash "path" gate) "a gate that was not installed reports a path")
      (true (search "No lint gate was installed" (%content-text payload))
            "the content does not say why no lint gate was installed")
      (asdf:clear-system "verb-nogate-proj"))))

(define-test the-verb-records-ours-when-it-creates-the-repository
  "A scaffold that creates its own repository records the disposition ours in
the new project's .envrc and lists .envrc in that repository's local exclude,
reporting both."
  (with-temp-project-root (session root)
    (let* ((payload (%call-scaffold root "name" "verb-ours-proj" "license" "MIT"))
           (recorded (gethash "disposition" payload))
           (project (merge-pathnames "scaffolds/verb-ours-proj/" root))
           (envrc (merge-pathnames ".envrc" project))
           (exclude (merge-pathnames ".git/info/exclude" project)))
      (true (hash-table-p recorded) "the result has no disposition object")
      (when (hash-table-p recorded)
        (is string= "ours" (gethash "disposition" recorded))
        (true (member (gethash "action_taken" recorded) '("created" "added")
                      :test #'equal)
              "the declaration was written: ~S" (gethash "action_taken" recorded)))
      (true (search (format nil "~%export DSMR_PROJECT_DISPOSITION=ours~%")
                    (read-file-into-string envrc))
            "the .envrc declares ours")
      (true (member ".envrc"
                    (mapcar (lambda (line) (string-trim " " line))
                            (uiop:split-string (read-file-into-string exclude)
                                               :separator '(#\Newline)))
                    :test #'string=)
            "the local exclude lists .envrc")
      (true (search "disposition" (%content-text payload))
            "the content reports the disposition")
      (asdf:clear-system "verb-ours-proj"))))

(define-test a-scaffold-in-an-existing-repository-asks-then-records
  "Inside an existing repository with nothing recorded, the verb returns the
disposition question with the three answers and their meanings and writes
nothing. Called again with an answer, it records the answer in the repository's
.envrc and then writes the project. With init_git false and no repository at
all, nothing is recorded and the result says why."
  (with-temp-project-root (session root)
    (uiop:run-program (list "git" "-C" (namestring root) "init" "-q"))
    (let* ((payload (%call-scaffold root "name" "verb-nested-proj"))
           (project (merge-pathnames "scaffolds/verb-nested-proj/" root)))
      (is string= "project-disposition-required" (gethash "error_type" payload)
          "the verb asks: ~S" (%content-text payload))
      (true (gethash "requires_disposition" payload) "requires_disposition is set")
      (is equalp #("ours" "contributing" "forked")
          (gethash "accepted_dispositions" payload) "the three answers, in order")
      (true (hash-table-p (gethash "disposition_meanings" payload))
            "each answer's meaning is given")
      (true (search "project-scaffold" (%content-text payload))
            "the question names the verb to call again")
      (false (probe-file project) "nothing was scaffolded")
      (false (probe-file (merge-pathnames ".envrc" root)) "no .envrc was written"))
    (let* ((payload (%call-scaffold root "name" "verb-nested-proj"
                                    "disposition" "contributing"))
           (recorded (gethash "disposition" payload)))
      (true (gethash "created" payload) "the project is written once answered: ~A"
            (%content-text payload))
      (true (hash-table-p recorded) "the result has no disposition object")
      (when (hash-table-p recorded)
        (is string= "contributing" (gethash "disposition" recorded)))
      (true (search (format nil "~%export DSMR_PROJECT_DISPOSITION=contributing~%")
                    (read-file-into-string (merge-pathnames ".envrc" root)))
            "the repository's .envrc declares contributing")
      (false (probe-file (merge-pathnames "scaffolds/verb-nested-proj/LICENSE" root))
             "no LICENSE is written into a contributing repository")
      (true (search "No licence text was written" (%content-text payload))
            "the content says no licence was written: ~A" (%content-text payload))
      (asdf:clear-system "verb-nested-proj")))
  (with-temp-project-root (session root)
    (let* ((payload (%call-scaffold root "name" "verb-nogit-proj" "init_git" nil))
           (recorded (gethash "disposition" payload)))
      (true (hash-table-p recorded) "the result has no disposition object")
      (when (hash-table-p recorded)
        (is string= "not-recorded" (gethash "action_taken" recorded))
        (true (stringp (gethash "reason" recorded)) "the result says why"))
      (asdf:clear-system "verb-nogit-proj"))))

(defun %plant-asd (directory name)
  "Write a component-free definition of system NAME into DIRECTORY and return
its pathname."
  (let ((path (merge-pathnames (concatenate 'string name ".asd") directory)))
    (with-open-file (out path :direction :output :if-exists :supersede)
      (format out "(asdf:defsystem ~S)~%" name))
    path))

(defmacro with-cl-source-registry ((value) &body body)
  "Evaluate BODY with the CL_SOURCE_REGISTRY environment variable set to
VALUE, restoring the previous value afterwards."
  (let ((old (gensym "OLD")))
    `(let ((,old (uiop:getenv "CL_SOURCE_REGISTRY")))
       (unwind-protect
            (progn (sb-posix:setenv "CL_SOURCE_REGISTRY" ,value 1)
                   ,@body)
         (if ,old
             (sb-posix:setenv "CL_SOURCE_REGISTRY" ,old 1)
             (sb-posix:unsetenv "CL_SOURCE_REGISTRY"))))))

(defun %call-register-keeping-state (name asd)
  "Call %REGISTER-WITH-ASDF on NAME and ASD with the image's source registry
initialized. Return (values ANSWER SAME-SEARCH-FUNCTIONS SAME-REGISTRY
SAME-PARAMETER), each SAME- value true when that piece of ASDF state is the
object it was before the call."
  (asdf/source-registry:ensure-source-registry)
  (let ((functions asdf:*system-definition-search-functions*)
        (registry asdf/source-registry:*source-registry*)
        (parameter asdf/source-registry:*source-registry-parameter*))
    (let ((answer (dsmr-mcp/src/project-scaffold::%register-with-asdf
                   name (namestring asd))))
      (values answer
              (eq functions asdf:*system-definition-search-functions*)
              (eq registry asdf/source-registry:*source-registry*)
              (eq parameter asdf/source-registry:*source-registry-parameter*)))))

(define-test registering-a-scaffold-leaves-the-image-registry-alone
  "A project inside a configured tree is reported as :SOURCE-REGISTRY, and the
image's search functions, source registry and registry parameter are the same
objects after the call."
  (with-temp-project-root (session root)
    (let* ((name "registry-probe-proj")
           (asd (%plant-asd root name)))
      (unwind-protect
           (with-cl-source-registry ((format nil "~A:~@[~A~]"
                                             (namestring root)
                                             (uiop:getenv "CL_SOURCE_REGISTRY")))
             (multiple-value-bind (answer same-functions same-registry same-parameter)
                 (%call-register-keeping-state name asd)
               (is eq :source-registry answer)
               (true same-functions "the search functions were replaced")
               (true same-registry "the image's source registry was cleared or re-read")
               (true same-parameter "the image's source-registry parameter was replaced")))
        (ignore-errors (asdf:clear-system name))))))

(define-test a-scaffold-outside-every-tree-is-reported-unregistered
  "A project outside every configured tree is reported as :UNREGISTERED, and the
image's search functions, source registry and registry parameter are the same
objects after the call."
  (with-temp-project-root (session root)
    (let* ((name "unregistered-probe-proj")
           (asd (%plant-asd root name)))
      (unwind-protect
           (multiple-value-bind (answer same-functions same-registry same-parameter)
               (%call-register-keeping-state name asd)
             (is eq :unregistered answer)
             (true same-functions "the search functions were replaced")
             (true same-registry "the image's source registry was cleared or re-read")
             (true same-parameter "the image's source-registry parameter was replaced"))
        (ignore-errors (asdf:clear-system name))))))

;;; --- the scaffold leaves the server image's ASDF state alone ----------------

(defun %asdf-state ()
  "Return this image's ASDF lookup state as a plist: :DEFINED-SYSTEMS, the
sorted names of the defined systems; :CENTRAL-REGISTRY and :SEARCH-FUNCTIONS,
copies of those lists; :SOURCE-REGISTRY, the source-registry object itself.
Initializes the source registry when it is not yet initialized."
  (asdf/source-registry:ensure-source-registry)
  (list :defined-systems (sort (copy-list (asdf:registered-systems)) #'string<)
        :central-registry (copy-list asdf:*central-registry*)
        :search-functions (copy-list asdf:*system-definition-search-functions*)
        :source-registry asdf/source-registry:*source-registry*))

(defun %asdf-state-changes (before after)
  "Return the keys of the %ASDF-STATE plists BEFORE and AFTER whose values
differ: compared with EQUAL, except :SOURCE-REGISTRY, compared with EQ."
  (loop for (key value) on before by #'cddr
        unless (funcall (if (eq key :source-registry) #'eq #'equal)
                        value (getf after key))
          collect key))

(defun %scaffold (root name)
  "Scaffold project NAME under ROOT's scaffolds/ directory with fixed field
values, and return WRITE-SCAFFOLD's plist."
  (write-scaffold :session-root root
                  :name name
                  :description "ASDF state test"
                  :author "Tester"
                  :license "MIT"
                  :copyright "Tester"
                  :year "2026"
                  :destination "scaffolds"))

(define-test scaffolding-leaves-the-defined-systems-unchanged
  "Outside every configured tree the scaffold reports :UNREGISTERED, inside a
configured tree :SOURCE-REGISTRY. In both placements the defined systems, the
central registry, the search functions, and the source-registry object are
unchanged by the call."
  (with-temp-project-root (session root)
    (let ((name "outside-tree-proj"))
      (unwind-protect
           (let* ((before (%asdf-state))
                  (result (%scaffold root name))
                  (changes (%asdf-state-changes before (%asdf-state))))
             (is eq :unregistered (getf result :registration))
             (false changes "the scaffold changed this image's ASDF state: ~S"
                    changes))
        (ignore-errors (asdf:clear-system name)))))
  (with-temp-project-root (session root)
    (let ((name "inside-tree-proj"))
      (unwind-protect
           (with-cl-source-registry ((format nil "~A/:~@[~A~]"
                                             (namestring root)
                                             (uiop:getenv "CL_SOURCE_REGISTRY")))
             (let* ((before (%asdf-state))
                    (result (%scaffold root name))
                    (changes (%asdf-state-changes before (%asdf-state))))
               (is eq :source-registry (getf result :registration))
               (false changes "the scaffold changed this image's ASDF state: ~S"
                      changes)))
        (ignore-errors (asdf:clear-system name))))))

(define-test the-comparison-catches-a-load-asd
  "Control for the comparison above: an explicit load of the scaffolded .asd
into this image shows as a change to the defined systems."
  (with-temp-project-root (session root)
    (let* ((name "control-load-proj")
           (result (%scaffold root name))
           (asd (merge-pathnames (format nil "~A.asd" name)
                                 (getf result :target-dir)))
           (before (%asdf-state)))
      (unwind-protect
           (progn
             (asdf:load-asd asd)
             (true (member :defined-systems
                           (%asdf-state-changes before (%asdf-state)))
                   "loading ~A left the defined systems unchanged" asd))
        (ignore-errors (asdf:clear-system (format nil "~A/tests" name)))
        (ignore-errors (asdf:clear-system name))))))

(define-test an-unregistered-project-is-reported-without-load-advice
  "Outside every configured tree the first next step says the project is outside
every configured source-registry tree and that a worker rooted at it, or a fresh
SBCL with it as its tree, finds it. No part of the reply advises load-asd."
  (with-temp-project-root (session root)
    (let ((name "unregistered-verb-proj"))
      (unwind-protect
           (let* ((payload (%call-scaffold root "name" name "license" "MIT"))
                  (step (aref (gethash "next_steps" payload) 0))
                  (text (%content-text payload)))
             (true (search "outside every configured ASDF source-registry tree" step)
                   "next step does not name the missing tree: ~A" step)
             (true (search "worker rooted at" step)
                   "next step does not name the worker route: ~A" step)
             (true (search "fresh SBCL" step)
                   "next step does not name the fresh-process route: ~A" step)
             (false (search "(asdf:load-asd" text)
                    "reply still advises load-asd: ~A" text))
        (ignore-errors (asdf:clear-system name))))))

(define-test an-unregistered-projects-load-step-agrees-with-its-registration
  "Outside every configured tree no next step tells the caller to run
load-system or run-tests, which cannot find the system in this image; the load
and test steps name the worker rooted at the project or a fresh SBCL with it as
its tree. On a configured tree the load step still names load-system."
  (with-temp-project-root (session root)
    (let ((name "unregistered-load-proj"))
      (unwind-protect
           (let ((steps (coerce (gethash "next_steps"
                                         (%call-scaffold root "name" name
                                                         "license" "MIT"))
                                'list)))
             (false (find-if (lambda (step) (search "run load-system" step)) steps)
                    "a next step advises load-system: ~S" steps)
             (false (find-if (lambda (step) (search "run run-tests" step)) steps)
                    "a next step advises run-tests: ~S" steps)
             (true (find-if (lambda (step)
                              (and (uiop:string-prefix-p "To load:" step)
                                   (search "worker rooted at" step)
                                   (search "fresh SBCL" step)))
                            steps)
                   "no load step names the worker or the fresh SBCL: ~S" steps))
        (ignore-errors (asdf:clear-system name)))))
  (with-temp-project-root (session root)
    (let ((name "registered-load-proj"))
      (unwind-protect
           (with-cl-source-registry ((format nil "~A/:~@[~A~]"
                                             (namestring root)
                                             (uiop:getenv "CL_SOURCE_REGISTRY")))
             (let ((steps (coerce (gethash "next_steps"
                                           (%call-scaffold root "name" name
                                                           "license" "MIT"))
                                  'list)))
               (true (find-if (lambda (step) (search "run load-system" step)) steps)
                     "the registered reply lost its load step: ~S" steps)))
        (ignore-errors (asdf:clear-system name))))))

;;; --- an image that started before the scaffold -------------------------------

(defun %late-registration-answers (tree)
  "Run the late-registration experiment in a child SBCL whose only source
registry is a :TREE over the empty directory TREE. Return the child's three
FIND-SYSTEM answers for late-probe, each T or NIL: before late-probe.asd
exists, after it is written under TREE, and after (asdf:clear-source-registry).
Signals an error when the child exits non-zero or prints fewer than three
answers."
  (let* ((asd (namestring (merge-pathnames "late-probe.asd" tree)))
         (ask "(format t \"late-probe ~S~%\" (and (asdf:find-system \"late-probe\" nil) t))")
         (forms (list "(require :asdf)"
                      ask
                      (format nil "(with-open-file (o ~S :direction :output) (write-line ~S o))"
                              asd "(asdf:defsystem \"late-probe\")")
                      ask
                      "(asdf:clear-source-registry)"
                      ask))
         (environment
           (cons (format nil "CL_SOURCE_REGISTRY=(:source-registry (:tree ~S) :ignore-inherited-configuration)"
                         (namestring tree))
                 (remove-if (lambda (entry)
                              (uiop:string-prefix-p "CL_SOURCE_REGISTRY=" entry))
                            (sb-ext:posix-environ))))
         (output (make-string-output-stream))
         (process (sb-ext:run-program
                   sb-ext:*runtime-pathname*
                   (list* "--noinform" "--non-interactive" "--no-userinit" "--no-sysinit"
                          (loop for form in forms append (list "--eval" form)))
                   :environment environment :output output :error nil :wait t))
         (answers (loop for line in (uiop:split-string (get-output-stream-string output)
                                                       :separator '(#\Newline))
                        when (uiop:string-prefix-p "late-probe " line)
                          collect (string= "T" (string-trim " " (subseq line 11))))))
    (unless (and (zerop (sb-ext:process-exit-code process)) (= 3 (length answers)))
      (error "Late-registration child exited ~D with answers ~S; check that ~A runs."
             (sb-ext:process-exit-code process) answers sb-ext:*runtime-pathname*))
    answers))

(define-test an-image-started-earlier-finds-the-project-after-the-measured-step
  "In an image whose source registry was read before the .asd existed,
FIND-SYSTEM misses the new system until (asdf:clear-source-registry) runs, and
finds it after. The reply for a project on the source registry gives exactly
that step."
  (with-temp-project-root (session root)
    (is equal '(nil nil t) (%late-registration-answers root)
        "find-system answers before the .asd, after it, and after clearing the source registry")))

(define-test the-registered-reply-carries-the-measured-step
  "For a project on a configured tree the first next step tells an image that
started before the scaffold to clear its source registry, and no part of the
reply advises load-asd."
  (with-temp-project-root (session root)
    (let ((name "registered-verb-proj"))
      (unwind-protect
           (with-cl-source-registry ((format nil "~A/:~@[~A~]"
                                             (namestring root)
                                             (uiop:getenv "CL_SOURCE_REGISTRY")))
             (let* ((payload (%call-scaffold root "name" name "license" "MIT"))
                    (step (aref (gethash "next_steps" payload) 0))
                    (text (%content-text payload)))
               (true (search "started before this scaffold: (asdf:clear-source-registry)"
                             step)
                     "next step does not give the measured step: ~A" step)
               (false (search "(asdf:load-asd" text)
                      "reply still advises load-asd: ~A" text)))
        (ignore-errors (asdf:clear-system name))))))

;;; --- runtime files stay out of the tracked tree ------------------------------

(define-test the-tracked-gitignore-lists-no-runtime-file
  "The emitted .gitignore names no runtime-local path, and every other line of
it is unchanged."
  (let* ((manifest (plan-scaffold :name "gitignore-proj"
                                  :description "gitignore test"
                                  :author "Tester"
                                  :license "MIT"
                                  :copyright "Tester"
                                  :year "2026"
                                  :destination "scaffolds"))
         (lines (uiop:split-string (cdr (assoc ".gitignore" manifest :test #'string=))
                                   :separator '(#\Newline))))
    (dolist (path (runtime-local-paths))
      (false (member path lines :test #'string=)
             "the tracked .gitignore lists ~A" path))
    (is equal '("*.fasl" "*.ufasl" "*.x86f" "*.cfasl" ".asdf-cache/" "bin/"
                "*.log" "*.pid" "")
        lines)))

(defun %long-dash-lines (text)
  "Return the 1-based numbers of the lines of TEXT holding an em or en dash."
  (let ((dashes (list (code-char #x2014) (code-char #x2013))))
    (loop for line in (uiop:split-string text :separator '(#\Newline))
          for number from 1
          when (find-if (lambda (char) (member char dashes)) line)
            collect number)))

(define-test control-the-long-dash-check-finds-each-dash
  "The long-dash check finds an em dash and an en dash each on its own, and
nothing in a line of ASCII hyphens."
  (is equal '(1) (%long-dash-lines (string (code-char #x2014))))
  (is equal '(1) (%long-dash-lines (string (code-char #x2013))))
  (is equal nil (%long-dash-lines "- -- ---")))

(define-test scaffold-output-carries-no-long-dash
  "No file the scaffold writes into a project's tracked tree carries an em or
en dash, for the default and the MIT licence. The local-only .envrc is left
out: its text is the operator's site template and is never committed."
  (dolist (licence '("AGPL-3.0-or-later" "MIT"))
    (let ((manifest (plan-scaffold :name "dash-proj"
                                   :description "dash test"
                                   :author "Tester"
                                   :license licence
                                   :copyright "Tester"
                                   :year "2026"
                                   :destination "scaffolds"))
          (local-only (apparatus-paths-for-profile :ours)))
      (dolist (entry manifest)
        (unless (member (car entry) local-only :test #'string=)
          (is equal nil (%long-dash-lines (cdr entry))
              "~A (~A) has a long dash on lines ~S"
              (car entry) licence (%long-dash-lines (cdr entry))))))))

(defun %call-with-exclude-template (directory patterns thunk)
  "Write PATTERNS as an exclude template under DIRECTORY, then call THUNK with
that template as the pattern set of record: *EXCLUDE-TEMPLATE-PATH* bound to it,
and DSMR_GIT_EXCLUDE_TEMPLATE and DSMR_EXCLUDE_RECORD unset for the extent of
the call. Returns THUNK's values."
  (let ((path (merge-pathnames "exclude-template" directory))
        (saved (mapcar (lambda (name) (cons name (uiop:getenv name)))
                       '("DSMR_GIT_EXCLUDE_TEMPLATE" "DSMR_EXCLUDE_RECORD"))))
    (with-open-file (out path :direction :output :if-exists :supersede)
      (dolist (pattern patterns)
        (write-line pattern out)))
    (let ((*exclude-template-path* path))
      (unwind-protect
           (progn
             (dolist (entry saved)
               (sb-posix:unsetenv (car entry)))
             (funcall thunk))
        (dolist (entry saved)
          (when (cdr entry)
            (sb-posix:setenv (car entry) (cdr entry) 1)))))))

(defun %git-in (directory &rest args)
  "Run git with ARGS in DIRECTORY, with no global excludes file, and return its
output string and exit code as two values."
  (multiple-value-bind (output error-output code)
      (uiop:run-program (list* "git" "-c" "core.excludesFile=/dev/null"
                               "-C" (namestring directory) args)
                        :output :string :error-output nil :ignore-error-status t)
    (declare (ignore error-output))
    (values output code)))

(define-test a-scaffolded-repository-excludes-its-local-tooling
  "A scaffold that creates its repository writes that repository's local exclude
with the pattern set of record, the apparatus paths ours keeps out of the
index, and the runtime-local paths: the set a doctor repair of the exclude
uses, so that repair finds nothing to add. git check-ignore matches the Slynk
port file and .envrc there and not src/main.lisp. The project files land before
the repository exists and the exclude is written as soon as it does; nothing is
staged, and git status lists no excluded tooling as untracked."
  (with-temp-project-root (session root)
    (let ((name "excluded-tooling-proj"))
      (unwind-protect
           (%call-with-exclude-template
            root '(".fixture-tooling/")
            (lambda ()
              (let* ((result (%scaffold root name))
                     (project (getf result :target-dir))
                     (exclude (getf result :exclude))
                     (lines (mapcar (lambda (line) (string-trim " " line))
                                    (uiop:split-string
                                     (read-file-into-string
                                      (merge-pathnames ".git/info/exclude" project))
                                     :separator '(#\Newline)))))
                (true (getf result :git-initialised) "the scaffold created no repository")
                (true (member (getf exclude :action-taken) '(:created :updated))
                      "the scaffold did not write the local exclude: ~S" exclude)
                (dolist (pattern (append '(".fixture-tooling/")
                                         (apparatus-paths-for-profile :ours)
                                         (runtime-local-paths)))
                  (true (member pattern lines :test #'string=)
                        "the local exclude does not list ~A" pattern))
                (is eq :already-present
                    (getf (repair-repo-exclude
                           project
                           :template-patterns (%exclude-patterns :ours *shape-catalog*)
                           :dry-run t)
                          :action-taken)
                    "a doctor repair of the exclude would add patterns")
                (dolist (path '(".dsmr-slynk.port" ".envrc"))
                  (is = 0 (nth-value 1 (%git-in project "check-ignore" "-q" path))
                      "git check-ignore does not match ~A" path))
                (is = 1 (nth-value 1 (%git-in project "check-ignore" "-q" "src/main.lisp"))
                    "git check-ignore matches src/main.lisp")
                (is string= "" (%git-in project "ls-files")
                    "the scaffold staged files")
                (false (search ".envrc" (%git-in project "status" "--porcelain"))
                       "git status lists .envrc as untracked"))))
        (ignore-errors (asdf:clear-system name))))))

(define-test a-scaffolded-repository-keeps-its-agent-prompt-out-of-the-index
  "A repository the scaffold creates lists /prompts/ once in its local exclude,
so the copied REPL guide stays on disk but out of git status, while
src/main.lisp is still untracked and not ignored. The doctor's own set is
unchanged: a repair of the exclude still finds nothing to add."
  (with-temp-project-root (session root)
    (let ((name "excluded-prompt-proj"))
      (unwind-protect
           (%call-with-exclude-template
            root '(".fixture-tooling/")
            (lambda ()
              (let* ((result (%scaffold root name))
                     (project (getf result :target-dir))
                     (lines (mapcar (lambda (line) (string-trim " " line))
                                    (uiop:split-string
                                     (read-file-into-string
                                      (merge-pathnames ".git/info/exclude" project))
                                     :separator '(#\Newline))))
                     (status (%git-in project "status" "--porcelain"
                                      "--untracked-files=all")))
                (true (getf result :git-initialised) "the scaffold created no repository")
                (true (probe-file (merge-pathnames "prompts/repl-driven-development.md"
                                                   project))
                      "the scaffold did not write the REPL guide")
                (is = 1 (count "/prompts/" lines :test #'string=)
                    "the local exclude does not list /prompts/ exactly once")
                (is = 0 (nth-value 1 (%git-in project "check-ignore" "-q"
                                              "prompts/repl-driven-development.md"))
                    "git check-ignore does not match the REPL guide")
                (is = 1 (nth-value 1 (%git-in project "check-ignore" "-q" "src/main.lisp"))
                    "git check-ignore matches src/main.lisp")
                (false (search "prompts/" status)
                       "git status lists the REPL guide: ~A" status)
                (true (search "src/main.lisp" status)
                      "git status does not list src/main.lisp: ~A" status)
                (is eq :already-present
                    (getf (repair-repo-exclude
                           project
                           :template-patterns (%exclude-patterns :ours *shape-catalog*)
                           :dry-run t)
                          :action-taken)
                    "a doctor repair of the exclude would add patterns"))))
        (ignore-errors (asdf:clear-system name))))))

(defun %prompt-catalog (path)
  "Return a one-item catalogue whose :PROMPT item lives at PATH."
  (list (make-shape-item :key :prompt
                         :path path
                         :tier :convenience
                         :apparatus-p t
                         :assertion :file-exists
                         :match path)))

(define-test the-prompt-exclude-pattern-follows-the-catalogue
  "The prompt exclude pattern is the anchored directory of the catalogue's
:PROMPT item, the anchored file for a root-level item, and nothing when the
catalogue has no :PROMPT item."
  (is equal '("/prompts/") (agent-prompt-exclude-patterns))
  (is equal '("/guides/") (agent-prompt-exclude-patterns (%prompt-catalog "guides/agent.md")))
  (is equal '("/agent.md") (agent-prompt-exclude-patterns (%prompt-catalog "agent.md")))
  (is equal nil (agent-prompt-exclude-patterns
                 (remove (catalog-item :prompt) *shape-catalog*))))

(define-test a-scaffold-with-no-pattern-set-reports-the-exclude-unwritten
  "When the pattern set of record cannot be read, the scaffold still writes the
project, and the verb reports that the local exclude was not written, and why."
  (with-temp-project-root (session root)
    (let ((name "unwritten-exclude-proj"))
      (unwind-protect
           (%call-with-exclude-template
            root '(".fixture-tooling/")
            (lambda ()
              (delete-file *exclude-template-path*)
              (let* ((payload (%call-scaffold root "name" name "license" "MIT"))
                     (text (%content-text payload)))
                (true (gethash "created" payload) "the project was not written: ~A" text)
                (true (search "The local exclude was not written: " text)
                      "the content does not say the exclude was not written: ~A" text))))
        (ignore-errors (asdf:clear-system name))))))
