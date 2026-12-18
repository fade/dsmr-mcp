#!/usr/bin/env bash
#
# Out of band test of scripts/fleet-member.sh, run by `make test-fleet-member`.
#
# git runs for real in scratch repositories, and the real
# skills/fleet/assign-bus.sh sets the bus tag in their .envrc files. direnv,
# the fleet launcher, and the host check are stubs that record their argv.
# Nothing reaches kitty, a session, the real bus, the operator's config
# directory, or the fleet's map.
#
# Usage: tests/scripts/fleet-member-test.sh

set -uo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
SCRIPT=${FMT_SCRIPT:-$REPO_ROOT/scripts/fleet-member.sh}
ASSIGN_BUS=$REPO_ROOT/skills/fleet/assign-bus.sh
PLAN=.planning

# Isolation: no DSMR_ setting, kitty socket, or git configuration from the
# calling shell.
for v in $(env | sed -n 's/^\(DSMR_[A-Za-z0-9_]*\)=.*/\1/p'); do unset "$v"; done
unset KITTY_LISTEN_ON KITTY_WINDOW_ID GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR LISP_WORKSPACE
WORK=$(mktemp -d "${TMPDIR:-/tmp}/fleet-member-test.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
WORK=$(cd "$WORK" && pwd -P)
export HOME=$WORK/home XDG_STATE_HOME=$WORK/state XDG_CONFIG_HOME=$WORK/config XDG_CACHE_HOME=$WORK/cache
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=$WORK/gitconfig
mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_STATE_HOME"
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

# if/else rather than `cond && ok || bad`, which would also report the failure
# branch whenever the success branch returns non-zero.
try() {
    local label=$1 detail=$2
    shift 2
    if "$@"; then ok "$label"; else bad "$label" "$detail"; fi
}

has()      { [[ $OUT == *"$1"* ]]; }
lacks()    { [[ $OUT != *"$1"* ]]; }
file_has() { grep -qF -- "$2" "$1"; }
file_lacks() { ! grep -qF -- "$2" "$1"; }
exists()   { [[ -e $1 ]]; }
absent()   { [[ ! -e $1 ]]; }
same()     { [[ $1 == "$2" ]]; }
last_line_is() { [[ ${OUT##*$'\n'} == "$1" ]]; }

# Stubs. Each logs under $FMT_LOGS, which every fixture points at its own
# directory. direnv answers `exec DIR printenv NAME` with the agent name in
# $FMT_LOGS/agent, else the directory's name. The real command prints the
# value on stdout and, for an allowed .envrc, "direnv: loading ..." on stderr.
STUBS=$WORK/bin
mkdir -p "$STUBS"
cat >"$STUBS/direnv" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FMT_LOGS/direnv.log"
case $1 in
    exec)
        # Replays tests/scripts/fixtures/direnv (see its SOURCE): stderr, stdout,
        # and exit status of the recorded state named in $FMT_LOGS/direnv-mode
        # (allowed-set, allowed-unset, blocked, failed-long, denied), allowed-set
        # by default. The
        # recorded path becomes the directory asked for, and the recorded agent
        # becomes $FMT_LOGS/agent, else the directory's name. rc2 is not a
        # recording: it exits 2 with no output.
        mode=$(cat "$FMT_LOGS/direnv-mode" 2>/dev/null || echo allowed-set)
        fx=$FMT_FIXTURES/direnv
        if [[ $mode == rc2 ]]; then exit 2; fi
        sed "s|@DIR@|$2|g" "$fx/$mode.err" >&2
        if [[ -f $FMT_LOGS/agent ]]; then agent=$(cat "$FMT_LOGS/agent"); else agent=$(basename "$2"); fi
        sed "s|captured-agent|$agent|" "$fx/$mode.out"
        exit "$(cat "$fx/$mode.rc")"
        ;;
    status)
        # `direnv status` in the recorded state's repository; rc2 has no
        # recording and prints no status. $FMT_LOGS/status-mode names another
        # recording to answer with (none: a directory with no .envrc).
        mode=$(cat "$FMT_LOGS/status-mode" 2>/dev/null || cat "$FMT_LOGS/direnv-mode" 2>/dev/null || echo allowed-set)
        [[ -f $FMT_FIXTURES/direnv/$mode.status ]] || exit 1
        sed -e "s|@DIR@|$PWD|g" -e "s|@SCRATCH@|$FMT_LOGS|g" "$FMT_FIXTURES/direnv/$mode.status"
        ;;
    *) exit 0 ;;
esac
EOF
cat >"$STUBS/launcher" <<'EOF'
#!/usr/bin/env bash
printf '%s: %s\n' "$PWD" "$*" >>"$FMT_LOGS/launcher.argv"
EOF
cat >"$STUBS/preflight" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FMT_LOGS/preflight.argv"
[[ ! -f $FMT_LOGS/preflight-fails ]]
EOF
# The bus watcher stub replays answers recorded from the real binary, in
# tests/scripts/fixtures/bus-watch-park (see its SOURCE), byte for byte except
# that the probe's bus name, capture-probe, is replaced by the bus the call
# names (--bus), else the fleet's bus in $FMT_LOGS/bus. The mode in
# $FMT_LOGS/watch-mode picks the recorded answers:
#   running       park.out; check-live-live.out until a park, then
#                 check-live-parked.out; reap.out
#   no-watcher    park-no-watcher.out; check-live-dead-parked.out; reap-none.out
#   reaped-none   as running, but reap-none.out (she reaped her own on LEAVE)
#   unparkable    park.out, then check-live-live.out whatever came before
#   unrecognised  as running, but reap prints check-live-live.out, a recorded
#                 line that no reap answers with
#   silent        as running, but reap prints nothing and exits 1
# --host-status prints host-status/live.out, or not-installed.out when
# $FMT_LOGS/host-not-installed exists. No capture exists of a reap answering survived or foreign, so none is tested.
export FMT_FIXTURES=$REPO_ROOT/tests/scripts/fixtures
cat >"$STUBS/dsmr-bus-watch" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FMT_LOGS/watch.argv"
mode=$(cat "$FMT_LOGS/watch-mode" 2>/dev/null || echo running)
reqbus=$(cat "$FMT_LOGS/bus" 2>/dev/null || echo alpha)
verb=
args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do
    case ${args[i]} in
        --park|--check-live|--reap|--host-status) verb=${args[i]} ;;
        --bus) reqbus=${args[i + 1]} ;;
    esac
done
emit() { sed "s/capture-probe/$reqbus/g" "$FMT_FIXTURES/bus-watch-park/$1.out"; }
case $verb in
    --park)
        case $mode in
            no-watcher) emit park-no-watcher ;;
            *) emit park; : >"$FMT_LOGS/parked" ;;
        esac
        ;;
    --check-live)
        case $mode in
            no-watcher) emit check-live-dead-parked; exit 1 ;;
            unparkable) emit check-live-live ;;
            *) if [[ -f $FMT_LOGS/parked ]]; then
                   # live-edit holds a sed expression applied to the recorded parked line
                   if [[ -f $FMT_LOGS/live-edit ]]; then emit check-live-parked | sed -f "$FMT_LOGS/live-edit"; else emit check-live-parked; fi
               else emit check-live-live; fi ;;
        esac
        ;;
    --reap)
        case $mode in
            running) emit reap ;;
            no-watcher|reaped-none) emit reap-none ;;
            unrecognised) emit check-live-live ;;
            silent) exit 1 ;;
        esac
        ;;
    --host-status)
        if [[ -f $FMT_LOGS/host-not-installed ]]; then
            cat "$FMT_FIXTURES/host-status/not-installed.out"
        else
            cat "$FMT_FIXTURES/host-status/live.out"
        fi
        ;;
    *) exit 2 ;;
esac
EOF
chmod 755 "$STUBS"/*
export PATH=$STUBS:$PATH

# mk_sister DIR: a git repository with a planning directory and an .envrc.
mk_sister() {
    mkdir -p "$1/$PLAN"
    git init -q "$1"
    printf 'fixture\n' >"$1/README"
    printf 'state\n' >"$1/$PLAN/STATE.md"
    # shellcheck disable=SC2016  # the expansion belongs in the written .envrc
    printf 'export DSMR_BUS_AGENT="${DSMR_BUS_AGENT:-%s}"\n' "${1##*/}" >"$1/.envrc"
    git -C "$1" add README
    git -C "$1" commit -qm 'Add README'
}

