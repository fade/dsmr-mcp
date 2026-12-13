#!/usr/bin/env bash
#
# Checks that scripts/sisters.sh takes each fleet's members and settings from
# its config file, that the launcher's --extra and the host check's --repo list
# name the same set, and that a config error stops the run before anything
# starts.
#
# Runs show mode against a scratch workspace and config directory. The launcher
# and host check are stubs that record their arguments. The test reads the
# script and the shipped examples, and runs make install-sisters and
# check-sisters with every destination under its scratch directory; it never
# reads or writes the operator's configuration.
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

# Reference reader for an example: each one-field line, comments stripped.
# Two-field lines are settings, not members.
entries_of() { sed -e 's/#.*//' "$1" | awk 'NF == 1 {print $1}'; }
# Values of the dir and exclude settings in an example.
setting_names_of() { sed -e 's/#.*//' "$1" | awk 'NF == 2 && ($1 == "dir" || $1 == "exclude") {print $2}'; }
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
    "$tilde/hm" \
    'scan no' \
    'stagger 3-10' > "$T/cfg/dsmr-mcp.conf"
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
printf '%s\n' 'valis' > "$T/cfg/valis.conf"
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
    run "${STOP_FLEET:-dsmr-mcp}" show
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
    [[ $(flag_values launcher --stagger) = 3-10 ]] || fail "example $fleet" "no --stagger 3-10"
    if [[ $fleet = valis ]]; then
        [[ $(flag_values preflight --fleet-dir) = "$T/ws/DeepSkyV2" ]] || fail "example $fleet" "fleet dir is $(flag_values preflight --fleet-dir)"
        differs "$(repo_set)" "$(printf '%s\n%s\n%s\n' "$want" "$T/ws/DeepSkyV2/scanned-a" "$T/ws/DeepSkyV2/valis")" \
            && fail "example $fleet" "--repo differs: $(repo_set | tr '\n' ' ')"
        repo_set | grep -q meta-bridge && fail "example $fleet" "meta-bridge reached the host check"
        has_line launcher --no-scan && fail "example $fleet" "valis passed --no-scan"
        [[ $(flag_values launcher --exclude) = meta-bridge ]] || fail "example $fleet" "no --exclude meta-bridge"
        has_line launcher --recall && fail "example $fleet" "valis passed --recall; its example keeps the recall line commented"
    else
        has_line launcher --no-scan || fail "example $fleet" "no --no-scan"
        differs "$(repo_set)" "$(extra_set)" && fail "example $fleet" "--repo differs from --extra"
        has_line launcher --recall || fail "example $fleet" "no --recall"
    fi
    pass "the shipped example $fleet parses and starts its members"
done

# Case 11a: a bare run lists the configured fleets.
mkdir -p "$T/listed"
printf '%s\n' 'one' > "$T/listed/fleet-one.conf"
printf '%s\n' 'two' > "$T/listed/fleet-two.conf"
printf '%s\n' 'not a config' > "$T/listed/notes.txt"
DSMR_FLEET_CONFIG_DIR=$T/listed run
[[ $rc != 0 ]] || fail "bare run lists" "exit 0"
invoked && fail "bare run lists" "a stub ran"
for w in '  fleet-one' '  fleet-two'; do
    grep -qxF -- "$w" "$T/err" || fail "bare run lists" "stderr lacks '$w': $(cat "$T/err")"
done
grep -q notes "$T/err" && fail "bare run lists" "listed a file that is not a config"
DSMR_FLEET_CONFIG_DIR=$T/empty run
grep -qxF '  none yet' "$T/err" || fail "bare run lists" "empty directory not reported: $(cat "$T/err")"
pass "a bare run lists the configured fleets"

