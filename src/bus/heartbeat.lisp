;;;; src/bus/heartbeat.lisp
;;;; SPDX-License-Identifier: AGPL-3.0-or-later
;;;;
;;;; The watcher heartbeat: how a running bus watch advertises that it is still
;;;; listening, and how a probe reads that advertisement back.
;;;;
;;;; A watch that has gone silently deaf looks, from outside, exactly like one
;;;; still doing its job: exit-on-event exits 0 after it fires, byte for byte the
;;;; same exit as a watch that never fired at all, so a dead watch and a live one
;;;; are indistinguishable from their exit alone. The heartbeat closes that gap.
;;;; While the watch runs it rewrites a small file once per poll; that file's
;;;; MTIME is the liveness signal — a live watch keeps it within one poll of now,
;;;; a dead one lets it age without bound. On any clean exit (fire, recycle, or
;;;; error) the file is removed, so an absent beat reads as "not running" rather
;;;; than "stale". Liveness reads the mtime alone; a status report reads the pid
;;;; and the log the watch follows from the contents. A beat that cannot be
;;;; written is dropped rather than allowed to take the watch down.
;;;;
;;;; The server hello is the beat's counterpart: each MCP server writes one for
;;;; its identity when it comes up, so a probe can tell a watcher with a server
;;;; behind it from one without. There is one hello per server process, under
;;;; the state home, so it answers the probe on every bus.
;;;;
;;;; This is a leaf. It uses #:cl and the ZeroMQ-free envelope, selector,
;;;; inert-read and host-file leaves, and nothing else. The standalone watcher
;;;; binary WRITES the beat and the MCP core READS it, so the two must agree on
;;;; the filename and format byte for byte: one implementation shared between
;;;; writer and reader is what keeps them from drifting. Pulling the ZeroMQ
;;;; transport in here would break the watcher, which deliberately links no
;;;; libzmq.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (require :sb-posix))