# fixture NAME: a workspace G/ws holding the leader alpha, the members gamma
# and lambda, and the unlisted repositories kappa and mu; a config
# G/config/alpha.conf naming alpha and gamma, with lambda disabled. Sets G, WS,
# CFG, and FMT_LOGS.
fixture() {
    G=$WORK/$1
    WS=$G/ws
    CFG=$G/config
    export FMT_LOGS=$G/logs XDG_STATE_HOME=$G/state
    mkdir -p "$WS" "$CFG" "$FMT_LOGS" "$XDG_STATE_HOME"
    local r
    for r in alpha gamma lambda kappa mu; do mk_sister "$WS/$r"; done
    MAP=$G/map.org
    {
        printf '# fleet alpha\nbus alpha\nmap %s\nalpha\ngamma\n#lambda\n' "$MAP"
    } >"$CFG/alpha.conf"
    # A map shaped like the real one: a Members table, then a table of
    # repositories that are not members, which also carries =name= cells.
    cat >"$MAP" <<EOF
#+title: Constellation

* Members

The fleet's repositories.

| repo     | root         | role   | bus   |
|----------+--------------+--------+-------|
| =alpha=  | $WS/alpha  | leader | alpha |
| =gamma=  | $WS/gamma  | sister | alpha |
| =lambda= | $WS/lambda | sister | alpha |

* Not members

Repositories with agents that are not in the fleet.

| repo | root | reason |
|------+------+--------|
| =mu= | $WS/mu | a dependency fork |
EOF
}

# fm ARGS...: run fleet-member.sh against the fixture; sets OUT (stdout and
# stderr) and RC.
fm() {
    OUT=$(LISP_WORKSPACE=$WS DSMR_FLEET_CONFIG_DIR=$CFG DSMR_ASSIGN_BUS=$ASSIGN_BUS \
          DSMR_START_SISTERS=$STUBS/launcher DSMR_PREFLIGHT=$STUBS/preflight \
          DSMR_BUS_WATCH=$STUBS/dsmr-bus-watch DSMR_BRINGUP_LOG_ROOT=$G/bringup bash "$SCRIPT" "$@" 2>&1)
    RC=$?
}

# fm_limited BLOCKS ARGS...: as fm, with writes to any file capped at BLOCKS KiB
# and SIGXFSZ ignored, so a write past the cap is a short write, not a kill.
fm_limited() {
    local blocks=$1
    shift
    OUT=$(trap '' XFSZ; ulimit -f "$blocks"
          LISP_WORKSPACE=$WS DSMR_FLEET_CONFIG_DIR=$CFG DSMR_ASSIGN_BUS=$ASSIGN_BUS \
          DSMR_START_SISTERS=$STUBS/launcher DSMR_PREFLIGHT=$STUBS/preflight \
          DSMR_BUS_WATCH=$STUBS/dsmr-bus-watch DSMR_BRINGUP_LOG_ROOT=$G/bringup bash "$SCRIPT" "$@" 2>&1)
    RC=$?
}

sha() { sha256sum "$1" | cut -d' ' -f1; }
backups() { find "$XDG_STATE_HOME/dsmr-mcp/fleet-backups" -maxdepth 1 -type f -name "$1.*" 2>/dev/null | wc -l; }
line_of() { grep -n -x -- "$2" "$1" | head -n 1 | cut -d: -f1; }
rc_is() { [[ $RC -eq $1 ]]; }
rc_nonzero() { [[ $RC -ne 0 ]]; }

# ---------------------------------------------------------------------------
note "add: a new member"
fixture add-new
fm add alpha kappa
try "add exits 0" "rc=$RC out=$OUT" rc_is 0
try "the config gains the member" "$(cat "$CFG/alpha.conf")" file_has "$CFG/alpha.conf" "kappa"
try "the config reports it" "$OUT" has "config kappa active"
try "the launcher got --no-scan --extra the repository" "$(cat "$FMT_LOGS/launcher.argv" 2>/dev/null)" \
    file_has "$FMT_LOGS/launcher.argv" "--no-scan --extra $WS/kappa --no-stagger --session-log"
try "the launcher ran in her repository" "$(cat "$FMT_LOGS/launcher.argv" 2>/dev/null)" \
    file_has "$FMT_LOGS/launcher.argv" "$WS/kappa: "
try "her bus tag is set through assign-bus" "$(cat "$WS/kappa/.envrc")" \
    file_has "$WS/kappa/.envrc" 'DSMR_BUS_SELECTOR:-alpha}'
try "the host check named the fleet directory and her" "$(cat "$FMT_LOGS/preflight.argv" 2>/dev/null)" \
    file_has "$FMT_LOGS/preflight.argv" "--fleet-dir $WS --repo $WS/kappa"
try "a backup of the config exists" "backups=$(backups alpha.conf)" test "$(backups alpha.conf)" -ge 1
try "the final line is started, not announced" "$OUT" \
    last_line_is "started, not announced: kappa on bus alpha; she is up when RESUMED kappa arrives"
try "the report names the map step" "$OUT" has "map kappa added to $MAP"
try "the report names the bus step" "$OUT" has "bus kappa "
try "the report names the host check" "$OUT" has "hostcheck kappa ok"
try "the report names the launch" "$OUT" has "launch kappa ok"
try "a fleet without a recall line starts her without --recall" "$(cat "$FMT_LOGS/launcher.argv" 2>/dev/null)" \
    file_lacks "$FMT_LOGS/launcher.argv" "--recall"

note "add: a fleet with recall on starts her with --recall"
fixture add-recall
printf 'recall on\n' >>"$CFG/alpha.conf"
fm add alpha kappa
try "add exits 0" "rc=$RC out=$OUT" rc_is 0
try "the launcher still got her session log" "$(cat "$FMT_LOGS/launcher.argv" 2>/dev/null)" \
    file_has "$FMT_LOGS/launcher.argv" "--session-log $G/bringup/kappa-"
try "the launcher got --recall" "$(cat "$FMT_LOGS/launcher.argv" 2>/dev/null)" \
    file_has "$FMT_LOGS/launcher.argv" " --recall"
fixture add-recall-off
printf 'recall off\n' >>"$CFG/alpha.conf"
fm add alpha kappa
try "with recall off, add exits 0" "rc=$RC out=$OUT" rc_is 0
try "with recall off, the launcher got no --recall" "$(cat "$FMT_LOGS/launcher.argv" 2>/dev/null)" \
    file_lacks "$FMT_LOGS/launcher.argv" "--recall"

note "add: a disabled member is uncommented in place"
fixture add-uncomment
before_lines=$(wc -l <"$CFG/alpha.conf")
before_at=$(line_of "$CFG/alpha.conf" '#lambda')
fm add alpha lambda
try "add exits 0" "rc=$RC out=$OUT" rc_is 0
try "the member is active" "$(cat "$CFG/alpha.conf")" test "$(line_of "$CFG/alpha.conf" 'lambda')" != ""
try "the line number of the member is unchanged" "was $before_at, now $(line_of "$CFG/alpha.conf" 'lambda')" \
    same "$(line_of "$CFG/alpha.conf" 'lambda')" "$before_at"
try "no line was added" "lines $(wc -l <"$CFG/alpha.conf") from $before_lines" \
    same "$(wc -l <"$CFG/alpha.conf")" "$before_lines"
try "the disabled form is gone" "$(cat "$CFG/alpha.conf")" file_lacks "$CFG/alpha.conf" "#lambda"

note "add: an active member is not duplicated"
fixture add-again
fm add alpha gamma
try "add exits 0" "rc=$RC out=$OUT" rc_is 0
try "the config says already active" "$OUT" has "config gamma already active"
try "the member appears once" "$(cat "$CFG/alpha.conf")" same "$(grep -c -x gamma "$CFG/alpha.conf")" 1
try "no backup is written for an unchanged config" "backups=$(backups alpha.conf)" same "$(backups alpha.conf)" 0
try "she is still started" "$(cat "$FMT_LOGS/launcher.argv" 2>/dev/null)" exists "$FMT_LOGS/launcher.argv"

note "add: a repository whose tag cannot be set stops before the launch"
fixture add-skip
rm -f "$WS/kappa/.envrc"
fm add alpha kappa
try "add exits non-zero" "rc=$RC out=$OUT" rc_nonzero
try "the SKIP line is named" "$OUT" has "SKIP"
try "the stop names the bus step" "$OUT" has "bus kappa SKIP"
try "the launcher stub never ran" "$(cat "$FMT_LOGS/launcher.argv" 2>/dev/null)" absent "$FMT_LOGS/launcher.argv"
try "the host check never ran" "$(cat "$FMT_LOGS/preflight.argv" 2>/dev/null)" absent "$FMT_LOGS/preflight.argv"
try "the stop is not announced as started" "$OUT" lacks "started, not announced"

note "add: refusals"
fixture add-refuse
mkdir -p "$WS/plain"
fm add alpha plain
try "a non-sister directory is refused" "rc=$RC out=$OUT" rc_nonzero
try "the refusal says to adopt it first" "$OUT" has "adopt it first"
try "the config is untouched by a refusal" "$(cat "$CFG/alpha.conf")" file_lacks "$CFG/alpha.conf" "plain"
fm add nosuch kappa
try "a fleet without a config is a config error" "rc=$RC" rc_is 2
fm add alpha
try "a missing repository is a usage error" "rc=$RC" rc_is 2
fm add alpha kappa --bogus
try "an unknown option is a usage error" "rc=$RC" rc_is 2
fm frobnicate alpha kappa
try "an unknown subcommand is a usage error" "rc=$RC" rc_is 2

