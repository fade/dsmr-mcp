;;;; dsmr-mcp.asd

;; Tell ASDF that eclector.parse-result et al. live in :eclector.
(asdf:register-system-packages "eclector"
                               '(:eclector.parse-result
                                 :eclector.reader
                                 :eclector.readtable
                                 :eclector.base))

(asdf:defsystem "dsmr-mcp"
  :class :package-inferred-system
  :description
  "DeepSky Systems Model-Context-Protocol server for Common Lisp: an
attached-image-first MCP exposing the verbs an agent needs to write
and debug Lisp inside a live development image, with hermetic
file-based ICP as a fallback for crash isolation and parallel workers."
  :author "Brian O'Reilly <fade@deepsky.com>"
  :license "AGPL-3.0-or-later"
  :version "0.1.0"
  :depends-on ("alexandria"
               "cl-ppcre"
               "com.inuoe.jzon"
               "closer-mop"
               "ubiquitous"
               "usocket"
               "bordeaux-threads"
               "eclector"
               "hunchentoot"
               "flexi-streams"
               "log4cl"
               "slynk-client"
               "pzmq"
               "dsmr-mcp/src/main"
               "dsmr-mcp/src/wire-strings"
               "dsmr-mcp/src/protocol"
               "dsmr-mcp/src/elicitation"
               "dsmr-mcp/src/attach/registry"
               "dsmr-mcp/src/attach/dispatch"
               "dsmr-mcp/src/hermetic/worker-client"
               "dsmr-mcp/src/hermetic/worker/server"
               "dsmr-mcp/src/hermetic/worker/registry"
               "dsmr-mcp/src/hermetic/worker/inspect"
               "dsmr-mcp/src/hermetic/worker/handlers"
               "dsmr-mcp/src/hermetic/worker/main"
               "dsmr-mcp/src/hermetic/pool"
               "dsmr-mcp/src/orphan"
               "dsmr-mcp/src/transport/dispatch-pool"
               "dsmr-mcp/src/attach/cancel"
               "dsmr-mcp/src/hermetic/dispatch"
               "dsmr-mcp/src/project-root"
               "dsmr-mcp/src/fs"
               "dsmr-mcp/src/package-context"
               "dsmr-mcp/src/cst"
               "dsmr-mcp/src/lisp-read-file"
               "dsmr-mcp/src/parinfer"
               "dsmr-mcp/src/lisp-edit-form-core"
               "dsmr-mcp/src/lisp-edit-form"
               "dsmr-mcp/src/lisp-patch-form"
               "dsmr-mcp/src/lisp-edit-comment-core"
               "dsmr-mcp/src/lisp-edit-comment"
               "dsmr-mcp/src/validate"
               "dsmr-mcp/src/clgrep"
               "dsmr-mcp/src/tools/lisp-check-parens"
               "dsmr-mcp/src/tools/lisp-read-file"
               "dsmr-mcp/src/tools/lisp-edit-form"
               "dsmr-mcp/src/tools/lisp-patch-form"
               "dsmr-mcp/src/tools/lisp-edit-comment"
               "dsmr-mcp/src/tools/fs-set-project-root"
               "dsmr-mcp/src/tools/fs-get-project-info"
               "dsmr-mcp/src/tools/fs-read-file"
               "dsmr-mcp/src/tools/fs-write-file"
               "dsmr-mcp/src/tools/fs-list-directory"
               "dsmr-mcp/src/tools/clgrep-search"
               "dsmr-mcp/src/tools/inspect-object"
               "dsmr-mcp/src/code-core"
               "dsmr-mcp/src/load-guard"
               "dsmr-mcp/src/system-loader-core"
               "dsmr-mcp/src/test-runner-core"
               "dsmr-mcp/src/tools/code-find"
               "dsmr-mcp/src/tools/code-describe"
               "dsmr-mcp/src/tools/code-find-references"
               "dsmr-mcp/src/tools/load-system"
               "dsmr-mcp/src/tools/run-tests"
               "dsmr-mcp/src/tools/inspect-thread"
               "dsmr-mcp/src/tools/inspect-restart"
               "dsmr-mcp/src/tools/inspect-condition"
               "dsmr-mcp/src/tools/status-fields"
               "dsmr-mcp/src/tools/pool-status"
               "dsmr-mcp/src/tools/pool-kill-worker"
               "dsmr-mcp/src/tools/attach-reset"
               "dsmr-mcp/src/tools/backend-status"
               "dsmr-mcp/src/reset"
               "dsmr-mcp/src/tools/reset-local"
               "dsmr-mcp/src/tools/reset-peer"
               "dsmr-mcp/src/tools/restart-process"
               "dsmr-mcp/src/notify"
               "dsmr-mcp/src/transport/tcp"
               "dsmr-mcp/src/transport/http"
               "dsmr-mcp/src/lsp/client"
               "dsmr-mcp/src/lsp/document"
               "dsmr-mcp/src/lsp/bridge"
               "dsmr-mcp/src/tools/lsp-completions"
               "dsmr-mcp/src/tools/lsp-hover"
               "dsmr-mcp/src/tools/lsp-diagnostics"
               "dsmr-mcp/src/tools/lsp-code-actions"
               "dsmr-mcp/src/attach/probe"
               "dsmr-mcp/src/slynk-port"
               "dsmr-mcp/src/envrc-template"
               "dsmr-mcp/src/git"
               "dsmr-mcp/src/repo-classify"
               "dsmr-mcp/src/project-exclude"
               "dsmr-mcp/src/template-render"
               "dsmr-mcp/src/project-shape"
               "dsmr-mcp/src/project-deviation"
               "dsmr-mcp/src/project-scaffold-templates"
               "dsmr-mcp/src/project-shape-catalog"
               "dsmr-mcp/src/project-assess"
               "dsmr-mcp/src/project-scaffold-core"
               "dsmr-mcp/src/project-debt"
               "dsmr-mcp/src/project-hook"
               "dsmr-mcp/src/project-gate-scan"
               "dsmr-mcp/src/project-doctor"
               "dsmr-mcp/src/project-scaffold"
               "dsmr-mcp/src/tools/project-scaffold"
               "dsmr-mcp/src/tools/project-doctor"
               "dsmr-mcp/src/clhs"
               "dsmr-mcp/src/memory"
               "dsmr-mcp/src/tools/memory-search"
               "dsmr-mcp/src/tools/clhs-lookup"
               "dsmr-mcp/src/install/config"
               "dsmr-mcp/src/install/defaults"
               "dsmr-mcp/src/install/claude"
               "dsmr-mcp/src/install/hooks"
               "dsmr-mcp/src/install/permissions"
               "dsmr-mcp/src/install"
               "dsmr-mcp/src/envrc-vars"
               "dsmr-mcp/src/envrc-init"
               "dsmr-mcp/src/bus/wal"
               "dsmr-mcp/src/bus/cursor"
               "dsmr-mcp/src/bus/election"
               "dsmr-mcp/src/bus/wakeup"
               "dsmr-mcp/src/bus/archive"
               "dsmr-mcp/src/bus/zmq"
               "dsmr-mcp/src/bus/selector"
               "dsmr-mcp/src/bus/roster"
               "dsmr-mcp/src/bus/broker"
               "dsmr-mcp/src/bus/envelope"
               "dsmr-mcp/src/bus/heartbeat"
               "dsmr-mcp/src/bus/status"
               "dsmr-mcp/src/bus/bus"
               "dsmr-mcp/src/bus/agent"
               "dsmr-mcp/src/tools/bus-helpers"
               "dsmr-mcp/src/tools/bus-publish"
               "dsmr-mcp/src/tools/bus-receive"
               "dsmr-mcp/src/tools/bus-status"
               "dsmr-mcp/src/tools/bus-inspect"
               "dsmr-mcp/src/tools/bus-roster"
               "dsmr-mcp/src/tools/bus-leave"
               "dsmr-mcp/src/bus-listener")
  :in-order-to ((test-op (test-op "dsmr-mcp/tests"))))

