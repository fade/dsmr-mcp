#!/usr/bin/env bash
#
# Checks that scripts/sisters.sh takes each fleet's members from its config
# file, that the launcher's --extra and the host check's --repo list name the
# same set, and that a config error stops the run before anything starts.
#
# Runs show mode against a scratch workspace and config directory. The launcher
# and host check are stubs that record their arguments. The test reads the
# script and the shipped examples; it never reads or writes the operator's
# configuration.
#
# Usage: bash tests/scripts/sisters-fleet-members-test.sh [SCRIPT]
set -u

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(cd -- "$here/../.." && pwd)
SCRIPT=${1:-$REPO_ROOT/scripts/sisters.sh}

T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT

pass_count=0
fail() { printf 'sisters-fleet-members-test: %s: %s\n' "$1" "$2" >&2; exit 1; }
pass() { printf 'ok: %s\n' "$1"; pass_count=$((pass_count + 1)); }

export HOME=$T/home
export LISP_WORKSPACE=$T/ws/
export XDG_CONFIG_HOME=$T/xdg-config
export XDG_STATE_HOME=$T/xdg-state
export DSMR_BRINGUP_LOG_ROOT=$T/logs
export DSMR_START_SISTERS=$T/bin/launcher
export DSMR_PREFLIGHT=$T/bin/preflight
export STUB_ARGV_DIR=$T/argv
unset DSMR_SKIP_PREFLIGHT DSMR_BRINGUP_LOG_KEEP DSMR_FLEET_CONFIG_DIR

mkdir -p "$T/home" "$T/ws/DeepSkyV2" "$T/bin" "$T/argv" "$T/cfg" || exit 1

# Stubs record their arguments, one per line.
for stub in launcher preflight; do
    printf '%s\n' '#!/usr/bin/env bash' \
        "printf '%s\\n' \"\$@\" > \"\$STUB_ARGV_DIR/$stub\"" 'exit 0' > "$T/bin/$stub"
    chmod +x "$T/bin/$stub"
done

mkmember() { mkdir -p "$1/.git" "$1/.planning"; }

# run FLEET [ARG...]: clear the recordings, run the script from $T.
run() {
    rm -f "$T/argv/launcher" "$T/argv/preflight"
    (cd "$T" && bash "$SCRIPT" "$@") > "$T/out" 2> "$T/err"
    rc=$?
}

invoked() { [[ -e $T/argv/launcher || -e $T/argv/preflight ]]; }

# Values after FLAG in a recording (one per occurrence).
flag_values() {
    awk -v f="$2" 'prev == f {print} {prev = $0}' "$T/argv/$1"
}
extra_set() { flag_values launcher --extra | tr ',' '\n' | sort; }
repo_set() { flag_values preflight --repo | sort; }
# differs A B: true when the two newline lists differ as sets.
differs() { ! diff <(printf '%s\n' "$1" | sort) <(printf '%s\n' "$2" | sort) > /dev/null; }
has_line() { grep -qxF -- "$2" "$T/argv/$1"; }