note "add: a failed host check stops before the launch"
fixture add-preflight
: >"$FMT_LOGS/preflight-fails"
fm add alpha kappa
try "add exits non-zero" "rc=$RC out=$OUT" rc_nonzero
try "she is not started" "$OUT" lacks "started, not announced"
try "the launcher never ran" "$(cat "$FMT_LOGS/launcher.argv" 2>/dev/null)" absent "$FMT_LOGS/launcher.argv"

note "add: a short write to the map is never installed"
fixture add-shortwrite
# Pad the map to 2040 bytes: the copy fits a 2 KiB cap, the edited copy does not.
pad=$((2040 - $(stat -c %s "$MAP") - 1))
printf '%*s\n' "$pad" '' | tr ' ' x >>"$MAP"
map_sha=$(sha "$MAP")
fm_limited 2 add alpha kappa --no-launch
try "add fails when the map cannot be written in full" "rc=$RC out=$OUT" rc_nonzero
try "the map is byte-identical" "size $(stat -c %s "$MAP")" same "$(sha "$MAP")" "$map_sha"
try "the map has no temporary file beside it" "$(ls -A "$G")" same "$(find "$G" -maxdepth 1 -name '.map.org.*' | wc -l)" 0
try "the failure names the file" "$OUT" has "$MAP"

note "add: a symlinked config and map stay symlinks"
fixture add-symlinks
mkdir -p "$G/dotfiles"
mv "$CFG/alpha.conf" "$G/dotfiles/alpha.conf"
mv "$MAP" "$G/dotfiles/map.org"
ln -s "$G/dotfiles/alpha.conf" "$CFG/alpha.conf"
ln -s "$G/dotfiles/map.org" "$MAP"
fm add alpha kappa --no-launch
try "add through symlinks exits 0" "rc=$RC out=$OUT" rc_is 0
try "the config is still a symlink" "$(ls -l "$CFG")" test -L "$CFG/alpha.conf"
try "the map is still a symlink" "$(ls -l "$G")" test -L "$MAP"
try "the config target gained the member" "$(cat "$G/dotfiles/alpha.conf")" file_has "$G/dotfiles/alpha.conf" "kappa"
try "the map target gained the row" "$(cat "$G/dotfiles/map.org")" file_has "$G/dotfiles/map.org" "=kappa="
try "no temporary file sits beside the links" "$(ls -A "$CFG" "$G")" same "$(find "$CFG" "$G" -maxdepth 1 -name '.*.??????' | wc -l)" 0

note "add: --no-launch and --dry-run"
fixture add-nolaunch
fm add alpha kappa --no-launch
try "add exits 0" "rc=$RC out=$OUT" rc_is 0
try "no launcher ran" "$(cat "$FMT_LOGS/launcher.argv" 2>/dev/null)" absent "$FMT_LOGS/launcher.argv"
try "the report says not started" "$OUT" has "in the config, not started (--no-launch)"
fixture add-dry
config_sha=$(sha "$CFG/alpha.conf")
envrc_sha=$(sha "$WS/kappa/.envrc")
fm add alpha kappa --dry-run
try "a dry run exits 0" "rc=$RC out=$OUT" rc_is 0
try "the config is byte-identical" "$(cat "$CFG/alpha.conf")" same "$(sha "$CFG/alpha.conf")" "$config_sha"
try "her .envrc is byte-identical" "$(cat "$WS/kappa/.envrc")" same "$(sha "$WS/kappa/.envrc")" "$envrc_sha"
try "no launcher ran" "$(cat "$FMT_LOGS/launcher.argv" 2>/dev/null)" absent "$FMT_LOGS/launcher.argv"
try "no host check ran" "$(cat "$FMT_LOGS/preflight.argv" 2>/dev/null)" absent "$FMT_LOGS/preflight.argv"
try "every step is a would line" "$OUT" has "would config kappa active"
try "a dry run writes no backup" "backups=$(backups alpha.conf)" same "$(backups alpha.conf)" 0

# snapshot DIR: everything remove and retire must leave alone in her
# repository: the tree, the status, the planning listing and sentinel, and the
# .envrc.
snapshot() {
    {
        git -C "$1" rev-parse 'HEAD^{tree}'
        git -C "$1" status --porcelain --ignored
        find "$1/$PLAN" -print | LC_ALL=C sort
        cat "$1/$PLAN/STATE.md"
        sha256sum <"$1/.envrc"
    }
}
watch_log() { cat "$FMT_LOGS/watch.argv" 2>/dev/null; }

# ---------------------------------------------------------------------------
note "remove: park the watch, comment the line, touch nothing else"
fixture rm-run
before=$(snapshot "$WS/gamma")
fm remove alpha gamma
try "remove exits 0" "rc=$RC out=$OUT" rc_is 0
try "her config line is commented" "$(cat "$CFG/alpha.conf")" file_has "$CFG/alpha.conf" "# member gamma"
try "no active line remains" "$(cat "$CFG/alpha.conf")" same "$(grep -c -x gamma "$CFG/alpha.conf")" 0
try "the report shows the recorded park answer" "$OUT" has "park gamma parked bus=alpha"
try "the park call names her agent and namespace" "$(watch_log)" \
    file_has "$FMT_LOGS/watch.argv" "--park --all-buses --agent gamma --namespace $WS/gamma/"
try "the park was checked on the fleet's bus" "$(watch_log)" \
    file_has "$FMT_LOGS/watch.argv" "--check-live --bus alpha --agent gamma --namespace $WS/gamma/"
try "remove never reaped" "$(watch_log)" file_lacks "$FMT_LOGS/watch.argv" "--reap"
try "the report ends removed" "$OUT" \
    last_line_is "removed: gamma (config line commented, watch parked on alpha)"
try "her map row stays" "$(cat "$MAP")" file_has "$MAP" "=gamma="
try "her repository is untouched" "$(snapshot "$WS/gamma")" same "$(snapshot "$WS/gamma")" "$before"
try "direnv was only asked for her agent and her .envrc's status" "$(cat "$FMT_LOGS/direnv.log")" \
    same "$(sort -u "$FMT_LOGS/direnv.log")" "exec $WS/gamma printenv DSMR_BUS_AGENT"$'\n'"status"
try "a backup of the config exists" "backups=$(backups alpha.conf)" test "$(backups alpha.conf)" -ge 1

fixture rm-agent
printf 'gamma-agent\n' >"$FMT_LOGS/agent"
fm remove alpha gamma
try "her agent is the one her environment gives" "$(watch_log)" \
    file_has "$FMT_LOGS/watch.argv" "--park --all-buses --agent gamma-agent --namespace $WS/gamma/"

fixture rm-nowatcher
printf 'no-watcher\n' >"$FMT_LOGS/watch-mode"
fm remove alpha gamma
try "a sister with no watcher is removed" "rc=$RC out=$OUT" rc_is 0
try "the report says no watcher was running" "$OUT" \
    last_line_is "removed: gamma (config line commented, no watcher was running)"
try "her line is commented" "$(cat "$CFG/alpha.conf")" file_has "$CFG/alpha.conf" "# member gamma"
try "the no-watcher case never reaped" "$(watch_log)" file_lacks "$FMT_LOGS/watch.argv" "--reap"

fixture rm-unparked
printf 'unparkable\n' >"$FMT_LOGS/watch-mode"
fm remove alpha gamma
try "a live watcher that is not parked fails" "rc=$RC out=$OUT" rc_nonzero
try "the failure names the line it read" "$OUT" has "live pid=304738 age_s=0 bus=alpha readers=0"
try "the failure says how to park by hand" "$OUT" has "--park --all-buses --agent gamma --namespace $WS/gamma/"
try "her config line stays commented" "$(cat "$CFG/alpha.conf")" file_has "$CFG/alpha.conf" "# member gamma"
try "the failure is not reported as removed" "$OUT" lacks "removed:"

# Suffixes after parked=1 (` deaf=<epoch>`, ` verbs=absent`) come from the
# usage text of --check-live in src/bus/watch.lisp, appended to the recorded
# check-live-parked.out line; no capture of the real binary exists for them.
for suffix in ' deaf=1796575100' ' verbs=absent' ' deaf=1796575100 verbs=absent'; do
    fixture "rm-suffix${suffix// /-}"
    printf 's/$/%s/\n' "$suffix" >"$FMT_LOGS/live-edit"
    fm remove alpha gamma
    try "parked=1 followed by${suffix} reads as removed" "rc=$RC out=$OUT" rc_is 0
    try "the report says removed (${suffix# })" "$OUT" \
        last_line_is "removed: gamma (config line commented, watch parked on alpha)"
