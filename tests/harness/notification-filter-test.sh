#!/usr/bin/env bash
# Drives harness/hooks/notification-filter.sh with recorded Notification input
# (tests/harness/fixtures/notification, provenance in SOURCE).
#
# A stub notify-send records each call as one JSON array of its arguments. The
# hook detaches notify-send, so a case waits for the call to land. Every case
# checks the hook's exit status (0), its stdout (empty), and either no call
# (dropped) or exactly one call with the expected argument array (forwarded).
# Each run_case dropped case also runs against a hook that forwards everything,
# and each run_case forwarded case against a hook that drops everything; the
# case must fail there. The run_plain case, and the cases with their own
# mutated hook copy (stdout, escaping, multi-value input, no notify-send,
# detach), are controlled separately. A case that passes both ways proves nothing.
set -eu -o pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
hook="$root/harness/hooks/notification-filter.sh"
fx="$root/tests/harness/fixtures/notification"
jq=$(command -v jq) || { echo "notification-filter-test: jq not found on PATH" >&2; exit 1; }
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

stubbin="$tmp/bin"
mkdir -p "$stubbin" "$tmp/fallback-repo"
calls="$tmp/calls"
cat >"$stubbin/notify-send" <<'STUB'
#!/bin/sh
"$JQ" -cn '$ARGS.positional' --args -- "$@" >>"$CALLS"
exit "${STUB_RC:-0}"
STUB
chmod +x "$stubbin/notify-send"

# Stub hooks for the red controls.
cat >"$tmp/forward-all.sh" <<'STUB'
#!/bin/sh
cat >/dev/null
notify-send "--app-name=Claude Code" -u normal -- "stub: Claude Code" "stub"
STUB
cat >"$tmp/drop-all.sh" <<'STUB'
#!/bin/sh
cat >/dev/null
STUB

pass=0 fail=0 controls=0

# invoke HOOK INPUT [WORKDIR]: sets rc, out, and the calls file.
rc=0 errs=''
pathx=''
invoke() {
  : >"$calls"
  rc=0
  # pathx, when set, replaces PATH wholly; errs keeps the hook's stderr and
  # $tmp/stdout its stdout.
  (cd "${3:-$tmp}" && PATH="${pathx:-$stubbin:$PATH}" CALLS="$calls" JQ="$jq" /bin/sh "$1" <"$2" >"$tmp/stdout" 2>"$tmp/errs") || rc=$?
  errs=$(cat "$tmp/errs")
}

# settle KIND: waits for the detached notify-send of a forwarded case to record
# its call, and gives a dropped case time to show a call it should not make.
# The all-forwarding and all-dropping stubs call notify-send synchronously.
settle() {
  local i
  case "$h" in "$tmp/forward-all.sh" | "$tmp/drop-all.sh") return 0 ;; esac
  if [ "$1" = drop ]; then sleep 0.3; return 0; fi
  for i in $(seq 60); do
    [ -s "$calls" ] && break
    sleep 0.05
  done
  sleep 0.1
}

# verdict KIND INPUT [EXPECTED [WORKDIR]] with HOOK in $h: prints nothing and
# returns 0 when the hook behaves as KIND (drop or forward) says.
verdict() {
  local kind=$1 input=$2 want=${3:-} dir=${4:-}
  invoke "$h" "$input" "$dir"
  [ "$rc" -eq 0 ] || { why="exit $rc"; return 1; }
  [ ! -s "$tmp/stdout" ] || { why="stdout not empty: $(od -c "$tmp/stdout" | head -n 1)"; return 1; }
  case "$errs" in *"not found"*) why="hook ran a command missing from its PATH: $errs"; return 1 ;; esac
  settle "$kind"
  if [ "$kind" = drop ]; then
    [ ! -s "$calls" ] || { why="dropped, but called: $(cat "$calls")"; return 1; }
  else
    [ "$(wc -l <"$calls")" -eq 1 ] || { why="forwarded, but calls are: $(cat "$calls")"; return 1; }
    [ "$(cat "$calls")" = "$want" ] || { why="forwarded with $(cat "$calls"), want $want"; return 1; }
  fi
}

