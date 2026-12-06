#!/usr/bin/env bash
#
# Out of band test of scripts/sister-stall-check.sh, run by
# `make test-sister-stall-check`. No kitty is involved: a stub `kitten` answers
# `ls` from listings this driver generates (mkls) and `get-text` from fixture
# files, and logs every command it receives.
#
# The stub refuses any socket outside the scratch socket directory, so a slip
# in this driver cannot reach a live kitty. Every screen is a recorded capture
# under tests/scripts/fixtures, or an edit of one (a cut, or typed text added);
# none is hand-drawn. The check compares a run with the screen saved by an
# earlier run, so a case ages the saved file with touch rather than waiting.
#
# Usage: tests/scripts/sister-stall-check-test.sh

set -uo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
SCRIPT=${SSC_SCRIPT:-$REPO_ROOT/scripts/sister-stall-check.sh}
WORK=$(mktemp -d "${TMPDIR:-/tmp}/ssc-test.XXXXXX")
# AF_UNIX paths are limited to 107 bytes, which a scratch TMPDIR can exceed.
SD=$(mktemp -d /tmp/ssc.XXXXXX)
trap 'rm -rf "$WORK" "$SD"' EXIT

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

unset KITTY_WINDOW_ID KITTY_LISTEN_ON
export DSMR_KITTY_SOCKET_DIR=$SD
export XDG_STATE_HOME=$WORK/xdg
export FX=$WORK/fx
export VERBS=$WORK/verbs
mkdir -p "$WORK/bin"
export DSMR_KITTEN=$WORK/bin/kitten
export PATH=$WORK/bin:$PATH
: > "$VERBS"

FIXTURES=$REPO_ROOT/tests/scripts/fixtures
STATE=$WORK/st
CAP=$WORK/cap

cat > "$WORK/bin/kitten" <<'STUB'
#!/usr/bin/env bash
# Stub kitten: `@ --to ADDRESS VERB ARGS...`. Logs the verb before any check.
set -u
[[ ${1:-} == @ && ${2:-} == --to ]] || exit 2
addr=$3
verb=$4
shift 4
printf '%s\n' "$verb" >> "$VERBS"
sock=${addr#unix:}
case $sock in "$DSMR_KITTY_SOCKET_DIR"/*) ;; *) exit 1 ;; esac
sb=${sock##*/}
case $verb in
    ls)
        [[ -f $FX/ls/$sb.json ]] || exit 1
        cat "$FX/ls/$sb.json"
        ;;
    get-text)
        [[ ${1:-} == --ansi && ${2:-} == --match ]] || exit 2
        win=${3#id:}
        key=$sb-$win
        n=$(cat "$FX/n/$key" 2>/dev/null || echo 0)
        echo $((n + 1)) > "$FX/n/$key"
        [[ -f $FX/unreadable/$key ]] && exit 1
        [[ -f $FX/screen/$key ]] || exit 1
        cat "$FX/screen/$key"
        ;;
    *) exit 2 ;;
esac
STUB
chmod +x "$WORK/bin/kitten"

# Forget the previous case: kitty state, saved screens and captures. The verb
# log is never truncated, so the read-only case sees every run.
reset() {
    rm -rf "$FX" "$STATE" "$CAP" "$XDG_STATE_HOME" "$SD"/kitty-* "$WORK/repos"
    mkdir -p "$FX/ls" "$FX/screen" "$FX/n" "$FX/unreadable"
    unset KITTY_WINDOW_ID KITTY_LISTEN_ON
}

mksock() {
    python3 -I -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$SD/kitty-$1"
}

# repo NAME: create a repository root and print its physical path.
repo() {
    mkdir -p "$WORK/repos/$1"
    (cd -P -- "$WORK/repos/$1" && pwd -P)
}

# mkls SOCK SPEC...: write the `ls` fixture for kitty-SOCK. SPEC is
# title|window-id|window-cwd|process-cwd[|kind], kind claude (default) or shell.
mkls() {
    printf '%s\n' "${@:2}" | jq -R -s '
        split("\n") | map(select(length > 0) | split("|"))
        | [ { id: 1, tabs: map({ title: .[0], windows: [ {
              id: (.[1] | tonumber), pid: ((.[1] | tonumber) + 1000), cwd: .[2], title: .[0],
              foreground_processes: [
                { pid: ((.[1] | tonumber) + 1001), cwd: .[3],
                  cmdline: (if .[4] == "shell" then ["-zsh"] else ["/usr/bin/script", "--quiet", "--flush", "--return",
                            "--log-timing", "/x/t", "--log-out", "/x/o", "--",
                            "direnv", "exec", .[3], "claude", "--permission-mode", "auto", "/worker"] end) } ] } ] }) } ]' \
        > "$FX/ls/kitty-$1.json"
}