done

# Controls: a field that only resembles parked=1 does not count.
fixture rm-parked10
printf 's/parked=1/parked=10/\n' >"$FMT_LOGS/live-edit"
fm remove alpha gamma
try "parked=10 does not count as parked" "rc=$RC out=$OUT" rc_nonzero
try "parked=10 is not reported as removed" "$OUT" lacks "removed:"

fixture rm-xparked
printf 's/ parked=1/ xparked=1/\n' >"$FMT_LOGS/live-edit"
fm remove alpha gamma
try "xparked=1 does not count as parked" "rc=$RC out=$OUT" rc_nonzero
try "xparked=1 is not reported as removed" "$OUT" lacks "removed:"

fixture rm-refused
fm remove alpha kappa
try "a repository outside the fleet is refused" "rc=$RC out=$OUT" rc_nonzero
try "the refusal says she is not a member" "$OUT" has "not a member of alpha"
try "the watcher was never called" "$(watch_log)" absent "$FMT_LOGS/watch.argv"

# A rerun after a partial failure completes the remaining steps.
fixture rm-disabled
config_sha=$(sha "$CFG/alpha.conf")
fm remove alpha lambda
try "remove on a disabled member proceeds" "rc=$RC out=$OUT" rc_is 0
try "the report says the line was already disabled" "$OUT" has "config lambda already disabled"
try "the park ran" "$(watch_log)" file_has "$FMT_LOGS/watch.argv" "--park --all-buses --agent lambda"
try "the config is unchanged" "" same "$(sha "$CFG/alpha.conf")" "$config_sha"
try "the report ends removed" "$OUT" last_line_is "removed: lambda (config line commented, watch parked on alpha)"

fixture rm-rerun
printf 'unparkable\n' >"$FMT_LOGS/watch-mode"
fm remove alpha gamma
try "the first remove fails to park" "rc=$RC out=$OUT" rc_nonzero
printf 'running\n' >"$FMT_LOGS/watch-mode"
fm remove alpha gamma
try "the rerun completes the park" "rc=$RC out=$OUT" rc_is 0
try "the rerun says the line was already disabled" "$OUT" has "config gamma already disabled"

# A fleet whose scan starts every repository in its directory.
scan_fixture() {
    fixture "$1"
    printf 'bus alpha\ndir %s\nscan yes\nmap %s\nexclude mu\n' "$WS" "$MAP" >"$CFG/alpha.conf"
}

note "remove and retire: a member started by the scan"
scan_fixture rm-scanned
fm remove alpha gamma
try "remove on a scanned member exits 0" "rc=$RC out=$OUT" rc_is 0
try "the config gains an exclude line" "$(cat "$CFG/alpha.conf")" file_has "$CFG/alpha.conf" "exclude gamma"
try "the report names the exclude" "$OUT" has "config gamma excluded from the scan"
try "she is parked" "$(watch_log)" file_has "$FMT_LOGS/watch.argv" "--park --all-buses --agent gamma"
try "the refusal text is gone" "$OUT" lacks "not an active member"
fm list alpha
try "list shows her disabled, as a member of record" "$OUT" has "disabled  gamma"
try "list does not also show her excluded" "$OUT" lacks "excluded  gamma"
try "the config records her as a disabled member" "$(cat "$CFG/alpha.conf")" file_has "$CFG/alpha.conf" "# member gamma"
fm check alpha
try "check reports no only-map for the removed scanned member" "$OUT" lacks "only-map gamma"
try "check reports no only-config for her" "$OUT" lacks "only-config gamma"
fm remove alpha gamma
try "a rerun on the excluded member parks again and exits 0" "rc=$RC out=$OUT" rc_is 0
try "the exclude line is not repeated" "" same "$(grep -c '^exclude gamma$' "$CFG/alpha.conf")" 1
try "the member line is not repeated" "" same "$(grep -c '^# member gamma$' "$CFG/alpha.conf")" 1
fm retire alpha gamma
try "retire after remove exits 0" "rc=$RC out=$OUT" rc_is 0
try "retire deletes the member line" "$(cat "$CFG/alpha.conf")" file_lacks "$CFG/alpha.conf" "# member gamma"
try "retire keeps the exclude line" "$(cat "$CFG/alpha.conf")" file_has "$CFG/alpha.conf" "exclude gamma"
try "retire deletes the map row" "$(cat "$MAP")" file_lacks "$MAP" "=gamma="
fm check alpha
try "check after retire reports no only-map for her" "$OUT" lacks "only-map gamma"
try "check after retire reports no only-config for her" "$OUT" lacks "only-config gamma"

note "the way back for a removed scanned member"
scan_fixture rt-roundtrip
fm remove alpha gamma
try "remove writes the exclude and member lines" "rc=$RC out=$OUT" rc_is 0
fm add alpha gamma --dry-run
try "add --dry-run exits 0 for an excluded disabled member" "rc=$RC out=$OUT" rc_is 0
try "add --dry-run says the scan starts her" "$OUT" has "the scan starts her again"
try "add --dry-run leaves the exclude line" "$(cat "$CFG/alpha.conf")" file_has "$CFG/alpha.conf" "exclude gamma"
fm add alpha gamma --no-launch
try "add exits 0 for an excluded disabled member" "rc=$RC out=$OUT" rc_is 0
try "add reports that the scan starts her again" "$OUT" has "the scan starts her again"
try "add deletes the exclude line" "$(cat "$CFG/alpha.conf")" file_lacks "$CFG/alpha.conf" "exclude gamma"
try "add deletes the member line" "$(cat "$CFG/alpha.conf")" file_lacks "$CFG/alpha.conf" "# member gamma"
fm list alpha
try "list shows her as scanned" "$OUT" has "scanned   gamma"
try "list does not show her disabled" "$OUT" lacks "disabled  gamma"
fm check alpha
try "check reports no drift line for her after the round trip" "$OUT" lacks " gamma"
fm remove alpha gamma
try "the second remove exits 0" "rc=$RC out=$OUT" rc_is 0
try "the second remove writes one exclude line" "" same "$(grep -c '^exclude gamma$' "$CFG/alpha.conf")" 1
try "the second remove writes one member line" "" same "$(grep -c '^# member gamma$' "$CFG/alpha.conf")" 1
config_sha=$(sha "$CFG/alpha.conf")
: >"$FMT_LOGS/watch.argv"
fm remove alpha gamma
try "the third remove exits 0" "rc=$RC out=$OUT" rc_is 0
try "a remove of a removed member writes nothing" "" same "$(sha "$CFG/alpha.conf")" "$config_sha"
try "it reports that she is already removed" "$OUT" has "config gamma already removed"
try "it does not call her config line commented" "$OUT" lacks "config line commented"
try "it still proves the park" "$(watch_log)" file_has "$FMT_LOGS/watch.argv" "--check-live"
try "it ends removed" "$OUT" last_line_is "removed: gamma (already removed, watch parked on alpha)"

# A member line left beside no exclude line (the exclude was deleted by hand)
# must not be written twice.
scan_fixture rt-orphan-member
printf '# member gamma\n' >>"$CFG/alpha.conf"
fm remove alpha gamma
try "remove with a leftover member line exits 0" "rc=$RC out=$OUT" rc_is 0
try "the leftover member line is not duplicated" "" same "$(grep -c '^# member gamma$' "$CFG/alpha.conf")" 1
try "the exclude line is written once" "" same "$(grep -c '^exclude gamma$' "$CFG/alpha.conf")" 1

# An exclude line alone never makes a member: the scan skips her, and so does
# the membership gate.
note "an excluded repository that is not a member"
fixture rm-excluded-nonmember
mkdir -p "$G/scanned"
mk_sister "$G/scanned/bridge"
printf 'bus alpha\ndir %s\nscan yes\nexclude bridge\n' "$G/scanned" >"$CFG/alpha.conf"
config_sha=$(sha "$CFG/alpha.conf")
fm retire alpha "$G/scanned/bridge" --dry-run
try "retire --dry-run refuses an excluded non-member" "rc=$RC out=$OUT" rc_nonzero
try "the refusal says she is not a member" "$OUT" has "not a member of alpha"
try "the dry run did not plan a reap" "$OUT" lacks "would reap"
fm retire alpha "$G/scanned/bridge"
try "retire refuses an excluded non-member" "rc=$RC out=$OUT" rc_nonzero
fm remove alpha "$G/scanned/bridge" --dry-run
try "remove --dry-run refuses an excluded non-member" "rc=$RC out=$OUT" rc_nonzero
fm remove alpha "$G/scanned/bridge"
try "remove refuses an excluded non-member" "rc=$RC out=$OUT" rc_nonzero
try "the config is untouched" "" same "$(sha "$CFG/alpha.conf")" "$config_sha"
try "the watcher was never called" "$(watch_log)" absent "$FMT_LOGS/watch.argv"
fm list alpha
try "list still shows her excluded" "$OUT" has "excluded  bridge"