(asdf:defsystem "dsmr-mcp/release"
  :description "The closure a release server core loads: the server, its installer, and the HyperSpec lookup."
  :author "Brian O'Reilly <fade@deepsky.com>"
  :license "AGPL-3.0-or-later"
  :depends-on ("dsmr-mcp"
               "dsmr-mcp/src/install"
               "clhs"))

(asdf:defsystem "dsmr-mcp/tests"
  :class :package-inferred-system
  :description "Test suite for dsmr-mcp."
  :depends-on ("zebra"
               "slynk"
               "dsmr-mcp"
               "dsmr-mcp/tests/smoke-test"
               "dsmr-mcp/tests/support/json-asserts"
               "dsmr-mcp/tests/support/zebra-report"
               "dsmr-mcp/tests/support/slynk-fixture"
               "dsmr-mcp/tests/support/bounded-eval"
               "dsmr-mcp/tests/support/portability-guard"
               "dsmr-mcp/tests/support/env-fixture"
               "dsmr-mcp/tests/support/gated-load-fixture"
               "dsmr-mcp/tests/state/session-test"
               "dsmr-mcp/tests/release/guard-test"
               "dsmr-mcp/tests/release/support-package-test"
               "dsmr-mcp/tests/protocol/handshake-test"
               "dsmr-mcp/tests/protocol/version-negotiation-test"
               "dsmr-mcp/tests/protocol/strict-initialize-test"
               "dsmr-mcp/tests/protocol/tools-list-test"
               "dsmr-mcp/tests/protocol/tools-doc-parity-test"
               "dsmr-mcp/tests/protocol/tools-call-test"
               "dsmr-mcp/tests/protocol/prompts-test"
               "dsmr-mcp/tests/protocol/argument-validation-test"
               "dsmr-mcp/tests/protocol/wire-string-normalization-test"
               "dsmr-mcp/tests/transport/stdio-test"
               "dsmr-mcp/tests/transport/concurrent-dispatch-test"
               "dsmr-mcp/tests/transport/stdio-envrc-question-test"
               "dsmr-mcp/tests/orphan-test"
               "dsmr-mcp/tests/run-test"
               "dsmr-mcp/tests/attach/repl-eval-attach-test"
               "dsmr-mcp/tests/attach/registry-test"
               "dsmr-mcp/tests/log/log-test"
               "dsmr-mcp/tests/dispatch/mode-router-test"
               "dsmr-mcp/tests/dispatch/result-content-guard-test"
               "dsmr-mcp/tests/hermetic/inspect-test"
               "dsmr-mcp/tests/hermetic/pool-settings-test"
               "dsmr-mcp/tests/hermetic/pool-records-test"
               "dsmr-mcp/tests/hermetic/pool-pressure-agent-test"
               "dsmr-mcp/tests/hermetic/hibernate-helpers-test"
               "dsmr-mcp/tests/hermetic/worker-client-test"
               "dsmr-mcp/tests/hermetic/subject-asd-files-test"
               "dsmr-mcp/tests/attach/inspect-test"
               "dsmr-mcp/tests/attach/inspect-thread-test"
               "dsmr-mcp/tests/attach/inspect-restart-test"
               "dsmr-mcp/tests/attach/inspect-condition-test"
               "dsmr-mcp/tests/support/fs-fixture"
               "dsmr-mcp/tests/support/git-fixture"
               "dsmr-mcp/tests/support/socket-scratch-test"
               "dsmr-mcp/tests/git/git-primitives-test"
               "dsmr-mcp/tests/repo/repo-classify-test"
               "dsmr-mcp/tests/exclude/project-exclude-test"
               "dsmr-mcp/tests/exclude/project-exclude-record-test"
               "dsmr-mcp/tests/fs/sandbox-test"
               "dsmr-mcp/tests/fs/symlink-escape-test"
               "dsmr-mcp/tests/fs/project-root-test"
               "dsmr-mcp/tests/fs/fs-verbs-test"
               "dsmr-mcp/tests/fs/lisp-read-file-test"
               "dsmr-mcp/tests/lisp-edit-form-test"
               "dsmr-mcp/tests/lisp-patch-form-test"
               "dsmr-mcp/tests/lisp-edit-comment-test"
               "dsmr-mcp/tests/validate-test"
               "dsmr-mcp/tests/read-time-eval-test"
               "dsmr-mcp/tests/read-time-eval-edge-test"
               "dsmr-mcp/tests/clgrep-test"
               "dsmr-mcp/tests/code-intelligence/code-core-test"
               "dsmr-mcp/tests/code-intelligence/code-find-test"
               "dsmr-mcp/tests/code-intelligence/code-describe-test"
               "dsmr-mcp/tests/code-intelligence/code-find-refs-test"
               "dsmr-mcp/tests/code-intelligence/load-system-test"
               "dsmr-mcp/tests/code-intelligence/run-tests-test"
               "dsmr-mcp/tests/notify/notify-test"
               "dsmr-mcp/tests/attach/probe-test"
               "dsmr-mcp/tests/attach/call-lock-test"
               "dsmr-mcp/tests/transport/tcp-test"
               "dsmr-mcp/tests/transport/http-test"
               "dsmr-mcp/tests/transport/transport-parity-test"
               "dsmr-mcp/tests/support/lsp-mock"
               "dsmr-mcp/tests/lsp/client-test"
               "dsmr-mcp/tests/lsp/document-test"
               "dsmr-mcp/tests/lsp/bridge-test"
               "dsmr-mcp/tests/shape/project-shape-test"
               "dsmr-mcp/tests/doctor/project-deviation-test"
               "dsmr-mcp/tests/doctor/project-assess-test"
               "dsmr-mcp/tests/doctor/project-debt-test"
               "dsmr-mcp/tests/doctor/project-gate-scan-test"
               "dsmr-mcp/tests/doctor/project-doctor-test"
               "dsmr-mcp/tests/doctor/project-licence-test"
               "dsmr-mcp/tests/doctor/project-hook-test"
               "dsmr-mcp/tests/scaffold/project-scaffold-test"
               "dsmr-mcp/tests/scaffold/project-scaffold-shape-test"
               "dsmr-mcp/tests/clhs/clhs-lookup-test"
               "dsmr-mcp/tests/memory/memory-pages-test"
               "dsmr-mcp/tests/memory/memory-search-test"
               "dsmr-mcp/tests/memory/memory-search-tool-test"
               "dsmr-mcp/tests/install/config-test"
               "dsmr-mcp/tests/envrc-template/envrc-template-test"
               "dsmr-mcp/tests/envrc-template/envrc-vars-test"
               "dsmr-mcp/tests/scaffold/project-scaffold-envrc-test"
               "dsmr-mcp/tests/elicitation/elicitation-test"
               "dsmr-mcp/tests/elicitation/launch-trigger-test"
               "dsmr-mcp/tests/elicitation/envrc-consent-schema-test"
               "dsmr-mcp/tests/install/defaults-test"
               "dsmr-mcp/tests/install/install-binary-test"
               "dsmr-mcp/tests/install/hooks-test"
               "dsmr-mcp/tests/install/install-entry-hook-test"
               "dsmr-mcp/tests/install/worktree-permissions-test"
               "dsmr-mcp/tests/slynk-port-test"
               "dsmr-mcp/tests/bus/wal-test"
               "dsmr-mcp/tests/bus/cursor-test"
               "dsmr-mcp/tests/bus/cursor-reap-test"
               "dsmr-mcp/tests/bus/selector-test"
               "dsmr-mcp/tests/bus/roster-test"
               "dsmr-mcp/tests/bus/envelope-test"
               "dsmr-mcp/tests/bus/agent-id-validation-test"
               "dsmr-mcp/tests/bus/election-test"
               "dsmr-mcp/tests/bus/status-test"
               "dsmr-mcp/tests/bus/broker-image-test"
               "dsmr-mcp/tests/bus/wakeup-test"
               "dsmr-mcp/tests/bus/watch-test"
               "dsmr-mcp/tests/bus/watch-leaf-isolation-test"
               "dsmr-mcp/tests/bus/hostfiles-test"
               "dsmr-mcp/tests/bus/inert-read-test"
               "dsmr-mcp/tests/bus/host-conditions-test"
               "dsmr-mcp/tests/bus/host-memory-test"
               "dsmr-mcp/tests/bus/host-fleetlog-test"
               "dsmr-mcp/tests/bus/host-identity-test"
               "dsmr-mcp/tests/bus/host-registry-test"
               "dsmr-mcp/tests/bus/host-buswatch-test"
               "dsmr-mcp/tests/bus/host-brokers-test"
               "dsmr-mcp/tests/bus/host-service-test"
               "dsmr-mcp/tests/bus/stranded-baseline-test"
               "dsmr-mcp/tests/bus/archive-test"
               "dsmr-mcp/tests/bus/zmq-test"
               "dsmr-mcp/tests/bus/flow-test"
               "dsmr-mcp/tests/bus/agent-test"
               "dsmr-mcp/tests/bus/self-echo-test"
               "dsmr-mcp/tests/tools/bus-identity-test"
               "dsmr-mcp/tests/tools/bus-receive-test"
               "dsmr-mcp/tests/tools/status-fields-test"
               "dsmr-mcp/tests/tools/bus-roster-test"
               "dsmr-mcp/tests/tools/bus-addressing-test"
               "dsmr-mcp/tests/tools/attach-reset-test"
               "dsmr-mcp/tests/tools/backend-status-test"
               "dsmr-mcp/tests/tools/bus-inspect-test"
               "dsmr-mcp/tests/tools/reset-local-test"
               "dsmr-mcp/tests/tools/reset-peer-test"
               "dsmr-mcp/tests/tools/restart-process-test"
               "dsmr-mcp/tests/tools/project-doctor-tool-test"
               "dsmr-mcp/tests/bus-listener-test"
               "dsmr-mcp/tests/report/axis-summary-test"
               "dsmr-mcp/tests/support/test-watchdog-test")
  :perform (test-op (o c)
                    (declare (ignore o))
                    (let* ((test-package-names
                            (remove-if-not
                             (lambda (dep)
                               (and (stringp dep)
                                    (uiop:string-prefix-p "dsmr-mcp/tests/" dep)))
                             (asdf:system-depends-on c)))
                           (any-failed nil)
                           (executed 0)
                           ;; Resolved at run time on purpose: ASDF reads this file
                           ;; before zebra is loaded, so the class cannot be named
                           ;; literally here.
                           (test-result-class (uiop:find-symbol* :test-result :zebra)))
                      ;; A filter that selects no package at all is a wiring fault, not a
                      ;; verdict on the code: nothing ran, so nothing was judged.
                      (when (null test-package-names)
                        (error "dsmr-mcp/tests: no test packages were selected: no ~
                                dependency carries the dsmr-mcp/tests/ prefix. Check ~
                                that the test systems are still listed as ~
                                dependencies under that prefix."))
                      (dolist (name test-package-names)
                        (let* ((package (or (find-package (string-upcase name))
                                            (error "Test package ~S not loaded." name)))
                               (result (uiop:symbol-call :zebra :test package)))
                          ;; Count the test results this run produced. Zebra creates one
                          ;; for each test the runner reaches, before its body runs, so
                          ;; this counts tests reached, skipped tests included, not
                          ;; bodies executed. The vector holds the individual checks
                          ;; too, so it has to be filtered: its raw length is not a
                          ;; test count.
                          (incf executed
                                (count-if (lambda (r) (typep r test-result-class))
                                          (uiop:symbol-call :zebra :results result)))
                          (when (uiop:symbol-call :zebra :results-with-status
                                                  :failed result)
                            (setf any-failed t))))
                      ;; A package holding no tests answers exactly as a package whose
                      ;; tests all passed, so a failures-only check reads an empty run
                      ;; as a green one.
                      (when (zerop executed)
                        (error "dsmr-mcp/tests: registration fault: ~D test ~
                                package~:P resolved and produced no test results, so ~
                                no test was registered or reached. Check that the ~
                                tests in those packages are still registered."
                               (length test-package-names)))
                      (when any-failed
                        (error "dsmr-mcp/tests: one or more zebra tests failed.")))))

;; Slow cross-process integration tests, kept OUT of the fast dsmr-mcp/tests
;; umbrella so the inner-loop suite stays quick. Each leaf here spawns a real
;; dsmr-mcp server subprocess (~10-12s/scenario) and skips cleanly when the
;; environment cannot spawn one. Run explicitly: (asdf:test-system "dsmr-mcp/tests/integration").
;; Each test runs under the per-test bound in tests/support/test-watchdog.lisp.

(asdf:defsystem "dsmr-mcp/tests/integration"
  :class :package-inferred-system
  :description "Slow cross-process integration tests for dsmr-mcp."
  :depends-on ("zebra"
               "com.inuoe.jzon"
               "slynk"
               "dsmr-mcp"
               "dsmr-mcp/tests/support/test-watchdog"
               "dsmr-mcp/tests/integration/stdio-elicitation-test"
               "dsmr-mcp/tests/integration/transport/stdio-integration-test"
               "dsmr-mcp/tests/integration/transport/bridge-test"
               "dsmr-mcp/tests/integration/attach/wire-cross-process-test"
               "dsmr-mcp/tests/integration/attach/run-tests-cross-process-test"
               "dsmr-mcp/tests/integration/attach/error-context-guard-test"
               "dsmr-mcp/tests/integration/attach/cancel-test"
               "dsmr-mcp/tests/integration/attach/liveness-wedge-test"
               "dsmr-mcp/tests/integration/attach/reset-race-test"
               "dsmr-mcp/tests/integration/hermetic/cancel-test"
               "dsmr-mcp/tests/integration/hermetic/worker-spawn-test"
               "dsmr-mcp/tests/integration/hermetic/repl-eval-parity-test"
               "dsmr-mcp/tests/integration/hermetic/circuit-breaker-test"
               "dsmr-mcp/tests/integration/hermetic/liveness-wedge-test"
               "dsmr-mcp/tests/integration/hermetic/pool-affinity-test"
               "dsmr-mcp/tests/integration/hermetic/worker-core-spawn-test"
               "dsmr-mcp/tests/integration/hermetic/worker-hibernate-test"
               "dsmr-mcp/tests/integration/hermetic/pool-hibernate-test"
               "dsmr-mcp/tests/integration/hermetic/pool-resume-test"
               "dsmr-mcp/tests/integration/hermetic/pool-requests-test"
               "dsmr-mcp/tests/integration/hermetic/pressure-relief-test"
               "dsmr-mcp/tests/integration/hermetic/subject-tree-worker-test"
               "dsmr-mcp/tests/integration/bus/failover-test"
               "dsmr-mcp/tests/integration/bus/broker-identity-test"
               "dsmr-mcp/tests/integration/bus/segmentation-test"
               "dsmr-mcp/tests/integration/bus/watch-integration-test"
               "dsmr-mcp/tests/integration/bus/watch-detach-integration-test"
               "dsmr-mcp/tests/integration/bus/host-support"
               "dsmr-mcp/tests/integration/bus/host-support-test"
               "dsmr-mcp/tests/integration/bus/host-cli-test"
               "dsmr-mcp/tests/integration/bus/host-restore-test"
               "dsmr-mcp/tests/integration/bus/fleet-log-wake-test"
               "dsmr-mcp/tests/integration/bus/host-adoption-test"
               "dsmr-mcp/tests/integration/bus/host-lifecycle-test"
               "dsmr-mcp/tests/integration/bus/host-service-test"
               "dsmr-mcp/tests/integration/bus/host-ownership-test"
               "dsmr-mcp/tests/integration/bus/host-migration-test"
               "dsmr-mcp/tests/integration/scripts/launcher-supervise-test"
               "dsmr-mcp/tests/integration/scripts/launcher-release-test"
               "dsmr-mcp/tests/integration/release/seal-test"
               "dsmr-mcp/tests/integration/release/release-ties-test")
  :perform (test-op (o c)
                    (declare (ignore o))
                    (let* ((test-package-names
                            (remove-if-not
                             (lambda (dep)
                               (and (stringp dep)
                                    (uiop:string-prefix-p "dsmr-mcp/tests/integration/" dep)))
                             (asdf:system-depends-on c))))
                      ;; Called through SYMBOL-CALL: ASDF reads this file before the
                      ;; runner's package exists.
                      (multiple-value-bind (any-failed reports stopped)
                          (uiop:symbol-call :dsmr-mcp/tests/support/test-watchdog
                                            :run-test-packages
                                            test-package-names)
                        (declare (ignore reports))
                        (when any-failed
                          (error "dsmr-mcp/tests/integration: one or more zebra tests failed.~
                                  ~@[~%Stopped at the per-test bound: ~{~A~^, ~}~]"
                                 stopped))))))