why=
# run_case TAG DETAIL KIND INPUT [EXPECTED [WORKDIR]]: real hook must pass,
# the opposite stub must fail.
run_case() {
  local tag=$1 detail=$2 kind=$3 input=$4 want=${5:-} dir=${6:-} stub
  h=$hook
  if verdict "$kind" "$input" "$want" "$dir"; then
    pass=$((pass + 1)); echo "ok [$tag] $detail"
  else
    fail=$((fail + 1)); echo "FAIL [$tag] $why"
  fi
  if [ "$kind" = drop ]; then stub=$tmp/forward-all.sh; else stub=$tmp/drop-all.sh; fi
  h=$stub
  if verdict "$kind" "$input" "$want" "$dir"; then
    fail=$((fail + 1)); echo "FAIL [$tag] control $(basename "$stub") also passed"
  else
    controls=$((controls + 1))
  fi
  if [ "$kind" = forward ] && [ -z "$pathx" ]; then
    fwd_tags+=("$tag"); fwd_inputs+=("$input"); fwd_wants+=("$want"); fwd_dirs+=("$dir")
  fi
}
fwd_tags=() fwd_inputs=() fwd_wants=() fwd_dirs=()

# run_plain TAG DETAIL KIND INPUT [EXPECTED [WORKDIR]]: the real hook only, for
# cases that assert the exit status and stdout (and the calls when given).
run_plain() {
  local tag=$1 detail=$2
  h=$hook
  if verdict "${@:3}"; then
    pass=$((pass + 1)); echo "ok [$tag] $detail"
  else
    fail=$((fail + 1)); echo "FAIL [$tag] $why"
  fi
}

# variant NAME JQ-FILTER FIXTURE: writes a changed copy of a recorded fixture to $tmp/NAME.json.
variant() { jq "$2" "$fx/$3" >"$tmp/$1.json"; }