# A map row is membership of record even beside an exclude line.
fixture rt-excluded-mapped
printf 'bus alpha\ndir %s\nscan yes\nmap %s\nexclude gamma\n' "$WS" "$MAP" >"$CFG/alpha.conf"
fm retire alpha gamma
try "retire passes the gate for an excluded repository with a map row" "rc=$RC out=$OUT" rc_is 0
try "her map row is gone" "$(cat "$MAP")" file_lacks "$MAP" "=gamma="

scan_fixture rt-scanned
fm retire alpha gamma
try "retire on a scanned member exits 0" "rc=$RC out=$OUT" rc_is 0
try "the config gains an exclude line" "$(cat "$CFG/alpha.conf")" file_has "$CFG/alpha.conf" "exclude gamma"
try "her map row is gone" "$(cat "$MAP")" file_lacks "$MAP" "=gamma="
try "she is reaped" "$(watch_log)" file_has "$FMT_LOGS/watch.argv" "--reap --all-buses --agent gamma"
scan_fixture rt-scanned-nomap
sed -i '/^map /d' "$CFG/alpha.conf"
fm retire alpha kappa
try "retire on a scanned member of a fleet with no map exits 0" "rc=$RC out=$OUT" rc_is 0
try "the exclude line is written" "$(cat "$CFG/alpha.conf")" file_has "$CFG/alpha.conf" "exclude kappa"
scan_fixture rm-scan-outside
mkdir -p "$G/elsewhere"
mk_sister "$G/elsewhere/zeta"
fm remove alpha "$G/elsewhere/zeta"
try "a repository outside the scanned directory is refused" "rc=$RC out=$OUT" rc_nonzero

# An allowed .envrc that does not set the variable: direnv prints its loading
# line on stderr and printenv exits 1 (recorded). Her directory name is the agent.
fixture rm-direnv-unset
printf 'allowed-unset\n' >"$FMT_LOGS/direnv-mode"
fm remove alpha gamma
try "remove succeeds when her .envrc does not set the agent" "rc=$RC out=$OUT" rc_is 0
try "her agent is her directory name" "$(watch_log)" \
    file_has "$FMT_LOGS/watch.argv" "--park --all-buses --agent gamma --namespace $WS/gamma/"
fixture rt-direnv-unset
printf 'allowed-unset\n' >"$FMT_LOGS/direnv-mode"
fm retire alpha gamma
try "retire succeeds when her .envrc does not set the agent" "rc=$RC out=$OUT" rc_is 0
try "retire reaps under her directory name" "$(watch_log)" \
    file_has "$FMT_LOGS/watch.argv" "--reap --all-buses --agent gamma --namespace $WS/gamma/"

fixture rm-direnv-rc2
printf 'rc2\n' >"$FMT_LOGS/direnv-mode"
config_sha=$(sha "$CFG/alpha.conf")
fm remove alpha gamma
try "an exit status other than 0 or 1 refuses" "rc=$RC out=$OUT" rc_nonzero
try "the refusal names the status" "$OUT" has "exited 2"
try "the config is untouched" "" same "$(sha "$CFG/alpha.conf")" "$config_sha"

# A blocked .envrc refuses with direnv's own reason; the directory name is
# never the fallback.
fixture rm-direnv-fails
printf 'blocked\n' >"$FMT_LOGS/direnv-mode"
config_sha=$(sha "$CFG/alpha.conf")
fm remove alpha gamma
try "remove refuses when direnv will not load her environment" "rc=$RC out=$OUT" rc_nonzero
try "the refusal names direnv and her repository" "$OUT" has "direnv"
try "the refusal says to run direnv allow" "$OUT" has "direnv allow"
try "the config is untouched" "" same "$(sha "$CFG/alpha.conf")" "$config_sha"
try "the watcher was never called" "$(watch_log)" absent "$FMT_LOGS/watch.argv"
try "the refusal is not reported as removed" "$OUT" lacks "removed:"

# An allowed .envrc that fails after more than 3000 bytes of stderr: direnv's
# error line is last, so the whole of stderr is read. The directory name is
# never the fallback.
for verb in remove retire; do
    fixture "direnv-failed-long-$verb"
    printf 'failed-long\n' >"$FMT_LOGS/direnv-mode"
    printf 'gamma-agent\n' >"$FMT_LOGS/agent"
    config_sha=$(sha "$CFG/alpha.conf")
    fm "$verb" alpha gamma --dry-run
    try "$verb --dry-run refuses a failing .envrc with a long stderr" "rc=$RC out=$OUT" rc_nonzero
    try "the refusal quotes direnv's error line" "$OUT" has "direnv: error exit status 1"
    try "the refusal names no agent" "$OUT" lacks "--agent"
    fm "$verb" alpha gamma
    try "$verb refuses a failing .envrc with a long stderr" "rc=$RC out=$OUT" rc_nonzero
    try "the config is untouched" "" same "$(sha "$CFG/alpha.conf")" "$config_sha"
    try "the watcher was never called" "$(watch_log)" absent "$FMT_LOGS/watch.argv"
done

# Output with no final newline: direnv's error line lands mid-line.
for verb in remove retire; do
    fixture "direnv-noeol-$verb"
    printf 'failed-noeol\n' >"$FMT_LOGS/direnv-mode"
    config_sha=$(sha "$CFG/alpha.conf")
    fm "$verb" alpha gamma --dry-run
    try "$verb --dry-run refuses an error line that follows unterminated output" "rc=$RC out=$OUT" rc_nonzero
    try "the refusal quotes direnv's error" "$OUT" has "direnv: error exit status 1"
    fm "$verb" alpha gamma
    try "$verb refuses an error line that follows unterminated output" "rc=$RC out=$OUT" rc_nonzero
    try "the config is untouched" "" same "$(sha "$CFG/alpha.conf")" "$config_sha"
done

# A status that finds no .envrc for a directory that has one names no allowed
# state: refuse, quoting the line the status gave.
fixture rm-status-unreadable
printf 'none\n' >"$FMT_LOGS/status-mode"
config_sha=$(sha "$CFG/alpha.conf")
fm remove alpha gamma
try "remove refuses a status that names no allowed state" "rc=$RC out=$OUT" rc_nonzero
try "the refusal quotes the status line" "$OUT" has "No .envrc or .env found"
try "the config is untouched" "" same "$(sha "$CFG/alpha.conf")" "$config_sha"

# A repository with no .envrc needs no status check: direnv exits 1 and the
# directory name is her agent.
fixture rm-no-envrc
rm -f "$WS/gamma/.envrc"
printf 'allowed-unset\n' >"$FMT_LOGS/direnv-mode"
printf 'none\n' >"$FMT_LOGS/status-mode"
fm remove alpha gamma --dry-run
try "a repository with no .envrc is not refused" "rc=$RC out=$OUT" rc_is 0
try "her agent is her directory name" "$OUT" has "--agent gamma"
try "no status was asked for" "$(cat "$FMT_LOGS/direnv.log")" file_lacks "$FMT_LOGS/direnv.log" "status"

# A denied .envrc exits 1 with nothing on stderr: only direnv's status says so.
for verb in remove retire; do
    fixture "direnv-denied-$verb"
    printf 'denied\n' >"$FMT_LOGS/direnv-mode"
    config_sha=$(sha "$CFG/alpha.conf")
    fm "$verb" alpha gamma --dry-run
    try "$verb --dry-run refuses a denied .envrc" "rc=$RC out=$OUT" rc_nonzero
    try "the refusal says it is denied" "$OUT" has "denied"
    try "the refusal says to run direnv allow" "$OUT" has "direnv allow"
    fm "$verb" alpha gamma
    try "$verb refuses a denied .envrc" "rc=$RC out=$OUT" rc_nonzero
    try "the config is untouched" "" same "$(sha "$CFG/alpha.conf")" "$config_sha"
    try "the watcher was never called" "$(watch_log)" absent "$FMT_LOGS/watch.argv"
done

fm retire alpha gamma
try "retire refuses when direnv will not load her environment" "rc=$RC out=$OUT" rc_nonzero
try "retire left the map row" "$(cat "$MAP")" file_has "$MAP" "=gamma="
try "retire never reaped" "$(watch_log)" absent "$FMT_LOGS/watch.argv"

fixture rm-dry
config_sha=$(sha "$CFG/alpha.conf")
fm remove alpha gamma --dry-run
try "a dry run exits 0" "rc=$RC out=$OUT" rc_is 0
try "the config is byte-identical" "$(cat "$CFG/alpha.conf")" same "$(sha "$CFG/alpha.conf")" "$config_sha"
try "the watcher was never called" "$(watch_log)" absent "$FMT_LOGS/watch.argv"
try "the plan is stated as would lines" "$OUT" has "would park gamma"

