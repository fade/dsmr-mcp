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
# $FMT_LOGS/agent, else the directory's name; the real command prints the
# variable's value and nothing else.
STUBS=$WORK/bin
mkdir -p "$STUBS"
cat >"$STUBS/direnv" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FMT_LOGS/direnv.log"
case $1 in
    exec)
        if [[ -f $FMT_LOGS/agent ]]; then cat "$FMT_LOGS/agent"; else basename "$2"; fi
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
    cat >"$CFG/alpha.conf" <<'EOF'
# fleet alpha
bus alpha
alpha
gamma
#lambda
EOF
}

# fm ARGS...: run fleet-member.sh against the fixture; sets OUT (stdout and
# stderr) and RC.
fm() {
    OUT=$(LISP_WORKSPACE=$WS DSMR_FLEET_CONFIG_DIR=$CFG DSMR_ASSIGN_BUS=$ASSIGN_BUS \
          DSMR_START_SISTERS=$STUBS/launcher DSMR_PREFLIGHT=$STUBS/preflight \
          DSMR_BRINGUP_LOG_ROOT=$G/bringup bash "$SCRIPT" "$@" 2>&1)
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
try "the report names each step" "$OUT" has "map kappa none"
try "the report names the bus step" "$OUT" has "bus kappa "
try "the report names the host check" "$OUT" has "hostcheck kappa ok"
try "the report names the launch" "$OUT" has "launch kappa ok"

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

printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
[[ $FAILED -eq 0 ]]
