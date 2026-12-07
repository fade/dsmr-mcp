;;;; tests/doctor/project-doctor-test.lisp
;;;; SPDX-License-Identifier: AGPL-3.0-or-later
;;;;
;;;; Zebra tests for repository normalization, over real git repositories.
;;;;
;;;; The property this file exists to defend is the one whose failure reaches a
;;;; third party: our tooling must never become tracked content in a repository
;;;; we do not own. Every other check here can be green while that one fails.
;;;;
;;;; Almost every assertion in this file is about absence, and an absence
;;;; assertion passes just as readily when the instrument is pointed at nothing
;;;; at all. So each of them is paired, inside one test, with the same
;;;; instrument observed answering the other way: a status that has been seen
;;;; non-empty before it is required to be empty, a first run that changed
;;;; something before a second run that must not, a snapshot comparison caught
;;;; noticing a hand edit before it is trusted to report equality, a baseline
;;;; asserted absent before it is asserted present.
;;;;
;;;; The ordering test is the one nothing else would catch. Exclude-then-write
;;;; and write-then-exclude produce identical end states on a run that
;;;; succeeds, so the only way to tell them apart is to make the write fail and
;;;; look at the exclude afterwards.
;;;;
;;;; Every test here measures the configuration that ships. A suite that reached
;;;; for an override to put our apparatus into a foreign worktree would prove
;;;; nothing about what the tool does when somebody runs it, which is the only
;;;; question these tests are asked.