# ---------------------------------------------------------------------------
note "retire: reap, delete the line and the row, touch nothing else"
fixture rt-run
before=$(snapshot "$WS/gamma")
map_before_not_members=$(sed -n '/^\* Not members/,$p' "$MAP")
fm retire alpha gamma
try "retire exits 0" "rc=$RC out=$OUT" rc_is 0
try "her config line is gone" "$(cat "$CFG/alpha.conf")" same "$(grep -c 'gamma' "$CFG/alpha.conf")" 0
try "her map row is gone" "$(cat "$MAP")" file_lacks "$MAP" "=gamma="
try "the other members' rows stay" "$(cat "$MAP")" file_has "$MAP" "=lambda="
try "the table of non-members is untouched" "" \
    same "$(sed -n '/^\* Not members/,$p' "$MAP")" "$map_before_not_members"
try "the reap call names her agent and namespace" "$(watch_log)" \
    file_has "$FMT_LOGS/watch.argv" "--reap --all-buses --agent gamma --namespace $WS/gamma/"
try "retire never parked" "$(watch_log)" file_lacks "$FMT_LOGS/watch.argv" "--park"
try "the report names the disenroll" "$OUT" \
    last_line_is "retired: gamma; disenroll her on bus alpha (bus-roster, MCP) and close her tab"
try "her repository is untouched" "$(snapshot "$WS/gamma")" same "$(snapshot "$WS/gamma")" "$before"
try "a backup of the map exists" "backups=$(backups map.org)" test "$(backups map.org)" -ge 1

fixture rt-self-reaped
printf 'reaped-none\n' >"$FMT_LOGS/watch-mode"
fm retire alpha gamma
try "retire succeeds when she reaped her own watcher" "rc=$RC out=$OUT" rc_is 0
try "the report shows the none answer" "$OUT" has "reap gamma none bus=*"

fixture rt-disabled
fm retire alpha lambda
try "a disabled member can be retired" "rc=$RC out=$OUT" rc_is 0
try "her line is gone" "$(cat "$CFG/alpha.conf")" same "$(grep -c 'lambda' "$CFG/alpha.conf")" 0
try "her row is gone" "$(cat "$MAP")" file_lacks "$MAP" "=lambda="

fixture rt-unrecognised
printf 'unrecognised\n' >"$FMT_LOGS/watch-mode"
fm retire alpha gamma
try "a reap answer it does not know fails" "rc=$RC out=$OUT" rc_nonzero
try "the failure says her watch was not reaped" "$OUT" has "her watch was not reaped"
try "the failure says how to reap by hand" "$OUT" has "--reap --all-buses --agent gamma --namespace $WS/gamma/"
try "the failure is not reported as retired" "$OUT" lacks "retired:"
try "her config line is still there" "$(cat "$CFG/alpha.conf")" same "$(grep -c -x gamma "$CFG/alpha.conf")" 1
try "her map row is still there" "$(cat "$MAP")" file_has "$MAP" "=gamma="
printf 'running\n' >"$FMT_LOGS/watch-mode"
fm retire alpha gamma
try "a rerun after the failed reap completes" "rc=$RC out=$OUT" rc_is 0
try "the rerun deleted her line" "$(cat "$CFG/alpha.conf")" same "$(grep -c 'gamma' "$CFG/alpha.conf")" 0
try "the rerun deleted her row" "$(cat "$MAP")" file_lacks "$MAP" "=gamma="

fixture rt-map-only
sed -i '/^gamma$/d' "$CFG/alpha.conf"
fm retire alpha gamma
try "retire proceeds for a repository in the map only" "rc=$RC out=$OUT" rc_is 0
try "her row is gone" "$(cat "$MAP")" file_lacks "$MAP" "=gamma="
fixture rt-config-only
sed -i '/=gamma=/d' "$MAP"
fm retire alpha gamma
try "retire proceeds for a repository in the config only" "rc=$RC out=$OUT" rc_is 0
try "her line is gone" "$(cat "$CFG/alpha.conf")" same "$(grep -c 'gamma' "$CFG/alpha.conf")" 0
fixture rt-config-only-nomap
sed -i '/^map /d' "$CFG/alpha.conf"
printf 'silent\n' >"$FMT_LOGS/watch-mode"
fm retire alpha gamma
try "a failed reap in a fleet with no map fails" "rc=$RC out=$OUT" rc_nonzero
printf 'running\n' >"$FMT_LOGS/watch-mode"
fm retire alpha gamma
try "the rerun in a fleet with no map completes" "rc=$RC out=$OUT" rc_is 0

fixture rt-silent
printf 'silent\n' >"$FMT_LOGS/watch-mode"
fm retire alpha gamma
try "a watcher that answers nothing fails" "rc=$RC out=$OUT" rc_nonzero

fixture rt-refused
fm retire alpha kappa
try "a repository in neither config nor map is refused" "rc=$RC out=$OUT" rc_nonzero
try "the watcher was never called" "$(watch_log)" absent "$FMT_LOGS/watch.argv"

fixture rt-dry
config_sha=$(sha "$CFG/alpha.conf")
map_sha=$(sha "$MAP")
fm retire alpha gamma --dry-run
try "a dry run exits 0" "rc=$RC out=$OUT" rc_is 0
try "the config is byte-identical" "" same "$(sha "$CFG/alpha.conf")" "$config_sha"
try "the map is byte-identical" "" same "$(sha "$MAP")" "$map_sha"
try "the watcher was never called" "$(watch_log)" absent "$FMT_LOGS/watch.argv"

# ---------------------------------------------------------------------------
# check and list run against the recorded host status (host-status/live.out).
# Its neutral names are the repositories here. On its bus alpha it registers
# alpha, gamma, delta, epsilon, zeta, eta, theta, and iota; alpha is also
# registered on the bus beta.
REGISTERED="alpha gamma delta epsilon zeta eta theta iota"

# check_fixture NAME CONFIG_MEMBERS MAP_MEMBERS [EXTRA_MAP_ROW]: a fleet alpha
# whose config and map hold the named members (space separated), with a table
# of non-members after the Members table. Sets G, WS, CFG, MAP, FMT_LOGS.
check_fixture() {
    local name=$1 cfg_members=$2 map_members=$3 extra=${4-} m
    G=$WORK/$name
    WS=$G/ws
    CFG=$G/config
    MAP=$G/map.org
    export FMT_LOGS=$G/logs XDG_STATE_HOME=$G/state
    mkdir -p "$WS" "$CFG" "$FMT_LOGS" "$XDG_STATE_HOME"
    for m in $cfg_members $map_members kappa mu; do
        [[ -d $WS/$m ]] || mk_sister "$WS/$m"
    done
    {
        printf 'bus alpha\nmap %s\n' "$MAP"
        for m in $cfg_members; do printf '%s\n' "$m"; done
    } >"$CFG/alpha.conf"
    {
        printf '#+title: Constellation\n\n* Members\n\n'
        printf '| repo | root | role | bus |\n|------+------+------+-----|\n'
        for m in $map_members; do printf '| =%s= | %s/%s | sister | alpha |\n' "$m" "$WS" "$m"; done
        [[ -z $extra ]] || printf '%s\n' "$extra"
        printf '\n* Not members\n\n| repo | root | reason |\n|------+------+--------|\n'
        printf '| =mu= | %s/mu | a dependency fork |\n| =nu= | %s/nu | retired |\n' "$WS" "$WS"
    } >"$MAP"
}

note "check: a clean fleet"
check_fixture check-clean "$REGISTERED" "$REGISTERED"
fm check alpha
try "a clean fleet exits 0" "rc=$RC out=$OUT" rc_is 0
try "nothing is reported as drift" "$OUT" lacks "only-"
try "nothing is reported as unlisted" "$OUT" lacks "unlisted-registration"
try "a non-member in the other table is not reported" "$OUT" lacks "mu"
try "the registration on another bus is not read as drift" "$OUT" lacks "beta"

note "check: the round trip after add"
check_fixture check-roundtrip "$REGISTERED" "$REGISTERED"
not_members_before=$(sed -n '/^\* Not members/,$p' "$MAP")
fm add alpha kappa
try "add exits 0" "rc=$RC out=$OUT" rc_is 0
try "the row is in the Members table, before the next heading" "$(cat "$MAP")" \
    same "$(sed -n '/^\* Members/,/^\* Not members/p' "$MAP" | grep -c '^| =kappa= |')" 1
try "the row is marked =name=" "$(cat "$MAP")" file_has "$MAP" "| =kappa= | $WS/kappa | sister | alpha |"
try "the table of non-members is byte-identical" "" \
    same "$(sed -n '/^\* Not members/,$p' "$MAP")" "$not_members_before"
fm check alpha
try "check reads the new row as a member and exits 0" "rc=$RC out=$OUT" rc_is 0
try "a member the host does not watch is a note" "$OUT" has "not-registered kappa"
try "the note is not drift" "$OUT" lacks "only-"

