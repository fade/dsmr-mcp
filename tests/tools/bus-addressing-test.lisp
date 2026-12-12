;;;; tests/tools/bus-addressing-test.lisp
;;;; SPDX-License-Identifier: AGPL-3.0-or-later
;;;;
;;;; The publish verb's recipient argument, end to end over a real bus.
;;;;
;;;; Three participants share one isolated in-process bus: a sender, the
;;;; participant it names, and a bystander that is named by nobody. What these
;;;; tests pin down is the whole of what a caller of the verb can observe:
;;;;
;;;;   - naming a recipient while the capability is off refuses, says how to
;;;;     turn it on, and publishes nothing at all;
;;;;   - with the capability on, the named participant is handed the message and
;;;;     the bystander is not;
;;;;   - the bystander's DURABLE CURSOR still moves past that record. That is the
;;;;     invariant addressing must never break: a reader that stopped at other
;;;;     people's mail would pin the log for everyone;
;;;;   - a bare name and a full NAMESPACE/NAME id name the same participant;
;;;;   - omitting the argument broadcasts exactly as it always did, and does so
;;;;     in the DEFAULT configuration with the capability off;
;;;;   - a recipient that is not a usable string is refused as invalid-argument
;;;;     before anything is published.
;;;;
;;;; The capability is switched on explicitly, and restored on unwind, inside
;;;; only the cases that need it. No case here requires addressed delivery to
;;;; work in the configuration this project ships.