screen() { cp "$FIXTURES/$3" "$FX/screen/kitty-$1-$2"; }

reads() {
    if [[ -f $FX/n/kitty-$1-$2 ]]; then cat "$FX/n/kitty-$1-$2"; else echo 0; fi
}

# The idle capture with $1 appended after the empty prompt, in normal intensity.
GLYPH=$'\xe2\x9d\xaf'
NBSP=$'\xc2\xa0'
PROMPT_EMPTY=$GLYPH$NBSP
screen_typed_text() {
    local c
    c=$(<"$FIXTURES/claude-idle.ansi")
    [[ $c == *"$PROMPT_EMPTY"$'\n'* ]] || { echo "fixture lost its prompt line" >&2; exit 1; }
    printf '%s\n' "${c/"$PROMPT_EMPTY"$'\n'/"$PROMPT_EMPTY$1"$'\n'}"
}

FAST=(--state-dir "$STATE" --capture-dir "$CAP")
OUT="" ERR="" RC=0
run() {
    RC=0
    "$SCRIPT" "$@" > "$WORK/out" 2> "$WORK/err" || RC=$?
    OUT=$(<"$WORK/out")
    ERR=$(<"$WORK/err")
}

one_sister() {
    reset
    mksock A
    R=$(repo zebra)
    mkls A "zebra|16|$R|$R"
    screen A 16 claude-idle.ansi
}

# skey ROOT: the state file prefix of a root, as the script derives it.
skey() { printf '%s-%s' "${1##*/}" "$(printf '%s' "$1" | sha256sum | cut -c1-12)"; }
# age ROOT: make the saved screen of ROOT five minutes old.
age() { touch -d '5 minutes ago' "$STATE/$(skey "$1").screen"; }

# No recorded screen of a permission dialog exists, because the Claude Code
# screen keeps no scrollback and the dialog is gone once answered. zsh-prompt.ansi
# stands in for one: it is a real capture that is neither idle nor running. Do
# not draw a dialog screen; replace this one with the first screen the script
# saves.
stall_setup() {
    one_sister
    screen A 16 zsh-prompt.ansi
}

# starts STRING PREFIX: succeed when STRING begins with PREFIX.
starts() { [[ $1 == "$2"* ]]; }

ts_re='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$'

note "idle and running screens"

one_sister
run "${FAST[@]}" "$R"
try "[idle] an idle prompt reports IDLE, one read" "rc=$RC out=$OUT" \
    test "$RC" = 0 -a "$OUT" = "IDLE zebra window=16" -a "$(reads A 16)" = 1

one_sister
screen A 16 claude-idle-suggestion.ansi
run "${FAST[@]}" "$R"
try "[idle-suggestion] a dim suggested prompt reports IDLE" "rc=$RC out=$OUT" \
    test "$RC" = 0 -a "$OUT" = "IDLE zebra window=16"

one_sister
screen_typed_text "half typed" > "$FX/screen/kitty-A-16"
run "${FAST[@]}" "$R"
try "[idle-typed] typed input counts as idle" "rc=$RC out=$OUT" \
    test "$RC" = 0 -a "$OUT" = "IDLE zebra window=16"

for f in claude-turn-running.ansi claude-turn-running-hooks.ansi claude-turn-running-thinking.ansi claude-agents-running.ansi; do
    one_sister
    screen A 16 "$f"
    run "${FAST[@]}" "$R"
    try "[running] $f reports RUNNING, one read" "rc=$RC out=$OUT" \
        test "$RC" = 0 -a "$OUT" = "RUNNING zebra window=16" -a "$(reads A 16)" = 1
done
one_sister
tail -n +2 "$FIXTURES/claude-agents-running.ansi" > "$FX/screen/kitty-A-16"
run "${FAST[@]}" "$R"
try "[running] a task panel with no waiting line reports RUNNING" "rc=$RC out=$OUT" \
    test "$RC" = 0 -a "$OUT" = "RUNNING zebra window=16"

note "saved screens and the stall rule"