note "check: the planted unmarked row is a control that fires"
check_fixture check-unmarked "$REGISTERED" "$REGISTERED"
fm check alpha
try "the clean map exits 0 first" "rc=$RC out=$OUT" rc_is 0
check_fixture check-unmarked2 "$REGISTERED" "$REGISTERED" '| kappa | /somewhere | sister | alpha |'
fm check alpha
try "a Members row without =name= exits 1" "rc=$RC out=$OUT" rc_is 1
try "the row is reported" "$OUT" has "unreadable-map-row | kappa | /somewhere | sister | alpha |"

note "check: each way the three surfaces disagree"
check_fixture check-only-config "$REGISTERED kappa" "$REGISTERED"
fm check alpha
try "a config member with no map row exits 1" "rc=$RC out=$OUT" rc_is 1
try "it is only-config" "$OUT" has "only-config kappa"
check_fixture check-only-map "$REGISTERED" "$REGISTERED kappa"
fm check alpha
try "a map row with no config line exits 1" "rc=$RC out=$OUT" rc_is 1
try "it is only-map" "$OUT" has "only-map kappa"
try "the non-members table is never only-map" "$OUT" lacks "only-map nu"
check_fixture check-unlisted "alpha gamma" "alpha gamma"
fm check alpha
try "a registration in neither config nor map exits 1" "rc=$RC out=$OUT" rc_is 1
try "it is unlisted-registration" "$OUT" has "unlisted-registration iota"
try "every unlisted registration on the bus is named" "$OUT" has "unlisted-registration zeta"
try "a registration on another bus is never unlisted" "$OUT" lacks "unlisted-registration beta"

note "check: a worktree sister needs no map row"
check_fixture check-worktree "$REGISTERED" "$REGISTERED"
git -C "$WS/kappa" worktree add -q "$G/wt-kappa" -b side
printf '%s\n' "$G/wt-kappa" >>"$CFG/alpha.conf"
fm check alpha
try "a config line naming a worktree path is not drift" "rc=$RC out=$OUT" rc_is 0
try "no only-config line names it" "$OUT" lacks "only-config"
mkdir -p "$G/elsewhere"
mk_sister "$G/elsewhere/plainrepo"
printf '%s\n' "$G/elsewhere/plainrepo" >>"$CFG/alpha.conf"
fm check alpha
try "an absolute path to a repository that is not a worktree still needs a row" "rc=$RC out=$OUT" rc_is 1
try "it is only-config" "$OUT" has "only-config plainrepo"
try "the worktree is still not named" "$OUT" lacks "only-config wt-kappa"

note "check: a one-token comment is not a disabled member"
check_fixture check-comments "$REGISTERED" "$REGISTERED"
printf '#TODO\n#----\n#old\n' >>"$CFG/alpha.conf"
fm check alpha
try "one-token comments are not drift" "rc=$RC out=$OUT" rc_is 0
try "a comment token with no directory is not a member" "$OUT" lacks "only-config TODO"
try "it is named as an unresolvable disabled line" "$OUT" has "unresolvable-disabled TODO"
try "a rule of dashes is not read at all" "$OUT" lacks "unresolvable-disabled ----"
printf '# member kappa\n' >>"$CFG/alpha.conf"
fm list alpha
try "the explicit form is a disabled member" "$OUT" has "disabled  kappa"
fm add alpha kappa --no-launch
try "add reads the explicit form back to active" "$(cat "$CFG/alpha.conf")" file_lacks "$CFG/alpha.conf" "# member kappa"

note "check: a name with an underscore, and another fleet's bus"
check_fixture check-underscore "$REGISTERED sys_one" "$REGISTERED sys_one"
fm check alpha
try "an underscore name is read from the map" "rc=$RC out=$OUT" rc_is 0
try "it is a member the host does not watch" "$OUT" has "not-registered sys_one"
check_fixture check-other-bus "alpha" "alpha"
printf 'bus beta\nmap %s\nalpha\n' "$MAP" >"$CFG/alpha.conf"
fm check alpha
try "only registrations on the fleet's own bus count" "rc=$RC out=$OUT" rc_is 0
try "the registrations on another bus are not unlisted" "$OUT" lacks "unlisted-registration"

note "check: no map, and no host service"
check_fixture check-nomap "$REGISTERED" "$REGISTERED"
{
    printf 'bus alpha\n'
    for m in $REGISTERED; do printf '%s\n' "$m"; done
} >"$CFG/alpha.conf"
fm check alpha
try "a config with no map line is compared with the host" "rc=$RC out=$OUT" rc_is 0
try "the missing map line is said" "$OUT" has "has no map line"
check_fixture check-nohost "$REGISTERED" "$REGISTERED"
: >"$FMT_LOGS/host-not-installed"
fm check alpha
try "no host service is a note, not drift" "rc=$RC out=$OUT" rc_is 0
try "the note says registrations were not compared" "$OUT" has "registrations not compared"

note "check: a map with no Members table is an error"
check_fixture check-badmap "$REGISTERED" "$REGISTERED"
printf '* Elsewhere\n\n| =alpha= |\n' >"$MAP"
fm check alpha
try "check exits 2" "rc=$RC out=$OUT" rc_is 2
try "the map file is named" "$OUT" has "$MAP"
fm add alpha kappa
try "add refuses it and names the file" "rc=$RC out=$OUT" rc_nonzero
try "add wrote nothing to the config first" "$(cat "$CFG/alpha.conf")" file_lacks "$CFG/alpha.conf" "kappa"

note "list: settings and members"
fixture list-run
fm list alpha
try "list exits 0" "rc=$RC out=$OUT" rc_is 0
try "the settings are shown" "$OUT" has "bus alpha"
try "an active member is shown with its path" "$OUT" has "gamma                    $WS/gamma"
try "a disabled member is shown" "$OUT" has "disabled  lambda"
fm list alpha extra
try "list takes only a fleet name" "rc=$RC" rc_is 2

note "add: a new repository the fleet's scan covers"
scan_fixture add-scanned
config_sha=$(sha "$CFG/alpha.conf")
fm add alpha kappa
try "add starts a new repository the fleet's scan covers" "rc=$RC out=$OUT" rc_is 0
try "no config line is written for a scanned repository" "$OUT" has "config kappa scanned"
try "the config is unchanged" "" same "$(sha "$CFG/alpha.conf")" "$config_sha"
try "her map row is added" "$(cat "$MAP")" file_has "$MAP" "=kappa="
try "her bus tag is set" "$(cat "$WS/kappa/.envrc")" file_has "$WS/kappa/.envrc" 'DSMR_BUS_SELECTOR:-alpha}'
try "the host check named the fleet directory and her" "$(cat "$FMT_LOGS/preflight.argv" 2>/dev/null)" \
    file_has "$FMT_LOGS/preflight.argv" "--fleet-dir $WS --repo $WS/kappa"
try "the launcher got --no-scan --extra her repository" "$(cat "$FMT_LOGS/launcher.argv" 2>/dev/null)" \
    file_has "$FMT_LOGS/launcher.argv" "--no-scan --extra $WS/kappa --no-stagger --session-log"
try "a scanned add ends started, not announced" "$OUT" \
    last_line_is "started, not announced: kappa on bus alpha; she is up when RESUMED kappa arrives"

scan_fixture add-scanned-dry
config_sha=$(sha "$CFG/alpha.conf")
map_sha=$(sha "$MAP")
envrc_sha=$(sha "$WS/kappa/.envrc" 2>/dev/null || echo none)
fm add alpha kappa --dry-run
try "add --dry-run for a scanned repository writes nothing" "rc=$RC out=$OUT" rc_is 0
try "the dry run plans the scanned config step" "$OUT" has "would config kappa scanned"
try "the dry run left the config alone" "" same "$(sha "$CFG/alpha.conf")" "$config_sha"
try "the dry run left the map alone" "" same "$(sha "$MAP")" "$map_sha"
try "the dry run left her .envrc alone" "" same "$(sha "$WS/kappa/.envrc" 2>/dev/null || echo none)" "$envrc_sha"
try "the dry run ran no launcher" "" absent "$FMT_LOGS/launcher.argv"
try "the dry run ran no host check" "" absent "$FMT_LOGS/preflight.argv"

scan_fixture add-excluded
config_sha=$(sha "$CFG/alpha.conf")
fm add alpha mu
try "add still refuses a repository the scan excludes" "rc=$RC out=$OUT" test "$RC" -ne 0 -a "${OUT#*excluded from the scan}" != "$OUT"
try "the excluded refusal left the config alone" "" same "$(sha "$CFG/alpha.conf")" "$config_sha"
try "the excluded refusal ran no launcher" "" absent "$FMT_LOGS/launcher.argv"