;; Package evolution guard - delete prior definition on warm reload.
(eval-when (:compile-toplevel :load-toplevel :execute)
  (let ((pkg (find-package '#:dsmr-mcp/tests/doctor/project-doctor-test)))
    (when pkg
      (sb-ext:without-package-locks (delete-package pkg)))))

(defpackage #:dsmr-mcp/tests/doctor/project-doctor-test
  (:use #:cl #:zebra)
  (:import-from #:dsmr-mcp/src/project-doctor
                #:normalise-repository
                #:report-changed
                #:report-already-correct
                #:report-recorded-debt
                #:report-accepted
                #:report-unresolved
                #:report-disposition
                #:report-disposition-source
                #:report-disposition-recorded
                #:report-warnings
                #:report-profile
                #:report-exclude
                #:report-debt-baseline
                #:report-remote-added
                #:report-envrc
                #:report-gitignore-leak
                #:report-not-in-record
                #:report-head-sha-before
                #:report-head-sha-after
                #:verify-no-tracked-apparatus
                #:*repair-writer*)
  (:import-from #:dsmr-mcp/src/project-assess
                #:gate-file-state)
  (:import-from #:dsmr-mcp/src/repo-classify
                #:record-disposition)
  (:import-from #:dsmr-mcp/src/envrc-vars
                #:managed-variables
                #:variable-name
                #:declared-p
                #:declared-values
                #:ensure-managed-declarations)
  (:import-from #:dsmr-mcp/src/slynk-port
                #:derive-slynk-port)
  (:import-from #:dsmr-mcp/src/fs
                #:write-file-string-atomically)
  (:import-from #:dsmr-mcp/src/project-deviation
                #:deviation-item
                #:foreign-apparatus-tracked)
  (:import-from #:dsmr-mcp/src/project-shape
                #:shape-item-key)
  (:import-from #:dsmr-mcp/src/project-shape-catalog
                #:catalog-item
                #:apparatus-paths-for-profile
                #:runtime-local-paths
                #:*assessed-tiers*
                #:*apparatus-assessed-profiles*)
  (:import-from #:dsmr-mcp/src/project-exclude
                #:*exclude-template-path*
                #:parse-exclude-patterns
                #:repo-exclude-path)
  (:import-from #:dsmr-mcp/src/project-gate-scan
                #:*linter-path*
                #:linter-path
                #:gate-scanner-available-p)
  (:import-from #:dsmr-mcp/src/project-debt
                #:render-pre-commit-hook)
  (:import-from #:dsmr-mcp/src/project-hook
                #:gate-hook-path
                #:gate-hook-wired-p
                #:configured-hooks-supported-p
                #:wire-gate-hook)
  (:import-from #:dsmr-mcp/src/git
                #:run-git
                #:git-head-sha
                #:git-remote-url
                #:git-tracked-files
                #:git-status-porcelain)
  (:import-from #:dsmr-mcp/tests/support/git-fixture
                #:with-temp-git-repo
                #:with-linked-worktree
                #:with-git-lacking-configured-hooks
                #:fixture-commit-file
                #:seed-exclude-patterns
                #:+ours-origin-url+
                #:+third-party-origin-url+
                #:+third-party-upstream-url+)
  (:import-from #:dsmr-mcp/tests/support/fs-fixture
                #:write-fixture-file
                #:%make-temp-directory))

(in-package #:dsmr-mcp/tests/doctor/project-doctor-test)

;;; ---------------------------------------------------------------------------
;;; The pattern set every fixture is measured against
;;; ---------------------------------------------------------------------------

(defvar +fixture-template-patterns+
  '(".claude/" "AGENTS.md" "CLAUDE.md")
  "The exclude patterns of record for the extent of this file.

Written to a file each test creates. A suite reading the developer's own
template would measure something different on every machine and nothing at all
on a build host that has none.

Deliberately does NOT list any of the apparatus paths the catalogue names. The
patterns that keep our own files out of a maintainer's index have to come from
the catalogue, and a template already carrying them would hide a run that never
consulted it.")

(defun %write-fixture-template (directory patterns)
  "Write PATTERNS to a template file under DIRECTORY and return its pathname."
  (let ((path (merge-pathnames "info/exclude"
                               (uiop:ensure-directory-pathname directory))))
    (ensure-directories-exist path)
    (with-open-file (out path :direction :output :if-exists :supersede
                              :if-does-not-exist :create
                              :element-type 'character)
      (write-line "# A fixture pattern set, written by the test that reads it." out)
      (terpri out)
      (dolist (pattern patterns)
        (write-line pattern out)))
    path))

(defmacro with-fixture-template ((&key (patterns '+fixture-template-patterns+))
                                 &body body)
  "Make a freshly written template the pattern set of record for BODY.

The environment override is cleared as well as the variable bound, so a shell
that already points the check elsewhere cannot change what this suite measures."
  (let ((dir (gensym "TEMPLATE-DIR-"))
        (path (gensym "TEMPLATE-"))
        (saved (gensym "SAVED-")))
    `(let* ((,dir (%make-temp-directory))
            (,path (%write-fixture-template ,dir ,patterns))
            (,saved (uiop:getenv "DSMR_GIT_EXCLUDE_TEMPLATE"))
            (*exclude-template-path* ,path))
       (unwind-protect
            (progn
              (setf (uiop:getenv "DSMR_GIT_EXCLUDE_TEMPLATE") "")
              ,@body)
         (setf (uiop:getenv "DSMR_GIT_EXCLUDE_TEMPLATE") (or ,saved ""))
         (uiop:delete-directory-tree ,dir :validate t :if-does-not-exist :ignore)))))

(defmacro with-no-linter ((root) &body body)
  "Run BODY with the quality-gate scanner genuinely unreachable.

Both the variable and the environment override are handled: a developer whose
shell already points DSMR_LINTER at a real binary would otherwise be running a
different test from the one written here."
  (let ((saved (gensym "SAVED-")))
    `(let ((,saved (uiop:getenv "DSMR_LINTER"))
           (*linter-path* (merge-pathnames
                           "no-linter-here"
                           (uiop:ensure-directory-pathname ,root))))
       (unwind-protect
            (progn (setf (uiop:getenv "DSMR_LINTER") "") ,@body)
         (setf (uiop:getenv "DSMR_LINTER") (or ,saved ""))))))

;;; ---------------------------------------------------------------------------
;;; Fixture shapes
;;; ---------------------------------------------------------------------------

(defun %clear-ambient-ignores (root)
  "Make every path in ROOT stageable regardless of how the host ignores things.

A repository created where a git init template and a global ignore file are
configured inherits both, and both cover our apparatus paths by design. A fixture that
has to place such a path in the index, or that must see one appear in git
status, would otherwise answer differently depending on whose machine the suite
ran on. Both sources are emptied for this repository alone."
  (seed-exclude-patterns root '())
  (let ((empty (write-fixture-file root ".git/no-ignores" "")))
    (run-git (list "config" "core.excludesFile" (namestring empty))
             :directory root))
  root)

(defun %remove-seeded-hook (root)
  "Delete any pre-commit hook the host's git template seeded into ROOT.

A git init template can install one into every new repository,
so a fixture that does not clear it starts with part of the gate already in
place and measures a different repair from the one written down."
  (uiop:delete-file-if-exists
   (merge-pathnames ".git/hooks/pre-commit" (uiop:ensure-directory-pathname root))))

(defun %seed-library (root)
  "Give ROOT the committed shape of a working third-party Lisp library.

Committed rather than merely written, so the working tree starts clean. A
fixture whose own files are untracked makes git status non-empty before the
doctor has done anything, and the emptiness this file asserts would then be
measuring the fixture rather than the run."
  (fixture-commit-file root "example.asd" "(asdf:defsystem \"example\")")
  (fixture-commit-file root "src/main.lisp" ";; source")
  (fixture-commit-file root "tests/main-test.lisp" ";; tests")
  root)

(defparameter +violating-source+
  "(defun swallow (x)
  (ignore-errors (error \"boom\"))
  x)
"
  "A source file carrying one violation nobody could call a matter of taste.
The rule against swallowing every condition is on by default, so a scan
reporting nothing here reported nothing at all.")

(defun %foreign-fixture (root)
  "Prepare ROOT as a clean, committed, foreign repository ready to be adopted."
  (%clear-ambient-ignores root)
  (%remove-seeded-hook root)
  (%seed-library root)
  root)

(defun %seed-flat-library (root)
  "Give ROOT the committed shape of a third-party library with a flat layout.

A system definition and its source at the top level, and neither of the two
directories our own projects always carry. A large part of the ecosystem ships
exactly this way, and the difference from the fixture above is what makes a
repair writing our layout into somebody else's tree observable at all: a fixture
that arrives already carrying src/ and tests/ satisfies a layout expectation
before the run starts, so such a repair would have nothing left to write and no
assertion could catch it."
  (fixture-commit-file root "example.asd" "(asdf:defsystem \"example\")")
  (fixture-commit-file root "example.lisp" ";; the whole library, at the top level")
  root)

(defun %flat-foreign-fixture (root)
  "Prepare ROOT as a clean, committed, flat-layout foreign repository."
  (%clear-ambient-ignores root)
  (%remove-seeded-hook root)
  (%seed-flat-library root)
  root)

;;; ---------------------------------------------------------------------------
;;; Reading a run
;;; ---------------------------------------------------------------------------

(defun %changed-items (report)
  "Return the item key of every change the run reported, NIL for the exclude."
  (mapcar (lambda (entry) (getf entry :item)) (report-changed report)))

(defun %unresolved-keys (report)
  "Return the item key each unresolved finding names, or NIL when it names none."
  (mapcar (lambda (entry)
            (or (getf entry :item)
                (let ((item (deviation-item (getf entry :deviation))))
                  (and item (shape-item-key item)))))
          (report-unresolved report)))

(defun %exclude-patterns-in (root)
  "Return the patterns ROOT's local exclude currently declares."
  (let ((path (repo-exclude-path root)))
    (if (probe-file path)
        (parse-exclude-patterns (uiop:read-file-string path))
        '())))

(defun %has-pattern-p (root pattern)
  "Return true when ROOT's local exclude declares PATTERN."
  (and (member pattern (%exclude-patterns-in root) :test #'string=) t))

;;; ---------------------------------------------------------------------------
;;; Whole-tree snapshots
;;; ---------------------------------------------------------------------------

(defun %git-directory-p (directory)
  "Return true when DIRECTORY is a repository's own git directory."
  (let ((last (car (last (pathname-directory directory)))))
    (and (stringp last) (string= last ".git"))))

(defun %relative-to (path base)
  "Return PATH as it reads from BASE."
  (let ((p (namestring path))
        (b (namestring (uiop:ensure-directory-pathname base))))
    (if (and (>= (length p) (length b)) (string= b p :end2 (length b)))
        (subseq p (length b))
        p)))

(defun %snapshot (root)
  "Return a sorted list of (RELATIVE-PATH . CONTENT) for every file under ROOT
outside its git directory.

Content rather than a length, so a change that happens to preserve the size is
still a change. This is what lets non-destructiveness be asserted over the whole
tree instead of over one hand-picked file, which would only ever prove that one
file survived."
  (let ((base (uiop:ensure-directory-pathname root))
        (found '()))
    (uiop:collect-sub*directories
     base
     (lambda (directory) (not (%git-directory-p directory)))
     (lambda (directory) (not (%git-directory-p directory)))
     (lambda (directory)
       (dolist (file (uiop:directory-files directory))
         (push (cons (%relative-to file base) (uiop:read-file-string file))
               found))))
    (sort found #'string< :key #'car)))

(defun %paths-in (root)
  "Return every path under ROOT outside its git directory, as it reads from ROOT."
  (mapcar #'car (%snapshot root)))

;;; ---------------------------------------------------------------------------
;;; CONTROL 1: nothing of ours reaches the maintainer's git status
;;; ---------------------------------------------------------------------------

(define-test control-nothing-of-ours-reaches-the-maintainers-status
  "CONTROL, and it is the one that matters.

The non-empty half comes first, deliberately. An apparatus file written into a
foreign worktree with the exclude left alone must appear in that maintainer's
git status, and unless that has been observed, \"git status is clean\" is
equally true of a repository in which nothing was ever written. The second half
then runs a full repair over a fresh fixture and requires the same instrument,
on the same kind of repository, to answer empty.

The index is checked as well as the status. Present is the correct state for an
adopted repository; in the index is the leak."
  (with-fixture-template ()
    ;; First: the instrument answering the other way.
    (with-temp-git-repo (root :origin-url +third-party-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (is equal '() (git-status-porcelain root)
          "precondition: the fixture starts clean")
      (write-fixture-file root ".mallet.lisp" ";; linter configuration")
      (true (git-status-porcelain root)
            "an apparatus file written with the exclude untouched is visible")
      (true (find-if (lambda (line) (search ".mallet.lisp" line))
                     (git-status-porcelain root))
            "and it is that file the maintainer would see"))
    ;; Then: the same instrument over a full run, and it must answer empty.
    (with-temp-git-repo (root :origin-url +third-party-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (let ((report (normalise-repository root :policy :repair
                                                  :disposition :contributing)))
        (true (report-changed report)
              "the run wrote something, so the emptiness below is about a run"))
      (is equal '() (git-status-porcelain root)
          "after a full repair the maintainer sees nothing at all")
      (dolist (path (apparatus-paths-for-profile :foreign))
        (false (member path (git-tracked-files root) :test #'string=)
               "no apparatus path is in the index")))))

;;; ---------------------------------------------------------------------------
;;; CONTROL 2: the exclude is updated before anything is written
;;; ---------------------------------------------------------------------------

(define-test control-the-exclude-is-updated-before-any-file-is-written
  "CONTROL. The ordering, which nothing else in this file would detect.

Exclude-then-write and write-then-exclude leave identical end states on a run
that succeeds, so the difference can only be seen when the write does not
happen. The writer is replaced with one that signals; the run dies; and the
exclude must already carry the apparatus patterns.

If the ordering were reversed the exclude would still be at its starting state
here, and this is the only test in the file that would go red."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +third-party-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (false (%has-pattern-p root ".mallet.lisp")
             "precondition: the exclude does not carry the apparatus pattern")
      (let ((*repair-writer*
              (lambda (path content)
                (declare (ignore path content))
                (error "the write step was replaced and refuses to run"))))
        (fail (normalise-repository root :policy :repair
                                                 :disposition :contributing) 'simple-error
              "the run dies at the first write"))
      (true (%has-pattern-p root ".mallet.lisp")
            "the exclude already carried the apparatus pattern when the write ran")
      (true (%has-pattern-p root "scripts/lint-lisp.sh")
            "and every other apparatus path with it")
      (true (%has-pattern-p root ".gate-baseline.md")
            "the frozen baseline's path among them, before anything could write it")
      (false (probe-file (merge-pathnames ".mallet.lisp" root))
             "and no apparatus file exists, which is what makes the order visible"))
    ;; The managed .envrc declarations: git ignores .envrc at every write of it.
    (with-temp-git-repo (root :origin-url +ours-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (write-fixture-file root ".envrc" (format nil "export FOO=1~%"))
      (flet ((ignored-p ()
               (zerop (nth-value 2 (run-git (list "check-ignore" "-q" ".envrc")
                                            :directory root
                                            :error-on-failure nil)))))
        (false (ignored-p) "precondition: git does not ignore .envrc")
        (let* ((seen '())
               (head (git-head-sha root))
               (*repair-writer*
                 (lambda (path content &rest options)
                   (when (string= ".envrc" (file-namestring path))
                     (push (ignored-p) seen))
                   (apply #'write-file-string-atomically path content options))))
          (normalise-repository root :policy :repair :disposition :ours)
          (true seen "the managed declarations went through the repair writer")
          (true (every #'identity seen)
                "git ignored .envrc at every write of it: ~S" seen)
          (is equal head (git-head-sha root) "HEAD did not move"))))))

;;; ---------------------------------------------------------------------------
;;; CONTROL 3: idempotence, with the first run observed changing something
;;; ---------------------------------------------------------------------------

(define-test control-a-second-run-changes-nothing-and-the-first-one-did
  "CONTROL.

Both halves in one test. An idempotence assertion over a run that never did
anything is satisfied by an implementation that does nothing at all, so the
first run is required to report changes before the second is required to report
none."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +third-party-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (let ((first (normalise-repository root :policy :repair
                                              :disposition :contributing)))
        (true (report-changed first)
              "the first run changed something")
        (is eq :updated (getf (report-exclude first) :action-taken)
            "including the local exclude"))
      (let ((second (normalise-repository root :policy :repair)))
        (is equal '() (report-changed second)
            "the second run changed nothing")
        (is eq :already-present (getf (report-exclude second) :action-taken)
            "and found the exclude already correct")
        (true (report-already-correct second)
              "and says what it found already correct rather than only staying silent")))))

;;; ---------------------------------------------------------------------------
;;; CONTROL 4: nothing pre-existing is overwritten or deleted
;;; ---------------------------------------------------------------------------

(define-test control-nothing-pre-existing-is-overwritten-or-deleted
  "CONTROL.

The whole tree is compared before and after, and then the comparison itself is
put to work: one file is edited by hand and the same comparison must detect it. An
equality assertion that has never been observed failing is not an instrument,
and a snapshot function that returned a constant would satisfy the first half
perfectly.

The fixture deliberately already carries a file at one of the paths a repair
would otherwise write. Without it the tree holds nothing a repair could collide
with, and the comparison would be equally happy against an implementation that
overwrites everything it finds."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +third-party-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (write-fixture-file root ".mallet.lisp" ";; the maintainer's own file")
      (let ((before (%snapshot root)))
        (true (assoc ".mallet.lisp" before :test #'string=)
              "precondition: the tree holds a file a repair could collide with")
        (normalise-repository root :policy :repair :disposition :contributing)
        (let ((after (%snapshot root)))
          (dolist (entry before)
            (is equal (cdr entry) (cdr (assoc (car entry) after :test #'string=))
                "every file present before the run is byte-identical after it"))
          ;; The comparison, caught noticing.
          (write-fixture-file root "src/main.lisp" ";; edited by hand")
          (let ((edited (%snapshot root)))
            (false (equal (cdr (assoc "src/main.lisp" before :test #'string=))
                          (cdr (assoc "src/main.lisp" edited :test #'string=)))
                   "the comparison detects a change when there is one")))))))

(define-test an-existing-file-at-an-apparatus-path-survives-the-repair
  "A file the repository already had is never replaced, and the rest of the
group is still installed around it."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +third-party-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (write-fixture-file root ".mallet.lisp" ";; the maintainer's own file")
      (normalise-repository root :policy :repair :disposition :contributing)
      (is equal ";; the maintainer's own file"
          (uiop:read-file-string (merge-pathnames ".mallet.lisp" root))
          "the existing file is untouched")
      (true (probe-file (merge-pathnames "scripts/lint-lisp.sh" root))
            "and the parts of the gate that were absent are installed"))))

(define-test a-destination-that-already-exists-is-reported-rather-than-replaced
  "An item that is unsatisfied while something already occupies its destination
is a finding, never a write.

A directory standing where a file is expected is the case that makes the two
questions come apart: the assertion is unsatisfied and the path is occupied."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +third-party-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (ensure-directories-exist
       (uiop:ensure-directory-pathname (merge-pathnames ".mallet.lisp" root)))
      (let ((report (normalise-repository root :policy :repair
                                                  :disposition :contributing)))
        (true (member :mallet-config (%unresolved-keys report))
              "the occupied destination is reported unresolved")
        (false (member :mallet-config (%changed-items report))
               "and nothing was written there")))))

;;; ---------------------------------------------------------------------------
;;; CONTROL 5: the head sha does not move
;;; ---------------------------------------------------------------------------

(define-test control-the-head-sha-does-not-move-and-the-check-would-notice
  "CONTROL.

The doctor makes no commits, so the head sha before a run equals the one after.
That equality is worth nothing unless the two readings can differ, so the same
fixture then takes a commit and the same comparison must see it.

The commit runs the gate the repair just wired. In a repository we do not own
that gate is informational and never refuses, so the commit goes through."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +third-party-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (let ((before (git-head-sha root))
            (report (normalise-repository root :policy :repair
                                          :disposition :contributing)))
        (is equal before (git-head-sha root)
            "the run left the head where it found it")
        (is equal (report-head-sha-before report) (report-head-sha-after report)
            "and the report says so with both values")
        ;; The comparison, caught noticing.
        (fixture-commit-file root "extra.txt" "x" :message "a commit")
        (false (equal before (git-head-sha root))
               "a commit does move it, so the equality above was measuring")))))

;;; ---------------------------------------------------------------------------
;;; CONTROL 6: the frozen baseline is written, not merely reported
;;; ---------------------------------------------------------------------------

(define-test control-the-frozen-baseline-is-written-not-merely-reported
  "CONTROL.

Absent before and present after, in one test. An existence assertion that was
never observed failing cannot tell a document that was written from a report
saying one was, and recording debt means nothing without the difference.

The repository is ours: a contributing repository keeps no baseline at all,
which a-contributing-repository-gets-no-gate-baseline covers. The run stages
nothing, so the file is present and untracked.

Takes an explicit branch when no linter is installed rather than relying on a
skip form to end the test."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +ours-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (fixture-commit-file root "src/violating.lisp" +violating-source+)
      (let ((baseline (merge-pathnames ".gate-baseline.md" root)))
        (false (probe-file baseline)
               "precondition: no baseline exists before the run")
        (if (not (gate-scanner-available-p (linter-path)))
            (let ((report (normalise-repository root :policy :record-as-debt
                                                     :disposition :ours)))
              (is eq :not-enumerated
                  (getf (report-debt-baseline report) :action-taken)
                  "with no linter installed the debt is not enumerated")
              (false (probe-file baseline)
                     "and nothing is written"))
            (let ((report (normalise-repository root :policy :record-as-debt
                                                     :disposition :ours)))
              (is eq :created (getf (report-debt-baseline report) :action-taken)
                  "the run says it created the baseline")
              (true (probe-file baseline)
                    "and the file is on disk, which is the part a report cannot fake")
              (false (member ".gate-baseline.md" (git-tracked-files root)
                             :test #'string=)
                     "the run stages nothing")
              (true (report-recorded-debt report)
                    "the run reports what it froze")))))))

(define-test the-baseline-names-the-seeded-violation
  "The document describes the repository it was written for.

A baseline rendered from a template rather than from a scan would satisfy every
existence assertion in this file while naming no repository at all."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +ours-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (fixture-commit-file root "src/violating.lisp" +violating-source+)
      (if (not (gate-scanner-available-p (linter-path)))
          (with-no-linter (root)
            (let ((report (normalise-repository root :policy :record-as-debt
                                                     :disposition :ours)))
              (is eq :not-enumerated
                  (getf (report-debt-baseline report) :action-taken)
                  "with no linter installed there is nothing to name")))
          (let* ((report (normalise-repository root :policy :record-as-debt
                                                    :disposition :ours))
                 (text (uiop:read-file-string
                        (merge-pathnames ".gate-baseline.md" root))))
            (true (plusp (getf (report-debt-baseline report) :site-count))
                  "the scan found at least one site")
            (true (search "violating.lisp" text)
                  "the baseline names the file the violation is in")
            (true (search "| src/violating.lisp:" text)
                  "and gives its position, so a reader can go and look"))))))

(define-test a-second-record-as-debt-run-leaves-the-baseline-alone
  "The frozen record is not rewritten.

A baseline is what was true when the gate went in. Rewriting it on a later run
destroys the record it exists to be, and makes that run report a change where
there was none."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +ours-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (fixture-commit-file root "src/violating.lisp" +violating-source+)
      (if (not (gate-scanner-available-p (linter-path)))
          (let ((report (normalise-repository root :policy :record-as-debt
                                                   :disposition :ours)))
            (is eq :not-enumerated
                (getf (report-debt-baseline report) :action-taken)
                "with no linter installed there is no baseline to leave alone"))
          (let ((baseline (merge-pathnames ".gate-baseline.md" root)))
            (normalise-repository root :policy :record-as-debt
                                       :disposition :ours)
            (let ((written (file-write-date baseline))
                  (text (uiop:read-file-string baseline)))
              (let ((second (normalise-repository root :policy :record-as-debt)))
                (is eq :already-present
                    (getf (report-debt-baseline second) :action-taken)
                    "the second run found it already present")
                (is = written (file-write-date baseline)
                    "and did not rewrite it")
                (is equal text (uiop:read-file-string baseline)
                    "its content is unchanged"))))))))

;;; ---------------------------------------------------------------------------
;;; CONTROL 7: an unavailable linter writes no baseline and says so
;;; ---------------------------------------------------------------------------

(define-test control-an-unavailable-linter-writes-no-baseline-and-says-so
  "CONTROL.

A baseline claiming zero sites would pass every other assertion in this file
while being a false record of a repository nobody scanned, and once written it
is indistinguishable from an honest empty one. So the scanner is made genuinely
unreachable, and the run must write nothing and name the reason."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +ours-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (fixture-commit-file root "src/violating.lisp" +violating-source+)
      (with-no-linter (root)
        (false (gate-scanner-available-p (linter-path))
               "precondition: the bound path holds no linter")
        (let ((report (normalise-repository root :policy :record-as-debt
                                                 :disposition :ours)))
          (is eq :not-enumerated
              (getf (report-debt-baseline report) :action-taken)
              "the run says the debt was not enumerated")
          (false (probe-file (merge-pathnames ".gate-baseline.md" root))
                 "and no document was written")
          (true (find-if (lambda (entry)
                           (search "not enumerated" (getf entry :reason)))
                         (report-unresolved report))
                "an unresolved finding names the reason"))))))

;;; ---------------------------------------------------------------------------
;;; The baseline per disposition
;;; ---------------------------------------------------------------------------

(define-test a-contributing-repository-gets-no-gate-baseline
  "A contributing repository is not held to a frozen gate baseline. An
assessment reports no finding for it, a repair leaves nothing about it
unresolved and writes none, and recording debt writes none either.

Lint sites are present, so a run that recorded a baseline would have sites to
put in it. The control below shows the same fixture carries the finding when
the repository is ours or forked."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +third-party-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (fixture-commit-file root "src/violating.lisp" +violating-source+)
      (let ((baseline (merge-pathnames ".gate-baseline.md" root))
            (assessed (normalise-repository root :disposition :contributing)))
        (true (report-unresolved assessed)
              "precondition: the assessment found something")
        (false (member :gate-baseline (%unresolved-keys assessed))
               "the assessment reports no baseline finding")
        (let ((repair (normalise-repository root :policy :repair
                                                 :disposition :contributing)))
          (if (configured-hooks-supported-p root)
              (is equal '() (report-unresolved repair)
                  "the repair leaves nothing unresolved")
              (true (every (lambda (key) (eq key :pre-commit))
                           (%unresolved-keys repair))
                    "the repair leaves only the gate this git cannot run"))
          (false (member :gate-baseline (%changed-items repair))
                 "the repair reports no baseline")
          (false (report-debt-baseline repair) "and records none")
          (false (probe-file baseline) "and none is on disk"))))
    (with-temp-git-repo (root :origin-url +third-party-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (fixture-commit-file root "src/violating.lisp" +violating-source+)
      (let ((debt (normalise-repository root :policy :record-as-debt
                                             :disposition :contributing)))
        (true (report-recorded-debt debt)
              "precondition: the run recorded debt")
        (false (report-debt-baseline debt)
               "recording debt reports no baseline")
        (false (probe-file (merge-pathnames ".gate-baseline.md" root))
               "and none is on disk")))))

(define-test the-gate-baseline-is-still-assessed-for-ours
  "CONTROL for the test above. The same fixture assessed as ours or forked
carries the baseline finding, so the contributing case passes because that
disposition is exempt, not because the item vanished everywhere."
  (dolist (disposition '(:ours :forked))
    (with-fixture-template ()
      (with-temp-git-repo (root :origin-url +ours-origin-url+
                                :initial-file "README.md" :initial-content "x")
        (%foreign-fixture root)
        (fixture-commit-file root "src/violating.lisp" +violating-source+)
        (let ((assessed (normalise-repository root :disposition disposition)))
          (true (member :gate-baseline (%unresolved-keys assessed))
                "~(~A~): the assessment reports the baseline finding"
                disposition))))))

(defun %baseline-entry (entries)
  "Return the first of ENTRIES about the frozen gate baseline, or NIL."
  (find-if (lambda (entry)
             (or (eq :gate-baseline (getf entry :item))
                 (let* ((deviation (getf entry :deviation))
                        (item (and deviation (deviation-item deviation))))
                   (and item (eq :gate-baseline (shape-item-key item))))))
           entries))

(define-test repair-records-the-gate-baseline-for-ours-and-forked
  "In a repository of ours or a fork, the baseline finding offers REPAIR and a
repair performs it: the measured baseline is written, reported as a change and
as the debt baseline, and nothing is left unresolved.

Branches on the linter being installed: absent, the repair says the debt was
not enumerated and writes nothing."
  (dolist (disposition '(:ours :forked))
    (with-fixture-template ()
      (with-temp-git-repo (root :origin-url +ours-origin-url+
                                :initial-file "README.md" :initial-content "x")
        (%foreign-fixture root)
        (fixture-commit-file root "src/violating.lisp" +violating-source+)
        (let* ((baseline (merge-pathnames ".gate-baseline.md" root))
               (finding (%baseline-entry
                         (report-unresolved
                          (normalise-repository root :disposition disposition)))))
          (true finding "~(~A~): the assessment reports the baseline" disposition)
          (true (member :repair (getf finding :restarts))
                "~(~A~): and offers REPAIR among its outcomes" disposition)
          (false (probe-file baseline) "precondition: no baseline exists")
          (let* ((repair (normalise-repository root :policy :repair
                                                    :disposition disposition))
                 (change (%baseline-entry (report-changed repair))))
            (if (gate-scanner-available-p (linter-path))
                (progn
                  (true (probe-file baseline)
                        "~(~A~): the repair wrote the baseline" disposition)
                  (when (probe-file baseline)
                    (true (search "| src/violating.lisp:"
                                  (uiop:read-file-string baseline))
                          "holding the measured site"))
                  (true change "the baseline is reported as a change")
                  (is eq :created (getf change :action-taken))
                  (is eq :created
                      (getf (report-debt-baseline repair) :action-taken)
                      "and as the debt baseline")
                  (false (%baseline-entry (report-unresolved repair))
                         "nothing about the baseline is unresolved")
                  (if (configured-hooks-supported-p root)
                      (is equal '() (report-unresolved repair)
                          "~(~A~): the repair leaves nothing unresolved"
                          disposition)
                      (true (every (lambda (key) (eq key :pre-commit))
                                   (%unresolved-keys repair))
                            "only the gate this git cannot run is left")))
                (progn
                  (false (probe-file baseline) "no linter, no baseline")
                  (is eq :not-enumerated
                      (getf (report-debt-baseline repair) :action-taken)
                      "the repair says the debt was not enumerated")))))))))

(define-test a-dry-run-reports-the-baseline-it-would-record
  "A dry repair of a repository of ours writes no baseline and reports the one it
would record, with the sites it measured."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +ours-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (fixture-commit-file root "src/violating.lisp" +violating-source+)
      (let* ((baseline (merge-pathnames ".gate-baseline.md" root))
             (dry (normalise-repository root :policy :repair :dry-run t
                                             :disposition :ours))
             (change (%baseline-entry (report-changed dry))))
        (false (probe-file baseline) "a dry run writes no baseline")
        (if (gate-scanner-available-p (linter-path))
            (progn
              (true change "the baseline it would record is reported")
              (is eq :would-create (getf change :action-taken))
              (is eq :would-create
                  (getf (report-debt-baseline dry) :action-taken))
              (true (plusp (or (getf (report-debt-baseline dry) :site-count) 0))
                    "with the sites it measured"))
            (is eq :not-enumerated
                (getf (report-debt-baseline dry) :action-taken)
                "with no linter installed the debt is not enumerated"))))))

(define-test a-second-repair-leaves-the-baseline-alone
  "A second repair finds the baseline already correct and leaves the file
byte-identical. The first run is required to have written it."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +ours-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (fixture-commit-file root "src/violating.lisp" +violating-source+)
      (if (not (gate-scanner-available-p (linter-path)))
          (let ((report (normalise-repository root :policy :repair
                                                   :disposition :ours)))
            (is eq :not-enumerated
                (getf (report-debt-baseline report) :action-taken)
                "with no linter installed there is no baseline to leave alone"))
          (let ((baseline (merge-pathnames ".gate-baseline.md" root)))
            (normalise-repository root :policy :repair :disposition :ours)
            (true (probe-file baseline) "the first repair wrote the baseline")
            (when (probe-file baseline)
              (let ((written (file-write-date baseline))
                    (octets (%octets baseline))
                    (second (normalise-repository root :policy :repair)))
                (false (%baseline-entry (report-changed second))
                       "the second repair reports no baseline change")
                (true (member :gate-baseline (report-already-correct second))
                      "and finds it already correct")
                (is = written (file-write-date baseline) "it was not rewritten")
                (is equalp octets (%octets baseline)
                    "and is byte-identical"))))))))

;;; ---------------------------------------------------------------------------
;;; CONTROL 8: a repair writes our apparatus and nothing else
;;; ---------------------------------------------------------------------------

(define-test control-a-foreign-repair-writes-our-apparatus-and-nothing-else
  "CONTROL. A repair in a repository we do not own creates files of ours and
never a file belonging to that project's own layout.

The fixture is flat, and that is the whole point of it. Measured against a
repository that already carries the directories our own projects have, a repair
that writes those directories has nothing left to write, and an assertion that
none appeared passes without ever being aimed at anything.

Every path the run creates is required to be one the exclude covers, which is
the same statement as the maintainer seeing nothing, made against the tree
rather than against git's report of it.

The second half puts the answer that held before the ruling back in force and
requires the same instrument, over the same fixture, to watch a directory of
ours land in somebody else's tree. Without it the first half is an assertion
about paths that never appear, which a run that wrote nothing at all satisfies
just as well."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +third-party-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%flat-foreign-fixture root)
      (let ((before (%paths-in root)))
        (false (member "src/main.lisp" before :test #'string=)
               "precondition: the fixture carries none of our layout")
        (normalise-repository root :policy :repair :disposition :contributing)
        (let ((written (set-difference (%paths-in root) before :test #'string=)))
          (true written
                "the run created something, so the check below has something to read")
          (dolist (path written)
            (true (member path (apparatus-paths-for-profile :foreign)
                          :test #'string=)
                  "~A is apparatus of ours" path))
          (false (member "src/main.lisp" written :test #'string=)
                 "no source directory of ours was written into their tree")
          (false (member "tests/main-test.lisp" written :test #'string=)
                 "and no test directory of ours either")))
      (is equal '() (git-status-porcelain root)
          "and everything the run created is invisible to the maintainer")))
  ;; The same instrument, with the answer that held before the ruling in force.
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +third-party-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%flat-foreign-fixture root)
      (let ((before (%paths-in root)))
        (let ((*assessed-tiers* '((:ours . (:invariant :gate))
                                  (:foreign . (:invariant))))
              (*apparatus-assessed-profiles* '()))
          (normalise-repository root :policy :repair :disposition :contributing))
        (let ((written (set-difference (%paths-in root) before :test #'string=)))
          (true (member "src/main.lisp" written :test #'string=)
                "held to somebody else's layout the run does write it, so the
assertions above were aimed at something that can happen"))))))

;;; ---------------------------------------------------------------------------
;;; Reporting
;;; ---------------------------------------------------------------------------

(define-test a-repair-run-reports-what-it-wrote-and-what-was-already-right
  "Changed and already-correct are separate lists, and both are populated.

One apparatus file is put in place before the run so that the already-correct
list has something true to carry. Without it the two lists could be told apart
only by one of them being empty, which an implementation that never populates
it satisfies exactly as well."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +third-party-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (write-fixture-file root "AGENTS.md" "# already in place")
      (let ((report (normalise-repository root :policy :repair
                                               :disposition :contributing)))
        (is eq :foreign (report-profile report))
        (is eq :contributing (report-disposition report))
        (true (member :mallet-config (%changed-items report))
              "the linter configuration was written and reported")
        (true (member :lint-script (%changed-items report))
              "the lint script with it")
        (true (probe-file (gate-hook-path root))
              "and the gate, which lives where no worktree reaches")
        (true (member :agents-doc (report-already-correct report))
              "the file that was already in place is reported as already correct")
        (false (member :agents-doc (%changed-items report))
               "and is not also reported as a change")))))

;;; ---------------------------------------------------------------------------
;;; The lint gate: installed for the repository's kind, wired, and only then
;;; called installed
;;; ---------------------------------------------------------------------------

(defun %octets (path)
  "Return the bytes of the file at PATH."
  (with-open-file (in path :element-type '(unsigned-byte 8))
    (let ((bytes (make-array (file-length in) :element-type '(unsigned-byte 8))))
      (read-sequence bytes in)
      bytes)))

(defun %executable-p (path)
  "Return true when the file at PATH is executable."
  (zerop (nth-value 2 (uiop:run-program (list "test" "-x" (namestring path))
                                        :ignore-error-status t))))

(defun %gate-mode-p (path mode)
  "Return true when the gate at PATH was rendered in MODE."
  (and (search (format nil "GATE_MODE='~A'" mode) (uiop:read-file-string path))
       t))

(defun %wiring-entry (entries)
  "Return the entry in ENTRIES that reports the gate's configured-hook wiring."
  (find-if (lambda (entry)
             (and (eq :pre-commit (getf entry :item))
                  (getf entry :path)
                  (string= "config" (file-namestring (getf entry :path)))))
           entries))

(defun %gate-file-entry (entries)
  "Return the entry in ENTRIES that reports the gate file itself."
  (find-if (lambda (entry)
             (and (eq :pre-commit (getf entry :item))
                  (getf entry :path)
                  (string= "lisp-gate" (file-namestring (getf entry :path)))))
           entries))

(defun %check-gate-not-installed (root report)
  "Assert REPORT names the gate unresolved as :NOT-INSTALLED with the reason, and
that no gate file is at ROOT's gate path."
  (let ((entry (%gate-file-entry (report-unresolved report))))
    (false (probe-file (gate-hook-path root)) "no gate file was written")
    (is eq :not-installed (getf entry :action-taken)
        "the gate is reported not installed: ~S" entry)
    (true (and (getf entry :reason)
               (search "configured hooks" (getf entry :reason)))
          "with the reason: ~S" entry)
    (false (%gate-file-entry (report-changed report))
           "the gate is not reported as a change")))

(defun %local-config-text (root)
  "Return the text of ROOT's local git config."
  (uiop:read-file-string
   (merge-pathnames ".git/config" (uiop:ensure-directory-pathname root))))

(defun %write-hookdir-pre-commit (root)
  "Write an executable shell pre-commit into ROOT's hooks directory; return its path.
Stands in for the hook the host's init template seeds into every new repository."
  (let ((path (write-fixture-file
               root ".git/hooks/pre-commit"
               (format nil "#!/bin/sh~%# somebody else's hook~%exit 0~%"))))
    (uiop:run-program (list "chmod" "+x" (namestring path)))
    path))

(defun %check-never-leaked (root)
  "Assert that nothing of ours is tracked in ROOT and its status is empty."
  (let ((tracked (git-tracked-files root)))
    (is equal '() (intersection tracked (apparatus-paths-for-profile :foreign)
                                :test #'string=)
        "nothing of ours is in the index: ~S" tracked)
    (false (find "lisp-gate" tracked :test #'search)
           "the gate is not in the index"))
  (is equal '() (git-status-porcelain root)
      "and the maintainer's status is empty"))

(defun %check-second-run-is-quiet (root &rest args)
  "Assert that a second repair run over ROOT, called with ARGS, changes nothing.
Returns the second run's report."
  (let ((again (apply #'normalise-repository root :policy :repair args)))
    (is equal '() (report-changed again) "the second run changed nothing")
    (when (gate-hook-wired-p root)
      (is eq :already-present
          (getf (wire-gate-hook root :dry-run t
                                     :profile (report-profile again))
                :action-taken)
          "and the wiring reads as already present")
      (true (member :pre-commit (report-already-correct again))
            "and the gate is reported already correct"))
    again))

(define-test a-foreign-repair-installs-the-informational-gate-and-wires-it
  "The gate lands executable and informational, git runs it, and the report names
both the file and the wiring as changes. A git without configured hooks gets no
gate, reported not installed."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +third-party-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (false (probe-file (gate-hook-path root)) "precondition: no gate yet")
      (let* ((report (normalise-repository root :policy :repair
                                                :disposition :contributing))
             (gate (gate-hook-path root)))
        (if (configured-hooks-supported-p root)
            (progn
              (true (probe-file gate) "the gate was written")
              (true (%executable-p gate) "and is executable")
              (true (%gate-mode-p gate "informational") "and informational")
              (false (%gate-mode-p gate "blocking") "and not blocking")
              (is eq :created
                  (getf (%gate-file-entry (report-changed report)) :action-taken)
                  "the gate file is reported as created")
              (true (gate-hook-wired-p root) "git runs the gate at pre-commit")
              (is eq :created
                  (getf (%wiring-entry (report-changed report)) :action-taken)
                  "the wiring is reported as created"))
            (%check-gate-not-installed root report)))
      (%check-never-leaked root)
      (%check-second-run-is-quiet root)
      (%check-never-leaked root))))

(define-test a-repair-in-a-linked-worktree-installs-the-shared-gate
  "LINKED-WORKTREE CONTROL. Run from a linked worktree, whose .git is a file, the
repair completes: the exclude and the gate land in the git directory the
worktrees share, the gate is wired, and nothing reaches either index. A git
without configured hooks gets no gate, reported not installed."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +third-party-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (with-linked-worktree (worktree root)
        (true (uiop:file-exists-p (merge-pathnames ".git" worktree))
              "precondition: the linked worktree's .git is a file")
        ;; The disposition is the repository's, recorded in the main worktree.
        (record-disposition root :contributing)
        (let* ((report (normalise-repository worktree :policy :repair))
               (shared (merge-pathnames ".git/" root)))
          (is equal (namestring (merge-pathnames "hooks/lisp-gate" shared))
              (namestring (gate-hook-path worktree))
              "the gate path is in the shared git directory")
          (is equal (namestring (merge-pathnames "info/exclude" shared))
              (namestring (getf (report-exclude report) :path))
              "the exclude written is the shared one")
          (if (configured-hooks-supported-p worktree)
              (progn
                (true (probe-file (gate-hook-path worktree)) "the gate was written")
                (true (%executable-p (gate-hook-path worktree)) "and is executable")
                (true (gate-hook-wired-p worktree) "the gate is wired")
                (true (gate-hook-wired-p root)
                      "and reads as wired from the main worktree too"))
              (%check-gate-not-installed worktree report))
          (%check-never-leaked worktree)
          (%check-never-leaked root))))))

(define-test an-existing-pre-commit-hook-is-left-alone-and-the-gate-goes-beside-it
  "A pre-commit already in the hooks directory is byte-identical after the repair,
and the gate is installed and wired next to it rather than mistaken for it. A git
without configured hooks gets no gate, reported not installed."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +third-party-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (let* ((existing (%write-hookdir-pre-commit root))
             (before (%octets existing))
             (report (normalise-repository root :policy :repair
                                           :disposition :contributing)))
        (is equalp before (%octets existing)
            "the existing hook is byte-identical after the repair")
        (false (member :pre-commit (report-already-correct report))
               "the existing hook was not taken for the gate")
        (if (configured-hooks-supported-p root)
            (progn
              (true (probe-file (gate-hook-path root)) "the gate was installed")
              (is eq :created
                  (getf (%gate-file-entry (report-changed report)) :action-taken)
                  "and reported as created")
              (true (gate-hook-wired-p root) "the gate is wired")
              (is eq :created
                  (getf (%wiring-entry (report-changed report)) :action-taken)
                  "and the wiring is reported as created"))
            (%check-gate-not-installed root report))
        (%check-never-leaked root)
        (%check-second-run-is-quiet root)
        (is equalp before (%octets existing)
            "and still byte-identical after a second run")))))

(define-test a-repository-of-ours-gets-the-blocking-gate
  "Declared ours on the call, the repository receives the blocking rendering. A
git without configured hooks gets no gate, reported not installed."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +ours-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (let ((report (normalise-repository root :policy :repair
                                               :disposition :ours))
            (gate (gate-hook-path root)))
        (is eq :ours (report-profile report))
        (if (configured-hooks-supported-p root)
            (progn
              (true (probe-file gate) "the gate was written")
              (true (%gate-mode-p gate "blocking") "and rendered blocking")
              (false (%gate-mode-p gate "informational") "and not informational")
              (true (gate-hook-wired-p root) "and wired"))
            (%check-gate-not-installed root report)))
      (%check-second-run-is-quiet root))))

(define-test a-present-gate-file-is-kept-and-only-the-wiring-is-added
  "A gate file already in place is left as it is and reported already correct;
only the missing wiring is written and reported as a change. A git without
configured hooks leaves the file as it is and reports the gate not installed."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +third-party-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (let ((gate (write-fixture-file root ".git/hooks/lisp-gate"
                                      (render-pre-commit-hook :profile :foreign))))
        (uiop:run-program (list "chmod" "+x" (namestring gate)))
        (false (gate-hook-wired-p root) "precondition: the gate is not wired")
        (let* ((before (%octets gate))
               (report (normalise-repository root :policy :repair
                                             :disposition :contributing)))
          (is equalp before (%octets gate) "the gate file is byte-identical")
          (false (%gate-file-entry (report-changed report))
                 "the gate file is not reported as a change")
          (if (configured-hooks-supported-p root)
              (progn
                (false (%gate-file-entry (report-unresolved report))
                       "nor as unresolved")
                (true (member :pre-commit (report-already-correct report))
                      "it is reported as already correct")
                (true (gate-hook-wired-p root) "the gate is now wired")
                (is eq :created
                    (getf (%wiring-entry (report-changed report)) :action-taken)
                    "and the wiring is reported as created"))
              (let ((entry (%gate-file-entry (report-unresolved report))))
                (is eq :not-installed (getf entry :action-taken)
                    "the gate is reported not installed: ~S" entry)
                (true (and (getf entry :reason)
                           (search "configured hooks" (getf entry :reason)))
                      "with the reason: ~S" entry)
                (false (member :pre-commit (report-already-correct report))
                       "and not reported already correct")))))
      (%check-never-leaked root)
      (%check-second-run-is-quiet root))))

(define-test a-gate-rendered-for-another-profile-is-replaced
  "PROFILE-CHANGE CONTROL. A repository adopted as foreign holds the
informational gate. Once it is declared ours on the call, the repair replaces that gate
with the blocking rendering and rewires the command, rather than reporting the
old gate already correct. A git without configured hooks leaves the old gate as
it is and reports the gate not installed."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +ours-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (let ((gate (gate-hook-path root)))
        (ensure-directories-exist gate)
        (write-fixture-file root ".git/hooks/lisp-gate"
                            (render-pre-commit-hook :profile :foreign))
        (uiop:run-program (list "chmod" "+x" (namestring gate)))
        (when (configured-hooks-supported-p root)
          (wire-gate-hook root :profile :foreign))
        (let* ((before (%octets gate))
               (report (normalise-repository root :policy :repair
                                                  :disposition :ours)))
          (is eq :ours (report-profile report))
          (false (member :pre-commit (report-already-correct report))
                 "the old gate is not reported already correct")
          (if (configured-hooks-supported-p root)
              (progn
                (true (%gate-mode-p gate "blocking") "the gate is now blocking")
                (true (%executable-p gate) "and executable")
                (is eq :replaced
                    (getf (%gate-file-entry (report-changed report)) :action-taken)
                    "the gate file is reported replaced")
                (true (gate-hook-wired-p root :profile :ours)
                      "the command is the blocking one")
                (is eq :replaced
                    (getf (%wiring-entry (report-changed report)) :action-taken)
                    "the wiring is reported replaced"))
              (let ((entry (%gate-file-entry (report-unresolved report))))
                (is equalp before (%octets gate) "the old gate is byte-identical")
                (is eq :not-installed (getf entry :action-taken)
                    "the gate is reported not installed: ~S" entry)
                (true (and (getf entry :reason)
                           (search "configured hooks" (getf entry :reason)))
                      "with the reason: ~S" entry))))
        (%check-second-run-is-quiet root)))))

(define-test the-gate-mode-follows-the-recorded-disposition
  "ours and forked install the blocking gate and render it byte for byte the
same; contributing installs the informational gate. The disposition is recorded
in each repository's .envrc."
  (flet ((gate-after (disposition)
           (with-fixture-template ()
             (with-temp-git-repo (root :origin-url +ours-origin-url+
                                       :initial-file "README.md" :initial-content "x")
               (%foreign-fixture root)
               (let ((report (normalise-repository root :policy :repair
                                                        :disposition disposition)))
                 (is eq disposition (report-disposition report))
                 (is eq :argument (report-disposition-source report))
                 (true (search (format nil "DSMR_PROJECT_DISPOSITION=~(~A~)"
                                       disposition)
                               (uiop:read-file-string
                                (merge-pathnames ".envrc" root)))
                       "~A is recorded in .envrc" disposition))
               (when (probe-file (gate-hook-path root))
                 (uiop:read-file-string (gate-hook-path root)))))))
    (let ((ours (gate-after :ours))
          (forked (gate-after :forked))
          (contributing (gate-after :contributing)))
      (when (and ours forked contributing)
        (true (search "GATE_MODE='blocking'" ours) "ours is blocking")
        (is equal ours forked "forked renders exactly as ours")
        (true (search "GATE_MODE='informational'" contributing)
              "contributing is informational")))))

(define-test a-hand-edited-disposition-re-renders-the-gate
  "Declared contributing and repaired, the gate is informational. The .envrc line
is then edited by hand to ours: the gate reads stale for the new profile, and a
repair with no disposition argument rewrites it blocking."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +ours-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (normalise-repository root :policy :repair :disposition :contributing)
      (when (configured-hooks-supported-p root)
        (true (%gate-mode-p (gate-hook-path root) "informational")
              "the contributing gate is informational")
        (let* ((envrc (merge-pathnames ".envrc" root))
               (text (uiop:read-file-string envrc))
               (old "DSMR_PROJECT_DISPOSITION=contributing")
               (at (search old text)))
          (true at "the declaration is in the file")
          (when at
            (with-open-file (out envrc :direction :output :if-exists :supersede)
              (write-string (concatenate 'string (subseq text 0 at)
                                         "DSMR_PROJECT_DISPOSITION=ours"
                                         (subseq text (+ at (length old))))
                            out))))
        (is eq :stale (gate-file-state root :ours)
            "the informational gate is stale for the declared profile")
        (let ((report (normalise-repository root :policy :repair)))
          (is eq :ours (report-disposition report))
          (is eq :ours (report-profile report))
          (true (%gate-mode-p (gate-hook-path root) "blocking")
                "the repair rewrote the gate blocking")
          (is eq :replaced
              (getf (%gate-file-entry (report-changed report)) :action-taken)))))))

(define-test a-repair-of-our-own-repository-excludes-the-envrc
  "A repair of a repository declared ours lists .envrc in the local exclude, so
the file holding the declaration never shows in git status. A dry run of the
same repository writes neither."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +ours-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (let ((dry (normalise-repository root :policy :repair :disposition :ours
                                            :dry-run t)))
        (is eq :would-record (getf (report-disposition-recorded dry) :action-taken))
        (false (probe-file (merge-pathnames ".envrc" root))
               "the dry run wrote no .envrc")
        (false (%has-pattern-p root ".envrc") "and did not exclude it"))
      (let ((report (normalise-repository root :policy :repair :disposition :ours)))
        (is eq :ours (report-profile report))
        (true (member (getf (report-disposition-recorded report) :action-taken)
                      '(:created :added))
              "the declaration was recorded"))
      (true (%has-pattern-p root ".envrc") ".envrc is in the local exclude")
      (false (find-if (lambda (line) (search ".envrc" line))
                      (git-status-porcelain root))
             "and not in git status"))))

(defun %envrc-file (root)
  "Return the pathname of ROOT's .envrc."
  (merge-pathnames ".envrc" (uiop:ensure-directory-pathname root)))

(defun %managed-names ()
  "Return the name of every managed .envrc variable, in table order."
  (mapcar #'variable-name (managed-variables)))

(define-test an-existing-envrc-gains-only-the-managed-lines-it-lacks
  "A writing run keeps every existing line and adds each managed declaration the
file lacks, once."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +ours-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (let ((original (format nil "export FOO=1~%export DSMR_BUS_AGENT=custom~%")))
        (write-fixture-file root ".envrc" original)
        (let* ((report (normalise-repository root :policy :repair
                                                  :disposition :ours))
               (text (uiop:read-file-string (%envrc-file root)))
               (entry (report-envrc report)))
          (is string= original (subseq text 0 (min (length text)
                                                    (length original)))
              "the two existing lines are byte-identical and still first")
          (is equal '("custom") (declared-values text "DSMR_BUS_AGENT")
              "DSMR_BUS_AGENT is declared once, with the operator's value")
          (dolist (name (%managed-names))
            (true (declared-p text name) "~A is declared" name))
          (true entry "the report names the step")
          (is eq :updated (getf entry :action-taken))
          (is equal (remove "DSMR_BUS_AGENT" (%managed-names) :test #'string=)
              (getf entry :added)
              "the names added are every managed variable but the one present")
          (is equal (report-head-sha-before report) (report-head-sha-after report)
              "HEAD did not move"))
        (let ((again (normalise-repository root :policy :repair)))
          (false (report-envrc again)
                 "a second run finds nothing missing and reports no step"))))))

(defun %mode-bits (path)
  "Return PATH's permission bits."
  (logand #o777 (sb-posix:stat-mode (sb-posix:stat (uiop:native-namestring path)))))

(define-test a-repaired-envrc-keeps-its-mode-and-asks-for-direnv-allow
  "A repair that edits .envrc has the file at its own permission bits as soon as
it is in place, and the report says direnv must allow the changed file again."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +ours-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (write-fixture-file root ".envrc" (format nil "export TOKEN=secret~%"))
      (sb-posix:chmod (uiop:native-namestring (%envrc-file root)) #o600)
      (let* ((seen '())
             (*repair-writer*
               (lambda (path content &rest options)
                 (prog1 (apply #'write-file-string-atomically path content options)
                   (when (string= ".envrc" (file-namestring path))
                     (push (%mode-bits path) seen)))))
             (report (normalise-repository root :policy :repair
                                                :disposition :ours))
             (entry (report-envrc report))
             (next (or (getf entry :next-step) "")))
        (is eq :updated (getf entry :action-taken))
        (is equal '(#o600) seen
            "the file was at #o600 the moment the write put it in place")
        (is = #o600 (%mode-bits (%envrc-file root)))
        (true (search "direnv allow" next) "the report names direnv allow: ~S" next)
        (true (search (uiop:native-namestring (uiop:ensure-directory-pathname root))
                      next)
              "and the directory to allow: ~S" next)))))

(defun %check-allow-step (report directory)
  "Check that REPORT gives the direnv allow step for DIRECTORY."
  (let ((next (or (getf (report-envrc report) :next-step) "")))
    (true (search "direnv allow" next) "the report names direnv allow: ~S" next)
    (true (search (uiop:native-namestring (uiop:ensure-directory-pathname directory))
                  next)
          "and the directory to allow: ~S" next)))

(define-test a-recorded-disposition-asks-for-direnv-allow
  "Recording the disposition changes .envrc, so the report gives the direnv allow
step even when the file already carries every managed declaration, and under a
policy that adds none."
  (with-fixture-template ()
    (dolist (policy '(:repair :accept))
      (with-temp-git-repo (root :origin-url +ours-origin-url+
                                :initial-file "README.md" :initial-content "x")
        (%foreign-fixture root)
        (write-fixture-file root ".envrc" (ensure-managed-declarations "" root))
        (let ((report (normalise-repository root :policy policy
                                                 :disposition :ours)))
          (is eq :added (getf (report-disposition-recorded report) :action-taken)
              "~A: the disposition joined the existing file" policy)
          (%check-allow-step report root))))))

(define-test a-created-envrc-asks-for-direnv-allow
  "A repair that creates the catalogue .envrc in a linked worktree gives the
direnv allow step for that worktree. The disposition and every managed
declaration are already in the main worktree's .envrc, so no other write
changes a .envrc."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +third-party-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (with-linked-worktree (worktree root)
        (record-disposition root :contributing)
        (let* ((main (%envrc-file root))
               (text (ensure-managed-declarations (uiop:read-file-string main)
                                                  root)))
          (write-fixture-file root ".envrc" text))
        (let ((report (normalise-repository worktree :policy :repair)))
          (true (find :envrc (report-changed report)
                      :key (lambda (entry) (getf entry :item)))
                "precondition: the repair created the worktree's .envrc")
          (is eq :already-present
              (getf (report-disposition-recorded report) :action-taken)
              "precondition: the disposition was already recorded")
          (%check-allow-step report worktree))))))

(define-test a-kept-mode-write-holds-content-only-at-owner-bits
  "With KEEP-MODE, the temporary file a write fills is owner-only, so the
content of a #o600 file is never readable by others mid-write. The write is
made to fail while its temporary file holds content, and the file is read then."
  (let* ((dir (ensure-directories-exist
               (merge-pathnames
                (format nil "dsmr-kept-mode-~D-~D/" (sb-posix:getpid)
                        (random 100000000 (make-random-state t)))
                (uiop:temporary-directory))))
         (path (merge-pathnames "secret.txt" dir))
         (modes '()))
    (unwind-protect
         (progn
           (with-open-file (out path :direction :output :if-does-not-exist :create)
             (write-string "old" out))
           (sb-posix:chmod (uiop:native-namestring path) #o600)
           (handler-case
               (handler-bind
                   ((error (lambda (condition)
                             (declare (ignore condition))
                             (dolist (file (uiop:directory-files dir))
                               (unless (equal (uiop:native-namestring file)
                                              (uiop:native-namestring path))
                                 (push (%mode-bits file) modes))))))
                 (write-file-string-atomically
                  path (format nil "new ~C" (code-char 9731))
                  :keep-mode t :external-format :latin-1))
             (error () nil))
           (true modes "the write failed with its temporary file in place")
           (true (every (lambda (mode) (zerop (logand mode #o077))) modes)
                 "the temporary file was owner-only: ~{~O~^ ~}" modes)
           (is string= "old" (uiop:read-file-string path)
               "the file itself is untouched"))
      (uiop:delete-directory-tree dir :validate t))))

(define-test a-dry-run-names-the-envrc-lines-it-would-add
  "A dry run leaves .envrc byte-identical and names every declaration a writing
run would add."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +ours-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (let ((original (format nil "export FOO=1~%")))
        (write-fixture-file root ".envrc" original)
        (let* ((report (normalise-repository root :policy :repair
                                                  :disposition :ours
                                                  :dry-run t))
               (entry (report-envrc report)))
          (is string= original (uiop:read-file-string (%envrc-file root))
              "the dry run wrote nothing to .envrc")
          (is eq :would-update (getf entry :action-taken))
          (is equal (%managed-names) (getf entry :added)
              "every managed variable would be added"))))))

(define-test a-created-envrc-carries-the-derived-port
  "A .envrc the run creates declares SLYNK_PORT once, defaulting to the port
derived from the repository root, under either profile."
  (dolist (disposition '(:contributing :ours))
    (with-fixture-template ()
      (with-temp-git-repo (root :origin-url +third-party-origin-url+
                                :initial-file "README.md" :initial-content "x")
        (%foreign-fixture root)
        (false (probe-file (%envrc-file root)) "precondition: no .envrc")
        (normalise-repository root :policy :repair :disposition disposition)
        (let* ((text (uiop:read-file-string (%envrc-file root)))
               (port (derive-slynk-port root))
               (declared (declared-values text "SLYNK_PORT")))
          (is = 1 (length declared)
              "~(~A~): SLYNK_PORT is declared once" disposition)
          (true (search (format nil ":-~D}" port) (or (first declared) ""))
                "~(~A~): the default is the derived port ~D, found ~S"
                disposition port (first declared))
          (dolist (name (%managed-names))
            (true (declared-p text name) "~(~A~): ~A is declared"
                  disposition name)))))))

(defun %leak-lines (report)
  "Return the gitignore leak REPORT names as a list of (LINE TEXT)."
  (mapcar (lambda (entry) (list (getf entry :line) (getf entry :text)))
          (getf (report-gitignore-leak report) :lines)))

(define-test a-tracked-gitignore-leak-is-reported-line-by-line
  "Each line of a tracked .gitignore naming a pattern our tooling keeps local is
reported with its 1-based number and text, with and without a trailing slash."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +ours-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (fixture-commit-file root ".gitignore"
                           (format nil "*.fasl~%.claude/~%CLAUDE.md~%.claude~%"))
      (let ((report (normalise-repository root :disposition :ours)))
        (is equal '((2 ".claude/") (3 "CLAUDE.md") (4 ".claude"))
            (%leak-lines report))
        (false (getf (report-gitignore-leak report) :whole-file)
               "*.fasl would remain")
        (true (search ".gitignore"
                      (namestring (getf (report-gitignore-leak report) :path)))
              "the finding names the file")))))

(define-test a-gitignore-holding-only-our-patterns-is-reported-whole
  "A tracked .gitignore whose every other line is blank or a comment is reported
as whole."
  (with-fixture-template (:patterns '(".planning" ".claude/"))
    (with-temp-git-repo (root :origin-url +ours-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (fixture-commit-file root ".gitignore"
                           (format nil "# local tooling~%~%.planning~%.envrc~%"))
      (let ((report (normalise-repository root :disposition :ours)))
        (is equal '((3 ".planning") (4 ".envrc")) (%leak-lines report))
        (true (getf (report-gitignore-leak report) :whole-file)
              "nothing but comments and blank lines would remain")))))

(define-test an-untracked-gitignore-is-not-a-leak
  "An untracked .gitignore is no finding, nor is a tracked one naming none of
our patterns."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +ours-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (write-fixture-file root ".gitignore" (format nil ".claude/~%"))
      (false (report-gitignore-leak (normalise-repository root :disposition :ours))
             "an untracked .gitignore is not reported"))
    (with-temp-git-repo (root :origin-url +ours-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (fixture-commit-file root ".gitignore" (format nil "*.fasl~%/build/~%"))
      (false (report-gitignore-leak (normalise-repository root :disposition :ours))
             "a tracked .gitignore with none of our patterns is not reported"))))

(define-test the-gitignore-is-never-edited-and-head-never-moves
  "Under every disposition, in a dry run and a writing run, the leaking tracked
.gitignore is byte-identical afterwards, HEAD is unchanged, and the finding is
reported."
  (dolist (disposition '(:ours :contributing :forked))
    (dolist (dry-run '(t nil))
      (with-fixture-template ()
        (with-temp-git-repo (root :origin-url (if (eq disposition :ours)
                                                  +ours-origin-url+
                                                  +third-party-origin-url+)
                                  :initial-file "README.md" :initial-content "x")
          (%foreign-fixture root)
          (fixture-commit-file root ".gitignore"
                               (format nil "*.fasl~%.claude/~%CLAUDE.md~%"))
          (let* ((path (merge-pathnames ".gitignore" root))
                 (bytes (%octets path))
                 (head (git-head-sha root))
                 (report (normalise-repository root :policy :repair
                                                    :disposition disposition
                                                    :dry-run dry-run)))
            (is equalp bytes (%octets path)
                "~(~A~) dry-run ~A: .gitignore is byte-identical"
                disposition dry-run)
            (is equal head (git-head-sha root)
                "~(~A~) dry-run ~A: HEAD did not move" disposition dry-run)
            (is equal '((2 ".claude/") (3 "CLAUDE.md")) (%leak-lines report)
                "~(~A~) dry-run ~A: the finding is reported"
                disposition dry-run)))))))

;;; ---------------------------------------------------------------------------
;;; Runtime-local paths, and excluded paths the pattern source lacks
;;; ---------------------------------------------------------------------------

(defmacro with-exclude-record (() &body body)
  "Run BODY with the exclude record fixture as the pattern source.
Restores DSMR_EXCLUDE_RECORD and DSMR_EXCLUDE_RECORD_SECTIONS on exit."
  (let ((saved (gensym "SAVED-")))
    `(let ((,saved (list (uiop:getenv "DSMR_EXCLUDE_RECORD")
                         (uiop:getenv "DSMR_EXCLUDE_RECORD_SECTIONS"))))
       (unwind-protect
            (progn
              (setf (uiop:getenv "DSMR_EXCLUDE_RECORD")
                    (namestring (asdf:system-relative-pathname
                                 "dsmr-mcp"
                                 "tests/exclude/fixtures/exclude-record/record"))
                    (uiop:getenv "DSMR_EXCLUDE_RECORD_SECTIONS")
                    "AI/planning tooling artifacts|AI-tooling (dsmr-mcp / agent prompts)|opencode-ai-artifacts|claude-code-runtime")
              ,@body)
         (setf (uiop:getenv "DSMR_EXCLUDE_RECORD") (or (first ,saved) "")
               (uiop:getenv "DSMR_EXCLUDE_RECORD_SECTIONS")
               (or (second ,saved) ""))))))

(defun %not-in-record (report)
  "Return the sorted patterns REPORT names as absent from the pattern source."
  (sort (copy-list (getf (report-not-in-record report) :patterns)) #'string<))

(define-test the-slynk-port-file-is-excluded-locally
  "The runtime-local paths hold the Slynk port file, and a writing run under every
disposition puts it in the local exclude."
  (true (member ".dsmr-slynk.port" (runtime-local-paths) :test #'string=)
        "the runtime-local paths hold the Slynk port file")
  (dolist (disposition '(:ours :contributing :forked))
    (with-fixture-template ()
      (with-temp-git-repo (root :origin-url +third-party-origin-url+
                                :initial-file "README.md" :initial-content "x")
        (%foreign-fixture root)
        (false (%has-pattern-p root ".dsmr-slynk.port")
               "~(~A~): precondition: not yet excluded" disposition)
        (normalise-repository root :policy :repair :disposition disposition)
        (true (%has-pattern-p root ".dsmr-slynk.port")
              "~(~A~): the local exclude lists .dsmr-slynk.port" disposition)))))

(define-test excluded-paths-the-record-lacks-are-reported
  "With the record as the pattern source, a contributing run reports the gate
files and the Slynk port file as excluded but absent from the record. A run of
ours tracks the gate files, so it reports only the port file."
  (with-exclude-record ()
    (with-temp-git-repo (root :origin-url +third-party-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (let ((report (normalise-repository root :policy :repair
                                               :disposition :contributing)))
        (is equal '(".dsmr-slynk.port" ".gate-baseline.md" ".mallet.lisp"
                    "scripts/lint-lisp.sh")
            (%not-in-record report))
        (is eq :record (getf (report-not-in-record report) :source-kind))
        (true (search "exclude-record/record"
                      (namestring (getf (report-not-in-record report) :source)))
              "the entry names the record compared against")))
    (with-temp-git-repo (root :origin-url +ours-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (let ((report (normalise-repository root :policy :repair
                                               :disposition :ours)))
        (is equal '(".dsmr-slynk.port") (%not-in-record report)
            "ours tracks the gate files, so they are not reported")
        (false (member ".mallet.lisp" (%not-in-record report) :test #'string=)
               "the gate files are absent")))))

(define-test with-no-record-the-template-is-what-is-compared
  "With no record configured, the comparison is against the template, and the
finding says so."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +third-party-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (let* ((report (normalise-repository root :policy :repair
                                                :disposition :contributing))
             (finding (report-not-in-record report)))
        (is eq :template (getf finding :source-kind))
        (is equal (namestring *exclude-template-path*)
            (namestring (getf finding :source))
            "the finding names the template")
        (true (member ".envrc" (%not-in-record report) :test #'string=)
              ".envrc is excluded and absent from the fixture template")
        (true (member ".dsmr-slynk.port" (%not-in-record report) :test #'string=))
        (false (member "CLAUDE.md" (%not-in-record report) :test #'string=)
               "a pattern the template holds is not reported")))))

(define-test a-file-at-the-gate-path-that-is-not-the-gate-is-left-alone
  "FOREIGN-FILE CONTROL. An executable script of somebody else's at the gate path
is byte-identical after the repair, reported unresolved, never wired, and never
reported already correct. The current rendering without its execute bit is
replaced and made executable."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +third-party-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (let ((gate (gate-hook-path root)))
        (ensure-directories-exist gate)
        (write-fixture-file root ".git/hooks/lisp-gate"
                            (format nil "#!/bin/sh~%echo mine~%"))
        (uiop:run-program (list "chmod" "+x" (namestring gate)))
        (let* ((before (%octets gate))
               (report (normalise-repository root :policy :repair
                                                  :disposition :contributing)))
          (is equalp before (%octets gate) "the file is byte-identical")
          (true (%gate-file-entry (report-unresolved report))
                "the gate file is reported unresolved")
          (false (member :pre-commit (report-already-correct report))
                 "it is not reported already correct")
          (false (%wiring-entry (report-changed report))
                 "no wiring is written for it")
          (false (gate-hook-wired-p root) "and it is not wired"))))
    (with-temp-git-repo (root :origin-url +third-party-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (let ((gate (write-fixture-file root ".git/hooks/lisp-gate"
                                      (render-pre-commit-hook :profile :foreign))))
        (false (%executable-p gate) "precondition: the gate is not executable")
        (let ((report (normalise-repository root :policy :repair
                                                 :disposition :contributing)))
          (true (%executable-p gate) "the gate is executable after the repair")
          (is eq :replaced
              (getf (%gate-file-entry (report-changed report)) :action-taken)
              "and reported replaced"))))))

(define-test a-conflicting-gate-entry-is-reported-and-never-replaced
  "A hook.lisp-gate.command set to something else leaves the config as found and
the wiring unresolved with a reason."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +third-party-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (run-git (list "config" "--local" "hook.lisp-gate.command"
                     "echo somebody-else")
               :directory root)
      (let* ((before (%local-config-text root))
             (report (normalise-repository root :policy :repair
                                           :disposition :contributing))
             (entry (%wiring-entry (report-unresolved report))))
        (is string= before (%local-config-text root)
            "the local config is unchanged")
        (true entry "the wiring is reported unresolved")
        (is eq :not-wired (getf entry :action-taken))
        (true (getf entry :reason) "with a reason: ~S" entry)
        (false (%wiring-entry (report-changed report))
               "and not reported as a change")
        (false (gate-hook-wired-p root) "the gate is not wired"))
      (%check-never-leaked root)
      (let ((again (%check-second-run-is-quiet root)))
        (true (%wiring-entry (report-unresolved again))
              "the second run still reports the conflict")))))

(define-test a-git-without-configured-hooks-gets-no-gate-file
  "UNSUPPORTED-GIT CONTROL. Where git cannot run configured hooks, the repair
writes no gate script and no hook entry, and reports the gate unresolved with
the reason. A dry run reports the same and writes nothing."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +third-party-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (with-git-lacking-configured-hooks ()
        (false (configured-hooks-supported-p root)
               "precondition: the wrapper git cannot run configured hooks")
        (dolist (dry-run '(t nil))
          (let* ((before (%local-config-text root))
                 (report (normalise-repository root :policy :repair
                                                    :disposition :contributing
                                                    :dry-run dry-run))
                 (entry (%gate-file-entry (report-unresolved report))))
            (false (probe-file (gate-hook-path root))
                   "no gate file was written (dry-run ~A)" dry-run)
            (is string= before (%local-config-text root)
                "the local config is unchanged (dry-run ~A)" dry-run)
            (true entry "the gate is reported unresolved: ~S"
                  (report-unresolved report))
            (true (and (getf entry :reason)
                       (search "configured hooks" (getf entry :reason)))
                  "with the reason: ~S" entry)
            (false (%gate-file-entry (report-changed report))
                   "the gate is not reported as a change")
            (false (%wiring-entry (report-changed report))
                   "nor is its wiring"))))
      (%check-never-leaked root))))

(define-test a-dry-run-writes-nothing-and-still-names-what-would-change
  "The file set and the exclude are identical afterwards, and the report is not."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +third-party-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (let ((before (%snapshot root))
            (exclude-before (%exclude-patterns-in root)))
        (let ((report (normalise-repository root :policy :repair :dry-run t
                                                 :disposition :contributing)))
          (true (report-changed report)
                "the report names what would change")
          (true (every (lambda (entry)
                         (member (getf entry :action-taken)
                                 '(:would-create :would-update)))
                       (report-changed report))
                "and every entry says it would rather than did")
          (is eq :would-update (getf (report-exclude report) :action-taken)))
        (is equal before (%snapshot root)
            "not one file under the root changed")
        (is equal exclude-before (%exclude-patterns-in root)
            "and the exclude is exactly as it was")
        (false (probe-file (merge-pathnames ".mallet.lisp" root))
               "nothing was created")))))

(define-test with-no-policy-nothing-is-written-and-every-finding-comes-back
  "An unattended run resolves nothing.

Without a policy there is no outcome, because nobody chose one. The findings
come back with the decisions each of them admits, for the caller to pick from."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +third-party-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (let ((before (%snapshot root))
            (exclude-before (%exclude-patterns-in root))
            (report (normalise-repository root :disposition :contributing)))
        (is equal '() (report-changed report))
        (true (report-unresolved report)
              "every finding comes back")
        (true (every (lambda (entry) (getf entry :restarts))
                     (report-unresolved report))
              "each carrying the decisions it admits")
        (is equal before (%snapshot root)
            "and nothing was written")
        (is equal exclude-before (%exclude-patterns-in root)
            "not even the exclude")))))

;;; ---------------------------------------------------------------------------
;;; A policy that does not apply
;;; ---------------------------------------------------------------------------

(define-test a-tracked-apparatus-file-is-unresolved-and-the-run-continues
  "Our apparatus already committed in somebody else's tree admits no repair, and
one such finding must not silence the rest.

Removing the file from their index is a change to their tracked tree, which is
the same act, in the other direction, as the leak the finding reports. So the
run reports it, says what could be decided about it instead, and carries on."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +third-party-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (fixture-commit-file root "CLAUDE.md" "# committed by somebody")
      (true (member "CLAUDE.md" (git-tracked-files root) :test #'string=)
            "precondition: it really is in their index")
      (let* ((report (normalise-repository root :policy :repair
                                               :disposition :contributing))
             (leak (find-if (lambda (entry)
                              (typep (getf entry :deviation)
                                     'foreign-apparatus-tracked))
                            (report-unresolved report))))
        (true leak "the leak is reported unresolved")
        (false (member :repair (getf leak :restarts))
               "repair is not among the decisions it admits")
        (true (member :record-as-debt (getf leak :restarts))
              "and the decisions that are on offer are named")
        (true (report-changed report)
              "the remaining findings were still acted on"))
      (true (member "CLAUDE.md" (git-tracked-files root) :test #'string=)
            "the committed file is still tracked")
      (true (probe-file (merge-pathnames "CLAUDE.md" root))
            "and still present"))))

(define-test acceptance-writes-nothing-and-is-reported-separately
  "A finding judged correct as written is recorded and not acted on. The
disposition is recorded before the snapshot, so the run has nothing of its own
to record either."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +third-party-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (record-disposition root :contributing)
      (let ((before (%snapshot root))
            (report (normalise-repository root :policy :accept-as-deliberate)))
        (is eq :already-present
            (getf (report-disposition-recorded report) :action-taken))
        (true (report-accepted report)
              "the findings are recorded as accepted")
        (is equal '() (report-changed report)
            "and none of them is reported as a change")
        (is equal before (%snapshot root)
            "nothing under the root was written")))))

;;; ---------------------------------------------------------------------------
;;; The upstream a fork-then-clone never recorded
;;; ---------------------------------------------------------------------------

(define-test a-supplied-upstream-is-added-and-reads-back
  "A supplied upstream is recorded as the upstream remote, and the run reports it
like any other change. It decides nothing: the disposition is the declared one."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +ours-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (false (git-remote-url root "upstream")
             "precondition: there is no upstream")
      (let ((report (normalise-repository
                     root :policy :repair
                          :disposition :forked
                          :upstream-url +third-party-upstream-url+)))
        (is eq :forked (report-disposition report))
        (true (report-remote-added report)
              "the run reports the remote it added")
        (is eq :added (getf (report-remote-added report) :action-taken)))
      (is equal +third-party-upstream-url+ (git-remote-url root "upstream")
          "and git can read it back"))))

(defun %git-file-text (root relative)
  "Return the text of RELATIVE under ROOT's git directory, or NIL when absent."
  (let ((path (merge-pathnames relative (merge-pathnames ".git/" root))))
    (when (probe-file path) (uiop:read-file-string path))))

(define-test a-jail-refusal-comes-before-any-write
  "JAIL CONTROL. The .envrc is a symlink to a file outside the session root, a
common direnv arrangement, so a supplied answer cannot be recorded. The refusal
arrives before the upstream remote, the exclude, the gate, the hooks config or
any worktree file is written. The same run with a plain .envrc does write, so
the comparison sees writes when there are some."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +third-party-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%foreign-fixture root)
      (let* ((outside (%make-temp-directory))
             (shared (merge-pathnames "lisp.envrc" outside)))
        (unwind-protect
             (progn
               (write-fixture-file outside "lisp.envrc"
                                   (format nil "export FOO=1~%"))
               (uiop:run-program (list "ln" "-s" (namestring shared)
                                       (namestring (merge-pathnames ".envrc" root))))
               (let ((tree (%snapshot root))
                     (exclude (%git-file-text root "info/exclude"))
                     (config (%git-file-text root "config"))
                     (hooks (mapcar #'namestring
                                    (uiop:directory-files
                                     (merge-pathnames ".git/hooks/" root)))))
                 (fail (normalise-repository root :policy :repair
                                                  :disposition :contributing
                                                  :upstream-url +third-party-upstream-url+)
                       'dsmr-mcp/src/repo-classify:project-disposition-not-recordable)
                 (false (git-remote-url root "upstream") "no upstream remote was added")
                 (is equal exclude (%git-file-text root "info/exclude")
                     "the exclude is unchanged")
                 (is equal config (%git-file-text root "config")
                     "the git config is unchanged")
                 (is equal hooks (mapcar #'namestring
                                         (uiop:directory-files
                                          (merge-pathnames ".git/hooks/" root)))
                     "nothing was added under hooks/")
                 (is equal tree (%snapshot root) "the worktree is unchanged")
                 (is equal (format nil "export FOO=1~%")
                     (uiop:read-file-string shared)
                     "the shared file is unchanged"))
               (delete-file (merge-pathnames ".envrc" root))
               (let ((config (%git-file-text root "config")))
                 (normalise-repository root :policy :repair
                                            :disposition :contributing
                                            :upstream-url +third-party-upstream-url+)
                 (true (git-remote-url root "upstream")
                       "control: with a plain .envrc the same run writes")
                 (false (equal config (%git-file-text root "config"))
                        "control: the git config changed")))
          (uiop:delete-directory-tree outside :validate t
                                              :if-does-not-exist :ignore))))))

;;; ---------------------------------------------------------------------------
;;; The post-condition, asked directly
;;; ---------------------------------------------------------------------------

(define-test the-post-condition-fires-on-apparatus-that-entered-the-index
  "VERIFY-NO-TRACKED-APPARATUS answers quietly for a clean repository and
signals for one whose index gained a path of ours.

Both halves in one test. A post-condition that has only ever been asked about
clean repositories is a line of code, not a check."
  (with-fixture-template ()
    (with-temp-git-repo (root :origin-url +third-party-origin-url+
                              :initial-file "README.md" :initial-content "x")
      (%clear-ambient-ignores root)
      (is equal '() (verify-no-tracked-apparatus
                     root :foreign dsmr-mcp/src/project-shape:*shape-catalog*)
          "a repository tracking none of our apparatus is quiet")
      (fixture-commit-file root "CLAUDE.md" "# leaked")
      (fail (verify-no-tracked-apparatus
             root :foreign dsmr-mcp/src/project-shape:*shape-catalog*)
            'foreign-apparatus-tracked
            "a path of ours in the index signals")
      (is equal '() (verify-no-tracked-apparatus
                     root :foreign dsmr-mcp/src/project-shape:*shape-catalog*
                     :already-tracked '("CLAUDE.md"))
          "unless it was already there when the run started, which is theirs to
report and not ours to have caused"))))
