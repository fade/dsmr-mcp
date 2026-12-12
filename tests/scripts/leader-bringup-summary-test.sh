#!/usr/bin/env bash
#
# Out of band test of skills/leader/bringup-summary.sh, run by
# `make test-leader-bringup-summary`.
#
# Real: git in scratch repositories, scripts/fleet-member.sh,
# skills/leader/gsd-drift.sh and skills/leader/worktree-sister-status.sh.
# Stubs replaying recorded output: the bus watcher (--check-live and
# --host-status answers recorded from the real binary) and the stall check.
# gh is a stub that logs its argv. Nothing reaches kitty, a bus, a session, or
# the operator's configuration. Fixture provenance is in
# tests/scripts/fixtures/leader-bringup-summary/SOURCE and the two
# fixtures/bus-watch-* and host-status directories.
#
# Usage: tests/scripts/leader-bringup-summary-test.sh

set -uo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
SCRIPT=$REPO_ROOT/skills/leader/bringup-summary.sh
FIXROOT=$REPO_ROOT/tests/scripts/fixtures
BS=$FIXROOT/leader-bringup-summary
PLAN=.planning

# Isolation: no DSMR_ setting, kitty socket, or git configuration from the
# calling shell.
while IFS= read -r v; do unset "$v"; done < <(env | sed -n 's/^\(DSMR_[A-Za-z0-9_]*\)=.*/\1/p')
unset KITTY_LISTEN_ON KITTY_WINDOW_ID GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GH LISP_WORKSPACE
WORK=$(mktemp -d "${TMPDIR:-/tmp}/leader-bringup-summary-test.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
WORK=$(cd "$WORK" && pwd -P)
export HOME=$WORK/home XDG_STATE_HOME=$WORK/state XDG_CONFIG_HOME=$WORK/config XDG_CACHE_HOME=$WORK/cache
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=$WORK/gitconfig
mkdir -p "$HOME" "$XDG_CONFIG_HOME"
cat >"$GIT_CONFIG_GLOBAL" <<'EOF'
[user]
	name = Fixture
	email = fixture@example.invalid
[init]
	defaultBranch = main
[commit]
	gpgsign = false
EOF

PASSED=0
FAILED=0
ok()   { printf '  ok    %s\n' "$1"; PASSED=$((PASSED + 1)); return 0; }
bad()  { printf '  FAIL  %s\n        %s\n' "$1" "${2:-}"; FAILED=$((FAILED + 1)); return 0; }
note() { printf '\n%s\n' "$1"; }

# if/else, not `cond && ok || bad`, which would also report the failure branch
# whenever ok returns non-zero.
try() {
    local label=$1 detail=$2
    shift 2
    if "$@"; then ok "$label"; else bad "$label" "$detail"; fi
}

has()   { grep -qF -- "$2" <<<"$1"; }
lacks() { ! grep -qF -- "$2" <<<"$1"; }
# cnt_is TEXT REGEX N: lines of TEXT matching REGEX number N.
cnt_is() { [[ $(grep -cE -- "$2" <<<"$1") -eq $3 ]]; }
rc_is()  { [[ $RC -eq $1 ]]; }

# Stubs live outside every snapshot root and log under $LOGS.
STUBS=$WORK/bin
LOGS=$WORK/logs
CTL=$WORK/ctl
mkdir -p "$STUBS" "$LOGS/answers" "$CTL"
export BSL_LOGS=$LOGS
cat >"$STUBS/dsmr-bus-watch" <<'EOF'
#!/usr/bin/env bash
# Replays recorded answers: --check-live prints the file answers/<agent> (else
# answers/default) with the exit status in <file>.rc; --host-status prints
# host-status. Every call is logged.
printf '%s\n' "$*" >>"$BSL_LOGS/watch.argv"
case ${1:-} in
    --check-live)
        agent='' prev=''
        for a in "$@"; do [ "$prev" = --agent ] && agent=$a; prev=$a; done
        f=$BSL_LOGS/answers/$agent
        [ -f "$f" ] || f=$BSL_LOGS/answers/default
        cat "$f"
        exit "$(cat "$f.rc" 2>/dev/null || echo 0)" ;;
    --host-status)
        cat "$BSL_LOGS/host-status" 2>/dev/null
        exit 0 ;;
    *) exit 99 ;;