(defpackage #:dsmr-mcp/src/bus/heartbeat
  (:use #:cl)
  (:local-nicknames (#:envelope #:dsmr-mcp/src/bus/envelope)
                    (#:selector #:dsmr-mcp/src/bus/selector)
                    (#:inert-read #:dsmr-mcp/src/bus/inert-read)
                    (#:hostfiles #:dsmr-mcp/src/bus/hostfiles))
  (:export #:default-watch-dir
           #:beat-path
           #:write-beat
           #:remove-beat
           #:beat-status
           #:beat-liveness
           #:read-beat
           #:watch-self-id
           #:hello-path
           #:write-hello
           #:read-hello
           #:remove-hello
           #:server-hello-dir
           #:server-hello-path
           #:server-hello-files
           #:live-server-hello-p
           #:remove-dead-server-hellos
           #:hello-live-p
           #:pid-alive-p
           #:watcher-state-path
           #:lock-holder
           #:pid-file-contents
           #:looks-like-watcher-p
           #:live-detached-pid
           #:recorded-id-matches-p
           #:legacy-detach-stem
           #:resolve-detach-stem
           #:marker-since
           #:+default-live-window-seconds+))

(in-package #:dsmr-mcp/src/bus/heartbeat)

(defconstant +default-live-window-seconds+ 5
  "How fresh a heartbeat must be, in seconds, to count as live. A live watch
   refreshes its beat every poll, so this need only exceed the poll interval with
   some slack. The single source of truth for the freshness window: the watcher's
   --check-live default and the MCP core's own liveness read both take it from
   here, so the writer's cadence and every reader's window can never drift apart.")

(defun default-watch-dir (&optional bus)
  "The watcher-heartbeat directory: watch/ under the state root for BUS, or
   under the unnamed root when BUS is nil.

   The root comes from the shared selector leaf, which imports nothing beyond cl
   and uiop. That is what keeps the watcher binary free of the ZeroMQ transport,
   so a sister repo needs no libzmq to arm a watch."
  (merge-pathnames "watch/" (selector:bus-root bus)))

(defun beat-path (self-id watch-dir)
  "The heartbeat file for SELF-ID under WATCH-DIR. Keyed on the SAME encoded id
   the cursor path uses, so the name a running watch writes and the name a
   --check-live probe (or the MCP core's liveness read) reads are identical byte
   for byte."
  (merge-pathnames (concatenate 'string (envelope:encode-id self-id) ".beat")
                   (uiop:ensure-directory-pathname watch-dir)))

(defun write-beat (path &key mode baseline poll-ms wal bus)
  "Refresh the heartbeat at PATH: rewrite it with a single readable diagnostic
   plist and let its MTIME advance. Called at the top of every poll, so a live
   watch keeps the file within one poll interval of now.

   WAL is the write-ahead log the watch reads, recorded as its native namestring
   under :WAL, and BUS the bus it resolved, recorded under :BUS with `default`
   for the unnamed bus. Both are written only when WAL is given; a beat without
   them reads as one whose log is unknown. The beat's path follows the resolved
   bus while an explicit --wal may name another bus's log, so only these fields
   say which log the watch is following.

   Wrapped in IGNORE-ERRORS deliberately: a beat-write failure, a full disk or a
   vanished directory, must never take the watcher down, and must never leak a
   line onto *standard-output*, where it would be read as a wake signal. A
   dropped beat costs one poll of liveness resolution; an unhandled error would
   cost the watch."
  (ignore-errors
   (ensure-directories-exist path)
   (with-open-file (out path :direction :output
                             :if-exists :supersede
                             :if-does-not-exist :create)
     ;; Not readably: a non-simple string would print as #A syntax, which the
     ;; state-file reader refuses.
     (with-standard-io-syntax
       (setf *print-readably* nil)
       (prin1 (list* :pid (sb-posix:getpid)
                     :mode mode
                     :baseline baseline
                     :poll-ms poll-ms
                     (and wal
                          (list :wal (coerce (uiop:native-namestring wal)
                                             'simple-string)
                                :bus (coerce (or bus "default")
                                             'simple-string))))
              out))))
  (values))

(defun remove-beat (path)
  "Remove the heartbeat at PATH if present. Called on every clean exit so an
   absent beat reads as `not running` rather than `stale`. Best-effort: a
   failure to unlink is never worth signalling over."
  (ignore-errors (when (probe-file path) (delete-file path))))

(defun beat-status (age-seconds window-seconds)
  "The liveness verdict for a beat AGE-SECONDS old measured against
   WINDOW-SECONDS: :LIVE when at or within the window, :STALE when past it.
   Factored out of BEAT-LIVENESS so the threshold is unit-testable directly,
   without arranging a file of a controlled age."
  (if (<= age-seconds window-seconds) :live :stale))

(defun beat-liveness (path window-seconds)
  "Read the heartbeat at PATH and classify it. Returns (VALUES STATUS AGE PID):

     :DEAD  — no file, or nothing readable there (AGE and PID both NIL)
     :LIVE  — the beat is at most WINDOW-SECONDS old
     :STALE — the beat is older than that

   Age is (now - file-write-date) in whole seconds, matching FILE-WRITE-DATE's
   one-second resolution: a live watch refreshes every poll so its beat is about
   a second old at most, a dead one grows without bound, and the window separates
   the two with room to spare. PID is read best-effort from the file's plist for
   the diagnostic line; a beat present but unreadable as a plist still counts by
   its age, just without a pid to name."
  (let ((mtime (ignore-errors (file-write-date path))))
    (if (null mtime)
        (values :dead nil nil)
        (let ((age (- (get-universal-time) mtime))
              (pid (ignore-errors
                    (getf (first (inert-read:read-state-file path)) :pid))))
          (values (beat-status age window-seconds) age pid)))))

(defun read-beat (path)
  "The plist of the heartbeat at PATH, or NIL when the file is absent, cannot be
   read, or holds anything but a plist. Never signals. A beat written before
   :WAL and :BUS were recorded reads without them."
  (ignore-errors
   (let ((datum (first (inert-read:read-state-file path))))
     (and (consp datum)
          (evenp (length datum))
          datum))))

;;; The server hello: a file each MCP server writes for its identity when it
;;; comes up addressable, so a probe can tell a live watcher with a server behind
;;; it from one whose session never loaded its verbs.

(defun watch-self-id (namespace name)
  "The bus id a watcher keys its files on for agent NAME in NAMESPACE: the
   <namespace>/<name> id with doubled and trailing separators removed. The
   watcher resolves --agent and --namespace through this, and the MCP server
   names its hello with it, so both name the same files."
  (hostfiles:normalise-agent-id (envelope:agent-id namespace :name name)))

(defun hello-path (self-id watch-dir)
  "The per-bus hello file for SELF-ID under WATCH-DIR: the encoded id with a
   .hello suffix, beside the beat BEAT-PATH names for the same id. Servers
   older than SERVER-HELLO-PATH write here; LIVE-SERVER-HELLO-P still reads it
   so their sessions do not read as having no verbs."
  (merge-pathnames (concatenate 'string (envelope:encode-id self-id) ".hello")
                   (uiop:ensure-directory-pathname watch-dir)))

(defun write-hello (path &key bus agent)
  "Write the server hello at PATH, a plist of:
   - :PID, this process;
   - :START-TIME, its PROCESS-START-TIME, NIL without /proc;
   - :BUS;
   - :AGENT;
   - :WRITTEN, the universal time.
   Returns T when written, NIL otherwise.

   The plist goes to a temporary file in the same directory, which is then
   renamed over PATH, so a reader gets the old hello or the new one and never a
   partial file. Never signals: a hello that cannot be written must not stop the
   server."
  (let ((temp (make-pathname :name (format nil "~A.~D" (pathname-name path)
                                           (sb-posix:getpid))
                             :type "tmp"
                             :defaults path)))
    (or (ignore-errors
         (ensure-directories-exist path)
         (with-open-file (out temp :direction :output
                                   :if-exists :supersede
                                   :if-does-not-exist :create)
           ;; Not readably: a non-simple string would print as #A syntax,
           ;; which the state-file reader refuses.
           (with-standard-io-syntax
             (setf *print-readably* nil)
             (prin1 (list :pid (sb-posix:getpid)
                          :start-time (process-start-time (sb-posix:getpid))
                          :bus bus
                          :agent agent
                          :written (get-universal-time))
                    out)))
         (sb-posix:rename (sb-ext:native-namestring temp)
                          (sb-ext:native-namestring path))
         t)
        (progn (ignore-errors (when (probe-file temp) (delete-file temp)))
               nil))))

(defun read-hello (path)
  "The plist of the server hello at PATH, or NIL when the file is absent, cannot
   be read, or holds anything but a plist. Never signals. The pid in it may name
   a server that has since exited, or a later process that took its pid: a
   crash leaves the file behind, so a reader checks it with HELLO-LIVE-P."
  (ignore-errors
   (let ((datum (first (inert-read:read-state-file path))))
     (and (consp datum)
          (evenp (length datum))
          (integerp (getf datum :pid))
          datum))))

(defun remove-hello (path)
  "Remove the server hello at PATH if present. Never signals."
  (ignore-errors (when (probe-file path) (delete-file path)))
  (values))

(defun pid-alive-p (pid)
  "True when PID is a positive integer naming a process that exists and is not
   a zombie. A process owned by another user counts: it exists."
  (and (integerp pid)
       (plusp pid)
       (handler-case (progn (sb-posix:kill pid 0) t)
         (sb-posix:syscall-error (e)
           (/= (sb-posix:syscall-errno e) sb-posix:esrch)))
       (let ((stat (ignore-errors
                    (uiop:read-file-string (format nil "/proc/~D/stat" pid)))))
         ;; The state letter follows the parenthesized command name.
         (not (and stat
                   (let ((close (position #\) stat :from-end t)))
                     (and close
                          (< (+ close 2) (length stat))
                          (char= (char stat (+ close 2)) #\Z))))))))

(defun process-start-time (pid)
  "The start time of process PID in clock ticks after boot: field 22 of
   /proc/PID/stat. NIL when it cannot be read, as for an exited process or on
   a host without /proc. Never signals."
  (ignore-errors
   (let* ((stat (uiop:read-file-string (format nil "/proc/~D/stat" pid)))
          ;; Fields restart after the parenthesized command name, which may
          ;; itself hold spaces; field 3 is the first one after it.
          (close (position #\) stat :from-end t))
          (fields (uiop:split-string (string-trim '(#\Space #\Newline)
                                                  (subseq stat (1+ close)))
                                     :separator " ")))
     (values (parse-integer (nth 19 fields))))))

(defun %boot-time ()
  "The btime line of /proc/stat: the boot time in seconds after the Unix
   epoch, or NIL. Never signals."
  (ignore-errors
   (with-open-file (in "/proc/stat")
     (loop for line = (read-line in nil)
           while line
           when (uiop:string-prefix-p "btime " line)
             return (values (parse-integer line :start 6))))))

(defun %clock-ticks-per-second ()
  "sysconf(_SC_CLK_TCK), the unit of PROCESS-START-TIME, or NIL when
   unavailable. 2 is the Linux number of _SC_CLK_TCK; this is consulted only
   where /proc exists."
  (ignore-errors
   (let ((ticks (sb-alien:alien-funcall
                 (sb-alien:extern-alien "sysconf"
                                        (function sb-alien:long sb-alien:int))
                 2)))
     (and (plusp ticks) ticks))))

(defconstant +hello-written-slack-seconds+ 5
  "How far after :WRITTEN a process may appear to have started and still count
   as the writer of a hello that records no :START-TIME. Covers the boot time's
   whole-second rounding and clock adjustment since boot.")

(defun %process-start-universal-time (pid)
  "When process PID started, as a universal time, or NIL when it cannot be
   worked out. Never signals."
  (let ((ticks (process-start-time pid))
        (boot (%boot-time))
        (per-second (%clock-ticks-per-second)))
    (and ticks boot per-second
         (+ boot (floor ticks per-second)
            (encode-universal-time 0 0 0 1 1 1970 0)))))

(defun hello-live-p (hello)
  "True when HELLO, a plist from READ-HELLO, names the running server that
   wrote it. Its :PID must pass PID-ALIVE-P (exists, not a zombie) and be the
   process that wrote it:
   - with :START-TIME recorded, PROCESS-START-TIME of the pid must equal it;
   - with none recorded (the shape older servers write), the pid must have
     started no later than :WRITTEN, give or take
     +HELLO-WRITTEN-SLACK-SECONDS+.
   Where /proc cannot be read, only PID-ALIVE-P applies, so a pid reused by
   another process reads as live there. Never signals."
  (ignore-errors
   (let ((pid (getf hello :pid)))
     (and (pid-alive-p pid)
          (cond ((null (process-start-time (sb-posix:getpid))) t)
                ((getf hello :start-time)
                 (eql (getf hello :start-time) (process-start-time pid)))
                (t
                 (let ((started (%process-start-universal-time pid))
                       (written (getf hello :written)))
                   (and started
                        (integerp written)
                        (<= started (+ written +hello-written-slack-seconds+))))))
          t))))

(defun server-hello-dir ()
  "Where MCP servers keep their hellos: dsmr-mcp/hello/ under the state home.
   One directory for every bus, so a hello answers the probe on any bus the
   session joins."
  (merge-pathnames "dsmr-mcp/hello/" (hostfiles:state-home)))

(defun server-hello-path (self-id &optional (pid (sb-posix:getpid)))
  "The hello file of the MCP server with PID for SELF-ID:
   <encoded-id>.<pid>.hello in SERVER-HELLO-DIR, built from a native namestring
   so nothing in the id can be read as a wildcard. One file per server process,
   so a server removes only its own on exit."
  (uiop:parse-native-namestring
   (format nil "~A~A.~D.hello"
           (uiop:native-namestring (server-hello-dir))
           (envelope:encode-id self-id)
           pid)))

(defun server-hello-files (self-id)
  "The per-process hello files for SELF-ID in SERVER-HELLO-DIR. A file counts
   only when its name is exactly the encoded id, a dot, decimal digits and
   .hello, so an id whose encoding extends this one's matches nothing here.
   Never signals."
  (let ((prefix (concatenate 'string (envelope:encode-id self-id) ".")))
    (remove-if-not
     (lambda (path)
       (let* ((native (uiop:native-namestring path))
              (name (subseq native (1+ (or (position #\/ native :from-end t)
                                           -1)))))
         (and (uiop:string-prefix-p prefix name)
              (uiop:string-suffix-p name ".hello")
              (let ((digits (subseq name (length prefix)
                                    (max (length prefix) (- (length name) 6)))))
                (and (plusp (length digits))
                     (every #'digit-char-p digits))))))
     (or (ignore-errors (uiop:directory-files (server-hello-dir))) '()))))

(defun live-server-hello-p (self-id &key legacy-dir)
  "True when a hello for SELF-ID names the running server that wrote it (see
   HELLO-LIVE-P). Every file SERVER-HELLO-FILES lists is read, and so is the
   per-bus hello under LEGACY-DIR when given (see HELLO-PATH). Never signals."
  (flet ((live-p (path)
           (hello-live-p (read-hello path))))
    (or (some #'live-p (server-hello-files self-id))
        (and legacy-dir
             (ignore-errors (live-p (hello-path self-id legacy-dir)))))))

(defun per-bus-hello-files (self-id)
  "The per-bus hello files (HELLO-PATH) for SELF-ID that exist: the one under
   the unnamed bus's watch directory and the one under watch/ in each
   directory beneath the unnamed bus root, which is where every named bus
   keeps its state. Never signals."
  (let* ((root (ignore-errors (selector:bus-root nil)))
         (dirs (and root
                    (cons (merge-pathnames "watch/" root)
                          (mapcar (lambda (dir) (merge-pathnames "watch/" dir))
                                  (or (ignore-errors (uiop:subdirectories root))
                                      '()))))))
    (remove-if-not (lambda (path) (ignore-errors (probe-file path)))
                   (mapcar (lambda (dir) (hello-path self-id dir)) dirs))))

(defun remove-dead-server-hellos (self-id)
  "Remove every hello for SELF-ID that HELLO-LIVE-P does not accept, including
   one that cannot be read: the per-process files SERVER-HELLO-FILES lists and
   the per-bus files PER-BUS-HELLO-FILES lists. These are what crashed servers
   leave behind, and no later server rewrites a per-bus file. Never signals."
  (dolist (path (append (server-hello-files self-id)
                        (per-bus-hello-files self-id))
                (values))
    (unless (hello-live-p (read-hello path))
      (remove-hello path))))

;;; The state files a detached watcher keeps under the state home: their paths
;;; come from the host-file leaf, the stem a running watcher actually writes
;;; under is resolved here, and the deafness marker's one field is read here,
;;; so the watcher's probe and the MCP core's inspection agree on all three.

(defun %whole-file-lock (type)
  "A lock record of TYPE covering the whole file."
  (make-instance 'sb-posix:flock :type type :whence sb-posix:seek-set
                                 :start 0 :len 0))

(defun lock-holder (path)
  "The pid of the process holding the watcher lock on PATH, or NIL when nobody
   holds it or PATH does not exist.

   Never call this from the process that holds the lock. POSIX drops a process's
   record locks on a file when it closes ANY descriptor for that file, and this
   opens and closes one."
  (let ((fd (ignore-errors (sb-posix:open (uiop:native-namestring path)
                                          sb-posix:o-rdonly))))
    (when fd
      (unwind-protect
           (ignore-errors
            (let ((lock (%whole-file-lock sb-posix:f-wrlck)))
              (sb-posix:fcntl fd sb-posix:f-getlk lock)
              (unless (= (sb-posix:flock-type lock) sb-posix:f-unlck)
                (sb-posix:flock-pid lock))))
        (ignore-errors (sb-posix:close fd))))))

(defun pid-file-contents (path)
  "The pid and the full bus id recorded in the pid file at PATH, as two values,
   either of them NIL when absent. A file holding a bare pid, as a watcher
   launched by hand from a shell writes, yields that pid and no id."
  (let ((lines (ignore-errors (uiop:read-file-lines path))))
    (values (and (first lines)
                 (ignore-errors (parse-integer (first lines) :junk-allowed t)))
            (let ((id (second lines)))
              (and id (plusp (length id)) id)))))

(defun looks-like-watcher-p (pid)
  "True when PID's command line names the watcher binary, or when there is no
   /proc to ask. Only consulted for a pid file nobody holds a lock on, where the
   recorded pid may since have been handed to some unrelated process."
  (if (probe-file "/proc/self/")
      (let ((cmdline (ignore-errors
                      (uiop:read-file-string (format nil "/proc/~D/cmdline" pid)))))
        (and cmdline (search "dsmr-bus-watch" cmdline) t))
      t))

(defun live-detached-pid (pid-path)
  "The pid of the detached watcher behind PID-PATH, or NIL when none is running.

   The lock holder answers first. A pid file with no lock on it still counts when
   its pid is alive and is plainly a watcher, which is how a watcher loop started
   by hand from a shell shows up."
  (or (lock-holder pid-path)
      (let ((pid (pid-file-contents pid-path)))
        (and pid (pid-alive-p pid) (looks-like-watcher-p pid) pid))))

(defun recorded-id-matches-p (pid-path self-id)
  "True when the pid file at PID-PATH records the same agent as SELF-ID, once
   both are normalized. A file with no recorded id matches nothing."
  (let ((recorded (nth-value 1 (pid-file-contents pid-path))))
    (and recorded self-id
         (string= (hostfiles:normalise-agent-id recorded)
                  (hostfiles:normalise-agent-id self-id)))))

(defun legacy-detach-stem (bus self-id)
  "The name-only stem of the detached watcher of SELF-ID on BUS: the bus and the
   agent name, with no trace of the namespace. Watchers started by builds older
   than HOSTFILES:DETACH-STEM still run under it until they are next restarted
   (see RESOLVE-DETACH-STEM)."
  (format nil "~A--~A"
          (hostfiles:field-token (or bus "default"))
          (hostfiles:field-token
           (hostfiles:agent-name (hostfiles:normalise-agent-id self-id)))))

(defun resolve-detach-stem (bus self-id)
  "The stem to look for SELF-ID's detached watcher on BUS under.

   That is the current stem (HOSTFILES:DETACH-STEM) unless a watcher is running
   under the name-only stem (LEGACY-DETACH-STEM) and records this same identity
   in its pid file. Then it is that stem, so the running watcher is adopted:
   --detach does not start a second one beside it, and --check-live, --wake,
   --reap and bus-inspect act on the files it is actually writing. A same-named
   watcher from another namespace records another identity and is never
   adopted.

   Only callers looking for an existing watcher use this. A new watcher always
   claims the current stem, and never calls this, since asking who holds a lock
   from the holder drops the lock (see LOCK-HOLDER)."
  (let ((current (hostfiles:detach-stem bus self-id))
        (legacy (legacy-detach-stem bus self-id)))
    (cond ((live-detached-pid (hostfiles:watch-state-file current "pid")) current)
          ((let ((legacy-pid (hostfiles:watch-state-file legacy "pid")))
             (and (live-detached-pid legacy-pid)
                  (recorded-id-matches-p legacy-pid self-id)))
           legacy)
          (t current))))

(defun watcher-state-path (bus self-id type)
  "The watcher state file of TYPE (\"parked\", \"deaf\", \"pid\", ...) for the
   full bus id SELF-ID on BUS, NIL standing for the unnamed bus: the path the
   running watcher writes, under the stem RESOLVE-DETACH-STEM answers, the
   rule --check-live reads by."
  (hostfiles:watch-state-file (resolve-detach-stem bus self-id) type))

(defun marker-since (path)
  "The Unix time recorded as `since=` in the marker file at PATH, or :UNKNOWN
   when the file cannot be read or carries no such field. Never signals."
  (let* ((text (ignore-errors (uiop:read-file-string path)))
         (start (and text (search "since=" text))))
    (or (and start
             (ignore-errors
              (parse-integer text :start (+ start (length "since="))
                                  :junk-allowed t)))
        :unknown)))