# want URGENCY FIXTURE-OR-FILE [SUFFIX]: the expected argument array for the
# summary and body rules, from the file's own cwd, title, and message.
want() {
  jq -c --arg u "$1" --arg s "${3:-}" '
    [ "--app-name=Claude Code", "-u", $u, "--",
      ((.cwd | split("/") | map(select(. != "")) | last) + ": " + ((.title | select(type == "string" and . != "")) // "Claude Code")),
      (((.message | select(type == "string" and . != "")) // "(no message)") + $s) ]' "$2"
}

# Recorded input.
run_case drop-idle_prompt "recorded" drop "$fx/idle_prompt.json"
run_case forward-permission_prompt "recorded" forward "$fx/permission_prompt.json" "$(want critical "$fx/permission_prompt.json")"
run_case forward-elicitation_dialog "recorded" forward "$fx/elicitation_dialog.json" "$(want critical "$fx/elicitation_dialog.json")"

# Every other documented type, from a recorded file unless recorded itself.
for t in auth_success elicitation_complete agent_completed quota_auto_resume_fired; do
  variant "d-$t" ".notification_type = \"$t\"" idle_prompt.json
  run_case "drop-$t" "derived from idle_prompt" drop "$tmp/d-$t.json"
done
run_case drop-elicitation_response "recorded" drop "$fx/elicitation_response.json"
for t in elicitation_url_dialog agent_needs_input quota_auto_resume_stale; do
  variant "f-$t" ".notification_type = \"$t\"" permission_prompt.json
  run_case "forward-$t" "derived from permission_prompt, critical" forward "$tmp/f-$t.json" "$(want critical "$tmp/f-$t.json")"
done
for t in auth_storage_failure quota_auto_resume_disabled plugin_notification; do
  variant "f-$t" ".notification_type = \"$t\"" permission_prompt.json
  run_case "forward-$t" "derived from permission_prompt, normal" forward "$tmp/f-$t.json" "$(want normal "$tmp/f-$t.json")"
done

# A type in no list, and a type that is missing or not a string, is forwarded.
variant unknown '.notification_type = "some_future_type"' permission_prompt.json
run_case unknown-type "derived from permission_prompt" forward "$tmp/unknown.json" "$(want normal "$tmp/unknown.json" $'\ntype: some_future_type')"
variant missing 'del(.notification_type)' permission_prompt.json
run_case missing-type "derived from permission_prompt" forward "$tmp/missing.json" "$(want normal "$tmp/missing.json" $'\ntype: none')"
variant empty '.notification_type = ""' permission_prompt.json
run_case empty-type "derived from permission_prompt" forward "$tmp/empty.json" "$(want normal "$tmp/empty.json" $'\ntype: none')"
variant nonstring '.notification_type = 7' permission_prompt.json
run_case non-string-type "derived from permission_prompt" forward "$tmp/nonstring.json" "$(want normal "$tmp/nonstring.json" $'\ntype: none')"

# Summary and body rules.
variant titled '.title = "subagent-routing"' permission_prompt.json
run_case title "derived from permission_prompt" forward "$tmp/titled.json" "$(want critical "$tmp/titled.json")"
variant nomsg '.message = ""' permission_prompt.json
run_case no-message "derived from permission_prompt" forward "$tmp/nomsg.json" "$(want critical "$tmp/nomsg.json")"
variant slash '.cwd = "/home/x/rhizome/"' permission_prompt.json
run_case repo-trailing-slash "derived from permission_prompt" forward "$tmp/slash.json" "$(want critical "$tmp/slash.json")"
variant nocwd 'del(.cwd)' permission_prompt.json
variant fallbackcwd '.cwd = "/x/fallback-repo"' permission_prompt.json
run_case repo-from-working-dir "derived from permission_prompt" forward "$tmp/nocwd.json" "$(want critical "$tmp/fallbackcwd.json")" "$tmp/fallback-repo"

# Input the hook cannot read is forwarded with the generic text.
unreadable=$(jq -cn '["--app-name=Claude Code", "-u", "normal", "--", "fallback-repo: Claude Code", "(unreadable notification)\ntype: none"]')
printf '%s' '"just a string"' >"$tmp/string.json"
printf '%s' 'not json' >"$tmp/garbage.json"
: >"$tmp/blank.json"
run_case not-an-object "derived: a JSON string" forward "$tmp/string.json" "$unreadable" "$tmp/fallback-repo"
run_case unreadable-input "derived: not JSON" forward "$tmp/garbage.json" "$unreadable" "$tmp/fallback-repo"
run_case empty-input "derived: no input" forward "$tmp/blank.json" "$unreadable" "$tmp/fallback-repo"

# sandbox NAME CMD...: prints a directory holding links to exactly the named
# commands. The hook's own commands are cat, basename, jq, notify-send, and
# timeout; a case removes one by leaving it out. A missing command fails a case
# through verdict only where the hook leaves its "not found" message on stderr,
# which the notify-send call does not, so no-notify-send watches jq instead.
sandbox() {
  local dir=$tmp/sandbox-$1 c
  shift
  mkdir -p "$dir"
  for c in "$@"; do
    if [ "$c" = notify-send ]; then ln -s "$stubbin/notify-send" "$dir/$c"; else ln -s "$(command -v "$c")" "$dir/$c"; fi
  done
  printf '%s' "$dir"
}
pathx=$(sandbox nojq cat basename notify-send)
run_case no-jq "recorded idle_prompt, jq absent from PATH" forward "$fx/idle_prompt.json" "$unreadable" "$tmp/fallback-repo"

# Counts the hook's jq calls, to show it stops before parsing when notify-send is absent.
cat >"$tmp/spy-jq" <<STUB
#!/bin/sh
echo run >>"$tmp/spy"
exec "$jq" "\$@"
STUB
chmod +x "$tmp/spy-jq"
nosend_dir=$(sandbox nosend cat basename)
ln -s "$tmp/spy-jq" "$nosend_dir/jq"

# no_send_ok HOOK: notify-send absent from PATH; the hook exits 0 with empty
# stdout, makes no call, and never runs jq.
no_send_ok() {
  h=$1 pathx=$nosend_dir
  : >"$tmp/spy"
  verdict drop "$fx/permission_prompt.json" || { pathx=; return 1; }
  pathx=
  [ ! -s "$tmp/spy" ] || { why="notify-send absent, but the hook ran jq"; return 1; }
}
if no_send_ok "$hook"; then
  pass=$((pass + 1)); echo "ok [no-notify-send] recorded permission_prompt, notify-send absent from PATH"
else
  fail=$((fail + 1)); echo "FAIL [no-notify-send] $why"
fi
sed '/^command -v notify-send/d' "$hook" >"$tmp/no-guard.sh"
if cmp -s "$tmp/no-guard.sh" "$hook"; then
  fail=$((fail + 1)); echo "FAIL [no-notify-send] mutation left the hook unchanged"
elif no_send_ok "$tmp/no-guard.sh"; then
  fail=$((fail + 1)); echo "FAIL [no-notify-send] control passed with the guard deleted"
else
  controls=$((controls + 1))
fi

# Not controlled: notify-send runs detached, so its exit status cannot reach the hook's.
STUB_RC=1 run_plain notify-send-fails "recorded permission_prompt, stub exits 1" forward "$fx/permission_prompt.json" "$(want critical "$fx/permission_prompt.json")"

# Text that starts with a hyphen is not read as an option.
variant inject '.message = "--version" | .cwd = "/home/x/-rf"' permission_prompt.json
run_case option-injection "derived from permission_prompt" forward "$tmp/inject.json" \
  "$(jq -cn '["--app-name=Claude Code", "-u", "critical", "--", "-rf: Claude Code", "--version"]')"

# Body markup: & < > in the message, title, and type reach notify-send escaped.
# Derived: no recorded notification carries markup.
variant markup '.message = "a <b>&</b> <a href=\"file:///etc\">x</a>" | .title = "t&<u>" | .notification_type = "x<&>y"' permission_prompt.json
markup_want=$(jq -cn '["--app-name=Claude Code", "-u", "normal", "--",
  "notify-probe-repo: t&amp;&lt;u&gt;",
  "a &lt;b&gt;&amp;&lt;/b&gt; &lt;a href=\"file:///etc\"&gt;x&lt;/a&gt;\ntype: x&lt;&amp;&gt;y"]')
run_case markup-escaped "derived from permission_prompt" forward "$tmp/markup.json" "$markup_want"

# Input holding several JSON values is unreadable, so it is forwarded.
printf '%s' '"x" {"notification_type":"idle_prompt"}' >"$tmp/multi.json"
run_case multiple-values "derived: a string, then an idle_prompt object" forward "$tmp/multi.json" "$unreadable" "$tmp/fallback-repo"

# must_fail TAG MUTANT KIND INPUT [EXPECTED [WORKDIR]]: the mutated hook copy
# MUTANT must fail the case.
must_fail() {
  local tag=$1 mut=$2
  shift 2
  h=$mut
  if cmp -s "$mut" "$hook"; then
    fail=$((fail + 1)); echo "FAIL [$tag] mutation left the hook unchanged"
  elif verdict "$@"; then
    fail=$((fail + 1)); echo "FAIL [$tag] control passed with the mutation"
  else
    controls=$((controls + 1))
  fi
}
sed 's/^esc=.*/esc=/' "$hook" >"$tmp/no-escape.sh"
must_fail markup-escaped "$tmp/no-escape.sh" forward "$tmp/markup.json" "$markup_want"
sed "s#jq -en 'input | type == \"object\"'#jq -e 'type == \"object\"'#" "$hook" >"$tmp/last-value.sh"
must_fail multiple-values "$tmp/last-value.sh" forward "$tmp/multi.json" "$unreadable" "$tmp/fallback-repo"
sed 's/^exit 0$/echo; exit 0/' "$hook" >"$tmp/blank-line.sh"
must_fail blank-stdout "$tmp/blank-line.sh" forward "$fx/permission_prompt.json" "$(want critical "$fx/permission_prompt.json")"

# Detach and bound: a notify-send that sleeps 20 s must neither hold the hook
# (under 1 s) nor outlive the 5 s timeout by more than a few seconds.
slowbin=$tmp/slowbin
mkdir -p "$slowbin"
cat >"$slowbin/notify-send" <<STUB
#!/bin/sh
echo \$\$ >"$tmp/slowpid"
exec sleep 20
STUB
chmod +x "$slowbin/notify-send"
detach_ok() {
  local t0 t1 pid i
  h=$1
  : >"$tmp/slowpid"
  pathx="$slowbin:$PATH"
  t0=$(date +%s%N); invoke "$1" "$fx/permission_prompt.json"; t1=$(date +%s%N)
  pathx=
  [ "$rc" -eq 0 ] || { why="exit $rc"; return 1; }
  [ ! -s "$tmp/stdout" ] || { why="stdout not empty"; return 1; }
  [ $(((t1 - t0) / 1000000)) -lt 1000 ] || { why="hook took $(((t1 - t0) / 1000000)) ms while notify-send slept 20 s, want under 1000"; return 1; }
  for i in $(seq 20); do [ -s "$tmp/slowpid" ] && break; sleep 0.05; done
  pid=$(cat "$tmp/slowpid")
  [ -n "$pid" ] || { why="the slow notify-send stub never ran"; return 1; }
  for i in $(seq 80); do
    kill -0 "$pid" 2>/dev/null || return 0
    sleep 0.1
  done
  kill "$pid" 2>/dev/null || true
  why="notify-send still running 8 s after the hook returned, want it ended by timeout"
  return 1
}
if detach_ok "$hook"; then
  pass=$((pass + 1)); echo "ok [detach-and-bound] hook returns under 1 s, slow notify-send ended by timeout"
else
  fail=$((fail + 1)); echo "FAIL [detach-and-bound] $why"
fi
sed 's/ & )$/ )/' "$hook" >"$tmp/synchronous.sh"
sed 's/^command -v timeout.*//' "$hook" >"$tmp/unbounded.sh"
for m in synchronous unbounded; do
  if cmp -s "$tmp/$m.sh" "$hook"; then
    fail=$((fail + 1)); echo "FAIL [detach-and-bound] $m mutation left the hook unchanged"
  elif detach_ok "$tmp/$m.sh"; then
    fail=$((fail + 1)); echo "FAIL [detach-and-bound] control passed with the $m hook"
  else
    controls=$((controls + 1))
  fi
done

# Urgency control: a copy of the hook with the two urgencies swapped must fail
# every forwarded run_case above that runs on the default PATH (the no-jq case
# and the run_plain cases are not included).
sed -e 's/critical/@@/g' -e 's/normal/critical/g' -e 's/@@/normal/g' "$hook" >"$tmp/swapped.sh"
swapped_bad=0
for i in "${!fwd_tags[@]}"; do
  h=$tmp/swapped.sh
  if verdict forward "${fwd_inputs[$i]}" "${fwd_wants[$i]}" "${fwd_dirs[$i]}"; then
    swapped_bad=$((swapped_bad + 1)); echo "FAIL [${fwd_tags[$i]}] passed with urgencies swapped"
  else
    controls=$((controls + 1))
  fi
done
if [ "${#fwd_tags[@]}" -eq 0 ]; then
  fail=$((fail + 1)); echo "FAIL [urgency-control] no forwarded cases recorded"
elif [ "$swapped_bad" -eq 0 ]; then
  pass=$((pass + 1)); echo "ok [urgency-control] ${#fwd_tags[@]} forwarded cases fail with the urgencies swapped"
else
  fail=$((fail + 1))
fi
echo "notification-filter: $pass passed, $fail failed, $controls red controls"
[ "$fail" -eq 0 ]