# Reference reader for an example: first field of each non-empty line, comments stripped.
entries_of() { sed -e 's/#.*//' "$1" | awk 'NF {print $1}'; }
resolve_entry() {
    case $1 in
        \~/*) printf '%s\n' "$T/home/${1#\~/}" ;;
        /*) printf '%s\n' "$1" ;;
        *) printf '%s\n' "$T/ws/$1" ;;
    esac
}

# Case 1: comments, whitespace, and path forms.
for n in dsmr-mcp alpha beta off1 off2; do mkmember "$T/ws/$n"; done
mkmember "$T/elsewhere/abs"
mkmember "$T/home/hm"
tilde='~'
printf '%s\n' \
    '# header comment' \
    '' \
    'dsmr-mcp' \
    'alpha' \
    $'\tbeta   # trailing comment' \
    '   #off2' \
    '#off1' \
    "$T/elsewhere/abs" \
    "$tilde/hm" > "$T/cfg/dsmr-mcp.conf"
export DSMR_FLEET_CONFIG_DIR=$T/cfg
run dsmr-mcp show
want=$(printf '%s\n' "$T/ws/dsmr-mcp" "$T/ws/alpha" "$T/ws/beta" "$T/elsewhere/abs" "$T/home/hm")
[[ $rc = 0 ]] || fail "comments and path forms" "exit $rc: $(cat "$T/err")"
[[ -e $T/argv/launcher && -e $T/argv/preflight ]] || fail "comments and path forms" "stub not invoked"
for a in --no-scan --dry-run --check-only; do
    { has_line launcher "$a" || has_line preflight "$a"; } || fail "comments and path forms" "missing $a"
done
[[ $(flag_values launcher --stagger) = 3-10 ]] || fail "comments and path forms" "no --stagger 3-10"
[[ $(flag_values launcher --leader) = dsmr-mcp ]] || fail "comments and path forms" "no --leader dsmr-mcp"
[[ $(flag_values preflight --fleet-dir) = "$T/ws" ]] || fail "comments and path forms" "fleet dir is $(flag_values preflight --fleet-dir)"
differs "$(extra_set)" "$want" && fail "comments and path forms" "--extra differs: $(extra_set | tr '\n' ' ')"
grep -qF "$T/cfg/dsmr-mcp.conf" "$T/out" || fail "comments and path forms" "stdout lacks config path"
while IFS= read -r p; do
    grep -qF "$p" "$T/out" || fail "comments and path forms" "stdout lacks $p"
done <<<"$want"
pass "comments, whitespace, and path forms"

# Case 2: one set for both consumers.
differs "$(extra_set)" "$(repo_set)" && fail "same set" "--extra and --repo differ"
pass "launcher --extra and host check --repo name the same set"

# Case 3: control, the comparison can fail.
dropped=$(repo_set | tail -n +2)
differs "$(extra_set)" "$dropped" || fail "control" "comparison did not report a dropped --repo"
pass "control: a dropped --repo is reported"

# Case 4: XDG default.
mkdir -p "$T/xdg-config/dsmr-mcp/fleet"
cp "$T/cfg/dsmr-mcp.conf" "$T/xdg-config/dsmr-mcp/fleet/dsmr-mcp.conf"
unset DSMR_FLEET_CONFIG_DIR
run dsmr-mcp show
[[ $rc = 0 ]] || fail "XDG default" "exit $rc: $(cat "$T/err")"
grep -qF "$T/xdg-config/dsmr-mcp/fleet/dsmr-mcp.conf" "$T/out" || fail "XDG default" "stdout lacks XDG path"
pass "default config directory follows XDG_CONFIG_HOME"
export DSMR_FLEET_CONFIG_DIR=$T/cfg

# Case 5: help and bare run.
run --help
[[ $rc = 0 ]] || fail "help" "exit $rc"
for w in "$T/cfg" valis dsmr-mcp; do
    grep -qF -- "$w" "$T/out" || fail "help" "stdout lacks $w"
done
run
[[ $rc != 0 ]] || fail "bare run" "exit 0"
pass "help prints usage and exits 0; a bare run fails"

# Case 6: missing config, show run.
mkdir -p "$T/empty"
export DSMR_FLEET_CONFIG_DIR=$T/empty
run dsmr-mcp show
[[ $rc != 0 ]] || fail "missing config, show" "exit 0"
grep -qF "$T/empty/dsmr-mcp.conf" "$T/err" || fail "missing config, show" "stderr lacks path: $(cat "$T/err")"
invoked && fail "missing config, show" "a stub ran"
pass "missing config stops a show run"

# Case 7: missing config, real run.
run dsmr-mcp
[[ $rc != 0 ]] || fail "missing config, real" "exit 0"
invoked && fail "missing config, real" "a stub ran"
if [[ -d $T/logs ]] && [[ -n $(find "$T/logs" -mindepth 1 -print -quit) ]]; then
    fail "missing config, real" "log directory created"
fi
pass "missing config stops a real run before the log directory"

# Config-error helper: CASE EXPECT_IN_STDERR... with $T/bad/dsmr-mcp.conf written by caller.
export DSMR_FLEET_CONFIG_DIR=$T/bad
mkdir -p "$T/bad"
expect_stop() {
    local case_name=$1
    shift
    run dsmr-mcp show
    [[ $rc != 0 ]] || fail "$case_name" "exit 0"
    invoked && fail "$case_name" "a stub ran"
    local w
    for w in "$@"; do
        grep -qF -- "$w" "$T/err" || fail "$case_name" "stderr lacks '$w': $(cat "$T/err")"
    done
}

# Case 8: missing member directory.
printf '%s\n' 'alpha' '# note' 'nowhere' > "$T/bad/dsmr-mcp.conf"
expect_stop "missing member directory" "$T/bad/dsmr-mcp.conf:3:" nowhere
pass "missing member directory names file and line"

# Case 9: malformed lines.
mkmember "$T/other/alpha"
mkdir -p "$T/ws/with,comma"
bad_line() {
    printf '%s\n' 'alpha' "$2" > "$T/bad/dsmr-mcp.conf"
    expect_stop "$1" ":2:" "${@:3}"
    pass "$1"
}
bad_line "two fields" 'alpha beta' field
bad_line "comma in name" 'with,comma' comma
bad_line "duplicate name" 'alpha' "line 1"
bad_line "same basename, other directory" "$T/other/alpha" "line 1"
bad_line "relative path with a slash" 'sub/alpha' "absolute path"

# Case 10: empty --no-scan fleet.
printf '%s\n' '# nothing' '' '#alpha' > "$T/bad/dsmr-mcp.conf"
expect_stop "empty no-scan fleet" "$T/bad/dsmr-mcp.conf"
pass "empty no-scan fleet stops the run"

# Case 11: shipped examples.
shopt -s nullglob
examples=("$REPO_ROOT"/config/fleet/*.conf.example)
shopt -u nullglob
((${#examples[@]} > 0)) || fail "shipped examples" "no config/fleet/*.conf.example"
mkmember "$T/ws/DeepSkyV2/scanned-a"
mkmember "$T/ws/DeepSkyV2/meta-bridge"
mkmember "$T/ws/DeepSkyV2/valis"
for ex in "${examples[@]}"; do
    fleet=$(basename "$ex" .conf.example)
    rm -rf "$T/shipped" && mkdir "$T/shipped"
    cp "$ex" "$T/shipped/$fleet.conf"
    resolved=()
    while IFS= read -r e; do
        [[ $e != /* ]] || fail "example $fleet" "absolute path entry: $e"
        r=$(resolve_entry "$e")
        mkmember "$r"
        resolved+=("$r")
    done < <(entries_of "$ex")
    ((${#resolved[@]} > 0)) || fail "example $fleet" "no entries"
    want=$(printf '%s\n' "${resolved[@]}")
    export DSMR_FLEET_CONFIG_DIR=$T/shipped
    run "$fleet" show
    [[ $rc = 0 ]] || fail "example $fleet" "exit $rc: $(cat "$T/err")"
    differs "$(extra_set)" "$want" && fail "example $fleet" "--extra differs from the entries"
    if [[ $fleet = valis ]]; then
        differs "$(repo_set)" "$(printf '%s\n%s\n%s\n' "$want" "$T/ws/DeepSkyV2/scanned-a" "$T/ws/DeepSkyV2/valis")" \
            && fail "example $fleet" "--repo differs: $(repo_set | tr '\n' ' ')"
        repo_set | grep -q meta-bridge && fail "example $fleet" "meta-bridge reached the host check"
        has_line launcher --no-scan && fail "example $fleet" "valis passed --no-scan"
        [[ $(flag_values launcher --exclude) = meta-bridge ]] || fail "example $fleet" "no --exclude meta-bridge"
    else
        differs "$(repo_set)" "$(extra_set)" && fail "example $fleet" "--repo differs from --extra"
    fi
    pass "shipped example $fleet"
done

# Case 12: no member list in the script.
names=()
for ex in "${examples[@]}"; do
    fleet=$(basename "$ex" .conf.example)
    while IFS= read -r e; do
        b=${e##*/}
        [[ $b = "$fleet" || $b = valis || $b = dsmr-mcp ]] && continue
        names+=("$b")
    done < <(entries_of "$ex")
