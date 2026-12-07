;;;; src/bus/status.lisp
;;;; SPDX-License-Identifier: AGPL-3.0-or-later
;;;;
;;;; Read-only aggregation of what can honestly be said about a coordination
;;;; bus: which broker is serving it, since when, under what parent, and against
;;;; which source.
;;;;
;;;; Three properties hold throughout this file and none of them is negotiable.
;;;;
;;;; Asking must not change the answer. Every question here has at least one
;;;; tempting implementation that mutates the thing it claims to observe, and
;;;; each of those is called out where it would otherwise be reached for. A
;;;; status read that quietly takes a lock, moves a cursor or removes a file is
;;;; worse than no status read at all, because the damage is invisible to
;;;; whoever ran it: they believed they were reading.
;;;;
;;;; Every value comes back with the check that produced it and with what that
;;;; check does NOT settle. A bare value cannot say which of those it is, and a
;;;; reader trusting a value further than the check behind it is the failure
;;;; this whole surface exists to remove. A weaker answer that states its bound
;;;; is correct; a confident wrong one is the thing that cost a peer fleet three
;;;; messages and three record edits to undo.
;;;;
;;;; Raw values only. Nothing here renders JSON and nothing here imports from
;;;; the tool layer, so the same facts are usable from a verb, from a test, and
;;;; from the image by hand. The wire shape belongs to whoever is answering a
;;;; client, and that is not this leaf's business.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (require :sb-posix))