esac
EOF
cat >"$STUBS/sister-stall-check.sh" <<'EOF'
#!/usr/bin/env bash
# Replays $BSL_LOGS/stall-out with the exit status in stall-rc. Logged.
printf '%s\n' "$*" >>"$BSL_LOGS/stall.argv"
[ -f "$BSL_LOGS/stall-out" ] && cat "$BSL_LOGS/stall-out"
exit "$(cat "$BSL_LOGS/stall-rc" 2>/dev/null || echo 0)"
EOF
cat >"$STUBS/gh" <<'EOF'
#!/usr/bin/env bash
# Replays $BSL_LOGS/gh-out with the exit status in gh-rc; fails when neither
# exists. Logged.
printf '%s\n' "$*" >>"$BSL_LOGS/gh.argv"
[ -f "$BSL_LOGS/gh-out" ] || exit 1
cat "$BSL_LOGS/gh-out"
exit "$(cat "$BSL_LOGS/gh-rc" 2>/dev/null || echo 0)"
EOF
# scripts/fleet-member.sh is not executable in the tree; the real script runs
# through this wrapper.
cat >"$STUBS/fleet-member.sh" <<EOF
#!/usr/bin/env bash
exec bash "$REPO_ROOT/scripts/fleet-member.sh" "\$@"
EOF
chmod +x "$STUBS"/*

# Answers recorded from the real binary (see fixtures/bus-watch-check-live-*
# and fixtures/host-status SOURCE files).
cp "$FIXROOT/bus-watch-check-live-live.out" "$LOGS/answers/default"
cp "$FIXROOT/host-status/not-installed.out" "$LOGS/host-status"

export DSMR_BUS_WATCH=$STUBS/dsmr-bus-watch
export DSMR_STALL_CHECK=$STUBS/sister-stall-check.sh
export GH=$STUBS/gh
export DSMR_FLEET_MEMBER=$STUBS/fleet-member.sh
export DSMR_GSD_DRIFT=$REPO_ROOT/skills/leader/gsd-drift.sh
export DSMR_WORKTREE_STATUS=$REPO_ROOT/skills/leader/worktree-sister-status.sh

# Workspace: the real directory ws and a symlink ws-link to it. LISP_WORKSPACE
# names the link with a trailing slash, so one repository reaches the script by
# several spellings.
WS=$WORK/ws
mkdir -p "$WS"
ln -s "$WS" "$WORK/ws-link"
export LISP_WORKSPACE=$WORK/ws-link/
LEADER_DIR=$WS/dsmr-mcp
MEMBERS=(alpha bravo charlie delta echo)

# park_file MEMBER MODE: abbrev, full, wrong, two, none.
park_file() {
    local d=$WS/$1 sha pf=$WS/$1/$PLAN/PARK.md
    sha=$(git -C "$d" rev-parse HEAD)
    if [[ $2 == none ]]; then rm -f "$pf"; return 0; fi
    case $2 in
        abbrev) printf 'repo: %s\nsha: %s\nnext: carry on\nwritten: 2026-01-01T00:00:00Z\n' "$1" "${sha:0:9}" ;;
        full)   printf 'repo: %s\nsha: %s\nnext: carry on\nwritten: 2026-01-01T00:00:00Z\n' "$1" "$sha" ;;
        wrong)  printf 'repo: %s\nsha: 0123456789abcdef\nnext: carry on\n' "$1" ;;
        two)    printf 'sha: %s\nhistory:\nsha: %s\n' "$sha" "$sha" ;;
    esac >"$pf"
}

mkrepo() {
    local d=$WS/$1
    git init -q "$d"
    printf 'x\n' >"$d/file"
    git -C "$d" add file
    git -C "$d" commit -qm first
    mkdir -p "$d/$PLAN"
    park_file "$1" "${2:-full}"
}

put_blocked() { # MEMBER FIXTURE|-
    if [[ $2 == - ]]; then rm -f "$WS/$1/$PLAN/BLOCKED.md"; else cp "$BS/$2" "$WS/$1/$PLAN/BLOCKED.md"; fi
}
clear_blocks() {
    local m
    for m in dsmr-mcp "${MEMBERS[@]}"; do put_blocked "$m" -; done
    rm -rf "$LEADER_DIR/$PLAN/sisters" "$WS/alpha/$PLAN/sisters"
}
# clean_state: every park OK, no block, a summary naming the leader's head.
clean_state() {
    local m
    clear_blocks
    for m in "${MEMBERS[@]}"; do park_file "$m" full; done
    park_file alpha abbrev
    park_file dsmr-mcp full
    printf 'commit %s\n' "$(git -C "$LEADER_DIR" rev-parse HEAD)" >"$LEADER_DIR/$PLAN/SUMMARY-clean-SUMMARY.md"
    rm -f "$LOGS"/answers/*.rc
    cp "$FIXROOT/bus-watch-check-live-live.out" "$LOGS/answers/default"
    find "$LOGS/answers" -type f ! -name default -delete
}

mkrepo dsmr-mcp full
for m in "${MEMBERS[@]}"; do mkrepo "$m" full; done
cat >"$LEADER_DIR/$PLAN/STATE.md" <<'EOF'
---
gsd_state_version: "1.0"
milestone: v9.1
current_phase: 7
status: executing
progress:
  status: nested
---

# Project State

## Project Reference

Some text.

## Current Position

Phase: 7 (Widgets) - EXECUTING
Plan: 2 of 4
Status: Executing the second plan

## Accumulated Context

Later text.
EOF
printf 'line one\nline two\n' >"$LEADER_DIR/$PLAN/CURRENT-CONTEXT.md"

# Routing mod: settings name the plugin directory and both files exist.
mkdir -p "$HOME/.claude/mods/subagent-routing/hooks"
: >"$HOME/.claude/mods/subagent-routing/hooks/hooks.json"
: >"$HOME/.claude/mods/subagent-routing/hooks/register.ts"
printf '{"env":{"CLAUDE_CODE_PLUGIN_DIRS":"%s"}}\n' "$HOME/.claude/mods/subagent-routing" >"$HOME/.claude/settings.json"

# Fleet config and map. echo is listed twice, by name and by an absolute path
# through the symlinked workspace.
CFG=$WORK/config-fleet
mkdir -p "$CFG"
export DSMR_FLEET_CONFIG_DIR=$CFG
MAPF=$WORK/map.org
{
    printf '| Name | Root | Role | Bus |\n'
    for m in dsmr-mcp "${MEMBERS[@]}"; do printf '| =%s= | %s | sister | dsmr-mcp |\n' "$m" "$WS/$m"; done
} >"$MAPF"
{
    printf 'scan no\nbus dsmr-mcp\nmap %s\n' "$MAPF"
    printf '%s\n' dsmr-mcp alpha bravo charlie delta echo "$WORK/ws-link/echo"
} >"$CFG/dsmr-mcp.conf"

# shellcheck disable=SC2119,SC2120 # arguments are optional and usually absent
run_summary() {
    OUT=$(cd "$LEADER_DIR" && bash "${SUMMARY:-$SCRIPT}" "$@" 2>"$LOGS/stderr")
    RC=$?
}

snapshot() {
    {
        find "$WS" "$HOME" -printf '%p %y %s %T@\n'
        find "$WS" "$HOME" -type f -print0 | sort -z | xargs -0 sha256sum
    } | sort
}

# ---------------------------------------------------------------- baseline
note "Baseline: every member parked at her head, no block, watch live"
clean_state
touch "$LEADER_DIR/file"
snap_before=$(snapshot)
run_summary
snap_after=$(snapshot)
try "an all-clear run exits 0" "rc=$RC out=$OUT" rc_is 0
try "no line starts with an attention mark" "$OUT" cnt_is "$OUT" '^! ' 0
try "the summary line names the leader and its bus" "$OUT" has "$OUT" "summary leader=dsmr-mcp bus=dsmr-mcp config=$CFG/dsmr-mcp.conf map=$MAPF"
try "the repo line carries the head and the branch" "$OUT" has "$OUT" "repo dsmr-mcp head=$(git -C "$LEADER_DIR" rev-parse --short=7 HEAD) branch=main dirty=0 unpushed-main=? (since last fetch) prs=?"
posn=$(grep -n '^## Current Position' "$LEADER_DIR/$PLAN/STATE.md" | cut -d: -f1)
nxt=$(grep -n '^## Accumulated Context' "$LEADER_DIR/$PLAN/STATE.md" | cut -d: -f1)
try "the state line carries the frontmatter and the position offset" "$OUT" has "$OUT" "state phase=7 status=executing milestone=v9.1 position=L$posn+$((nxt - posn)) size=1KB"
try "the Current Position lines follow" "$OUT" has "$OUT" "  Plan: 2 of 4"
try "the park line carries next:" "$OUT" has "$OUT" "park OK written=2026-01-01T00:00:00Z next: carry on"
try "the context line counts the file" "$OUT" has "$OUT" "context CURRENT-CONTEXT.md 2 lines"
try "the routing mod reads ok" "$OUT" has "$OUT" "routing-mod ok"
try "the roster counts six members" "$OUT" has "$OUT" "roster 6 members (0 need attention)"
try "a live watcher shows its bus and readers" "$OUT" has "$OUT" "watch=live bus=dsmr-mcp readers=1"
try "the not-installed host is one plain line" "$OUT" has "$OUT" "host not-installed"
try "no open block reads as one blocks line" "$OUT" has "$OUT" "blocks 0 open (0 clear)"
try "the run wrote nothing under the workspace or home" "$(diff <(printf '%s\n' "$snap_before") <(printf '%s\n' "$snap_after") | head -5)" \
    test "$snap_before" = "$snap_after"

# Controls for the no-writes listing: it must be able to go red.
snap_a=$(snapshot)
printf 'x\n' >>"$WS/alpha/file"
snap_b=$(snapshot)
try "control: the listing sees a changed file" "listings equal after a write" test "$snap_a" != "$snap_b"
git -C "$WS/alpha" checkout -q -- file
touch "$LEADER_DIR/file"
snap_a=$(snapshot)
git -C "$LEADER_DIR" status --porcelain >/dev/null
snap_b=$(snapshot)
try "control: a plain git status refreshes the index the listing covers" "index unchanged after git status" test "$snap_a" != "$snap_b"

# ------------------------------------------------------------------ dedupe
note "Dedupe: each repository once however many spellings reach it"
list_out=$(bash "$DSMR_FLEET_MEMBER" list dsmr-mcp 2>&1)
try "fleet-member.sh list prints the doubled member twice" "$list_out" cnt_is "$list_out" '^active +echo ' 2
clean_state
put_blocked echo blocked-open.md
run_summary
try "the doubled member has one roster line" "$OUT" cnt_is "$OUT" '^  echo +' 1
try "the doubled member's open block prints once" "$OUT" cnt_is "$OUT" '^! OPEN echo: ' 1
try "the roster counts six members although seven entries exist" "$OUT" has "$OUT" "roster 6 members"
p_echo_once() { [[ $(grep -cE '^  echo +' <<<"$OUT") -eq 1 && $(grep -cE '^! OPEN echo: ' <<<"$OUT") -eq 1 ]]; }

# ------------------------------------------------------------- park states
note "Park states"
clean_state
park_file bravo wrong
park_file charlie two
park_file delta none
run_summary
try "a wrong sha is MISMATCH on an attention line" "$OUT" cnt_is "$OUT" '^! bravo +MISMATCH ' 1
try "two sha lines are SCHEMA on an attention line" "$OUT" cnt_is "$OUT" '^! charlie +SCHEMA ' 1
try "no park file is NO-PARK-FILE on an attention line" "$OUT" cnt_is "$OUT" '^! delta +NO-PARK-FILE ' 1
try "an abbreviated sha that prefixes the head is OK, not flagged" "$OUT" cnt_is "$OUT" '^  alpha +OK ' 1
try "the roster counts three needing attention" "$OUT" has "$OUT" "roster 6 members (3 need attention)"
try "attention lines make the exit status 1" "rc=$RC" rc_is 1
clean_state
printf 'repo: x\nsha:\n' >"$WS/charlie/$PLAN/PARK.md"
run_summary
try "an empty sha value is MISMATCH, not OK" "$OUT" cnt_is "$OUT" '^! charlie +MISMATCH ' 1

# ------------------------------------------------------------------ blocks
note "Blocks"
clean_state
put_blocked alpha blocked-open.md
run_summary
try "an open stanza prints an attention header" "$OUT" has "$OUT" "! blocks 1 open"
try "its BLOCKED line prints" "$OUT" has "$OUT" "! OPEN alpha: BLOCKED: No bus channel and no Lisp tooling in this session."
try "its NEEDS line prints" "$OUT" has "$OUT" "!   NEEDS:   op, on theta, three acts"
try "an open block makes the exit status 1" "rc=$RC" rc_is 1

for fx in blocked-discharged-inside blocked-discharged-heading blocked-struck-heading blocked-was-blocked; do
    clean_state
    put_blocked alpha "$fx.md"
    run_summary
    try "$fx reads clear" "$OUT" has "$OUT" "blocks 0 open (1 clear)"
    try "$fx prints no open line" "$OUT" lacks "$OUT" "OPEN"
done

clean_state
put_blocked alpha blocked-appended-after-discharged.md
run_summary
try "a stanza appended after a discharged one is open" "$OUT" has "$OUT" "! OPEN alpha: BLOCKED: No bus channel and no Lisp tooling in this session."
try "only the appended stanza is open" "$OUT" cnt_is "$OUT" '^! OPEN ' 1

clean_state
put_blocked alpha blocked-reads-waiting.md
run_summary
rw_lines=$(wc -l <"$BS/blocked-reads-waiting.md" | tr -d ' ')
try "a file with no stanza and no early zero statement is unclassified, named with its path and size" "$OUT" \
    has "$OUT" "blocks 0 open (0 clear, 1 unclassified: alpha $WS/alpha/$PLAN/BLOCKED.md $rw_lines lines)"
try "an unclassified file does not start an attention line" "$OUT" cnt_is "$OUT" '^! blocks' 0

clean_state
for m in dsmr-mcp "${MEMBERS[@]}"; do put_blocked "$m" blocked-zero-open.md; done
run_summary
try "zero-open files give exactly one blocks line" "$OUT" cnt_is "$OUT" '^blocks' 1
try "zero-open files count as clear" "$OUT" has "$OUT" "blocks 0 open (6 clear)"
try "zero-open files print no open line" "$OUT" lacks "$OUT" "OPEN"
try "an all-clear run with block files still exits 0" "rc=$RC" rc_is 0

clean_state
mkdir -p "$WS/alpha/$PLAN/sisters/sis"
cp "$BS/blocked-open.md" "$WS/alpha/$PLAN/sisters/sis/BLOCKED.md"
run_summary
try "a worktree sister's block is labelled MEMBER/NAME" "$OUT" has "$OUT" "! OPEN alpha/sis: BLOCKED:"

clean_state
printf 'BLOCKED: danger \033[31mred\033[0m text\nNEEDS:   \033]0;title\007 something\n' >"$WS/alpha/$PLAN/BLOCKED.md"
run_summary
try "control characters in file text never reach the output" "$(printf '%s' "$OUT" | od -c | head -3)" \
    test "$(printf '%s' "$OUT" | tr -d '\000-\010\013-\037\177' | wc -c)" -eq "$(printf '%s' "$OUT" | wc -c)"
try "the text around the stripped bytes still prints" "$OUT" has "$OUT" "danger [31mred[0m text"

# --------------------------------------------------------- usage and status
note "Usage and exit status"
OUT=$(cd "$WORK" && bash "$SCRIPT" 2>&1); RC=$?
try "outside a git work tree the exit status is 2" "rc=$RC out=$OUT" rc_is 2
OUT=$(cd "$LEADER_DIR" && bash "$SCRIPT" --bogus 2>&1); RC=$?
try "an unknown option exits 2" "rc=$RC" rc_is 2
OUT=$(cd "$LEADER_DIR" && bash "$SCRIPT" --help 2>&1); RC=$?
try "--help exits 0 and prints usage" "rc=$RC out=$OUT" has "$OUT" "usage: bringup-summary.sh"

# ---------------------------------------------------------------- controls
note "Controls: a copy with one behaviour removed must fail the same assertions"
# patch_copy NAME ANCHOR-REGEX REPLACEMENT-LINE: replace the single script line
# matching the anchor; refuse unless exactly one line matched and exactly one
# line differs afterwards.
patch_copy() {
    local name=$1 anchor=$2 repl=$3 copy=$CTL/$1.sh line n
    n=$(grep -cE -- "$anchor" "$SCRIPT")
    if [[ $n -ne 1 ]]; then bad "$name: the anchor matches exactly one script line" "matched $n lines for $anchor"; return 1; fi
    while IFS= read -r line; do
        if [[ $line =~ $anchor ]]; then printf '%s\n' "$repl"; else printf '%s\n' "$line"; fi
    done <"$SCRIPT" >"$copy"
    n=$(diff "$SCRIPT" "$copy" | grep -c '^>')
    if [[ $n -ne 1 ]]; then bad "$name: the copy differs in exactly one line" "differs in $n lines"; return 1; fi
    ok "$name: the copy differs from the script in exactly one line"
}

DEDUPE_KEY="dedupe_paths() { awk -F'\\t' '1'; }"
if patch_copy dedupe-off '^dedupe_paths\(\) ' "$DEDUPE_KEY"; then
    clean_state
    put_blocked echo blocked-open.md
    SUMMARY=$CTL/dedupe-off.sh run_summary
    unset SUMMARY
    try "dedupe control: the copy still runs (exit 0 or 1)" "rc=$RC" test "$RC" -le 1
    try "dedupe control: the copy reached the roster" "$OUT" has "$OUT" "roster "
    if p_echo_once; then bad "dedupe control: the copy fails the dedupe assertions" "the copy still printed echo once"; else ok "dedupe control: the copy fails the dedupe assertions"; fi
fi

p_resolved_only() { has "$OUT" "blocks 0 open (5 clear)" && lacks "$OUT" "OPEN"; }
resolved_state() {
    clean_state
    put_blocked alpha blocked-discharged-inside.md
    put_blocked bravo blocked-discharged-heading.md
    put_blocked charlie blocked-struck-heading.md
    put_blocked delta blocked-was-blocked.md
    put_blocked echo blocked-zero-open.md
}
resolved_state
run_summary
try "resolved history alone reads blocks 0 open (5 clear) with no open line" "$OUT" p_resolved_only
if patch_copy discharge-off '^DISCHARGE_WORDS=' "DISCHARGE_WORDS='zzzneverzzz'"; then
    resolved_state
    SUMMARY=$CTL/discharge-off.sh run_summary
    unset SUMMARY
    try "discharge control: the copy still runs (exit 0 or 1)" "rc=$RC" test "$RC" -le 1
    try "discharge control: the copy reached the blocks line" "$OUT" has "$OUT" "blocks "
    if p_resolved_only; then bad "discharge control: the copy fails the resolved-only assertion" "the copy still read the history as resolved"; else ok "discharge control: the copy fails the resolved-only assertion"; fi
fi

# ------------------------------------------------------------------ argv audit
note "Nothing was armed, drained or written through a probe"
try "the bus watcher was asked only --check-live and --host-status" "$(cat "$LOGS/watch.argv")" \
    test "$(grep -cvE '^(--check-live|--host-status)' "$LOGS/watch.argv")" -eq 0
try "the bus watcher was asked at least once" "no calls logged" test -s "$LOGS/watch.argv"
try "the script runs git status with --no-optional-locks" "" grep -qF -- '--no-optional-locks status' "$SCRIPT"

printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
[[ $FAILED -eq 0 ]]