stall_setup
run "${FAST[@]}" "$R"
try "[first-sighting] a frameless screen seen first is recorded, not stalled" "rc=$RC out=$OUT" \
    test "$RC" = 0 -a "$OUT" = "NOFRAME zebra window=16" -a -f "$STATE/$(skey "$R").screen" -a ! -e "$CAP"
try "[state-modes] state directory is mode 700, saved screen mode 600" \
    "dir=$(stat -c %a "$STATE") file=$(stat -c %a "$STATE/$(skey "$R").screen")" \
    test "$(stat -c %a "$STATE")" = 700 -a "$(stat -c %a "$STATE/$(skey "$R").screen")" = 600
try "[state-keeps-raw] the saved screen is the screen read" "differs" \
    cmp -s "$STATE/$(skey "$R").screen" "$FIXTURES/zsh-prompt.ansi"

stall_setup
run "${FAST[@]}" --min-age 3600 "$R"
touch -d '10 seconds ago' "$STATE/$(skey "$R").screen"
before=$(stat -c %Y "$STATE/$(skey "$R").screen")
run "${FAST[@]}" --min-age 3600 "$R"
try "[young] an unchanged screen younger than --min-age is not stalled and keeps its time" \
    "rc=$RC out=$OUT before=$before after=$(stat -c %Y "$STATE/$(skey "$R").screen")" \
    test "$RC" = 0 -a "$OUT" = "NOFRAME zebra window=16" -a "$(stat -c %Y "$STATE/$(skey "$R").screen")" = "$before" -a ! -e "$CAP"

