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
;;;; than "stale". The contents are diagnostics only; nothing keys off them, and
;;;; a beat that cannot be written is dropped rather than allowed to take the
;;;; watch down.
;;;;
;;;; Beside the beat sits the server hello, which the MCP server writes for the
;;;; same identity when it comes up, so a probe can tell a watcher with a server
;;;; behind it from one without.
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
           #:watcher-state-path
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

;;; The server hello: a file an MCP server writes beside its identity's beat when
;;; it comes up addressable, so a probe can tell a live watcher with a server
;;; behind it from one whose session never loaded its verbs.

(defun watch-self-id (namespace name)
  "The bus id a watcher keys its files on for agent NAME in NAMESPACE: the
   <namespace>/<name> id with doubled and trailing separators removed. The
   watcher resolves --agent and --namespace through this, and the MCP server
   names its hello with it, so both name the same files."
  (hostfiles:normalise-agent-id (envelope:agent-id namespace :name name)))

(defun hello-path (self-id watch-dir)
  "The server hello file for SELF-ID under WATCH-DIR: the encoded id with a
   .hello suffix, beside the beat BEAT-PATH names for the same id."
  (merge-pathnames (concatenate 'string (envelope:encode-id self-id) ".hello")
                   (uiop:ensure-directory-pathname watch-dir)))

(defun write-hello (path &key bus agent)
  "Write the server hello at PATH: a plist of :PID (this process), :BUS, :AGENT
   and :WRITTEN (universal time). Returns T when written, NIL otherwise.

   The plist goes to a temporary file in the same directory, which is then
   renamed over PATH, so a reader sees the old hello or the new one and never a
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
   a server that has since exited: a crash leaves the file behind, so a reader
   checks that the pid is alive."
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

;;; The state files a detached watcher keeps under the state home: their paths
;;; come from the host-file leaf, and the deafness marker's one field is read
;;; here, so the watcher's probe and the MCP core's inspection agree on both.

(defun watcher-state-path (bus self-id type)
  "The watcher state file of TYPE (\"parked\", \"deaf\", \"pid\", ...) for the
   full bus id SELF-ID on BUS, NIL standing for the unnamed bus: the path the
   detached watcher writes, named by the host-file leaf."
  (hostfiles:watch-state-file (hostfiles:detach-stem bus self-id) type))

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