note "list: the owner setting"
fixture list-owner
fm list alpha
try "list shows the owner setting" "$OUT" has "owner none"
printf 'owner acme-org\n' >>"$CFG/alpha.conf"
fm list alpha
try "list shows the owner the config names" "$OUT" has "owner acme-org"
printf 'owner a/b\n' >"$CFG/alpha.conf"
fm list alpha
try "a malformed owner line stops list" "rc=$RC out=$OUT" test "$RC" -eq 2 -a "${OUT#*owner takes}" != "$OUT"
printf 'owner one\nowner two\n' >"$CFG/alpha.conf"
fm list alpha
try "a second owner line stops list" "rc=$RC out=$OUT" test "$RC" -eq 2 -a "${OUT#*second owner}" != "$OUT"

note "add from an installed copy"
PFX=$WORK/prefix
make -s -C "$REPO_ROOT" install-fleet-member PREFIX="$PFX" BINDIR="$PFX/bin" LIBDIR="$PFX/lib/dsmr-mcp" >/dev/null 2>&1
INSTALLED=$PFX/bin/fleet-member.sh
# fmi ARGS...: run the installed copy with the fixture's settings and no
# DSMR_PREFLIGHT or DSMR_START_SISTERS beyond those in the environment (FMI_ENV).
FMI_ENV=()
fmi() {
    OUT=$(env LISP_WORKSPACE="$WS" DSMR_FLEET_CONFIG_DIR="$CFG" DSMR_ASSIGN_BUS="$ASSIGN_BUS" \
          DSMR_BUS_WATCH="$STUBS/dsmr-bus-watch" DSMR_BRINGUP_LOG_ROOT="$G/bringup" \
          "${FMI_ENV[@]}" bash "$INSTALLED" "$@" 2>&1)
    RC=$?
}
plant_checkout_tools() {
    mkdir -p "$WS/dsmr-mcp/scripts"
    cp "$STUBS/preflight" "$WS/dsmr-mcp/scripts/preflight.sh"
    cp "$STUBS/launcher" "$WS/dsmr-mcp/scripts/start-sisters.sh"
    chmod 755 "$WS/dsmr-mcp/scripts/preflight.sh" "$WS/dsmr-mcp/scripts/start-sisters.sh"
}

fixture add-installed
plant_checkout_tools
FMI_ENV=()
fmi add alpha kappa
try "an installed add runs the host check and the launcher from the workspace checkout" "rc=$RC out=$OUT" rc_is 0
try "the checkout's host check named the fleet directory and her" "$(cat "$FMT_LOGS/preflight.argv" 2>/dev/null)" \
    file_has "$FMT_LOGS/preflight.argv" "--fleet-dir $WS --repo $WS/kappa"
try "the checkout's launcher got --no-scan --extra her repository" "$(cat "$FMT_LOGS/launcher.argv" 2>/dev/null)" \
    file_has "$FMT_LOGS/launcher.argv" "--no-scan --extra $WS/kappa"
try "the installed add reports the host check ok" "$OUT" has "hostcheck kappa ok"
try "the installed add reports the launch ok" "$OUT" has "launch kappa ok"

fixture add-no-hostcheck
FMI_ENV=(DSMR_START_SISTERS="$STUBS/launcher")
config_sha=$(sha "$CFG/alpha.conf")
map_sha=$(sha "$MAP")
envrc_sha=$(sha "$WS/kappa/.envrc")
fmi add alpha kappa
try "with no host check anywhere add stops before writing" "rc=$RC out=$OUT" rc_is 1
try "the stop names the beside-the-script path" "$OUT" has "$PFX/bin/preflight.sh"
try "the stop names the checkout path" "$OUT" has "$WS/dsmr-mcp/scripts/preflight.sh"
try "the stop names DSMR_PREFLIGHT" "$OUT" has "DSMR_PREFLIGHT"
try "the stop names DSMR_SKIP_PREFLIGHT" "$OUT" has "DSMR_SKIP_PREFLIGHT"
try "the stop left the config alone" "" same "$(sha "$CFG/alpha.conf")" "$config_sha"
try "the stop left the map alone" "" same "$(sha "$MAP")" "$map_sha"
try "the stop left her .envrc alone" "" same "$(sha "$WS/kappa/.envrc")" "$envrc_sha"
try "the stop ran no launcher" "" absent "$FMT_LOGS/launcher.argv"
fmi add alpha kappa --dry-run
try "the dry run stops the same way" "rc=$RC out=$OUT" rc_is 1

fixture add-skip-hostcheck
FMI_ENV=(DSMR_START_SISTERS="$STUBS/launcher" DSMR_SKIP_PREFLIGHT=1)
fmi add alpha kappa
try "DSMR_SKIP_PREFLIGHT=1 still launches without a host check" "rc=$RC out=$OUT" rc_is 0
try "the skip is reported" "$OUT" has "hostcheck kappa skipped (DSMR_SKIP_PREFLIGHT=1)"
try "the skipped run still launched" "$(cat "$FMT_LOGS/launcher.argv" 2>/dev/null)" exists "$FMT_LOGS/launcher.argv"

fixture add-bad-preflight
plant_checkout_tools
: >"$G/not-executable"
chmod 644 "$G/not-executable"
config_sha=$(sha "$CFG/alpha.conf")
FMI_ENV=(DSMR_PREFLIGHT="$G/not-executable")
fmi add alpha kappa
try "an unusable DSMR_PREFLIGHT is refused by name" "rc=$RC out=$OUT" rc_is 1
try "the refusal names DSMR_PREFLIGHT and the path" "$OUT" has "DSMR_PREFLIGHT is $G/not-executable"
try "the preflight refusal left the config alone" "" same "$(sha "$CFG/alpha.conf")" "$config_sha"
try "the preflight refusal ran no launcher" "" absent "$FMT_LOGS/launcher.argv"

fixture add-bad-launcher
plant_checkout_tools
: >"$G/not-executable"
chmod 644 "$G/not-executable"
config_sha=$(sha "$CFG/alpha.conf")
FMI_ENV=(DSMR_START_SISTERS="$G/not-executable")
fmi add alpha kappa
try "an unusable DSMR_START_SISTERS is refused by name" "rc=$RC out=$OUT" rc_is 1
try "the refusal names DSMR_START_SISTERS and the path" "$OUT" has "DSMR_START_SISTERS is $G/not-executable"
try "the launcher refusal left the config alone" "" same "$(sha "$CFG/alpha.conf")" "$config_sha"

fixture add-assign-bus-directory
mkdir -p "$G/assign-dir"
config_sha=$(sha "$CFG/alpha.conf")
map_sha=$(sha "$MAP")
FMI_ENV=(DSMR_ASSIGN_BUS="$G/assign-dir" DSMR_START_SISTERS="$STUBS/launcher" DSMR_SKIP_PREFLIGHT=1)
fmi add alpha kappa
try "a directory in DSMR_ASSIGN_BUS is refused" "rc=$RC out=$OUT" rc_is 1
try "the refusal names DSMR_ASSIGN_BUS and the path" "$OUT" has "DSMR_ASSIGN_BUS is $G/assign-dir"
try "the directory refusal left the config alone" "" same "$(sha "$CFG/alpha.conf")" "$config_sha"
try "the directory refusal left the map alone" "" same "$(sha "$MAP")" "$map_sha"
try "the directory refusal ran no launcher" "" absent "$FMT_LOGS/launcher.argv"

note "add --no-launch needs no host check"
fixture add-no-launch-no-hostcheck
FMI_ENV=()
fmi add alpha kappa --no-launch
try "--no-launch records her with no host check anywhere" "rc=$RC out=$OUT" rc_is 0
try "the config gains her line" "$(cat "$CFG/alpha.conf")" file_has "$CFG/alpha.conf" "kappa"
try "the run reports no host check" "$OUT" has "hostcheck kappa none (--no-launch)"
try "no launcher ran" "" absent "$FMT_LOGS/launcher.argv"

note "add: a scanned repository in a subdirectory of the workspace"
fixture add-scanned-subdir
mkdir -p "$WS/sub"
mv "$WS/kappa" "$WS/sub/kappa"
printf 'bus alpha\ndir %s\nscan yes\nmap %s\n' "$WS/sub" "$MAP" >"$CFG/alpha.conf"
config_sha=$(sha "$CFG/alpha.conf")
fm add alpha "$WS/sub/kappa"
try "add starts a repository in the fleet's subdirectory by absolute path" "rc=$RC out=$OUT" rc_is 0
try "no config line is written for the subdirectory member" "$OUT" has "config kappa scanned"
try "the subdirectory config is unchanged" "" same "$(sha "$CFG/alpha.conf")" "$config_sha"
try "the launcher got her absolute path" "$(cat "$FMT_LOGS/launcher.argv" 2>/dev/null)" \
    file_has "$FMT_LOGS/launcher.argv" "--no-scan --extra $WS/sub/kappa"

printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
[[ $FAILED -eq 0 ]]