;; Package evolution guard: drop a prior incarnation so a reload picks up the
;; current import/export set rather than stale symbols.
(eval-when (:compile-toplevel :load-toplevel :execute)
  (let ((pkg (find-package '#:dsmr-mcp/tests/tools/bus-addressing-test)))
    (when pkg
      (sb-ext:without-package-locks (delete-package pkg)))))

(defpackage #:dsmr-mcp/tests/tools/bus-addressing-test
  (:use #:cl #:zebra)
  (:local-nicknames (#:broker #:dsmr-mcp/src/bus/broker)
                    (#:agent #:dsmr-mcp/src/bus/agent)
                    (#:envelope #:dsmr-mcp/src/bus/envelope)
                    (#:roster #:dsmr-mcp/src/bus/roster)
                    (#:wal #:dsmr-mcp/src/bus/wal))
  (:import-from #:dsmr-mcp/src/tools/base
                #:tool-handle)
  (:import-from #:dsmr-mcp/src/tools/bus-helpers
                #:session-agent
                #:disconnect-session-bus)
  (:import-from #:dsmr-mcp/src/tools/bus-publish
                #:bus-publish-tool)
  (:import-from #:dsmr-mcp/src/tools/bus-receive
                #:bus-receive-tool)
  (:import-from #:dsmr-mcp/src/tools/bus-status
                #:bus-status-tool)
  (:import-from #:dsmr-mcp/src/tools/bus-leave
                #:bus-leave-tool)
  (:import-from #:dsmr-mcp/src/tools/bus-inspect
                #:bus-inspect-tool)
  (:import-from #:dsmr-mcp/src/state
                #:make-session
                #:session-project-root)
  (:import-from #:dsmr-mcp/tests/support/env-fixture
                #:with-clean-resolution-env))

(in-package #:dsmr-mcp/tests/tools/bus-addressing-test)

;;; ---------------------------------------------------------------------------
;;; Fixture: an isolated host bus on a temp XDG_STATE_HOME, served in-process.
;;; ---------------------------------------------------------------------------

(defun %make-temp-directory (&optional (prefix "dsmr-bus-addr-"))
  "Create a uniquely named temp directory under /tmp whose name starts with
   PREFIX, and return its pathname.
   The suffix is drawn from a state seeded per call, because SBCL's default
   random state is identical in every fresh image: without the seeding two runs
   walk the same names, and a leftover tree from an earlier run turns an absence
   assertion into a flake."
  (loop
    (let* ((rand-part (format nil "~A~8,'0X" prefix
                              (random #xFFFFFFFF (make-random-state t))))
           (dir-pn (uiop:ensure-directory-pathname
                    (merge-pathnames rand-part #p"/tmp/"))))
      (unless (probe-file dir-pn)
        (ensure-directories-exist dir-pn)
        (return dir-pn)))))

(defun %serve-bus-in-process (paths)
  "Elect a broker on PATHS and serve it on a background thread. Returns a thunk
   that stops it and joins the thread."
  (broker:ensure-bus-dirs paths)
  (let* ((br (broker:start-broker paths :block nil))
         (stop nil)
         (thread (sb-thread:make-thread
                  (lambda () (broker:serve-broker br (lambda () stop)))
                  :name "bus-addressing-test-broker")))
    (lambda ()
      (setf stop t)
      (ignore-errors (sb-thread:join-thread thread))
      (ignore-errors (broker:stop-broker br)))))

(defmacro with-isolated-bus (&body body)
  "Run BODY with XDG_STATE_HOME pointed at a fresh temp directory and an
   in-process broker serving the unnamed bus derived from it, so the verbs
   connect to a private bus and never touch the developer's host-wide one."
  (let ((dir (gensym "DIR")) (saved (gensym "SAVED")) (stop (gensym "STOP")))
    `(let* ((,dir (%make-temp-directory))
            (,saved (uiop:getenv "XDG_STATE_HOME")))
       (unwind-protect
            (progn
              (setf (uiop:getenv "XDG_STATE_HOME") (namestring ,dir))
              (let ((,stop (%serve-bus-in-process (broker:make-bus-paths))))
                (unwind-protect (progn ,@body)
                  (funcall ,stop))))
         (setf (uiop:getenv "XDG_STATE_HOME") (or ,saved ""))
         (ignore-errors (uiop:delete-directory-tree
                         ,dir :validate t :if-does-not-exist :ignore))))))

(defmacro with-rooted-session ((session-var) &body body)
  "Bind SESSION-VAR to a fresh session rooted at a temp project directory, with
   DSMR_BUS_AGENT and the other resolution vars neutralized, and disconnect every
   participant the session opened on the way out."
  (let ((root (gensym "ROOT")))
    `(with-clean-resolution-env
       (let* ((,root (%make-temp-directory))
              (,session-var (make-session :id "bus-addressing"
                                          :project-root ,root)))
         (unwind-protect (progn ,@body)
           (ignore-errors (disconnect-session-bus ,session-var))
           (ignore-errors (uiop:delete-directory-tree
                           ,root :validate t :if-does-not-exist :ignore)))))))

(defun call-with-direct-addressing (enabled thunk)
  "Run THUNK with direct addressing definitively on or off, whatever the ambient
   shell says. The capability reads a special variable and an environment
   variable, so a test that set only the first would still answer one way in a
   developer's direnv shell and another in an empty CI environment. The inherited
   value is put back afterwards."
  (let ((previous (uiop:getenv "DSMR_BUS_DIRECT_ADDRESSING"))
        (agent:*direct-addressing-enabled* enabled))
    (unwind-protect
         (progn (ignore-errors (sb-posix:unsetenv "DSMR_BUS_DIRECT_ADDRESSING"))
                (funcall thunk))
      (if previous
          (sb-posix:setenv "DSMR_BUS_DIRECT_ADDRESSING" previous 1)
          (ignore-errors (sb-posix:unsetenv "DSMR_BUS_DIRECT_ADDRESSING"))))))

(defmacro with-direct-addressing ((enabled) &body body)
  `(call-with-direct-addressing ,enabled (lambda () ,@body)))

;;; ---------------------------------------------------------------------------
;;; Driving the verbs
;;; ---------------------------------------------------------------------------

(defun %args (&rest kvs)
  "An MCP arguments hash-table from alternating string-key/value pairs."
  (let ((ht (make-hash-table :test 'equal)))
    (loop for (k v) on kvs by #'cddr do (setf (gethash k ht) v))
    ht))

(defun %invoke (class session kvs)
  "Invoke the tool CLASS for SESSION and return its result payload, unwrapped
   from the JSON-RPC envelope."
  (let ((tool (make-instance class :session session)))
    (gethash "result" (tool-handle tool 1 (apply #'%args kvs)))))

(defun %publish (session &rest kvs)
  (%invoke 'bus-publish-tool session kvs))

(defun %receive (session &rest kvs)
  (%invoke 'bus-receive-tool session kvs))

(defun %field (payload key)
  (gethash key payload))

(defun %error-type (payload)
  (and (gethash "isError" payload) (gethash "error_type" payload)))

(defun %content-text (payload)
  (gethash "text" (aref (gethash "content" payload) 0)))

(defun %texts (payload)
  "The bodies of the messages a receive handed back, in delivery order."
  (map 'list (lambda (m) (gethash "text" m)) (gethash "messages" payload)))

(defun %own-namespace (session)
  "The bus namespace this session's participants live under."
  (namestring (session-project-root session)))

(defun %qualified (session name)
  "The full bus id a bare NAME resolves to under SESSION's namespace, built the
   way the bus builds it: the project root with its trailing separator serving as
   the single separator at the join."
  (concatenate 'string (%own-namespace session) name))

(defun %durable-cursor (a)
  "The seq A's durable cursor file holds, or 0 when there is nothing readable
   there. Read straight off disk rather than through a handle: the point of the
   assertion is that the position a NON-recipient persists really did move past
   somebody else's mail."
  (let ((path (merge-pathnames (envelope:encode-id (agent:agent-id a))
                               (broker:bus-paths-cursors-dir
                                (agent:agent-paths a)))))
    (or (and (probe-file path)
             (with-open-file (in path :if-does-not-exist nil)
               (let ((value (and in (read in nil nil))))
                 (and (integerp value) (>= value 0) value))))
        0)))

(defmacro with-three-participants ((session sender named bystander) &body body)
  "The common shape of every case here: an isolated bus, a rooted session, and
   three participants already connected under stable names.

   Connected BEFORE any traffic on purpose. A participant that has never read
   joins at the current head, so anything published before it connects is not
   owed to it and an absence assertion would pass for the wrong reason."
  `(with-isolated-bus
     (with-rooted-session (,session)
       (let ((,sender (session-agent ,session "sender"))
             (,named (session-agent ,session "named"))
             (,bystander (session-agent ,session "bystander")))
         (declare (ignorable ,sender ,named ,bystander))
         ,@body))))

;;; ---------------------------------------------------------------------------
;;; The capability is off in every shipped configuration
;;; ---------------------------------------------------------------------------

(define-test naming-a-recipient-is-refused-while-the-capability-is-off
  "The default configuration. The refusal carries an error_type of its own so a
caller can branch on the taxonomy rather than the prose, the text names the
environment variable that turns the capability on, and nothing whatever is put
on the log: the participant that was named is shown no message at all."
  (with-three-participants (session sender named bystander)
    (declare (ignore sender bystander))
    (with-direct-addressing (nil)
      (let ((refused (%publish session "message" "for you alone"
                               "agent_id" "sender" "to" "named")))
        (is string= "direct-addressing-disabled" (%error-type refused)
            "the refusal names the disabled capability, not a generic error")
        (true (search "DSMR_BUS_DIRECT_ADDRESSING" (%content-text refused))
              "and says how to turn the capability on")
        (false (%field refused "published")
               "nothing reports itself as published"))
      (let ((mail (%receive session "agent_id" "named" "timeout_ms" 0)))
        (is = 0 (%field mail "count")
            "the named participant is handed nothing, so nothing was published")
        (is = 0 (%field mail "remaining_pending")
            "and nothing is waiting for it either"))
      (is = 0 (%durable-cursor named)
          "a refused publish leaves the log with nothing on it to walk past"))))

(define-test omitting-a-recipient-broadcasts-in-the-default-configuration
  "The whole existing behaviour of the verb, unchanged, with the capability off.
Every subscribed participant is handed the message and the reply reports no
recipient. A broadcast must never depend on a switch that ships off."
  (with-three-participants (session sender named bystander)
    (declare (ignore sender named bystander))
    (with-direct-addressing (nil)
      (let ((sent (%publish session "message" "for everyone"
                            "agent_id" "sender")))
        (true (%field sent "published"))
        (is eq 'null (%field sent "to")
            "an un-addressed publish reports no recipient")
        (true (integerp (%field sent "seq"))
              "and still reports the seq the broker assigned it"))
      (is equal '("for everyone")
          (%texts (%receive session "agent_id" "named" "timeout_ms" 0)))
      (is equal '("for everyone")
          (%texts (%receive session "agent_id" "bystander" "timeout_ms" 0))))))

;;; ---------------------------------------------------------------------------
;;; With the capability explicitly on
;;; ---------------------------------------------------------------------------

(define-test an-addressed-message-reaches-only-the-participant-it-names
  "The capability is switched on explicitly here, as it is in every case below.
The named participant gets the message; the bystander gets nothing; the sender
does not take delivery of its own."
  (with-three-participants (session sender named bystander)
    (declare (ignore sender named bystander))
    (with-direct-addressing (t)
      (let ((sent (%publish session "message" "for you alone"
                            "agent_id" "sender" "to" "named")))
        (true (%field sent "published"))
        (is string= (%qualified session "named") (%field sent "to")
            "the reply reports the full id the bare name qualified to")
        (true (search (%qualified session "named") (%content-text sent))
              "and the rendered text names the recipient rather than the bus"))
      (is equal '("for you alone")
          (%texts (%receive session "agent_id" "named" "timeout_ms" 0))
          "the participant it names is handed it")
      (is = 0 (%field (%receive session "agent_id" "bystander" "timeout_ms" 0)
                      "count")
          "a participant the message does not name is shown nothing")
      (is = 0 (%field (%receive session "agent_id" "sender" "timeout_ms" 0)
                      "count")
          "and the sender does not take delivery of its own message"))))

(define-test a-full-bus-id-names-the-same-participant-a-bare-name-does
  "A caller that already holds a sister's full NAMESPACE/NAME id passes it
straight through. A bare name is qualified with THIS session's namespace and can
therefore never reach an identically named agent in another project."
  (with-three-participants (session sender named bystander)
    (declare (ignore sender named bystander))
    (with-direct-addressing (t)
      (let ((sent (%publish session "message" "by full id"
                            "agent_id" "sender"
                            "to" (%qualified session "named"))))
        (true (%field sent "published"))
        (is string= (%qualified session "named") (%field sent "to")
            "a value carrying a separator is used exactly as given"))
      (is equal '("by full id")
          (%texts (%receive session "agent_id" "named" "timeout_ms" 0)))
      (is = 0 (%field (%receive session "agent_id" "bystander" "timeout_ms" 0)
                      "count")))))

(define-test a-bystander-cursor-still-walks-past-mail-for-somebody-else
  "The invariant addressing must never break. A participant that is not the
recipient is shown nothing AND its durable cursor moves past the record anyway.
A reader that stopped at other people's mail would hold the log's oldest
outstanding position for as long as it ran, which pins the log for the whole
fleet."
  (with-three-participants (session sender named bystander)
    (declare (ignore sender named))
    (with-direct-addressing (t)
      (let ((seq (%field (%publish session "message" "not for you"
                                   "agent_id" "sender" "to" "named")
                         "seq")))
        (true (integerp seq))
        (let ((skipped (%receive session "agent_id" "bystander"
                                 "timeout_ms" 0)))
          (is = 0 (%field skipped "count")
              "the bystander is shown nothing")
          (is = 0 (%field skipped "remaining_pending")
              "and is told nothing is waiting for it"))
        (is = seq (%durable-cursor bystander)
            "the bystander's persisted cursor sits ON the addressed record")
        (%publish session "message" "for everyone" "agent_id" "sender")
        (is equal '("for everyone")
            (%texts (%receive session "agent_id" "bystander" "timeout_ms" 0))
            "and the next broadcast still reaches it")))))

;;; ---------------------------------------------------------------------------
;;; Argument refusals
;;; ---------------------------------------------------------------------------

(define-test a-recipient-that-is-not-a-string-is-refused
  "Refused as invalid-argument before anything is published, with the capability
ON so the refusal is unmistakably about the value and not about the switch."
  (with-three-participants (session sender named bystander)
    (declare (ignore sender named bystander))
    (with-direct-addressing (t)
      (is string= "invalid-argument"
          (%error-type (%publish session "message" "hello"
                                 "agent_id" "sender" "to" 42)))
      (is string= "invalid-argument"
          (%error-type (%publish session "message" "hello"
                                 "agent_id" "sender" "to" t)))
      (is = 0 (%field (%receive session "agent_id" "named" "timeout_ms" 0)
                      "count")
          "a refused call publishes nothing"))))

(define-test an-empty-recipient-is-refused-rather-than-naming-nobody
  "An empty string qualified with the namespace would name <namespace>/ , which
is no participant at all, and the message would then be delivered to no reader
while the call reported success."
  (with-three-participants (session sender named bystander)
    (declare (ignore sender named bystander))
    (with-direct-addressing (t)
      (is string= "invalid-argument"
          (%error-type (%publish session "message" "hello"
                                 "agent_id" "sender" "to" "")))
      (is = 0 (%field (%receive session "agent_id" "named" "timeout_ms" 0)
                      "count")
          "a refused call publishes nothing"))))

(defmacro with-foreign-participant ((var name) &body body)
  "Bind VAR to a participant joined to the SAME bus under a namespace of its own,
   standing in for a sister agent living in another repository.

   Its namespace is a fresh temp directory, so it can never collide with the
   session's own root, and it is disconnected and removed on the way out. This is
   the shape the defect took in the field: the agent a leader named by bare name
   lived in a different repository, and qualifying that name with the SENDER's
   namespace produced an id no participant had ever answered to."
  (let ((ns (gensym "NS")))
    `(let* ((,ns (%make-temp-directory))
            (,var (agent:connect-agent (namestring ,ns) :name ,name)))
       (unwind-protect (progn ,@body)
         (ignore-errors (agent:disconnect-agent ,var))
         (ignore-errors (uiop:delete-directory-tree
                         ,ns :validate t :if-does-not-exist :ignore))))))

(define-test a-bare-name-reaches-the-participant-that-actually-holds-it
  "The failure this exists to stop. A sister agent lives in another repository, so
its namespace is not the sender's. Naming it by the name it answers to has to
reach it: the recipient a bare name resolves to is decided by who is on the bus,
never by where the sender happens to live."
  (with-three-participants (session sender named bystander)
    (declare (ignore sender named bystander))
    (with-foreign-participant (sister "boomer")
      (with-direct-addressing (t)
        (let ((sent (%publish session "message" "clean up that test suite"
                              "agent_id" "sender" "to" "boomer")))
          (true (%field sent "published")
                "the publish succeeds")
          (is string= (agent:agent-id sister) (%field sent "to")
              "and reports the sister's REAL id, not one built from the sender's \
namespace"))
        (is equal '("clean up that test suite")
            (agent:agent-receive sister :timeout-ms 500)
            "the sister in the other repository is handed the message")))))

(define-test a-bare-name-nobody-answers-to-is-refused-rather-than-published
  "A bare name that matches no participant this bus has ever carried must not be
turned into an id and published to. Qualifying it produces a well-formed id with
no cursor behind it, addressed delivery then filters the record to that id, and
the message reaches nobody while the reply reports a seq and success.

The refusal names what it considered, so the caller can see the spelling it
should have used instead of guessing again."
  (with-three-participants (session sender named bystander)
    (declare (ignore sender named bystander))
    (with-direct-addressing (t)
      (let ((refused (%publish session "message" "into the void"
                               "agent_id" "sender" "to" "nobody-answers-to-this")))
        (is string= "unresolvable-recipient" (%error-type refused)
            "the refusal has a type of its own so a caller can branch on it")
        (false (%field refused "published")
               "nothing reports itself as published")
        (false (integerp (%field refused "seq"))
               "and no seq comes back, because nothing reached the log")
        (let ((text (%content-text refused)))
          (true (search "nobody-answers-to-this" text)
                "the refusal quotes the name it could not place")
          (true (search "named" text)
                "and names the participants it considered")
          (true (search "bystander" text))))
      (is = 0 (%field (%receive session "agent_id" "named" "timeout_ms" 0)
                      "count")
          "a refused call publishes nothing"))))

(define-test a-bare-name-two-participants-answer-to-is-refused
  "Two repositories may each run an agent called by the same name, and on one bus
both are reachable. A bare name then picks out two identities and the verb cannot
know which was meant, so it refuses and lists both full ids. Silently preferring
the sender's own namespace is what produced the phantom in the first place."
  (with-three-participants (session sender named bystander)
    (declare (ignore sender named bystander))
    (with-foreign-participant (twin "named")
      (with-direct-addressing (t)
        (let ((refused (%publish session "message" "which one of you"
                                 "agent_id" "sender" "to" "named")))
          (is string= "unresolvable-recipient" (%error-type refused)
              "an ambiguous bare name is refused, not resolved by proximity")
          (false (%field refused "published"))
          (let ((text (%content-text refused)))
            (true (search (%qualified session "named") text)
                  "both candidates are named in full: the one here")
            (true (search (agent:agent-id twin) text)
                  "and the one in the other repository")))
        (is = 0 (%field (%receive session "agent_id" "named" "timeout_ms" 0)
                        "count")
            "and neither of them is handed anything")
        (is equal '() (agent:agent-receive twin :timeout-ms 0))))))

;;; ---------------------------------------------------------------------------
;;; Full ids and the NAME@NAMESPACE form
;;; ---------------------------------------------------------------------------

(defun %log-head (a)
  "The highest seq on the log of the bus A is connected to, or 0 for an empty
   log. Read straight off the log, so an absence assertion sees what was written
   and not what a reply claimed."
  (or (values (wal:scan (broker:bus-paths-wal (agent:agent-paths a)))) 0))

(defmacro with-temp-namespace ((var &key (prefix "dsmr-bus-addr-")) &body body)
  "Bind VAR to the namestring of a fresh temp directory whose name starts with
   PREFIX, standing in for another project's root, and remove it on the way out."
  (let ((dir (gensym "DIR")))
    `(let* ((,dir (%make-temp-directory ,prefix))
            (,var (namestring ,dir)))
       (unwind-protect (progn ,@body)
         (ignore-errors (uiop:delete-directory-tree
                         ,dir :validate t :if-does-not-exist :ignore))))))

(define-test a-name-at-namespace-recipient-reaches-the-participant-it-names
  "NAME@NAMESPACE is read as the participant NAMESPACE/NAME. The namespace may be
written with or without its trailing separator; both spellings reach the same
participant, and the reply reports the full id."
  (with-three-participants (session sender named bystander)
    (declare (ignore sender named bystander))
    (with-direct-addressing (t)
      (let* ((home (%own-namespace session))
             (aliases (list (concatenate 'string "named@"
                                         (string-right-trim "/" home))
                            (concatenate 'string "named@" home))))
        (dolist (alias aliases)
          (let ((sent (%publish session "message" alias
                                "agent_id" "sender" "to" alias)))
            (true (%field sent "published")
                  "the alias is published")
            (is string= (%qualified session "named") (%field sent "to")
                "and the reply names the full id it was read as")))
        (is equal aliases
            (%texts (%receive session "agent_id" "named" "timeout_ms" 0))
            "the participant it names is handed both messages")
        (is = 0 (%field (%receive session "agent_id" "bystander" "timeout_ms" 0)
                        "count")
            "and nobody else is shown either")))))

(define-test the-sender-form-the-bus-prints-is-a-reply-address
  "A reader shown a message from another project sees its author as
name@namespace. Copying that string into the to argument has to reach the author,
so the address here comes from the bus's own renderer rather than being typed."
  (with-three-participants (session sender named bystander)
    (declare (ignore sender named bystander))
    (with-foreign-participant (sister "boomer")
      (with-direct-addressing (t)
        (let* ((alias (envelope:author-display
                       (envelope:encode-id (agent:agent-id sister))
                       (%own-namespace session)))
               (sent (%publish session "message" "a reply to the author"
                               "agent_id" "sender" "to" alias)))
          (true (find #\@ alias)
                "the bus prints a sender from another project as name@namespace")
          (true (%field sent "published"))
          (is string= (agent:agent-id sister) (%field sent "to")
              "the reply reports the author's full id"))
        (is equal '("a reply to the author")
            (agent:agent-receive sister :timeout-ms 500)
            "and the author is handed the message")))))

(define-test a-full-id-nobody-holds-is-refused-and-nothing-is-logged
  "A full id with no cursor and no roster entry on this bus names nobody. Accepted,
it would be appended to the log and reach no reader while the reply reported a
seq. It is refused instead, and the log does not move."
  (with-three-participants (session sender named bystander)
    (declare (ignore named bystander))
    (with-direct-addressing (t)
      (with-temp-namespace (elsewhere)
        (let* ((ghost (concatenate 'string elsewhere "sister"))
               (head (%log-head sender))
               (refused (%publish session "message" "into the void"
                                  "agent_id" "sender" "to" ghost)))
          (is string= "unresolvable-recipient" (%error-type refused)
              "the refusal has the same type a bare name gets")
          (false (%field refused "published")
                 "nothing reports itself as published")
          (false (integerp (%field refused "seq"))
                 "and no seq comes back")
          (true (search ghost (%content-text refused))
                "the refusal quotes the id it was given")
          (is = head (%log-head sender)
              "and nothing was appended to the log"))))))

(define-test a-name-at-namespace-nobody-holds-is-refused-and-nothing-is-logged
  "An alias is held to the same rule as a full id. When the name is held on the
bus under another namespace, the refusal names that participant's full id, so the
caller can see which one it probably meant."
  (with-three-participants (session sender named bystander)
    (declare (ignore named bystander))
    (with-direct-addressing (t)
      (with-temp-namespace (elsewhere)
        (let* ((alias (concatenate 'string "named@" elsewhere))
               (head (%log-head sender))
               (refused (%publish session "message" "into the void"
                                  "agent_id" "sender" "to" alias)))
          (is string= "unresolvable-recipient" (%error-type refused))
          (false (%field refused "published")
                 "nothing reports itself as published")
          (false (integerp (%field refused "seq"))
                 "and no seq comes back")
          (let ((text (%content-text refused)))
            (true (search alias text)
                  "the refusal quotes what it was given")
            (true (search (%qualified session "named") text)
                  "and names the participant that does answer to that name"))
          (is = head (%log-head sender)
              "and nothing was appended to the log"))))))

(define-test an-id-whose-cursor-is-gone-is-refused
  "What decides is the bus's record of a participant, not the spelling of its id.
A participant that joined and left, whose cursor has since been removed and which
was never enrolled, is nobody the bus can deliver to."
  (with-three-participants (session sender named bystander)
    (declare (ignore named bystander))
    (with-temp-namespace (elsewhere)
      (let* ((gone (agent:connect-agent elsewhere :name "departed"))
             (id (agent:agent-id gone))
             (cursor (broker:cursor-path-for (agent:agent-paths gone) id)))
        (agent:disconnect-agent gone)
        (true (probe-file cursor)
              "the participant left a cursor behind when it disconnected")
        (uiop:delete-file-if-exists cursor)
        (with-direct-addressing (t)
          (let* ((head (%log-head sender))
                 (refused (%publish session "message" "nobody is there"
                                    "agent_id" "sender" "to" id)))
            (is string= "unresolvable-recipient" (%error-type refused))
            (false (%field refused "published")
                   "nothing reports itself as published")
            (is = head (%log-head sender)
                "and nothing was appended to the log")))))))

(define-test a-namespace-holding-an-at-sign-is-not-misread
  "A project root may contain an at sign. Its full id starts with a separator, so
it is never read as an alias, and its NAME@NAMESPACE form splits at the at sign
that comes before the first separator."
  (with-three-participants (session sender named bystander)
    (declare (ignore sender named bystander))
    (with-temp-namespace (odd :prefix "dsmr-bus-addr@")
      (let* ((sister (agent:connect-agent odd :name "sister"))
             (id (agent:agent-id sister))
             (alias (concatenate 'string "sister@" (string-right-trim "/" odd))))
        (unwind-protect
             (with-direct-addressing (t)
               (dolist (to (list id alias))
                 (let ((sent (%publish session "message" to
                                       "agent_id" "sender" "to" to)))
                   (true (%field sent "published"))
                   (is string= id (%field sent "to")
                       "the full id and the alias both name the participant")))
               (is equal (list id alias)
                   (agent:agent-receive sister :timeout-ms 500)
                   "and the participant is handed both messages"))
          (ignore-errors (agent:disconnect-agent sister)))))))

(define-test a-participant-that-has-left-still-receives-mail-sent-meanwhile
  "A participant that disconnected keeps its cursor, so the bus still has a record
of it, and mail addressed to its full id while it is away is accepted. It is
handed that mail when it comes back under the same name."
  (with-three-participants (session sender named bystander)
    (declare (ignore sender named bystander))
    (with-temp-namespace (elsewhere)
      (let ((id (let ((away (agent:connect-agent elsewhere :name "returning")))
                  (prog1 (agent:agent-id away)
                    (agent:disconnect-agent away)))))
        (with-direct-addressing (t)
          (let ((sent (%publish session "message" "while you were out"
                                "agent_id" "sender" "to" id)))
            (true (%field sent "published"))
            (is string= id (%field sent "to"))))
        (let ((back (agent:connect-agent elsewhere :name "returning")))
          (unwind-protect
               (is equal '("while you were out")
                   (agent:agent-receive back :timeout-ms 500)
                   "the participant is handed the mail when it comes back")
            (ignore-errors (agent:disconnect-agent back))))))))

(define-test an-enrolled-participant-that-has-not-joined-is-still-addressable
  "An agent listed on the bus's roster ahead of its first connect is a participant
the bus has a record of, so a message to its full id is accepted."
  (with-three-participants (session sender named bystander)
    (declare (ignore named bystander))
    (with-temp-namespace (elsewhere)
      (let ((paths (agent:agent-paths sender))
            (id (concatenate 'string elsewhere "expected")))
        (true (roster:enroll id (broker:bus-paths-roster-dir paths)
                             (broker:bus-paths-roster-state paths))
              "the agent is enrolled")
        (with-direct-addressing (t)
          (let ((sent (%publish session "message" "when you arrive"
                                "agent_id" "sender" "to" id)))
            (true (%field sent "published"))
            (is string= id (%field sent "to"))))))))

(define-test publishing-as-a-path-is-refused-and-points-at-the-to-argument
  "An agent_id containing a separator is refused as invalid-argument, and the
refusal points at the to argument, which is how another participant is named.
Nothing is published and no identity holding the path is created."
  (with-three-participants (session sender named bystander)
    (declare (ignore named bystander))
    (let* ((head (%log-head sender))
           (refused (%publish session "message" "hello"
                              "agent_id" "/tmp/elsewhere/sister")))
      (is string= "invalid-argument" (%error-type refused))
      (let ((text (%content-text refused)))
        (true (search "to argument" text)
              "the refusal names the to argument")
        (true (search "bus-publish" text)
              "and the verb it belongs to"))
      (is = head (%log-head sender)
          "nothing was appended to the log")
      (is = 0 (%field (%receive session "agent_id" "named" "timeout_ms" 0)
                      "count")
          "and nobody is handed anything")
      (false (find-if (lambda (id) (search "/tmp/elsewhere/sister" id))
                      (agent:known-participant-ids (agent:agent-paths sender)))
             "no identity holding the path exists on the bus"))))

(define-test every-other-verb-taking-an-agent-id-refuses-a-path
  "Each bus verb that takes agent_id refuses one containing a separator the way
bus-publish does: invalid-argument, prefixed with the verb's own name, pointing
at the to argument. None of them creates an identity holding the path."
  (with-three-participants (session sender named bystander)
    (declare (ignore named bystander))
    (loop for (class verb) in '((bus-receive-tool "bus-receive")
                                (bus-status-tool "bus-status")
                                (bus-leave-tool "bus-leave")
                                (bus-inspect-tool "bus-inspect"))
          do (let* ((refused (ignore-errors
                              (%invoke class session
                                       (list "agent_id" "/tmp/elsewhere/sister"))))
                    (text (and refused (%content-text refused))))
               (is string= "invalid-argument"
                   (and refused (%error-type refused))
                   "the verb refuses the path as invalid-argument")
               (true (and text (search "to argument" text))
                     "and points at the to argument")
               (true (and text
                          (eql 0 (search (concatenate 'string verb ":") text)))
                     "with the verb's own name first")))
    (false (find-if (lambda (id) (search "/tmp/elsewhere/sister" id))
                    (agent:known-participant-ids (agent:agent-paths sender)))
           "no identity holding the path exists on the bus")))
