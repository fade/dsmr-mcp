#!/usr/bin/env bash
#
# Out of band test of skills/leader/bringup-summary.sh, run by
# `make test-leader-bringup-summary`.
#
# Real: git in scratch repositories, scripts/fleet-member.sh,
# skills/leader/gsd-drift.sh, and skills/leader/worktree-sister-status.sh.
# Stubs replaying recorded output: the bus watcher (--check-live and
# --host-status answers recorded from the real binary) and the stall check.
# gh is a stub that logs its argv. Nothing reaches kitty, a bus, a session, or
# the operator's configuration. Fixture provenance is in
# tests/scripts/fixtures/leader-bringup-summary/SOURCE and the SOURCE files in
# fixtures/bus-watch-park and fixtures/host-status.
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
# For each ROOT argument prints the lines of $BSL_LOGS/stall-out whose second
# field is the root's directory name; prints $BSL_LOGS/stall-err on stderr; exits
# with the status in stall-rc. Logged.
printf '%s\n' "$*" >>"$BSL_LOGS/stall.argv"
for r in "$@"; do
    [ -f "$BSL_LOGS/stall-out" ] && awk -v n="${r##*/}" '$2 == n' "$BSL_LOGS/stall-out"
done
[ -f "$BSL_LOGS/stall-err" ] && cat "$BSL_LOGS/stall-err" >&2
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
cat >"$STUBS/sisters.sh" <<'EOF'
#!/usr/bin/env bash
# Replays $BSL_LOGS/sisters-out with the exit status in sisters-rc; exits 1
# with no output when the file is absent. Logs its argv and whether the
# preflight skip was set. Starts nothing.
printf '%s skip=%s\n' "$*" "${DSMR_SKIP_PREFLIGHT:-}" >>"$BSL_LOGS/sisters.argv"
[ -f "$BSL_LOGS/sisters-out" ] || exit 1
cat "$BSL_LOGS/sisters-out"
exit "$(cat "$BSL_LOGS/sisters-rc" 2>/dev/null || echo 0)"
EOF
# scripts/fleet-member.sh is not executable in the tree; the real script runs
# through this wrapper.
cat >"$STUBS/fleet-member.sh" <<EOF
#!/usr/bin/env bash
exec bash "$REPO_ROOT/scripts/fleet-member.sh" "\$@"
EOF
chmod +x "$STUBS"/*

# Answers recorded from the real binary (fixtures/host-status/SOURCE; the
# bus-watch-check-live-* files have no SOURCE).
cp "$FIXROOT/bus-watch-check-live-live.out" "$LOGS/answers/default"
cp "$FIXROOT/host-status/not-installed.out" "$LOGS/host-status"

export DSMR_BUS_WATCH=$STUBS/dsmr-bus-watch
export DSMR_STALL_CHECK=$STUBS/sister-stall-check.sh
export GH=$STUBS/gh
export DSMR_FLEET_MEMBER=$STUBS/fleet-member.sh
export DSMR_SISTERS=$STUBS/sisters.sh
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
# fleet_launcher: the recorded dry run of the dsmr-mcp fleet with its member
# lines replaced by the test fleet's six members (fixtures/.../SOURCE), so a
# default run reads its members from the launcher and raises no fallback line.
fleet_launcher() {
    awk -v ws="$WS" '
BEGIN { split("dsmr-mcp alpha bravo charlie delta echo", m, " ") }
/^  [^ ]+ +\/home\/op\/ws\// {
    if (!printed) { for (i = 1; i <= 6; i++) printf "  %-24s %s/%s\n", m[i], ws, m[i]; printed = 1 }
    next
}
{ print }' "$BS/sisters-show-dsmr-mcp.out" >"$LOGS/sisters-out"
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
    cp "$BS/stall-check.out" "$LOGS/stall-out"
    rm -f "$LOGS/stall-err" "$LOGS/stall-rc" "$LOGS/gh-out" "$LOGS/gh-rc"
    rm -f "$LOGS/sisters-rc" "$CFG/valis.conf"
    fleet_launcher
    export DSMR_SISTERS=$STUBS/sisters.sh
    cp "$FIXROOT/host-status/not-installed.out" "$LOGS/host-status"
    write_map
    write_config
    rm -rf "$WS/foxtrot"
    export GH=$STUBS/gh
    unset DSMR_FLEET_MAP
    mkdir -p "$HOME/.claude/mods/subagent-routing/hooks"
    : >"$HOME/.claude/mods/subagent-routing/hooks/hooks.json"
    : >"$HOME/.claude/mods/subagent-routing/hooks/register.ts"
    printf '{"env":{"CLAUDE_CODE_PLUGIN_DIRS":"%s"}}\n' "$HOME/.claude/mods/subagent-routing" >"$HOME/.claude/settings.json"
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
# write_map [ROW...]: the fleet map, plus any extra rows given verbatim.
write_map() {
    local m
    {
        printf '* Members\n\n| Name | Root | Role | Bus |\n'
        for m in dsmr-mcp "${MEMBERS[@]}"; do printf '| =%s= | %s | sister | dsmr-mcp |\n' "$m" "$WS/$m"; done
        (($# == 0)) || printf '%s\n' "$@"
    } >"$MAPF"
}
# write_config [ENTRY...]: the fleet config, plus any extra member entries.
write_config() {
    {
        printf 'scan no\nbus dsmr-mcp\nmap %s\n' "$MAPF"
        printf '%s\n' dsmr-mcp alpha bravo charlie delta echo "$WORK/ws-link/echo"
        (($# == 0)) || printf '%s\n' "$@"
    } >"$CFG/dsmr-mcp.conf"
}
write_map
write_config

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
try "the repo line carries the head and the branch" "$OUT" has "$OUT" "repo dsmr-mcp head=$(git -C "$LEADER_DIR" rev-parse --short=7 HEAD) branch=main dirty=0 unpushed=1 unpushed-main=? (since last fetch) prs=?"
posn=$(grep -n '^## Current Position' "$LEADER_DIR/$PLAN/STATE.md" | cut -d: -f1)
nxt=$(grep -n '^## Accumulated Context' "$LEADER_DIR/$PLAN/STATE.md" | cut -d: -f1)
try "the state line carries the frontmatter and the position offset" "$OUT" has "$OUT" "state phase=7 status=executing milestone=v9.1 position=L$posn+$((nxt - posn)) size=1KB"
try "the Current Position lines follow" "$OUT" has "$OUT" "  Plan: 2 of 4"
try "the park line carries next:" "$OUT" has "$OUT" "park OK written=2026-01-01T00:00:00Z next: carry on"
try "the context line counts the file" "$OUT" has "$OUT" "context CURRENT-CONTEXT.md 2 lines"
try "the routing mod reads ok" "$OUT" has "$OUT" "routing-mod ok"
try "the roster counts six members" "$OUT" has "$OUT" "roster 6 members (0 need attention)"
try "with a launcher answer the summary line names the launcher as the source" "$OUT" has "$OUT" " members=launcher"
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

# ---------------------------------------------------------------- launcher
note "Membership from the launcher's dry run"
# Recorded dry runs (fixtures/leader-bringup-summary/SOURCE); /home/op/ws in
# them becomes the scratch workspace.
use_launcher() { sed "s#/home/op/ws#$WS#g" "$BS/$1" >"$LOGS/sisters-out"; }
SCAN_NAMES=(c3po dsmr fulcrum hekate mercer runciter seven ubik valis)
DSMR_NAMES=(rhizome fade-rhizome-init fade-stumpwm-init system_scripts clink boomer zebra parsector)
mk_scanned() { local n; mkrepo clim-clog full; for n in "${SCAN_NAMES[@]}"; do mkrepo "DeepSkyV2/$n" full; done; }
rm_scanned() { rm -rf "$WS/clim-clog" "$WS/DeepSkyV2"; }
mk_dsmr() { local n; for n in "${DSMR_NAMES[@]}"; do mkrepo "$n" full; done; }
rm_dsmr() { local n; for n in "${DSMR_NAMES[@]}"; do rm -rf "${WS:?}/$n"; done; }

clean_state
mk_scanned
use_launcher sisters-show-valis.out
printf 'bus valis\nscan no\n%s\n' "$WS/clim-clog" >"$CFG/valis.conf"
run_summary valis
try "a launcher answer names itself as the member source" "$OUT" has "$OUT" " members=launcher"
try "the header gains no new line" "$OUT" cnt_is "$OUT" '^summary ' 1
try "the roster holds the config member and the nine scanned members once each" "$OUT" has "$OUT" "roster 10 members ("
for n in clim-clog "${SCAN_NAMES[@]}"; do
    try "member $n arrives through the launcher's member section" "$OUT" cnt_is "$OUT" "^(! |  )$n +" 1
done
try "the trailing host-check, launch, and wait lines are not members" "$OUT" test "$(grep -cE 'missing-on-disk|\(wait|kitten|tab\(s\)' <<<"$OUT")" -eq 0
p_stops_at_blank() { cnt_is "$OUT" '^! missing-on-disk' 0 && has "$OUT" "roster 10 members ("; }
try "the parser stops at the first blank line" "$OUT" p_stops_at_blank
try "the launcher was asked for the dry run of the named leader" "$(cat "$LOGS/sisters.argv")" has "$(cat "$LOGS/sisters.argv")" "valis show skip=1"

rm_scanned

clean_state
mk_dsmr
use_launcher sisters-show-dsmr-mcp.out
run_summary
try "a launcher answer with a config of its own is a union, deduped by directory" "$OUT" has "$OUT" "roster 14 members ("
try "a launcher member the config lacks is on the roster" "$OUT" cnt_is "$OUT" '^(! |  )parsector +' 1
try "a config member the launcher lacks stays on the roster" "$OUT" cnt_is "$OUT" '^(! |  )alpha +' 1
try "the leader appears once though both sources name it" "$OUT" cnt_is "$OUT" '^(! |  )dsmr-mcp +' 1
rm_dsmr

# Members-only config: no settings lines at all.
clean_state
mk_dsmr
printf '%s\n' dsmr-mcp alpha bravo charlie delta echo >"$CFG/dsmr-mcp.conf"
cp "$CFG/dsmr-mcp.conf" "$WORK/members-only.conf"
run_summary
try "a members-only config lists its members with no launcher" "$OUT" has "$OUT" "roster 6 members ("
use_launcher sisters-show-dsmr-mcp.out
run_summary
try "a members-only config with the launcher lists the union" "$OUT" has "$OUT" "roster 14 members ("
try "a members-only config was not rewritten" "$(diff "$WORK/members-only.conf" "$CFG/dsmr-mcp.conf")" cmp -s "$WORK/members-only.conf" "$CFG/dsmr-mcp.conf"
rm_dsmr

# Fallback: the launcher fails, prints nothing, prints no member section, or is
# absent.
fallback_case() { # LABEL
    run_summary
    try "$1: the header says fleet-member" "$OUT" has "$OUT" " members=fleet-member"
    try "$1: the roster is the config's" "$OUT" has "$OUT" "roster 6 members ("
    try "$1: exactly one attention line, saying scanned members may be missing" "$OUT" \
        test "$(grep -c '^! ' <<<"$OUT")" -eq 1 -a "$(grep -cF '! members: launcher dry run gave no member list; the roster comes from fleet-member.sh and may omit scanned members' <<<"$OUT")" -eq 1
}
clean_state
use_launcher sisters-show-dsmr-mcp.out
printf '1\n' >"$LOGS/sisters-rc"
fallback_case "a launcher that fails with output"
clean_state
: >"$LOGS/sisters-out"
fallback_case "a launcher that prints nothing"
clean_state
sed -n '/host check/,$p' "$BS/sisters-show-dsmr-mcp.out" >"$LOGS/sisters-out"
fallback_case "a launcher that prints no member section"
clean_state
sed 's/fleet dsmr-mcp from/fleet other from/' "$BS/sisters-show-dsmr-mcp.out" >"$LOGS/sisters-out"
fallback_case "a launcher that names another fleet"
clean_state
DSMR_SISTERS=$WORK/no-such-launcher fallback_case "an absent launcher"
clean_state
run_summary valis
try "neither source answering reads members=none" "$OUT" has "$OUT" " members=none"
try "neither source answering is an attention line" "$OUT" cnt_is "$OUT" '^! fleet: fleet-member.sh list valis failed' 1

# The launcher is only ever asked for its dry run.
try "the launcher was called at least once" "no calls logged" test -s "$LOGS/sisters.argv"
try "every launcher call carried a second argument and the preflight skip" "$(cat "$LOGS/sisters.argv")" \
    test "$(grep -cvE '^[^ ]+ [^ ]+ skip=1$' "$LOGS/sisters.argv")" -eq 0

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

for fx in blocked-discharged-inside blocked-heading-discharged blocked-was-blocked; do
    clean_state
    put_blocked alpha "$fx.md"
    run_summary
    try "$fx reads clear" "$OUT" has "$OUT" "blocks 0 open (1 clear)"
    try "$fx prints no open line" "$OUT" lacks "$OUT" "OPEN"
done

# A discharge word that is not the first word of a status line discharges nothing:
# these two read as a conflict with their zero-open head.
for fx in blocked-discharged-heading blocked-struck-heading; do
    clean_state
    put_blocked alpha "$fx.md"
    run_summary
    try "$fx reads as a conflict" "$OUT" cnt_is "$OUT" '^! blocks-conflict alpha: head says ".*" but 1 BLOCKED: stanzas carry no discharge line; owner should mark them$' 1
    try "$fx is counted in the blocks line" "$OUT" has "$OUT" "! blocks 0 open, 1 in conflict (0 clear)"
    try "$fx makes the exit status 1" "rc=$RC" rc_is 1
done

# compose NAME PART...: BLOCKED.md of NAME made of fixtures, one blank line apart.
compose() {
    local m=$1 f first=1
    shift
    : >"$WS/$m/$PLAN/BLOCKED.md"
    for f in "$@"; do
        ((first)) || printf '\n' >>"$WS/$m/$PLAN/BLOCKED.md"
        first=0
        cat "$BS/$f" >>"$WS/$m/$PLAN/BLOCKED.md"
    done
}
# open_case LABEL REGEX PART...: the parts alone read OPEN with one open line
# matching REGEX; under the zero-open head they read as a conflict naming the
# same count, and never as clear.
open_case() {
    local label=$1 rx=$2
    shift 2
    clean_state
    compose alpha "$@"
    run_summary
    try "$label: reads open" "$OUT" cnt_is "$OUT" "^! OPEN alpha: $rx" 1
    try "$label: the blocks line counts it open" "$OUT" has "$OUT" "! blocks 1 open ("
    try "$label: exit status 1" "rc=$RC" rc_is 1
    clean_state
    compose alpha blocked-head-zero.md "$@"
    run_summary
    try "$label: under a zero-open head it is a conflict" "$OUT" cnt_is "$OUT" '^! blocks-conflict alpha: head says ".*0 OPEN BLOCKS.*" but 1 BLOCKED: stanzas ' 1
    try "$label: under a zero-open head the file is not counted clear" "$OUT" lacks "$OUT" "(1 clear"
    try "$label: conflict exit status 1" "rc=$RC" rc_is 1
}
open_case "a stanza written inside a code fence" 'BLOCKED: the full test gate' blocked-ask-fenced.md
open_case "a stanza indented four spaces" 'BLOCKED: the acceptance gate' blocked-ask-indented.md
open_case "a stanza whose NEEDS says pre-cleared" 'BLOCKED: I cannot reach amilyn' blocked-ask-pre-cleared.md
open_case "a stanza after a WAS BLOCKED stanza" 'BLOCKED: No bus channel' blocked-was-blocked-stanza.md blocked-open.md
open_case "a stanza after a discharged stanza with no heading" 'BLOCKED: No bus channel' blocked-discharged-stanza.md blocked-open.md
open_case "a fenced stanza after a discharged stanza" 'BLOCKED: the full test gate' blocked-discharged-stanza.md blocked-ask-fenced.md

clean_state
put_blocked alpha blocked-appended-after-discharged.md
run_summary
try "a stanza appended after a discharged one under a zero-open head is a conflict" "$OUT" \
    cnt_is "$OUT" '^! blocks-conflict alpha: .* but 1 BLOCKED: stanzas ' 1

clean_state
compose alpha blocked-open.md blocked-ask-fenced.md blocked-ask-indented.md blocked-ask-pre-cleared.md
run_summary
try "four open stanzas print two asks and a count of the rest" "$OUT" cnt_is "$OUT" '^! OPEN alpha: ' 2
try "the rest are counted on one line" "$OUT" has "$OUT" "!   (+2 more)"
try "the blocks line counts all four" "$OUT" has "$OUT" "! blocks 4 open ("

clean_state
put_blocked alpha blocked-conflict.md
run_summary
try "a file whose zero-open head sits over undischarged stanzas is one conflict line" "$OUT" \
    cnt_is "$OUT" '^! blocks-conflict alpha: head says "\*\*0 OPEN BLOCKS as of 2026-09-11T2118Z\.\*\* This stamp' 1
try "the conflict names the stanza count and the remedy" "$OUT" has "$OUT" "but 2 BLOCKED: stanzas carry no discharge line; owner should mark them"
try "a conflict is never also printed as open asks" "$OUT" cnt_is "$OUT" '^! OPEN ' 0
try "a conflict is not hidden: the exit status is 1" "rc=$RC" rc_is 1
try "the blocks line counts the conflict" "$OUT" has "$OUT" "! blocks 0 open, 1 in conflict (0 clear)"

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

# ------------------------------------------------------------ watch fields
note "Watch answers: recorded lines, and one-field edits of them"
# Derived lines: the suffixes ` deaf=<epoch>` and ` verbs=absent`, and a dead
# line with ` parked=1`, are appended to recorded lines following the
# --check-live usage text in src/bus/watch.lisp; no capture of them exists
# (see fixtures/bus-watch-park/SOURCE).
live_line=$(cat "$FIXROOT/bus-watch-check-live-live.out")
dead_line=$(cat "$FIXROOT/bus-watch-check-live-dead.out")
set_answer() { printf '%s\n' "$2" >"$LOGS/answers/$1"; }
# watch_case LABEL ANSWER FLAG REGEX: bravo answers ANSWER; its row is flagged
# (FLAG 1) or not (FLAG 0) and matches REGEX.
watch_case() {
    clean_state
    set_answer bravo "$2"
    run_summary
    if [[ $3 == 1 ]]; then
        try "$1 is an attention line" "$OUT" cnt_is "$OUT" "^! bravo .*$4" 1
    else
        try "$1 is not an attention line" "$OUT" cnt_is "$OUT" "^  bravo .*$4" 1
    fi
}
watch_case "a live answer" "$live_line" 0 'watch=live bus=dsmr-mcp readers=1$'
watch_case "a deaf= answer prints DEAF and" "$live_line deaf=1796575100" 1 'deaf=1796575100 DEAF$'
watch_case "a deaf=unknown answer prints DEAF and" "$live_line deaf=unknown" 1 'deaf=unknown DEAF$'
watch_case "verbs=absent" "$live_line verbs=absent" 1 'verbs=absent NO-VERBS$'
watch_case "an answer for another bus" "${live_line/bus=dsmr-mcp/bus=other}" 1 'bus=other .*WRONG-BUS$'
watch_case "a dead answer" "$dead_line" 1 'watch=dead bus=dsmr-mcp readers=0 NOT-LIVE$'
watch_case "a dead answer with parked=1" "$dead_line parked=1" 0 'watch=dead .*watch-parked=1$'
parked_line=$(sed 's/capture-probe/dsmr-mcp/' "$FIXROOT/bus-watch-park/check-live-parked.out")
watch_case "a parked live answer" "$parked_line" 0 'watch=live bus=dsmr-mcp readers=0 watch-parked=1$'
watch_case "a live answer with readers=0 and no deaf=" "${live_line/readers=1/readers=0}" 0 'watch=live bus=dsmr-mcp readers=0$'
watch_case "the recorded unknown answer" "$(cat "$FIXROOT/bus-watch-check-live-unknown.out")" 1 'watch=unknown NO-ANSWER$'
watch_case "an empty answer" "" 1 'watch=unknown NO-ANSWER$'

# ------------------------------------------------------------------ stall
note "Stall check"
clean_state
run_summary
try "recorded quiet lines fold into one count" "$OUT" has "$OUT" "stall 5 quiet (IDLE 5)"
try "the stall check was not asked about the leader's own repository" "$(cat "$LOGS/stall.argv")" \
    test "$(grep -cF "$LEADER_DIR" "$LOGS/stall.argv")" -eq 0
clean_state
sed 's/^IDLE alpha window=3$/NOTAB alpha/' "$BS/stall-check.out" >"$LOGS/stall-out"
run_summary
try "a NOTAB line is quiet, counted apart" "$OUT" has "$OUT" "stall 5 quiet (IDLE 4, NOTAB 1)"
# Derived lines: STALLED, UNREADABLE and AMBIGUOUS follow the grammar in the
# usage text of scripts/sister-stall-check.sh; the live fleet showed only IDLE
# and NOTAB, so no capture of them exists.
for state_line in 'STALLED alpha window=3 since=2026-12-12T16:00:00Z capture=/tmp/capture-alpha' \
    'UNREADABLE alpha window=3' 'AMBIGUOUS alpha windows=3,9'; do
    clean_state
    sed "s#^IDLE alpha window=3\$#$state_line#" "$BS/stall-check.out" >"$LOGS/stall-out"
    run_summary
    try "${state_line%% *} prints on an attention line" "$OUT" cnt_is "$OUT" "^! stall ${state_line%% *} alpha " 1
    try "${state_line%% *} makes the exit status 1" "rc=$RC" rc_is 1
done
clean_state
cp "$BS/stall-unsupported.err" "$LOGS/stall-err"
printf '3\n' >"$LOGS/stall-rc"
rm -f "$LOGS/stall-out"   # the real exit 3 printed nothing on stdout
run_summary
try "exit 3 prints one stall unavailable line with the first message line" "$OUT" \
    has "$OUT" "stall unavailable (exit 3: sister-stall-check.sh: unsupported: no kitty socket"
try "an unavailable stall check is not an attention line" "rc=$RC" rc_is 0
clean_state
cp "$BS/stall-usage.err" "$LOGS/stall-err"
printf '2\n' >"$LOGS/stall-rc"
rm -f "$LOGS/stall-out"
run_summary
try "exit 2 prints one stall unavailable line" "$OUT" has "$OUT" "stall unavailable (exit 2: sister-stall-check.sh: unknown option: --bogus)"

# ------------------------------------------------------------------- host
note "Host service: the recorded answer, and one-field edits of it"
HOSTLIVE=$FIXROOT/host-status/live.out
# The owner=client, memory pressure, and stale service variants are single sed
# edits of live.out; no capture of those states exists (see
# fixtures/host-status/SOURCE).
host_case() { # LABEL SED-EXPR EXPECT
    clean_state
    sed "$2" "$HOSTLIVE" >"$LOGS/host-status"
    run_summary
    try "$1" "$OUT" has "$OUT" "$3"
}
host_case "the recorded live host is one healthy line" 's/^$//' "host alive buses=3 beat-age=0 memory=ok"
host_case "owner=client prints an attention line" 's/^bus alpha owner=host/bus alpha owner=client/' "! host bus alpha owner=client"
host_case "memory pressure prints an attention line" 's/^memory state=ok/memory state=pressure/' "! host memory state=pressure"
host_case "a stale service prints an attention line" 's/^service state=alive/service state=stale/' "! host service state=stale"
clean_state
: >"$LOGS/host-status"
run_summary
try "no answer from the host check is an attention line" "$OUT" has "$OUT" "! host unavailable"

# --------------------------------------------------------- pull requests
note "Open pull request count"
clean_state
cp "$BS/gh-pr-count.out" "$LOGS/gh-out"
run_summary
try "the recorded count reads prs=0" "$OUT" has "$OUT" " prs=0"
clean_state
sed 's/0/3/' "$BS/gh-pr-count.out" >"$LOGS/gh-out"
run_summary
try "a count of three reads prs=3" "$OUT" has "$OUT" " prs=3"
clean_state
run_summary
try "a failing gh reads prs=?" "$OUT" has "$OUT" " prs=?"
clean_state
GH=$WORK/no-such-gh run_summary
try "an absent gh reads prs=?" "$OUT" has "$OUT" " prs=?"
clean_state
printf 'not a number\n' >"$LOGS/gh-out"
run_summary
try "a non-numeric answer reads prs=?" "$OUT" has "$OUT" " prs=?"
try "gh was asked only for the open pull request count" "$(cat "$LOGS/gh.argv")" \
    test "$(grep -cvxF 'pr list --state open --json number --jq length' "$LOGS/gh.argv")" -eq 0

# ----------------------------------------------------------- routing mod
note "Routing mod"
clean_state
printf '{"env":{}}\n' >"$HOME/.claude/settings.json"
run_summary
try "no plugin entry reads not enabled" "$OUT" has "$OUT" "! routing mod not enabled: CLAUDE_CODE_PLUGIN_DIRS has no ~/.claude/mods/subagent-routing entry"
clean_state
rm -f "$HOME/.claude/mods/subagent-routing/hooks/register.ts"
run_summary
try "a missing file reads not installed" "$OUT" has "$OUT" "! routing mod not installed: $HOME/.claude/mods/subagent-routing/hooks/register.ts"

# -------------------------------------------- own repository, drift, origin
note "Own repository: unpushed commits, dirty files, off-process commits"
git init -q --bare "$WORK/origin.git"
git -C "$LEADER_DIR" remote add origin "$WORK/origin.git"
git -C "$LEADER_DIR" push -q origin main
clean_state
run_summary
try "a pushed main reads unpushed=0 unpushed-main=0" "$OUT" has "$OUT" "unpushed=0 unpushed-main=0 (since last fetch)"
git -C "$LEADER_DIR" checkout -q -b side
printf 'side\n' >>"$LEADER_DIR/file"
git -C "$LEADER_DIR" commit -qam "side change"
run_summary
try "a commit held only on another branch reads unpushed=1 unpushed-main=0" "$OUT" has "$OUT" "unpushed=1 unpushed-main=0 (since last fetch)"
git -C "$LEADER_DIR" checkout -q main
git -C "$LEADER_DIR" branch -q -D side
run_summary
printf 'second\n' >>"$LEADER_DIR/file"
run_summary
try "a modified tracked file counts as dirty" "$OUT" has "$OUT" " dirty=1 "
git -C "$LEADER_DIR" commit -qam "second change"
run_summary
try "one commit past origin reads unpushed=1 unpushed-main=1" "$OUT" has "$OUT" "unpushed=1 unpushed-main=1 (since last fetch)"
try "a commit no summary names is an OFF-PROCESS attention line" "$OUT" \
    cnt_is "$OUT" "^! OFF-PROCESS [0-9a-f]{12} second change$" 1
try "the drift line counts it" "$OUT" has "$OUT" "drift drift=1 in-flight=0"
try "a sister's drift is a count line, never an attention line" "$OUT" \
    cnt_is "$OUT" '^drift-sisters alpha=1 bravo=1 charlie=1 delta=1 echo=1 ' 1
clean_state

# ------------------------------------------------- map, config, peer fleets
note "Map and config disagreements, and what is only counted"
write_map '| =peerx= | /nonexistent/peerx | sister | valis |' '| =Peerwhistler= | /nonexistent/pw | peer fleet |'
mkrepo foxtrot full
run_summary
try "another fleet's rows and unlisted agent repos are counted on one line" "$OUT" \
    has "$OUT" "others 1 agent-bearing repos outside the config and the map, 2 map rows on another fleet (not findings)"
try "no line names another fleet's member or the unlisted repository" "$OUT" \
    test "$(grep -cE 'peerx|Peerwhistler|foxtrot' <<<"$OUT")" -eq 0
try "none of it starts an attention line" "rc=$RC out=$OUT" cnt_is "$OUT" '^! ' 0
p_others_one() { has "$OUT" "others 1 agent-bearing repos"; }
clean_state
write_map '| =kilo= | /nonexistent/kilo | sister | dsmr-mcp |'
run_summary
try "a map member of this fleet missing from the config is one attention line" "$OUT" \
    cnt_is "$OUT" '^! map-only kilo ' 1
clean_state
write_config "$WS/ghostly"
run_summary
try "a config member missing on disk is one attention line" "$OUT" \
    cnt_is "$OUT" "^! missing-on-disk ghostly $WS/ghostly\$" 1
try "a member missing on disk is never probed" "$(cat "$LOGS/watch.argv")" \
    test "$(grep -cF -- '--agent ghostly' "$LOGS/watch.argv")" -eq 0
clean_state
mkrepo golf full
write_config "# member golf"
run_summary
try "a disabled member is named on one plain line" "$OUT" cnt_is "$OUT" '^disabled golf$' 1
try "a disabled member is not on the roster" "$OUT" has "$OUT" "roster 6 members"
rm -rf "$WS/golf"

# ------------------------------------------------------- worktree sisters
note "Worktree sisters"
clean_state
mkdir -p "$WS/alpha/$PLAN/sisters/sis"
printf 'name: sis\nworktree: %s/nowhere\nbranch: feat/x\n' "$WORK" >"$WS/alpha/$PLAN/sisters/sis/WORKTREE"
run_summary
try "a registration naming a missing worktree reads NO-WORKTREE on an attention line" "$OUT" \
    cnt_is "$OUT" '^! wt alpha/sis NO-WORKTREE branch=feat/x left=no$' 1

# ---------------------------------------------------- record, fields, helpers
note "STATE.md with a missing key, sister-sourced fields, member spaces"
cp "$LEADER_DIR/$PLAN/STATE.md" "$WORK/STATE.md.keep"
clean_state
sed '/^current_phase:/d' "$WORK/STATE.md.keep" >"$LEADER_DIR/$PLAN/STATE.md"
run_summary
try "a missing current_phase prints - and keeps the later fields in place" "$OUT" has "$OUT" "state phase=- status=executing milestone=v9.1 "
sed '/^milestone:/d; /^status:/d' "$WORK/STATE.md.keep" >"$LEADER_DIR/$PLAN/STATE.md"
run_summary
try "two missing keys leave current_phase and the dashes in place" "$OUT" has "$OUT" "state phase=7 status=- milestone=- "
cp "$WORK/STATE.md.keep" "$LEADER_DIR/$PLAN/STATE.md"

clean_state
printf 'repo: x\nsha: %s\nnext: n\nwritten: bad\033[31mstamp\n' "$(git -C "$WS/bravo" rev-parse HEAD | cut -c1-9)" >"$WS/bravo/$PLAN/PARK.md"
printf 'repo: x\nsha: \033[31mevil\n' >"$WS/charlie/$PLAN/PARK.md"
run_summary
try "escape bytes in a sister's written: never reach the output" "$(printf '%s' "$OUT" | od -c | head -3)" \
    test "$(printf '%s' "$OUT" | tr -d '\000-\010\013-\037\177' | wc -c)" -eq "$(printf '%s' "$OUT" | wc -c)"
try "a sha that is not hex prints ?" "$OUT" cnt_is "$OUT" '^! charlie +MISMATCH +parked=\? ' 1
mkdir -p "$WS/alpha/$PLAN/sisters/sis"
printf 'name: sis\nworktree: %s/nowhere\nbranch: feat/\033[31mx\n' "$WORK" >"$WS/alpha/$PLAN/sisters/sis/WORKTREE"
run_summary
try "escape bytes in a worktree sister's branch never reach the output" "$(printf '%s' "$OUT" | od -c | head -3)" \
    test "$(printf '%s' "$OUT" | tr -d '\000-\010\013-\037\177' | wc -c)" -eq "$(printf '%s' "$OUT" | wc -c)"
try "the worktree line still names the sister" "$OUT" cnt_is "$OUT" '^! wt alpha/sis NO-WORKTREE ' 1

clean_state
mkrepo "dir with space/spacey" full
# fleet-member.sh rejects a config entry with spaces; a scanned member of the
# launcher is the way such a path reaches the summary.
sed "/^  echo /a\\
  spacey                   $WS/dir with space/spacey" "$LOGS/sisters-out" >"$LOGS/sisters-out.new"
mv -f "$LOGS/sisters-out.new" "$LOGS/sisters-out"
run_summary
try "a member path with spaces joins the roster" "$OUT" cnt_is "$OUT" '^  spacey +' 1
try "a member path with spaces is not missing on disk" "$OUT" cnt_is "$OUT" 'missing-on-disk' 0
try "the watcher was asked for the spaced path whole" "$(cat "$LOGS/watch.argv")" has "$(cat "$LOGS/watch.argv")" "--agent spacey --namespace $WS/dir with space/spacey/"
rm -rf "${WS:?}/dir with space"

# ---------------------------------------------------- disabled, map-only, helpers
note "Disabled and map-only members, helper failures, stall exits"
clean_state
mkrepo golf full
write_config "# member golf"
cp "$BS/blocked-open.md" "$WS/golf/$PLAN/BLOCKED.md"
run_summary
try "a disabled member's open ask prints, labelled" "$OUT" cnt_is "$OUT" '^! OPEN golf\(disabled\): BLOCKED: No bus channel' 1
cp "$BS/blocked-reads-waiting.md" "$WS/golf/$PLAN/BLOCKED.md"
run_summary
try "a disabled member's unclassified file is counted, not named by path" "$OUT" \
    has "$OUT" "blocks 0 open (0 clear, 1 unclassified among disabled and map-only members)"
cp "$BS/blocked-zero-open.md" "$WS/golf/$PLAN/BLOCKED.md"
run_summary
try "a disabled member's clear file is counted" "$OUT" has "$OUT" "blocks 0 open (1 clear)"
cp "$BS/blocked-conflict.md" "$WS/golf/$PLAN/BLOCKED.md"
run_summary
try "a disabled member's conflict prints" "$OUT" cnt_is "$OUT" '^! blocks-conflict golf\(disabled\): ' 1
rm -rf "${WS:?}/golf"

clean_state
mkrepo kilo full
cp "$BS/blocked-open.md" "$WS/kilo/$PLAN/BLOCKED.md"
write_map "| =kilo= | $WS/kilo | sister | dsmr-mcp |"
run_summary
try "a map-only member of this bus is still read for blocks" "$OUT" cnt_is "$OUT" '^! OPEN kilo\(map-only\): BLOCKED: No bus channel' 1
try "the map-only member is also its own attention line" "$OUT" cnt_is "$OUT" '^! map-only kilo ' 1
rm -rf "${WS:?}/kilo"

clean_state
write_map '* Not members' '| Name | Root | Role | Bus |' '| =kilo= | /nonexistent/kilo | sister | dsmr-mcp |'
run_summary
try "a row outside the Members table is not a map-only member" "$OUT" cnt_is "$OUT" '^! map-only' 0

clean_state
DSMR_GSD_DRIFT=$WORK/no-such-drift run_summary
try "a missing drift helper is an attention line" "$OUT" cnt_is "$OUT" '^! drift unavailable: ' 1
try "no sister's drift reads as a measured zero" "$OUT" cnt_is "$OUT" '^drift-sisters 0 across' 0
try "all sisters without an answer is an attention line" "$OUT" cnt_is "$OUT" '^! drift-sisters unknown across 5 ' 1
clean_state
mkdir -p "$WS/alpha/$PLAN/sisters/sis"
printf 'name: sis\nworktree: %s/nowhere\nbranch: feat/x\n' "$WORK" >"$WS/alpha/$PLAN/sisters/sis/WORKTREE"
DSMR_WORKTREE_STATUS=$WORK/no-such-wt run_summary
try "a missing worktree helper is an attention line naming the member" "$OUT" cnt_is "$OUT" '^! wt alpha: worktree-sister-status.sh answered no sister line \(exit 127\); 1 registered$' 1

clean_state
printf 'STALLED alpha window=3 since=2026-12-12T16:00:00Z capture=/tmp/capture-alpha\n' >"$LOGS/stall-out"
printf 'sister-stall-check.sh: internal error: boom\n' >"$LOGS/stall-err"
printf '4\n' >"$LOGS/stall-rc"
run_summary
try "an exit of 4 keeps the STALLED line already printed" "$OUT" cnt_is "$OUT" '^! stall STALLED alpha ' 1
try "an exit of 4 quotes the error line from stderr" "$OUT" has "$OUT" "stall unavailable (exit 4: sister-stall-check.sh: internal error: boom)"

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
    dedupe_state() {
        clean_state
        put_blocked echo blocked-open.md
        mkrepo foxtrot full
    }
    dedupe_state
    run_summary
    try "dedupe: the real script prints the doubled member once and counts the workspace once" "$OUT" \
        test "$(p_echo_once && p_others_one && echo yes)" = yes
    dedupe_state
    SUMMARY=$CTL/dedupe-off.sh run_summary
    unset SUMMARY
    try "dedupe control: the copy still runs (exit 0 or 1)" "rc=$RC" test "$RC" -le 1
    try "dedupe control: the copy reached the roster" "$OUT" has "$OUT" "roster "
    if p_echo_once; then bad "dedupe control: the copy fails the member dedupe assertion" "the copy still printed echo once"; else ok "dedupe control: the copy fails the member dedupe assertion"; fi
    if p_others_one; then bad "dedupe control: the copy fails the workspace dedupe assertion" "the copy still counted the workspace once"; else ok "dedupe control: the copy fails the workspace dedupe assertion"; fi
fi

# A copy whose parser does not stop at the blank line reads the recorded
# "  (wait 4s)" line as a member.
clean_state
mk_scanned
use_launcher sisters-show-valis.out
printf 'bus valis\nscan no\n%s\n' "$WS/clim-clog" >"$CFG/valis.conf"
if patch_copy stop-off '^/\^\$/ \{ exit \}$' '/^$/ { next }'; then
    SUMMARY=$CTL/stop-off.sh run_summary valis
    unset SUMMARY
    try "stop control: the copy still runs to a roster" "$OUT" has "$OUT" "roster "
    if p_stops_at_blank; then bad "stop control: the copy fails the blank-line assertion" "the copy still stopped at the blank line"; else ok "stop control: the copy fails the blank-line assertion"; fi
fi
rm_scanned

p_resolved_only() { has "$OUT" "blocks 0 open (5 clear)" && lacks "$OUT" "OPEN" && lacks "$OUT" "blocks-conflict"; }
resolved_state() {
    clean_state
    put_blocked alpha blocked-discharged-inside.md
    put_blocked bravo blocked-heading-discharged.md
    compose charlie blocked-head-zero.md blocked-discharged-stanza.md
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

# A copy whose status test is widened to a discharge word anywhere in a
# stanza line reads the pre-cleared NEEDS as discharged, so the open
# assertions that hold for the real script go red.
# shellcheck disable=SC2016 # awk program text, not shell expansions
WIDE_LINE='        if (is_status($0) || tolower($0) ~ /(discharged|resolved|cleared|lifted|spent|closed|settled|superseded|struck|withdrawn|fixed|was)/) disc[np] = 1'
p_pre_cleared_open() { has "$OUT" "! OPEN alpha: BLOCKED: I cannot reach amilyn" && has "$OUT" "! blocks 1 open ("; }
pre_cleared_state() {
    clean_state
    put_blocked alpha blocked-ask-pre-cleared.md
}
pre_cleared_state
run_summary
try "widening control: the real script reads the pre-cleared ask as open" "$OUT" p_pre_cleared_open
# shellcheck disable=SC2016 # an ERE anchor, not a shell expansion
if patch_copy widened-status '^        if \(is_status\(\$0\)\) disc\[np\] = 1$' "$WIDE_LINE"; then
    pre_cleared_state
    SUMMARY=$CTL/widened-status.sh run_summary
    unset SUMMARY
    try "widening control: the copy still runs (exit 0 or 1)" "rc=$RC" test "$RC" -le 1
    try "widening control: the copy reached the blocks line" "$OUT" has "$OUT" "blocks "
    if p_pre_cleared_open; then bad "widening control: the copy fails the open assertion" "the copy still read the ask as open"; else ok "widening control: the copy fails the open assertion"; fi
fi

# ------------------------------------------------------------------ argv audit
note "Nothing was armed, drained or written through a probe"
try "the bus watcher was asked only --check-live and --host-status" "$(cat "$LOGS/watch.argv")" \
    test "$(grep -cvE '^(--check-live|--host-status)' "$LOGS/watch.argv")" -eq 0
try "the bus watcher was asked at least once" "no calls logged" test -s "$LOGS/watch.argv"
try "the stall check was asked only for repository roots" "$(cat "$LOGS/stall.argv")" \
    test "$(grep -cE -- '(^| )-' "$LOGS/stall.argv")" -eq 0
try "the script runs git status with --no-optional-locks" "" grep -qF -- '--no-optional-locks status' "$SCRIPT"

printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
[[ $FAILED -eq 0 ]]