# Case 11b: the peer example with its settings deleted, as a config written
# before the settings moved into it, stops at the leader check.
rm -rf "$T/unmigrated" && mkdir "$T/unmigrated"
sed -E '/^(dir|scan|exclude|stagger|bus|map) /d' "$REPO_ROOT/config/fleet/valis.conf.example" > "$T/unmigrated/valis.conf"
grep -qE '^(dir|scan|exclude|stagger|bus|map) ' "$T/unmigrated/valis.conf" && fail "unmigrated" "settings left in the copy"
DSMR_FLEET_CONFIG_DIR=$T/unmigrated run valis show
[[ $rc != 0 ]] || fail "unmigrated" "exit 0"
invoked && fail "unmigrated" "a stub ran"
grep -qF 'does not name the leader valis' "$T/err" || fail "unmigrated" "not the leader check: $(cat "$T/err")"
grep -qF 'dir directive' "$T/err" || fail "unmigrated" "stderr lacks the dir directive: $(cat "$T/err")"
pass "an unmigrated scanning config stops naming the dir directive"

# Case 12: no member list in the script.
names=()
for ex in "${examples[@]}"; do
    fleet=$(basename "$ex" .conf.example)
    while IFS= read -r e; do
        b=${e##*/}
        [[ $b = "$fleet" || $b = valis || $b = dsmr-mcp ]] && continue
        names+=("$b")
    done < <(entries_of "$ex"; setting_names_of "$ex")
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
# valis_conf MEMBER...: write the valis fleet's config, its settings after the
# members so member line numbers start at 1.
valis_conf() {
    printf '%s\n' "$@" 'dir DeepSkyV2' 'scan yes' 'exclude meta-bridge' 'stagger 3-10' > "$T/bad/valis.conf"
}
valis_conf outside

# Case 13: the scan matches the launcher's sister test.
run valis show
[[ $rc = 0 ]] || fail "scan predicate" "exit $rc: $(cat "$T/err")"
repo_set | grep -q 'no-planning' && fail "scan predicate" ".git without .planning was scanned"
repo_set | grep -qxF "$T/ws2/DeepSkyV2/worktree" || fail "scan predicate" ".git as a file was not scanned"
pass "scan skips .git without .planning and accepts .git as a file"

# Case 14: an entry the launcher would drop silently stops the run.
valis_conf outside meta-bridge
mkmember "$T/ws2/meta-bridge"
run valis show
[[ $rc != 0 ]] || fail "excluded name" "exit 0"
invoked && fail "excluded name" "a stub ran"
grep -qF "valis.conf:2:" "$T/err" || fail "excluded name" "stderr lacks file and line: $(cat "$T/err")"
pass "an entry named like the excluded member stops the run"
valis_conf outside scanned-a
mkmember "$T/ws2/scanned-a"
run valis show
[[ $rc != 0 ]] || fail "scan collision" "exit 0"
invoked && fail "scan collision" "a stub ran"
grep -qF "valis.conf:2:" "$T/err" || fail "scan collision" "stderr lacks file and line: $(cat "$T/err")"
pass "an entry named like a scanned member stops the run"

# Case 15: a listed directory the launcher would refuse stops the run.
mkdir -p "$T/ws2/plain"
valis_conf outside plain
run valis show
[[ $rc != 0 ]] || fail "not a sister" "exit 0"
invoked && fail "not a sister" "a stub ran"
grep -qF "valis.conf:2:" "$T/err" || fail "not a sister" "stderr lacks file and line: $(cat "$T/err")"
pass "a listed directory without .git and .planning stops the run"

# Case 16: the leader must be a member.
rm -rf "$T/ws2/DeepSkyV2/valis"
valis_conf outside
run valis show
[[ $rc != 0 ]] || fail "leader missing, scan" "exit 0"
invoked && fail "leader missing, scan" "a stub ran"
grep -qF "valis.conf" "$T/err" || fail "leader missing, scan" "stderr lacks file: $(cat "$T/err")"
grep -qF 'dir directive' "$T/err" && fail "leader missing, scan" "migration hint for a config that has settings"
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

# Cases 20 onward: settings. A fleet the script has never heard of, in a
# workspace of its own.
mkdir -p "$T/ws3/hive"
for n in orbweaver spinner drop-a drop-b; do mkmember "$T/ws3/hive/$n"; done
mkmember "$T/ws3/lone"
export LISP_WORKSPACE=$T/ws3
STOP_FLEET=orbweaver
conf=$T/bad/orbweaver.conf

# Case 20: a fleet named only by its config starts with its settings.
[[ $(grep -c -- orbweaver "$SCRIPT") = 0 ]] || fail "unnamed fleet" "the script names orbweaver"
printf '%s\n' 'lone' 'dir hive' 'scan yes' 'stagger 2-5' > "$conf"
run orbweaver show
[[ $rc = 0 ]] || fail "unnamed fleet" "exit $rc: $(cat "$T/err")"
[[ $(flag_values launcher --leader) = orbweaver ]] || fail "unnamed fleet" "no --leader orbweaver"
[[ $(flag_values launcher --stagger) = 2-5 ]] || fail "unnamed fleet" "no --stagger 2-5"
[[ $(flag_values preflight --fleet-dir) = "$T/ws3/hive" ]] || fail "unnamed fleet" "fleet dir is $(flag_values preflight --fleet-dir)"
has_line launcher --no-scan && fail "unnamed fleet" "a scanning fleet passed --no-scan"
has_line launcher --exclude && fail "unnamed fleet" "--exclude without an exclude line"
differs "$(extra_set)" "$T/ws3/lone" && fail "unnamed fleet" "--extra differs: $(extra_set | tr '\n' ' ')"
differs "$(repo_set)" "$(printf '%s\n' "$T/ws3/lone" "$T/ws3/hive/"{orbweaver,spinner,drop-a,drop-b})" \
    && fail "unnamed fleet" "--repo differs: $(repo_set | tr '\n' ' ')"
pass "a fleet named only by its config starts"

# Case 21: two exclusions.
printf '%s\n' 'lone' 'dir hive' 'scan yes' 'exclude drop-a' 'exclude drop-b' > "$conf"
run orbweaver show
[[ $rc = 0 ]] || fail "two excludes" "exit $rc: $(cat "$T/err")"
differs "$(repo_set)" "$(printf '%s\n' "$T/ws3/lone" "$T/ws3/hive/orbweaver" "$T/ws3/hive/spinner")" \
    && fail "two excludes" "--repo differs: $(repo_set | tr '\n' ' ')"
[[ $(flag_values launcher --exclude) = drop-a,drop-b ]] || fail "two excludes" "--exclude is $(flag_values launcher --exclude)"
has_line launcher --stagger && fail "two excludes" "--stagger without a stagger line"
pass "a scanning fleet with two excludes skips both and starts the rest"

# Case 22: a member line naming either excluded repository stops the run.
mkmember "$T/ws3/drop-b"
printf '%s\n' 'lone' 'drop-b' 'dir hive' 'scan yes' 'exclude drop-a' 'exclude drop-b' > "$conf"
expect_stop "member excluded" "orbweaver.conf:2:" "excluded"
pass "a member line naming an excluded repository stops"

# Cases 23 to 26: malformed settings stop the run at their line.
printf '%s\n' 'lone' 'scan yes' > "$conf"
expect_stop "scan without dir" "orbweaver.conf:2:" "dir line"
pass "scan yes without dir stops"
printf '%s\n' 'lone' 'exclude drop-a' > "$conf"
expect_stop "exclude without scan" "orbweaver.conf:2:" "scan yes"
pass "exclude without scan stops"
printf '%s\n' 'lone' 'dir hive' 'dir hive' 'scan yes' > "$conf"
expect_stop "second dir" "orbweaver.conf:3:" "second dir"
pass "a second dir line stops"
for st in 10-3 3to10 3- -3 'x-y'; do
    printf '%s\n' 'lone' "stagger $st" > "$conf"
    expect_stop "stagger $st" "orbweaver.conf:2:" "stagger" "$st"
done
printf '%s\n' 'lone' 'scan yes no' > "$conf"
expect_stop "three-field setting" "orbweaver.conf:2:" "one value"
pass "a malformed stagger or setting stops"

# Case 27: a disabled member is not started, and prose is not a member. The
# library is checked directly too: the membership scripts read the same parse.
printf '%s\n' "$T/ws3/hive/orbweaver" '#lone' '# Disabled: lone' > "$conf"
run orbweaver show
[[ $rc = 0 ]] || fail "disabled member" "exit $rc: $(cat "$T/err")"
differs "$(extra_set)" "$T/ws3/hive/orbweaver" && fail "disabled member" "--extra differs: $(extra_set | tr '\n' ' ')"
parsed=$(bash -c 'source "$1"; fc_read "$2" "$3" || exit 1; printf "%s\n" "${FC_DISABLED[*]}|${FC_DISABLED_LINES[*]}|${FC_ENTRIES[*]}|$FC_DIRECTIVE_COUNT"' \
    _ "$REPO_ROOT/scripts/fleet-config.sh" "$conf" "$T/ws3")
[[ $parsed = "lone|2|$T/ws3/hive/orbweaver|0" ]] || fail "disabled member" "library parse: $parsed"
pass "a disabled member is not started"

# Case 27b: the usage text gives the disabled form the writers emit.
run --help
grep -qF -- '# member NAME' "$T/out" || fail "usage" "help does not name the '# member NAME' form: $(grep -n 'comment' "$T/out")"
grep -qF -- 'only #NAME' "$T/out" && fail "usage" "help still names #NAME as the disabled form"
pass "the usage text names the disabled-member form"

# Case 27c: recall on starts every session with DSMR_RECALL=1, a config without
# the line or with recall off starts none with it, and any other value stops
# the run. The real launcher runs here in its dry-run mode, behind a kitten
# that answers nothing, so its launch lines are what a start would send kitty.
mkdir -p "$T/kbin"
printf '%s\n' '#!/usr/bin/env bash' 'exit 1' > "$T/kbin/kitten"
chmod +x "$T/kbin/kitten"
run_real() {
    rm -f "$T/argv/launcher" "$T/argv/preflight"
    (
        export DSMR_START_SISTERS=$REPO_ROOT/scripts/start-sisters.sh PATH=$T/kbin:$PATH \
            KITTY_LISTEN_ON=unix:$T/kitty.sock
        unset KITTY_WINDOW_ID
        cd "$T" && bash "$SCRIPT" "$@"
    ) > "$T/out" 2> "$T/err"
    rc=$?
}
launch_lines() { grep -c '^kitten @ --to ' "$T/out"; }
recall_lines() { grep '^kitten @ --to ' "$T/out" | grep -cF -- ' --env DSMR_RECALL=1 '; }
printf '%s\n' "$T/ws3/hive/orbweaver" 'lone' 'recall on' > "$conf"
run orbweaver show
[[ $rc = 0 ]] || fail "recall on" "exit $rc: $(cat "$T/err")"
has_line launcher --recall || fail "recall on" "no --recall"
run_real orbweaver show
[[ $rc = 0 ]] || fail "recall on" "real launcher exit $rc: $(cat "$T/err")"
[[ $(launch_lines) = 2 ]] || fail "recall on" "$(launch_lines) launch lines, want 2: $(cat "$T/out")"
[[ $(recall_lines) = 2 ]] || fail "recall on" "$(recall_lines) of 2 launch lines carry DSMR_RECALL=1"
pass "recall on: 2 of 2 launch lines carry --env DSMR_RECALL=1"
for off in '' 'recall off'; do
    printf '%s\n' "$T/ws3/hive/orbweaver" 'lone' ${off:+"$off"} > "$conf"
    run orbweaver show
    [[ $rc = 0 ]] || fail "recall ${off:-absent}" "exit $rc: $(cat "$T/err")"
    has_line launcher --recall && fail "recall ${off:-absent}" "--recall passed"
    run_real orbweaver show
    [[ $rc = 0 ]] || fail "recall ${off:-absent}" "real launcher exit $rc: $(cat "$T/err")"
    [[ $(launch_lines) = 2 ]] || fail "recall ${off:-absent}" "$(launch_lines) launch lines, want 2"
    [[ $(recall_lines) = 0 ]] || fail "recall ${off:-absent}" "$(recall_lines) launch lines carry DSMR_RECALL=1"
done
pass "recall absent or off: 0 of 2 launch lines carry DSMR_RECALL=1"
printf '%s\n' 'lone' 'recall maybe' > "$conf"
expect_stop "recall maybe" "orbweaver.conf:2:" "recall takes on or off" "maybe"
printf '%s\n' 'lone' 'recall on' 'recall on' > "$conf"
expect_stop "second recall" "orbweaver.conf:3:" "second recall"
pass "recall maybe, or a second recall line, stops the run"
# Case 28 runs the fleet as case 27 left it, so restore that config.
printf '%s\n' "$T/ws3/hive/orbweaver" '#lone' '# Disabled: lone' > "$conf"

# Case 28: install and check, every destination under the scratch directory.
# The installed wrapper finds the library under ../lib/dsmr-mcp; a lone copy
# names both places it looked.
S=$T/install
mk_vars=(PREFIX="$S" BINDIR="$S/bin" LIBDIR="$S/lib/dsmr-mcp" FLEET_CONFIG_DIR="$S/cfg")
make -s -C "$REPO_ROOT" install-sisters "${mk_vars[@]}" > "$T/out" 2>&1 || fail "install" "install-sisters failed: $(cat "$T/out")"
cmp -s "$REPO_ROOT/scripts/fleet-config.sh" "$S/lib/dsmr-mcp/fleet-config.sh" || fail "install" "library not installed under LIBDIR"
if [[ ! -x $S/bin/sisters.sh ]] || ! cmp -s "$REPO_ROOT/scripts/sisters.sh" "$S/bin/sisters.sh"; then
    fail "install" "wrapper not installed under BINDIR"
fi
make -s -C "$REPO_ROOT" check-sisters "${mk_vars[@]}" > "$T/out" 2>&1 || fail "check" "check-sisters failed: $(cat "$T/out")"
grep -qxF "match: $S/lib/dsmr-mcp/fleet-config.sh" "$T/out" || fail "check" "library not compared: $(cat "$T/out")"
grep -q MIGRATE "$T/out" && fail "check" "a config seeded from its example needs migrating: $(cat "$T/out")"
printf '%s\n' 'dsmr-mcp' 'alpha' > "$S/cfg/dsmr-mcp.conf"
make -s -C "$REPO_ROOT" check-sisters "${mk_vars[@]}" > "$T/out" 2>&1 || fail "check" "check-sisters failed: $(cat "$T/out")"
for k in scan stagger bus map recall; do
    grep -qxF "MIGRATE $S/cfg/dsmr-mcp.conf: lacks the $k directive config/fleet/dsmr-mcp.conf.example carries" "$T/out" \
        || fail "check" "no MIGRATE line for $k: $(cat "$T/out")"
done
grep -q "MIGRATE $S/cfg/valis.conf" "$T/out" && fail "check" "seeded valis config reported: $(cat "$T/out")"
SCRIPT=$S/bin/sisters.sh run orbweaver show
[[ $rc = 0 ]] || fail "installed wrapper" "exit $rc: $(cat "$T/err")"
mkdir -p "$T/lone-bin"
cp "$S/bin/sisters.sh" "$T/lone-bin/sisters.sh"
SCRIPT=$T/lone-bin/sisters.sh run orbweaver show
[[ $rc != 0 ]] || fail "lone wrapper" "exit 0"
invoked && fail "lone wrapper" "a stub ran"
for w in "$T/lone-bin/fleet-config.sh" "$T/lone-bin/../lib/dsmr-mcp/fleet-config.sh"; do
    grep -qF -- "$w" "$T/err" || fail "lone wrapper" "stderr lacks $w: $(cat "$T/err")"
done
pass "install-sisters places the library with the wrapper, and check-sisters names missing settings"

printf 'ok: %d cases passed\n' "$pass_count"