(defpackage #:dsmr-mcp/src/bus/status
  (:use #:cl)
  (:local-nicknames (#:broker #:dsmr-mcp/src/bus/broker)
                    (#:roster #:dsmr-mcp/src/bus/roster)
                    (#:cursor #:dsmr-mcp/src/bus/cursor)
                    (#:envelope #:dsmr-mcp/src/bus/envelope)
                    (#:wal #:dsmr-mcp/src/bus/wal)
                    (#:heartbeat #:dsmr-mcp/src/bus/heartbeat)
                    (#:election #:dsmr-mcp/src/bus/election))
  (:export #:process-alive-p
           #:parent-pid
           #:broker-identity
           #:lock-holder-count
           #:rotation-armed
           #:cursor-inventory
           #:identity-visibility
           #:+default-cursor-fresh-window-seconds+))

(in-package #:dsmr-mcp/src/bus/status)

;;; ------------------------------------------------------------- a stated fact

(defun %fact (value &key establishes does-not-establish basis red-condition)
  "One reported fact: the value, the check that produced it, what that check
   does not settle, and how the value was obtained.

   A plist rather than a wire object on purpose. This leaf is read from a verb,
   from a test, and from a live image by hand, and only the first of those three
   wants JSON. The renderer at the tool boundary is where BASIS is checked
   against the closed set of ways a value can have been obtained and where a
   classification carrying no failure condition is refused; the spelling used
   here is the spelling that set expects.

   RED-CONDITION is included only when there is one to state. A measurement has
   no failure state of its own. A word chosen out of a small set does, and
   naming the condition that would flip it is what makes the word checkable by
   somebody who was not here when it was written."
  (append (list :value value
                :establishes establishes
                :does-not-establish does-not-establish
                :basis basis)
          (when red-condition (list :red-condition red-condition))))

(defun %unavailable (establishes does-not-establish red-condition
                     &key (basis "durable-record"))
  "A fact whose value could not be obtained, saying why.

   The value is the word `unavailable`, and never a zero, an empty string or a
   nil dressed up as one. Unavailable and zero are different claims: one says
   nothing was measured, the other says something was measured and came out at
   nothing. A surface that answers a missing measurement with a plausible number
   is how a reader comes to believe a figure nobody took."
  (%fact "unavailable"
         :establishes establishes
         :does-not-establish does-not-establish
         :basis basis
         :red-condition red-condition))

;;; ------------------------------------------------------ live process facts

(defun process-alive-p (pid)
  "True when a process with PID exists on this host right now.

   The cross-check without which a recorded pid means nothing. A row in the
   kernel's lock table names the process that CREATED the lock, and that row
   outlives the process whenever a child inherited the descriptor, so a pid read
   from anywhere is a claim about the past until this says otherwise. Measured
   on this machine: a lock row naming a pid that no longer existed, with the
   lock still held by the inheriting child."
  (and (integerp pid)
       (plusp pid)
       (not (null (ignore-errors (probe-file (format nil "/proc/~D" pid)))))))

(defun parent-pid (pid)
  "The parent pid the process PID reports right now, or NIL when it cannot be
   read.

   Read live from the running process rather than from any record, because the
   live value is the one that carries information. A broker outlives the process
   that spawned it, and when that process exits the broker is adopted by
   another; only the running process knows that happened, and a record written
   at start never will."
  (ignore-errors
   (with-open-file (in (format nil "/proc/~D/status" pid) :if-does-not-exist nil)
     (when in
       (loop for line = (read-line in nil nil)
             while line
             when (and (>= (length line) 5) (string= "PPid:" line :end2 5))
               do (return (parse-integer line :start 5 :junk-allowed t)))))))

;;; ------------------------------------------------------------ broker identity

(defun broker-identity (paths)
  "Who is serving the bus at PATHS, since when, under what parent, and against
   what source. Returns a plist of stated facts.

   Running comes from the election lock and from nothing else. The presence of
   an identity record is not evidence that a broker is running: the record is a
   file, it is left behind by a broker that died, and reporting it as current is
   exactly the stale-state failure this reader exists to avoid. Equally, the
   recorded pid is repeated only when a process with that pid actually exists,
   since a pid is reused after its process exits.

   A free lock has two meanings and they are reported apart. Nobody is serving
   this bus is one of them. The other is that a broker is on its way up, which
   this reader can say only when this process is the one that launched it and
   that process is still alive. Starting is a weaker claim than running and is
   labelled as such: nothing here establishes that the broker will arrive, only
   that something which might is still running.

   The image the broker booted from is reported beside the source it recorded,
   because a broker started from a prebuilt image serves whatever that image
   froze. Nothing here compares the two, which is exactly why both are stated.

   The parent is read live from the running process. The record carries the
   parent the broker had at start, and the two are reported side by side because
   a difference between them is the reparenting: the process that spawned the
   broker has exited and something else adopted it. Neither value alone shows
   that.

   A bus with no identity record at all, which is every bus that predates
   brokers recording themselves, reports running or not from the lock and
   reports each identity field as unavailable with the reason. It does not
   report zeros."
  (let* ((state (cond ((broker:broker-running-p paths) :running)
                      ((broker:broker-spawned-here-p paths) :starting)
                      (t :not-running)))
         (record (broker:read-broker-identity paths))
         (recorded-pid (broker:broker-identity-pid record))
         (live (and recorded-pid (process-alive-p recorded-pid)))
         (started (broker:broker-identity-started-at record))
         (revision (broker:broker-identity-revision record))
         (version (broker:broker-identity-version record))
         (image (broker:broker-identity-image record))
         (image-written (broker:broker-identity-image-written record)))
    (list
     :running
     (ecase state
       (:running
        (%fact "running"
               :establishes
               "a non-blocking attempt to take this bus's election lock found it already held"
               :does-not-establish
               "it does not establish which process holds the lock, nor that the holder is serving. A lock belongs to an open file description, so a child that inherited a dead broker's descriptor keeps this answering running."
               :basis "active-probe"
               :red-condition
               "the last open file description holding the election lock is closed, which happens when the broker and every process that inherited its descriptor have exited"))
       (:starting
        (%fact "starting"
               :establishes
               "this process launched a broker for this bus, that process is running now, and a non-blocking attempt to take the election lock found it free"
               :does-not-establish
               "it does not establish that the broker will take the role. One was launched, it is still alive, and it has not taken the role yet, and that is the whole of the claim. A process that comes up and never reaches the election reads exactly like one still climbing, for as long as it lives."
               :basis "passive-inference"
               :red-condition
               "the launched broker takes the election lock, which turns this into running, or that process exits without having taken it, which turns this into not-running"))
       (:not-running
        (%fact "not-running"
               :establishes
               "a non-blocking attempt to take this bus's election lock found it free and released it again immediately, and no broker this process launched for this bus is still running"
               :does-not-establish
               "it does not establish that no broker is coming. Another process may have spawned one that has not reached the election, and this reader has no way to see that; it knows only about launches of its own."
               :basis "active-probe"
               :red-condition
               "a broker takes this bus's election lock, or this process launches one")))

     :pid
     (cond
       ((null record)
        (%unavailable
         "no identity record exists on this bus, so nothing recorded which process took the broker role"
         "it does not establish that no broker is running. A bus whose broker started before brokers recorded themselves has no record and serves normally, and the running answer above is the one to read for that."
         "a broker starts on this bus and writes an identity record"))
       ((null recorded-pid)
        (%unavailable
         "an identity record exists on this bus but names no pid"
         "it does not establish that no broker is running; it establishes only that the record is incomplete."
         "a broker starts on this bus and writes a complete identity record"))
       (live
        (%fact recorded-pid
               :establishes
               "the identity record this bus's broker wrote at start names this pid, and a process with that pid exists now"
               :does-not-establish
               "it does not establish that this process is still the broker. A pid is reused once its process exits, and the record is a file that a restarted broker may not have rewritten. Agreement between this and the holder of the election lock is what would settle it, and that agreement is not asserted here."
               :basis "durable-record"))
       (t
        (%unavailable
         "an identity record names a pid, and no process with that pid exists now"
         "it does not establish that no broker is serving this bus. A broker that restarted without the record being rewritten, and a broker whose descriptor was inherited by a child that outlived it, both look exactly like this."
         "a broker starts on this bus and writes its own pid into the record")))

     :parent-pid
     (let ((parent (and live (parent-pid recorded-pid))))
       (if parent
           (%fact parent
                  :establishes
                  "the running process with this bus's recorded broker pid reports this parent pid right now"
                  :does-not-establish
                  "it does not establish that this is the process that spawned the broker. A broker whose spawning process has exited is adopted, and this then names whatever adopted it rather than anything that knows about the bus."
                  :basis "active-probe")
           (%unavailable
            "no live process with a recorded broker pid was available to ask for its parent"
            "it does not establish that the broker has no parent, only that none could be read."
            "a process with the recorded broker pid exists and its status can be read"
            :basis "active-probe")))

     :parent-pid-at-start
     (let ((at-start (broker:broker-identity-ppid-at-start record)))
       (if at-start
           (%fact at-start
                  :establishes
                  "the broker recorded this as its parent at the moment it won the role"
                  :does-not-establish
                  "it does not establish the broker's parent now. Reparenting after the spawning process exits changes the live value and never changes this one, which is the whole reason both are reported."
                  :basis "durable-record")
           (%unavailable
            "no identity record on this bus names the parent the broker had at start"
            "it does not establish that the broker had no parent, only that none was recorded."
            "a broker starts on this bus and records its parent")))

     :started-at
     (if started
         (%fact started
                :establishes
                "a broker wrote this bus's identity record at this universal time"
                :does-not-establish
                "it does not establish that a broker has been serving continuously since then. It is the time a record was written, and a broker that died an hour later leaves it unchanged."
                :basis "durable-record")
         (%unavailable
          "no identity record on this bus names a start time"
          "it does not establish that the broker started recently, or long ago; nothing was recorded either way."
          "a broker starts on this bus and records when"))

     :uptime-seconds
     (if started
         (%fact (max 0 (- (get-universal-time) started))
                :establishes
                "the difference between now and the start time in this bus's identity record"
                :does-not-establish
                "it does not establish continuous service. It is the age of a record, so a broker that died and was replaced without the record being rewritten reports the older figure and looks like the longer-lived one."
                :basis "durable-record")
         (%unavailable
          "no start time was recorded on this bus, so no age can be taken from it"
          "it does not establish that the broker started recently; an age was not computed at all."
          "a broker starts on this bus and records when"))

     :source-revision
     (if revision
         (%fact revision
                :establishes
                "the broker recorded this source revision when it started, so this is the source it loaded"
                :does-not-establish
                "it does not establish that this agrees with the current working tree. The tree moves while a broker goes on serving whatever it loaded, and a reader wanting that comparison makes it against a revision they name rather than against whatever the tree happens to hold at the moment of asking."
                :basis "durable-record"
                :red-condition
                "a broker starts from a different source and records a different revision")
         (%unavailable
          "the broker recorded no source revision, because nothing in the image it ran carries one"
          "it does not establish that the broker is serving the current working tree, and it does not establish that it is not. Nothing was recorded, so nothing can be compared. The version below names the release the image reported and says nothing about which source built it."
          "the build begins baking a revision into the image and a broker started from it records one"))

     :recorded-version
     (if version
         (%fact version
                :establishes
                "the broker's image reported this version string for itself at start"
                :does-not-establish
                "it does not establish which source the broker is serving. A version string moves once a release, while the source under it moves many times a day, so it cannot settle agreement with the working tree and must not be read as a revision."
                :basis "durable-record"
                :red-condition
                "a broker is started from an image reporting a different version")
         (%unavailable
          "no identity record on this bus names a version"
          "it does not establish anything about the source the broker is serving."
          "a broker starts on this bus and records the version its image reports"))

     :image
     (if image
         (%fact image
                :establishes
                "the broker read this path from the running process as the image it booted from, and recorded it at start"
                :does-not-establish
                "it does not establish that the image agrees with the working tree. Nothing here compares the two. A prebuilt image is frozen at the moment it was made, so a broker on one built before a source change serves the old code and reports exactly as cleanly as one built after it. A broker on the stock system image built its code from source at start and is a different case, which is why the path is reported rather than a yes or no."
                :basis "durable-record"
                :red-condition
                "a broker starts from a different image and records a different path")
         (%unavailable
          "no identity record on this bus names the image its broker booted from"
          "it does not establish that the broker is serving current code, and it does not establish that it is not. A bus whose broker started before brokers recorded their image has none, and serves normally."
          "a broker starts on this bus and records the image it booted from"))

     :image-written
     (if image-written
         (%fact image-written
                :establishes
                "the file at the recorded image path carried this write time when the broker read it at start"
                :does-not-establish
                "it does not establish how old the code in that image is. It is the time the file was written, so an image rebuilt from unchanged source reads as new, and it says nothing about which source went into it. It also describes the file as it was at start: the image may have been rebuilt underneath a broker that is still serving the copy it mapped."
                :basis "durable-record"
                :red-condition
                "a broker starts from an image file carrying a different write time")
         (%unavailable
          "no identity record on this bus names a write time for its broker's image"
          "it does not establish that the image is old, or new; nothing was recorded either way."
          "a broker starts on this bus and records when its image was written")))))

;;; ------------------------------------------------- reading the lock table
;;;
;;; How many open file descriptions hold a lock on a given file, read without
;;; taking, converting or opening a lock on that file. The kernel publishes one
;;; row per open file description, so counting rows counts holders, and two
;;; descriptors opened by a single process show up as two rows rather than one.
;;;
;;; The whole of the difficulty is correlating a row to the file. Measured on
;;; this machine, and the reason none of this is shorter:
;;;
;;;   - The inode column agrees exactly with what a stat of the file reports.
;;;   - The device column does NOT agree with the device number a stat reports,
;;;     on the filesystem the real bus roots live on. That filesystem gives each
;;;     subvolume an anonymous device number which is not the superblock device
;;;     the kernel prints, and the minor is printed in lowercase hexadecimal
;;;     besides. Encoding the stat value therefore matches nothing in
;;;     production while passing every test written against a memory filesystem.
;;;   - The pid column names the process that CREATED the lock, and the row
;;;     outlives that process whenever a child inherited the descriptor.

(defun %lock-table-rows ()
  "(values ROWS READABLE-P) for the kernel's lock table.

   The second value exists because an unreadable table and an empty one are
   different answers. Reporting the first as a count of zero would say that
   nothing holds the lock, which is the strongest possible claim, on the
   strength of having failed to look."
  (let ((rows (ignore-errors
               (with-open-file (in "/proc/locks" :if-does-not-exist nil)
                 (when in
                   (cons :read
                         (loop for line = (read-line in nil nil)
                               while line collect line)))))))
    (if rows (values (cdr rows) t) (values nil nil))))

(defun %row-tokens (line)
  "LINE split on runs of whitespace, with empty pieces dropped."
  (let ((tokens '())
        (start nil))
    (dotimes (i (length line))
      (let ((ch (char line i)))
        (if (member ch '(#\Space #\Tab))
            (when start
              (push (subseq line start i) tokens)
              (setf start nil))
            (unless start (setf start i)))))
    (when start (push (subseq line start) tokens))
    (nreverse tokens)))

(defun %classify-row (tokens)
  "(values KIND COLUMN PID) for one row of the lock table.

   KIND is :HOLDER for a row naming a held lock, :WAITER for the indented
   continuation row printed for a process blocked on one, :BLANK for nothing,
   and :UNPARSEABLE for a shape this does not recognise.

   A waiter holds nothing, so counting it would inflate the holder count and
   report a bus as busier than it is. The device and inode columns are located
   from the END of the row rather than by a fixed index, because the leading
   columns shift under those continuation rows."
  (let ((n (length tokens)))
    (cond ((zerop n) (values :blank nil nil))
          ((< n 6) (values :unparseable nil nil))
          ((string= (second tokens) "->") (values :waiter nil nil))
          (t (let ((column (nth (- n 3) tokens))
                   (pid (parse-integer (nth (- n 4) tokens) :junk-allowed t)))
               (if (and column pid (= 2 (count #\: column)))
                   (values :holder column pid)
                   (values :unparseable nil nil)))))))

(defun %calibrated-device-column (path)
  "The device column the lock table prints for files in PATH's directory, or NIL
   when it cannot be learned.

   Learned rather than computed, for the reason set out above: encoding the
   device number a stat reports is measurably wrong on the filesystem the real
   bus roots live on. So a throwaway file is created beside PATH, locked, found
   in the table by its own inode, and removed. Whatever the filesystem does with
   device numbers, the answer is the string the kernel actually prints, with no
   hexadecimal arithmetic anywhere.

   The lock is taken on the throwaway file and on nothing else. PATH itself is
   never opened here, so calibrating cannot perturb the count that is about to
   be taken on it, and the throwaway is removed on every way out including an
   error."
  (let* ((dir (uiop:pathname-directory-pathname path))
         (probe (merge-pathnames (format nil "devcal-~D" (random 100000000)) dir))
         (fd nil))
    (unwind-protect
         (ignore-errors
          (setf fd (election:open-lock probe))
          (election:lock-shared fd)
          (let ((inode (sb-posix:stat-ino (sb-posix:stat (namestring probe)))))
            (multiple-value-bind (rows readable) (%lock-table-rows)
              (when readable
                (dolist (line rows)
                  (multiple-value-bind (kind column) (%classify-row (%row-tokens line))
                    (when (eq kind :holder)
                      (let ((cut (position #\: column :from-end t)))
                        (when (and cut
                                   (eql inode (parse-integer column :start (1+ cut)
                                                                    :junk-allowed t)))
                          (return (subseq column 0 cut)))))))))))
      (when fd
        (ignore-errors (election:unlock fd))
        (ignore-errors (election:close-lock fd)))
      (ignore-errors (when (probe-file probe) (delete-file probe))))))

(defun lock-holder-count (path)
  "How many open file descriptions hold a lock on PATH right now, or NIL when
   the kernel's lock table cannot be read or cannot be correlated to this file.

   One row per open file description, so the row count IS the holder count.
   That is what the answer turns on: a lock belongs to an open file description
   rather than to a process or to a path, so two descriptors held by one process
   are two holders and are visible as two.

   PATH is stat'ed afresh on every call and its inode is never cached across
   calls. A file deleted and recreated gets a new inode, and a cached one would
   go on counting for a file that no longer exists, silently.

   A row this does not recognise abandons the whole count rather than being
   skipped: a count taken from a table whose shape has changed underneath is
   worth less than no count at all, and a caller that meets NIL falls back to an
   answer that says it is the weaker one."
  (let ((inode (ignore-errors (sb-posix:stat-ino (sb-posix:stat (namestring path))))))
    (when inode
      (multiple-value-bind (rows readable) (%lock-table-rows)
        (when readable
          (let ((device (%calibrated-device-column path)))
            (when device
              (let ((wanted (format nil "~A:~D" device inode))
                    (holders 0))
                (dolist (line rows holders)
                  (multiple-value-bind (kind column) (%classify-row (%row-tokens line))
                    (case kind
                      (:holder (when (string= column wanted) (incf holders)))
                      (:unparseable (return nil))
                      (t nil))))))))))))

(defun rotation-armed (paths)
  "Whether a member leaving the bus at PATHS right now would seal the log.
   Returns one stated fact, with the number of holders it counted alongside it.

   The log rotates when the LAST member leaves cleanly, so the question is
   whether exactly one open file description still holds the membership lock.
   It is reported as a condition with its basis attached, never left to be
   worked out from a member count by whoever is reading, because that
   reconstruction is where a quiet bus was once relayed to a peer fleet as an
   operational hazard.

   Two things that look like the right implementation are wrong, and both are
   worth stating because a maintainer will reach for them.

   The upgrade-to-exclusive test in the election leaf must never be called from
   here. It is the primitive the clean-shutdown path itself uses, so it looks
   exactly like the answer, and it is: on success it converts the caller's own
   shared lock to an exclusive one, and there is no downgrade anywhere in this
   tree. The reader silently becomes the exclusive holder and every subsequent
   join blocks, invisibly to whoever ran it, because they believed they were
   reading. Nothing in this function's call path touches it.

   Opening a fresh descriptor on the membership file just to test the lock is
   wrong differently. A lock belongs to an open file description, not to a
   process and not to a path, so a new descriptor taken inside a process that
   already holds one collides with its own and answers `not last` for ever,
   whatever the real membership is.

   Where the kernel's lock table cannot answer, the advisory roster does, and
   says so in its own terms. Where neither can, the answer is unknown with the
   reason. Defaulting to armed or to not armed would both be claims, and one of
   them is the claim this field exists to stop being made."
  (let* ((members (broker:bus-paths-members paths))
         (holders (lock-holder-count members)))
    (if holders
        (append
         (%fact (if (= holders 1) "armed" "not-armed")
                :establishes
                (format nil "the kernel's lock table lists ~D open file description~:P holding a lock on this bus's membership file at this instant, and the log is sealed by the last member out"
                        holders)
                :does-not-establish
                "it does not establish that the count still holds a moment later, since a member may join or leave between this read and anything done about it, and it says nothing about whether those holders are healthy, only that they exist. It settles nothing at all about a bus on another host."
                :basis "active-probe"
                :red-condition
                "the holder count moves off one: another member joining makes this not armed, and the departure of every member but one makes it armed")
         (list :holders holders))
        (let* ((entries (ignore-errors
                         (roster:members (broker:bus-paths-roster-dir paths))))
               (enrolled (count-if (lambda (e) (eq (roster:entry-status e) :enrolled))
                                   entries)))
          (append
           (if (plusp enrolled)
               (%fact (if (= enrolled 1) "armed" "not-armed")
                      :establishes
                      (format nil "the kernel's lock table could not be read or could not be correlated to this bus's membership file, so the answer comes from the advisory roster, which records ~D enrolled agent~:P"
                              enrolled)
                      :does-not-establish
                      "it does not establish that any enrolled agent holds the membership lock, nor that a lock holder is enrolled. The roster is an unenforced record of what agents declared: one that went away without saying so still holds its lock and is counted here as present, and one that joined without ever taking the lock is counted too. This is a materially weaker answer than a count taken from the kernel and is not a substitute for it."
                      :basis "roster-advisory"
                      :red-condition
                      "an agent enrols or is disenrolled, which moves this count with nothing having happened to any lock")
               (%fact "unknown"
                      :establishes
                      "neither mechanism could answer: the kernel's lock table was unreadable or could not be correlated to this bus's membership file, and the advisory roster records no enrolled agent to count instead"
                      :does-not-establish
                      "it does not establish that rotation is armed, and it does not establish that it is not. Both of those are claims, and one of them is the claim that turned a quiet bus into a reported hazard."
                      :basis "passive-inference"
                      :red-condition
                      "the kernel's lock table becomes readable and correlatable, or an agent enrols on this bus"))
           (list :holders nil))))))

;;; ------------------------------------------------- who holds what, and who reads
;;;
;;; Three records describe the participants on a bus and none of them is
;;; authoritative. The roster says who declared themselves. The cursors say what
;;; positions exist. The watch beats say something wrote recently. Read
;;; carefully together they show a great deal; read as a liveness check any one
;;; of them is wrong, and the ways each is wrong are stated beside the answers
;;; rather than left for a reader to discover.

(defconstant +default-cursor-fresh-window-seconds+ 300
  "How recently a cursor must have been written to count as advancing.

   Far wider than the watch heartbeat's window, and for a different reason. A
   beat is rewritten every poll whatever the traffic, so its freshness is about
   the watcher. A cursor moves only when a message is delivered, so on a quiet
   bus every cursor goes stale while every reader is perfectly healthy. The
   width is what keeps this from reading as a liveness check; the stated bound
   is what keeps it from being used as one.")

(defun cursor-inventory (paths)
  "Every cursor on the bus at PATHS: what each one holds, whether it is
   stranded and how, how old it is, and whether its identity is ephemeral or
   stable. Returns the rows under a stated fact, with counts beside them.

   The counts are returned rather than left to be taken from the list, because
   unreaped accumulation is the thing worth seeing and nobody notices the length
   of a list they did not print. One cursor is written per subagent session, so
   a directory that has grown into the hundreds is the ordinary way this shows.

   Whether an identity is ephemeral is decided by the predicate the cursor sweep
   itself decides eligibility with, and by no other rule. If this surface and
   that sweep ever came to disagree about the word, both would be untrustworthy
   and neither failure would be visible.

   The head and the log's generation are read once and passed to every row. They
   are properties of the log rather than of any cursor, and reading them per
   cursor costs a full pass over the log each time: on the largest live bus that
   is the difference between an answer and a quarter of a minute of waiting.

   Every file in the cursor directory is listed, including one that does not
   look like a cursor. A stray file there is worth seeing rather than filtering
   away, since something put it there."
  (let* ((dir (broker:bus-paths-cursors-dir paths))
         (log (broker:bus-paths-wal paths))
         (files (or (ignore-errors (uiop:directory-files dir)) '()))
         (head (ignore-errors (wal:scan log)))
         (generation (ignore-errors (wal:generation log)))
         (now (get-universal-time))
         (rows '()))
    (dolist (file files)
      (let* ((name (file-namestring file))
             (sub (cursor:make-subscriber name log file))
             (written (ignore-errors (file-write-date file))))
        (multiple-value-bind (position log-head recorded current)
            (if head
                (handler-case
                    (cursor:cursor-and-head sub :head head :log-generation generation)
                  (error () (values nil head nil generation)))
                (values (ignore-errors (cursor:cursor-value sub)) head nil generation))
          (push (list :name name
                      :ephemeral (broker:ephemeral-cursor-name-p name)
                      :cursor position
                      :head log-head
                      :recorded-generation recorded
                      :log-generation current
                      :stranded-reason
                      (when head
                        (ignore-errors
                         (cursor:stranded-reason sub :head head
                                                     :log-generation generation)))
                      :age-seconds (and written (- now written)))
                rows))))
    (setf rows (nreverse rows))
    (list
     :count
     (%fact (length rows)
            :establishes
            "how many files exist in this bus's cursor directory right now"
            :does-not-establish
            "it does not establish how many participants are reading. A cursor outlives the session that wrote it, so this counts positions on record and not agents at work."
            :basis "durable-record")
     :ephemeral-count
     (%fact (count-if (lambda (row) (getf row :ephemeral)) rows)
            :establishes
            "how many of those files carry the auto-generated per-process name shape, decided by the same predicate the cursor sweep uses"
            :does-not-establish
            "it does not establish how many are eligible to be swept away. Eligibility also requires the file to be old, and dropping that condition would take a live subagent's position the moment a broker restarted."
            :basis "durable-record")
     :stranded-count
     (%fact (count-if (lambda (row) (getf row :stranded-reason)) rows)
            :establishes
            "how many of those positions cannot be positions in the log as it now stands, either because they name a record past its end or because they were taken against a log that has since been replaced"
            :does-not-establish
            "it does not establish that the rest are sound. A cursor written before generations were recorded names no generation at all, so it cannot be found mismatched, and on a bus whose cursors all predate that this count reports the absence of evidence rather than the absence of the fault."
            :basis "durable-record")
     :cursors
     (%fact rows
            :establishes
            "for each file in this bus's cursor directory: the position it holds, the log head and generation it was compared against, why it is stranded if it is, how long since it was last written, and whether its name is ephemeral or stable"
            :does-not-establish
            "a row does not establish that the identity it is named for is running, or that the position was written by that identity. A cursor file is a durable position and nothing else, and the two live buses this was read on hold hundreds of them whose sessions ended long ago."
            :basis "durable-record"))))

(defun %watched-identities (entries files)
  "The identities whose watch beat is worth reading, from roster ENTRIES and
   cursor FILES together, deduplicated and sorted.

   Two records because neither alone covers the bus. The roster names an agent
   listed ahead of its first connect and one that has since left, so it is the
   only record of an identity that never took a position. A cursor file appears
   the moment a participant subscribes, so it is the only record on a bus whose
   fleet armed and went to work without anybody writing a roster, which is an
   ordinary convention and not a misconfiguration. Asking the roster alone there
   returns nothing, and nothing is byte-identical to every participant being
   dead: the one answer an operator acts on.

   Ephemeral cursor names are left out. There is one per subagent session and
   they outnumber a fleet's own names by a wide margin, so including them buries
   the identities the question was about.

   Sorted so the list does not churn between two reads of an unchanged bus, which
   is what lets a difference between them mean something."
  (let ((ids '()))
    (dolist (entry entries)
      (let ((id (roster:entry-id entry)))
        (when (stringp id) (push id ids))))
    (dolist (file files)
      (let ((name (file-namestring file)))
        (unless (broker:ephemeral-cursor-name-p name)
          (let ((id (envelope:decode-id name)))
            (when (stringp id) (push id ids))))))
    (sort (remove-duplicates ids :test #'string=) #'string<)))

(defun %armed-on-log (recorded log)
  "Whether the log RECORDED in a beat is LOG: :YES when the two name the same
   file, :NO when they differ, :UNKNOWN when RECORDED is not a string. Files
   that exist are compared by truename, so two spellings of one path agree;
   otherwise the native namestrings are compared. Never signals."
  (if (not (stringp recorded))
      :unknown
      (or (ignore-errors
           (let* ((mine (uiop:parse-native-namestring recorded))
                  (a (probe-file mine))
                  (b (probe-file log)))
             (if (if (and a b)
                     (equal (uiop:native-namestring a) (uiop:native-namestring b))
                     (string= (uiop:native-namestring mine)
                              (uiop:native-namestring log)))
                 :yes
                 :no)))
          :unknown)))

(defun %hearing-facts (id bus watch-dir)
  "What else bears on whether the watcher for ID on BUS can be heard, as a
   plist: :PARKED, true while its park marker exists; :DEAF, the epoch its
   deafness marker records, :UNKNOWN for a marker that cannot be read, or NIL
   with none; and :SERVER, :PRESENT while a server hello for ID names a running
   process and :ABSENT otherwise. The hello is read as the watcher's
   --check-live reads it (HEARTBEAT:LIVE-SERVER-HELLO-P, with WATCH-DIR as the
   per-bus location), so a zombie counts as exited. The markers are read at the
   paths the watcher writes them to. Never signals."
  (let* ((parked (ignore-errors
                  (probe-file (heartbeat:watcher-state-path bus id "parked"))))
         (deaf (ignore-errors (heartbeat:watcher-state-path bus id "deaf")))
         (server (ignore-errors
                  (heartbeat:live-server-hello-p id :legacy-dir watch-dir))))
    (list :parked (and parked t)
          :deaf (and deaf (ignore-errors (probe-file deaf))
                     (heartbeat:marker-since deaf))
          :server (if server :present :absent))))

(defun identity-visibility (paths &key
                                    bus
                                    (watch-dir (merge-pathnames
                                                "watch/" (broker:bus-paths-root paths)))
                                    (fresh-window-seconds
                                     +default-cursor-fresh-window-seconds+))
  "Who is enrolled on the bus at PATHS, who holds a cursor without being
   enrolled, and what the watch beats say. Returns three stated facts.

   For each enrolled identity: whether it has a cursor, how recently that cursor
   was written, and whether it recorded leaving. For each cursor with no roster
   entry: whether the name is an auto-generated per-process one, which is
   ordinary, or a stable name reading with no enrollment, which is the shape of
   a participant working under a borrowed identity and is invisible today while
   it is happening.

   WATCH-DIR defaults to the watch directory under this bus's own root. A caller
   that knows the bus by name should pass the watch directory that leaf derives
   for that name, rather than relying on the default agreeing with it. BUS
   names the bus the park and deafness markers are read for, NIL for the
   unnamed bus.

   Three bounds hold over everything returned here and are attached to the facts
   they belong to, because each has been trusted further than it goes:

   The roster is advisory and unenforced. An entry establishes that an identity
   declared itself once, not that any process exists now.

   A cursor's freshness establishes that something advanced that cursor. It does
   not establish that the intended agent did, and an identity being read under by
   the wrong process is precisely the case the unenrolled list exists to make
   visible, so nothing here may claim to have ruled it out.

   A watch beat establishes that a watcher wrote a file recently, and records
   the log it reads. It does not establish that anything follows what the
   watcher writes, and it cannot detect a missing recycle interval at all. Each
   beat row therefore carries the log, whether it is this bus's own, the park
   and deafness markers, and whether a server hello names a running process,
   so the beat is never the only fact about an identity."
  (let* ((entries (or (ignore-errors (roster:members (broker:bus-paths-roster-dir paths)))
                      '()))
         (files (or (ignore-errors
                     (uiop:directory-files (broker:bus-paths-cursors-dir paths)))
                    '()))
         (now (get-universal-time))
         (claimed '())
         (members '()))
    (dolist (entry entries)
      (let* ((id (roster:entry-id entry))
             (name (and (stringp id)
                        (file-namestring (broker:cursor-path-for paths id))))
             (file (and name (find name files :key #'file-namestring :test #'string=)))
             (written (and file (ignore-errors (file-write-date file))))
             (age (and written (- now written))))
        (when name (push name claimed))
        (push (list :id id
                    :status (roster:entry-status entry)
                    :departed-at (roster:entry-departed-at entry)
                    :cursor-name name
                    :has-cursor (and file t)
                    :ephemeral (and name (broker:ephemeral-cursor-name-p name))
                    :cursor-age-seconds age
                    :cursor-advanced-recently (and age (<= age fresh-window-seconds)))
              members)))
    (let ((members (nreverse members))
          (unenrolled
            (loop for file in files
                  for name = (file-namestring file)
                  unless (member name claimed :test #'string=)
                    collect (list :name name
                                  :kind (if (broker:ephemeral-cursor-name-p name)
                                            "ephemeral"
                                            "stable-without-enrollment"))))
          (beats
            (loop for id in (%watched-identities entries files)
                  collect (let ((beat-path (heartbeat:beat-path id watch-dir)))
                            (multiple-value-bind (status age pid)
                                (heartbeat:beat-liveness
                                 beat-path heartbeat:+default-live-window-seconds+)
                              (let ((wal (and (not (eq status :dead))
                                              (getf (heartbeat:read-beat beat-path)
                                                    :wal))))
                                (list* :id id :status status
                                       :age-seconds age :pid pid
                                       :wal (and (stringp wal) wal)
                                       :armed-on-this-bus
                                       (%armed-on-log
                                        wal (broker:bus-paths-wal paths))
                                       (%hearing-facts id bus watch-dir))))))))
      (list
       :members
       (%fact members
              :establishes
              "every identity this bus's roster records, with whether a cursor exists for it, how long since that cursor was written, and whether it recorded leaving"
              :does-not-establish
              "it does not establish that any of these identities is running. The roster is advisory and unenforced, so an entry says an identity declared itself and nothing more, and a departed entry keeps its cursor. Nor does a recently written cursor establish that the identity it is named for wrote it: it establishes only that something did."
              :basis "roster-advisory")
       :unenrolled
       (%fact unenrolled
              :establishes
              "every cursor on this bus with no roster entry, separated into the auto-generated per-process names and the stable names"
              :does-not-establish
              "a stable name here does not establish that anybody is working under a borrowed identity. It establishes that a stable name holds a position on a bus that never enrolled it, which is the shape that case takes and also the shape left behind by an identity that was never enrolled in the first place. Distinguishing the two takes a person, and this makes the question askable rather than answering it."
              :basis "durable-record"
              :red-condition
              "a stable name appears in this list, or one already here starts advancing")
       :watch-beat
       (%fact beats
              :establishes
              "for every identity this bus holds a record of, which is its roster's entries together with the stable cursor holders, whether a watch heartbeat file exists for it under this bus's watch directory, how old it is and which log it records, whether the identity is parked or marked deaf, and whether a server hello for it names a running process. Both records are read because neither alone covers the bus: a fleet may arm its watches and go to work without anybody writing a roster, which is an ordinary convention, and asking the roster alone there returns nothing while an empty answer is byte-identical to every participant being dead. Cursors carrying an auto-generated ephemeral name are left out, so this list is shorter than the cursor inventory by that many: there is one per subagent session, and they would bury the names the question was about"
              :does-not-establish
              "it does not establish that anything is following what the watcher writes. The beat sits under this bus's watch directory whichever log the watcher reads, so each row names that log and whether it is this bus's own, or unknown for a beat that does not record it. A live watcher armed on this bus, unparked and not marked deaf can still go unheard; only the reader count --check-live reports answers that. The beat also cannot detect a missing recycle interval, so a watch that has gone silently deaf can go on beating. The server field says only that a process holding the hello is running, not that its session has loaded its tools. A live beat is therefore weaker evidence than it reads as, and a dead one is the stronger of the two answers."
              :basis "durable-record")))))