done
((${#names[@]} > 0)) || fail "no member list in script" "no entries to look for"
# script_names FILE: member names from the examples that FILE contains as whole words.
script_names() {
    local b
    for b in "${names[@]}"; do
        ! grep -qwF -- "$b" "$1" || printf '%s\n' "$b"
    done
}
found=$(script_names "$SCRIPT")
[[ -z $found ]] || fail "no member list in script" "script names: $(tr '\n' ' ' <<<"$found")"
pass "script names no member from the shipped examples"
cp "$SCRIPT" "$T/script-copy.sh"
printf '# %s\n' "${names[0]}" >> "$T/script-copy.sh"
[[ -n $(script_names "$T/script-copy.sh") ]] || fail "no member list in script control" "planted name not reported"
pass "control: a planted member name is reported"

# Cases 13 onward: scan and resolution rules. A valis workspace of its own, so
# the shipped examples above are not disturbed.
mkdir -p "$T/ws2/DeepSkyV2"
mkmember "$T/ws2/DeepSkyV2/valis"
mkmember "$T/ws2/DeepSkyV2/scanned-a"
mkmember "$T/ws2/DeepSkyV2/meta-bridge"
mkmember "$T/ws2/outside"
mkdir -p "$T/ws2/DeepSkyV2/no-planning/.git"
mkdir -p "$T/ws2/DeepSkyV2/worktree/.planning"
printf 'gitdir: elsewhere\n' > "$T/ws2/DeepSkyV2/worktree/.git"
export LISP_WORKSPACE=$T/ws2/
export DSMR_FLEET_CONFIG_DIR=$T/bad
printf '%s\n' 'outside' > "$T/bad/valis.conf"

# Case 13: the scan matches the launcher's sister test.
run valis show
[[ $rc = 0 ]] || fail "scan predicate" "exit $rc: $(cat "$T/err")"
repo_set | grep -q 'no-planning' && fail "scan predicate" ".git without .planning was scanned"
repo_set | grep -qxF "$T/ws2/DeepSkyV2/worktree" || fail "scan predicate" ".git as a file was not scanned"
pass "scan skips .git without .planning and accepts .git as a file"

# Case 14: an entry the launcher would drop silently stops the run.
printf '%s\n' 'outside' 'meta-bridge' > "$T/bad/valis.conf"
mkmember "$T/ws2/meta-bridge"
run valis show
[[ $rc != 0 ]] || fail "excluded name" "exit 0"
invoked && fail "excluded name" "a stub ran"
grep -qF "valis.conf:2:" "$T/err" || fail "excluded name" "stderr lacks file and line: $(cat "$T/err")"
pass "an entry named like the excluded member stops the run"
printf '%s\n' 'outside' 'scanned-a' > "$T/bad/valis.conf"
mkmember "$T/ws2/scanned-a"
run valis show
[[ $rc != 0 ]] || fail "scan collision" "exit 0"
invoked && fail "scan collision" "a stub ran"
grep -qF "valis.conf:2:" "$T/err" || fail "scan collision" "stderr lacks file and line: $(cat "$T/err")"
pass "an entry named like a scanned member stops the run"

# Case 15: a listed directory the launcher would refuse stops the run.
mkdir -p "$T/ws2/plain"
printf '%s\n' 'outside' 'plain' > "$T/bad/valis.conf"
run valis show
[[ $rc != 0 ]] || fail "not a sister" "exit 0"
invoked && fail "not a sister" "a stub ran"
grep -qF "valis.conf:2:" "$T/err" || fail "not a sister" "stderr lacks file and line: $(cat "$T/err")"
pass "a listed directory without .git and .planning stops the run"

# Case 16: the leader must be a member.
rm -rf "$T/ws2/DeepSkyV2/valis"
printf '%s\n' 'outside' > "$T/bad/valis.conf"
run valis show
[[ $rc != 0 ]] || fail "leader missing, scan" "exit 0"
invoked && fail "leader missing, scan" "a stub ran"
grep -qF "valis.conf" "$T/err" || fail "leader missing, scan" "stderr lacks file: $(cat "$T/err")"
pass "a valis fleet without its leader in the scan stops the run"
mkmember "$T/ws2/dsmr-mcp"
printf '%s\n' '#dsmr-mcp' 'outside' > "$T/bad/dsmr-mcp.conf"
run dsmr-mcp show
[[ $rc != 0 ]] || fail "leader missing, config" "exit 0"
invoked && fail "leader missing, config" "a stub ran"
grep -qF "dsmr-mcp.conf" "$T/err" || fail "leader missing, config" "stderr lacks file: $(cat "$T/err")"
pass "a config without the leader stops the run"

# Case 17: an entry resolving to the filesystem root stops the run.
printf '%s\n' 'dsmr-mcp' '/' > "$T/bad/dsmr-mcp.conf"
run dsmr-mcp show
[[ $rc != 0 ]] || fail "root entry" "exit 0"
invoked && fail "root entry" "a stub ran"
grep -qF "dsmr-mcp.conf:2:" "$T/err" || fail "root entry" "stderr lacks file and line: $(cat "$T/err")"
grep -q 'bad array subscript' "$T/err" && fail "root entry" "shell error: $(cat "$T/err")"
pass "an entry of / stops the run naming the line"

# Case 18: a CRLF file reads like an LF file.
printf 'dsmr-mcp\r\n# note\r\noutside\r\n' > "$T/bad/dsmr-mcp.conf"
run dsmr-mcp show
[[ $rc = 0 ]] || fail "CRLF" "exit $rc: $(cat "$T/err")"
differs "$(extra_set)" "$(printf '%s\n%s\n' "$T/ws2/dsmr-mcp" "$T/ws2/outside")" && fail "CRLF" "--extra differs: $(extra_set | tr '\n' ' ')"
pass "a CRLF config file reads like an LF one"

# Case 19: a relative LISP_WORKSPACE stops the run.
LISP_WORKSPACE=relative/ws run dsmr-mcp show
[[ $rc != 0 ]] || fail "relative workspace" "exit 0"
invoked && fail "relative workspace" "a stub ran"
grep -q 'absolute' "$T/err" || fail "relative workspace" "stderr lacks 'absolute': $(cat "$T/err")"
pass "a relative LISP_WORKSPACE stops the run"

printf 'ok: %d cases passed\n' "$pass_count"