# The first STALLED run for a saved screen.
stall_setup
run "${FAST[@]}" "$R"
age "$R"
saved_at=$(stat -c %Y "$STATE/$(skey "$R").screen")
since_want=$(date -u -d "@$saved_at" +%Y-%m-%dT%H:%M:%SZ)
run "${FAST[@]}" "$R"
since=${OUT#*since=}; since=${since%% *}
cap=${OUT##*capture=}
try "[stalled] an unchanged frameless screen old enough is STALLED, exit 1" "rc=$RC out=$OUT" \
    test "$RC" = 1 -a "$(wc -l <<<"$OUT")" = 1 -a "$(starts "$OUT" "STALLED zebra window=16 since=" && echo y)" = y
try "[stalled-since] since is the saved screen's time in UTC" "since=$since want=$since_want" \
    test "$since" = "$since_want" -a -n "$(grep -E "$ts_re" <<<"$since")"
try "[stalled-capture] the capture is one file named for the session, in a mode-700 directory, mode 600" \
    "cap=$cap" \
    test "${cap#"$CAP"/}" != "$cap" -a -n "$(grep -E '^[0-9]{8}T[0-9]{6}Z-zebra-w16\.ansi$' <<<"${cap##*/}")" \
         -a -f "$cap" -a "$(stat -c %a "$CAP")" = 700 -a "$(stat -c %a "$cap")" = 600 \
         -a "$(find "$CAP" -type f | wc -l)" = 1
try "[stalled-capture-bytes] the capture equals the recorded screen" "differs" \
    cmp -s "$cap" "$FIXTURES/zsh-prompt.ansi"
try "[stalled-keeps-time] a stall run does not refresh the saved screen" \
    "saved=$saved_at now=$(stat -c %Y "$STATE/$(skey "$R").screen")" \
    test "$(stat -c %Y "$STATE/$(skey "$R").screen")" = "$saved_at"
first_cap=$cap
run "${FAST[@]}" "$R"
try "[stalled-once] a later run of the same stall reports the same capture and writes no second" \
    "rc=$RC out=$OUT" \
    test "$RC" = 1 -a "${OUT##*capture=}" = "$first_cap" -a "$(find "$CAP" -type f | wc -l)" = 1 \
         -a "$(stat -c %Y "$STATE/$(skey "$R").screen")" = "$saved_at"

# A changed screen resets the age and the capture.
head -n 3 "$FIXTURES/zsh-prompt.ansi" > "$FX/screen/kitty-A-16"
run "${FAST[@]}" "$R"
try "[changing] a frameless screen that differs from the saved one is CHANGING, saved over" \
    "rc=$RC out=$OUT" \
    test "$RC" = 0 -a "$OUT" = "CHANGING zebra window=16" \
         -a "$(cmp -s "$STATE/$(skey "$R").screen" "$FX/screen/kitty-A-16" && echo y)" = y
run "${FAST[@]}" "$R"
try "[changed-resets] the changed screen starts a new age: not stalled on the next run" \
    "rc=$RC out=$OUT" \
    test "$RC" = 0 -a "$OUT" = "NOFRAME zebra window=16"
age "$R"
run "${FAST[@]}" "$R"
try "[stalled-recapture] once aged, the new screen stalls with a capture of its own" \
    "rc=$RC out=$OUT" \
    test "$RC" = 1 -a "${OUT##*capture=}" != "$first_cap" -a "$(find "$CAP" -type f | wc -l)" = 2

stall_setup
run "${FAST[@]}" "$R"
age "$R"
screen A 16 claude-idle.ansi
run "${FAST[@]}" "$R"
try "[unknown-then-idle] a prompt frame after a saved screen reports IDLE and drops the saved screen" \
    "rc=$RC out=$OUT" \
    test "$RC" = 0 -a "$OUT" = "IDLE zebra window=16" -a ! -e "$STATE/$(skey "$R").screen" -a ! -e "$CAP"

stall_setup
run "${FAST[@]}" --min-age 0 "$R"
run "${FAST[@]}" --min-age 0 "$R"
try "[min-age-zero] --min-age 0 stalls on the second sighting with no ageing" "rc=$RC out=$OUT" \
    test "$RC" = 1 -a "$(starts "$OUT" "STALLED zebra window=16 since=" && echo y)" = y

# The capture name is pinned, so the collision does not depend on the clock.
stall_setup
run "${FAST[@]}" "$R"
age "$R"
mkdir -p "$CAP"
printf 'keep\n' > "$CAP/20260101T000000Z-zebra-w16.ansi"
DSMR_STALL_STAMP=20260101T000000Z run "${FAST[@]}" "$R"
cap=${OUT##*capture=}
try "[stalled-no-overwrite] a capture name already taken is never replaced; the next suffix is used" "rc=$RC out=$OUT" \
    test "$RC" = 1 -a "$(<"$CAP/20260101T000000Z-zebra-w16.ansi")" = keep \
         -a "${cap##*/}" = 20260101T000000Z-zebra-w16-1.ansi -a -f "$cap" \
         -a "$(cmp -s "$cap" "$FIXTURES/zsh-prompt.ansi" && echo y)" = y

stall_setup
run "${FAST[@]}" "$R"
age "$R"
run "${FAST[@]}" "$R"
gone=${OUT##*capture=}
rm -f "$gone"
run "${FAST[@]}" "$R"
cap=${OUT##*capture=}
try "[stale-capture] a capture that no longer exists is written again, not reported" "rc=$RC out=$OUT" \
    test "$RC" = 1 -a -f "$cap"

stall_setup
run "${FAST[@]}" "$R"
age "$R"
mkls A "zebra|17|$R|$R"
screen A 17 zsh-prompt.ansi
run "${FAST[@]}" "$R"
try "[window-change] the same screen in another window is a first sighting" "rc=$RC out=$OUT" \
    test "$RC" = 0 -a "$OUT" = "NOFRAME zebra window=17"

stall_setup
run --capture-dir "$CAP" "$R"
touch -d '5 minutes ago' "$XDG_STATE_HOME/dsmr-mcp/stall-check/$(skey "$R").screen"
run "$R"
cap=${OUT##*capture=}
try "[stalled-default-dir] with no directory options, state and captures go under XDG_STATE_HOME" \
    "rc=$RC out=$OUT" \
    test "$RC" = 1 -a "${cap#"$XDG_STATE_HOME"/dsmr-mcp/stall-captures/}" != "$cap" -a -f "$cap"

# Two roots with one last component keep separate state.
reset
mksock A
P1=$(repo a/zebra)
P2=$(repo b/zebra)
mkls A "zebra|11|$P1|$P1" "zebra|12|$P2|$P2"
screen A 11 zsh-prompt.ansi
screen A 12 claude-idle.ansi
run "${FAST[@]}" "$P1" "$P2"
age "$P1"
run "${FAST[@]}" "$P1" "$P2"
try "[same-basename] a frameless root still stalls beside an idle root of the same name" "rc=$RC out=$OUT" \
    test "$RC" = 1 -a "$(starts "$(sed -n 1p <<<"$OUT")" "STALLED zebra window=11 since=" && echo y)" = y \
         -a "$(sed -n 2p <<<"$OUT")" = "IDLE zebra window=12"

note "other verdicts"

one_sister
touch "$FX/unreadable/kitty-A-16"
run "${FAST[@]}" "$R"
try "[unreadable] a screen kitty does not return is UNREADABLE and leaves no state" "rc=$RC out=$OUT" \
    test "$RC" = 0 -a "$OUT" = "UNREADABLE zebra window=16" -a ! -e "$STATE/$(skey "$R").screen"

one_sister
O=$(repo other)
mkls A "other|16|$O|$O"
run "${FAST[@]}" "$R"
try "[notab] a root with no window is NOTAB and no screen is read" "rc=$RC out=$OUT" \
    test "$RC" = 0 -a "$OUT" = "NOTAB zebra" -a "$(reads A 16)" = 0

one_sister
mkdir -p "$R/sub"
mkls A "zebra|16|$R/sub|$R/sub"
run "${FAST[@]}" "$R"
try "[subdir] a window working in a subdirectory does not match" "rc=$RC out=$OUT" \
    test "$RC" = 0 -a "$OUT" = "NOTAB zebra"

one_sister
mksock B
mkls A "zebra|16|$R|$R"
mkls B "zebra|17|$R|$R"
screen B 17 claude-idle.ansi
run "${FAST[@]}" "$R"
try "[ambiguous] two windows in one root are AMBIGUOUS and never read" "rc=$RC out=$OUT" \
    test "$RC" = 0 -a -n "$(grep -E '^AMBIGUOUS zebra windows=(16,17|17,16)$' <<<"$OUT")" \
         -a "$(reads A 16)" = 0 -a "$(reads B 17)" = 0

# A shell tab in the root beside the session is not a second session.
one_sister
screen A 16 zsh-prompt.ansi
mkls A "zebra|16|$R|$R" "shell|17|$R|$R|shell"
screen A 17 zsh-prompt.ansi
run "${FAST[@]}" --min-age 0 "$R"
run "${FAST[@]}" --min-age 0 "$R"
try "[shell-tab] a shell window in the root does not make the session AMBIGUOUS, and is not read" "rc=$RC out=$OUT" \
    test "$RC" = 1 -a "$(starts "$OUT" "STALLED zebra window=16 since=" && echo y)" = y -a "$(reads A 17)" = 0

# With no Claude Code window left, the shell tab in the root is reported.
one_sister
mkls A "zebra|16|$R|$R|shell"
screen A 16 zsh-prompt.ansi
run "${FAST[@]}" "$R"
try "[shell-only] a root with only a shell window reports that window" "rc=$RC out=$OUT" \
    test "$RC" = 0 -a "$OUT" = "NOFRAME zebra window=16"

one_sister
mkdir -p "$WORK/elsewhere"
mkls A "zebra|16|$R|$WORK/elsewhere"
run "${FAST[@]}" "$R"
try "[window-cwd] the window's own directory matches" "rc=$RC out=$OUT" \
    test "$RC" = 0 -a "$OUT" = "IDLE zebra window=16"

one_sister
mkls A "zebra|16|$WORK/elsewhere|$R"
run "${FAST[@]}" "$R"
try "[fg-cwd] a foreground process's directory matches" "rc=$RC out=$OUT" \
    test "$RC" = 0 -a "$OUT" = "IDLE zebra window=16"

one_sister
ln -s "$R" "$WORK/zlink"
run "${FAST[@]}" "$WORK/zlink"
try "[symlink-root] a root given as a symbolic link resolves" "rc=$RC out=$OUT" \
    test "$RC" = 0 -a "$OUT" = "IDLE zebra window=16"
rm -f "$WORK/zlink"

reset
mksock A
RA=$(repo alpha)
RB=$(repo beta)
mkls A "alpha|11|$RA|$RA" "beta|12|$RB|$RB"
screen A 11 claude-idle.ansi
screen A 12 zsh-prompt.ansi
run "${FAST[@]}" "$RA" "$RB"
age "$RB"
run "${FAST[@]}" "$RA" "$RB"
try "[two-sisters] lines follow argument order; only the stalled sister is STALLED" "rc=$RC out=$OUT" \
    test "$RC" = 1 -a "$(wc -l <<<"$OUT")" = 2 -a "$(sed -n 1p <<<"$OUT")" = "IDLE alpha window=11" \
         -a "$(starts "$(sed -n 2p <<<"$OUT")" "STALLED beta window=12 since=" && echo y)" = y \
         -a "$(grep -c '^STALLED' <<<"$OUT")" = 1 -a "$(find "$CAP" -type f | wc -l)" = 1

note "no waiting"

stall_setup
run "${FAST[@]}" "$R"
age "$R"
t0=${EPOCHREALTIME//[!0-9]/}
run "${FAST[@]}" "$R"
t1=${EPOCHREALTIME//[!0-9]/}
try "[no-wait] a stalled run finishes within seconds and reads each window once" \
    "rc=$RC us=$((t1 - t0)) reads=$(reads A 16)" \
    test "$RC" = 1 -a "$((t1 - t0))" -lt 5000000 -a "$(reads A 16)" = 2

note "usage and environment"

one_sister
before=$(wc -l < "$VERBS")
run "${FAST[@]}"
rc1=$RC
run "${FAST[@]}" --bogus "$R"
rc2=$RC
run "${FAST[@]}" --min-age abc "$R"
rc3=$RC
run "${FAST[@]}" --interval 5 "$R"
rc4=$RC
run "${FAST[@]}" "$WORK/no-such-root"
rc5=$RC
ln -s "$R" "$WORK/zlink"
run "${FAST[@]}" "$R" "$WORK/zlink"
rc6=$RC
rm -f "$WORK/zlink"
try "[usage] no root, unknown option, bad number, the obsolete --interval option, missing root, repeated root exit 2 with no kitty command" \
    "rcs=$rc1 $rc2 $rc3 $rc4 $rc5 $rc6" \
    test "$rc1 $rc2 $rc3 $rc4 $rc5 $rc6" = "2 2 2 2 2 2" -a "$(wc -l < "$VERBS")" = "$before"

one_sister
TMPDIR=$WORK/no-such-dir run "${FAST[@]}" "$R"
try "[internal-error] an abort exits 4, not 1, and says so" "rc=$RC err=$ERR" \
    test "$RC" = 4 -a -n "$(grep 'internal error' <<<"$ERR")"

reset
R=$(repo zebra)
run "${FAST[@]}" "$R"
try "[unsupported-no-socket] no kitty socket exits 3" "rc=$RC err=$ERR" test "$RC" = 3

one_sister
DSMR_KITTEN=$WORK/no-such-kitten run "${FAST[@]}" "$R"
try "[unsupported-no-kitten] a missing kitten exits 3" "rc=$RC err=$ERR" test "$RC" = 3

reset
mksock A
R=$(repo zebra)
run "${FAST[@]}" "$R"
try "[unsupported-no-answer] a socket that answers nothing exits 3" "rc=$RC err=$ERR" \
    test "$RC" = 3 -a -n "$(grep 'no kitty socket answered ls' <<<"$ERR")"

note "installed layout"

one_sister
mkdir -p "$WORK/decoy"
BINDIR=$WORK/decoy LIBDIR=$WORK/decoy make --no-print-directory -C "$REPO_ROOT" install-restart-session \
    PREFIX="$WORK/prefix" BINDIR="$WORK/prefix/bin" LIBDIR="$WORK/prefix/lib/dsmr-mcp" >"$WORK/make.out" 2>&1
RC=0
"$WORK/prefix/bin/sister-stall-check.sh" "${FAST[@]}" "$R" > "$WORK/out" 2> "$WORK/err" || RC=$?
OUT=$(<"$WORK/out")
ERR=$(<"$WORK/err")
try "[installed-layout] the installed copy finds both libraries and runs" "rc=$RC err=$ERR out=$OUT" \
    test "$RC" = 0 -a "$OUT" = "IDLE zebra window=16" \
         -a -f "$WORK/prefix/lib/dsmr-mcp/claude-screen.sh" -a -f "$WORK/prefix/lib/dsmr-mcp/kitty-sockets.sh" \
         -a -z "$(ls -A "$WORK/decoy")"

note "read-only"

verbs_ok() {
    [[ -s $VERBS ]] && grep -qx get-text "$VERBS" && ! grep -qvxE 'ls|get-text' "$VERBS"
}
try "[read-only] every command the stub received across the suite was ls or get-text" \
    "verbs: $(sort "$VERBS" | uniq -c | tr '\n' ' ')" verbs_ok

one_sister
"$DSMR_KITTEN" @ --to "unix:$SD/kitty-A" send-text --match id:16 x >/dev/null 2>&1
try "[read-only-control] the stub's log records a verb other than ls and get-text" \
    "last: $(tail -n 1 "$VERBS")" \
    test "$(tail -n 1 "$VERBS")" = send-text

printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
((FAILED == 0))
