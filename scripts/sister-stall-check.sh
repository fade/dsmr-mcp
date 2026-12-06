#!/usr/bin/env bash
#
# Report Claude Code sessions whose kitty tab shows no Claude Code prompt frame
# and the same screen as when it was first seen, at least --min-age seconds ago.
#
# A permission dialog replaces the prompt frame until it is answered. The
# pending dialog never reaches the agent it holds, and the session's bus
# watcher still answers live, so nothing else reports it. The Claude Code screen
# keeps no scrollback, so the screen of each stalled session is saved for
# inspection.
#
# Never waits: each run saves a frameless screen under the state directory and
# compares it with the copy saved by an earlier run.
#
# Read-only toward kitty: the only kitty commands sent are ls and get-text.
#
# General tooling with no fleet roster: the caller names the repository roots.

set -Eeuo pipefail
# Byte-wise string handling: the screen glyphs are matched as bytes.
export LC_ALL=C

PROGNAME=${0##*/}
# Exit status 1 is reserved for STALLED: any other abort is status 4.
trap 'if [[ ${BASHPID:-} == "$$" ]]; then printf "%s: internal error at line %s\n" "$PROGNAME" "$LINENO" >&2; fi; exit 4' ERR
KITTEN=${DSMR_KITTEN:-kitten}
MIN_AGE=60
STATE_BASE=${XDG_STATE_HOME:-$HOME/.local/state}/dsmr-mcp
STATE_DIR=$STATE_BASE/stall-check
CAPTURE_DIR=$STATE_BASE/stall-captures

usage() {
    cat <<EOF
Usage: $PROGNAME [options] ROOT...

Read the kitty tab of the Claude Code session working in each repository ROOT
and report a session whose screen shows no Claude Code prompt frame and is
unchanged since it was first seen, at least --min-age seconds ago. A permission
dialog replaces the prompt frame, so such a session is waiting at a dialog, or
Claude Code is no longer running in the tab. Nothing is typed: the only kitty
commands sent are ls and get-text. The run never waits.

A ROOT matches the kitty window with a Claude Code process in its foreground
whose working directory, or the working directory of that process, resolves to
ROOT. Only when no such window exists, a window whose own or foreground working
directory resolves to ROOT matches. Every kitty instance that has a socket is
searched.

Each run saves the screen of a session that shows no prompt frame under the
state directory, keyed by the physical path of ROOT, with the window id. The
saved file's modification time is when that screen was first seen. A screen
equal to the saved one leaves the file alone; a different one, or one in
another window, replaces it; a prompt frame removes it. Run the check at every
report: a screen seen unchanged on a later run, at least --min-age after it was
first seen, is STALLED.

Options:
  --min-age SECONDS    age the saved screen must reach to count as stalled,
                       default 60
  --state-dir DIR      where the screens of the previous run are kept, default
                       dsmr-mcp/stall-check under XDG_STATE_HOME
                       (~/.local/state when unset)
  --capture-dir DIR    where the screen of a stalled session is saved, default
                       dsmr-mcp/stall-captures under XDG_STATE_HOME
  -h, --help           this text

Standard output, one line per ROOT, in argument order. NAME is the last
component of ROOT once symbolic links are resolved:
  IDLE NAME window=ID          prompt frame on screen; typed input counts as idle
                               only on a one-line prompt, and a prompt holding
                               several lines reads as no frame
  RUNNING NAME window=ID       a turn, background agents, or a task panel
  NOFRAME NAME window=ID       no prompt frame; first sighting of this screen, or
                               unchanged for less than --min-age since then
  CHANGING NAME window=ID      no prompt frame; the screen differs from the
                               saved one
  STALLED NAME window=ID since=TIME capture=PATH
                               no prompt frame, and the screen is unchanged
                               since it was first seen, at least --min-age ago. TIME is
                               when that screen was first seen, in UTC. PATH is
                               the screen as it is now, saved once per stall,
                               or - when it could not be written.
  UNREADABLE NAME window=ID    kitty did not return the screen
  NOTAB NAME                   no kitty window works in ROOT
  AMBIGUOUS NAME windows=IDS   more than one kitty window works in ROOT

Exit status: 0 no session stalled, 1 any STALLED line, 2 usage error, 3
unsupported environment (no kitten, jq, library, or reachable kitty socket), 4
internal error.

Environment: DSMR_KITTEN names the kitten binary, DSMR_KITTY_SOCKET_DIR the
directory searched for kitty-* sockets (default /tmp), XDG_STATE_HOME the base
of the default state and capture directories, DSMR_STALL_STAMP a fixed
timestamp for capture file names (tests).
EOF
}

die_usage() {
    printf '%s: %s\n' "$PROGNAME" "$*" >&2
    exit 2
}

unsupported() {
    printf '%s: unsupported: %s\n' "$PROGNAME" "$*" >&2
    exit 3
}

note() {
    printf '%s: %s\n' "$PROGNAME" "$*" >&2
}

is_number() {
    [[ $1 =~ ^[0-9]+(\.[0-9]+)?$ ]]
}

# Run one kitty remote-control command. The command line is an array at every
# step: a string variable is not word-split under zsh, which sends nothing and
# reports nothing.
kit() {
    local addr=$1
    shift
    timeout 10 "$KITTEN" @ --to "$addr" "$@"
}

ROOTS=()
while (($#)); do
    case $1 in
        -h|--help)        usage; exit 0 ;;
        --min-age)        (($# >= 2)) || die_usage "$1 needs a value"; MIN_AGE=$2; shift 2 ;;
        --min-age=*)      MIN_AGE=${1#*=}; shift ;;
        --state-dir)      (($# >= 2)) || die_usage "$1 needs a value"; STATE_DIR=$2; shift 2 ;;
        --state-dir=*)    STATE_DIR=${1#*=}; shift ;;
        --capture-dir)    (($# >= 2)) || die_usage "$1 needs a value"; CAPTURE_DIR=$2; shift 2 ;;
        --capture-dir=*)  CAPTURE_DIR=${1#*=}; shift ;;
        --)               shift; ROOTS+=("$@"); break ;;
        -*)               die_usage "unknown option: $1" ;;
        *)                ROOTS+=("$1"); shift ;;
    esac
done

((${#ROOTS[@]})) || die_usage "name at least one repository root (see --help)"
is_number "$MIN_AGE" || die_usage "--min-age needs a number of seconds: $MIN_AGE"
[[ -n $STATE_DIR ]] || die_usage "--state-dir needs a directory"
[[ -n $CAPTURE_DIR ]] || die_usage "--capture-dir needs a directory"

count=${#ROOTS[@]}
R_PATH=() R_NAME=() R_KEY=()
for ((i = 0; i < count; i++)); do
    [[ -d ${ROOTS[i]} ]] || die_usage "not a directory: ${ROOTS[i]}"
    R_PATH[i]=$(cd -P -- "${ROOTS[i]}" && pwd -P)
    R_NAME[i]=${R_PATH[i]##*/}
    [[ -n ${R_NAME[i]} ]] || die_usage "root has no name: ${ROOTS[i]}"
    # State file prefix: the name for the reader, a hash of the physical path so
    # two roots with one last component never share state.
    R_KEY[i]=${R_NAME[i]}-$(printf '%s' "${R_PATH[i]}" | sha256sum | cut -c1-12)
    for ((j = 0; j < i; j++)); do
        [[ ${R_PATH[i]} != "${R_PATH[j]}" ]] || die_usage "${ROOTS[j]} and ${ROOTS[i]} name the same directory"
    done
done

# The shared libraries sit beside this script in a checkout and under
# ../lib/dsmr-mcp once installed.
self=$(readlink -f -- "${BASH_SOURCE[0]}")
selfdir=${self%/*}
for name in kitty-sockets.sh claude-screen.sh; do
    lib=""
    for cand in "$selfdir/$name" "$selfdir/../lib/dsmr-mcp/$name"; do
        if [[ -r $cand ]]; then lib=$cand; break; fi
    done
    if [[ -z $lib ]]; then
        note "$name not found at $selfdir/$name or $selfdir/../lib/dsmr-mcp/$name"
        exit 3
    fi
    # shellcheck source=/dev/null  # path is computed from this script's own location
    source "$lib"
done

command -v "$KITTEN" >/dev/null 2>&1 || unsupported "$KITTEN not found; kitty remote control is required"
command -v jq >/dev/null 2>&1 || unsupported "jq not found"

declare -a socks=()
kitty_socket_paths socks
((${#socks[@]})) || unsupported "no kitty socket under ${DSMR_KITTY_SOCKET_DIR:-/tmp}; kitty remote control is required"

declare -A LS_JSON=()
reachable=0
for s in "${socks[@]}"; do
    if json=$(kit "unix:$s" ls 2>/dev/null); then
        LS_JSON["unix:$s"]=$json
        reachable=1
    else
        note "skipping unix:$s: ls failed"
    fi
done
((reachable)) || unsupported "no kitty socket answered ls"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

declare -A CANON=()
# Physical path of $1, or $1 itself when it cannot be resolved.
canon() {
    if [[ -z ${CANON[$1]+x} ]]; then
        CANON[$1]=$(cd -P -- "$1" 2>/dev/null && pwd -P) || CANON[$1]=$1
    fi
}

# Succeeds when files $1 and $2 hold the same text once escape sequences are removed.
same_screen() {
    cmp -s <(strip_ansi < "$1") <(strip_ansi < "$2")
}

# Create directory $1, mode 700, when it does not exist.
ensure_dir() {
    # shellcheck disable=SC2174  # only the deepest directory needs mode 700
    [[ -d $1 ]] || mkdir -p -m 700 -- "$1"
}

# Replace the saved screen of state key $1 with file $2, seen in window $3, and
# forget its capture marker. The new file's time is the time this screen was
# first seen.
save_state() {
    local key=$1 src=$2 win=$3 t
    ensure_dir "$STATE_DIR" || return 1
    t=$(mktemp "$STATE_DIR/.$key.XXXXXX") || return 1
    if ! printf '%s\n' "$win" > "$t" || ! mv -f -- "$t" "$STATE_DIR/$key.window"; then
        rm -f -- "$t"
        return 1
    fi
    t=$(mktemp "$STATE_DIR/.$key.XXXXXX") || return 1
    if ! cat -- "$src" > "$t" || ! mv -f -- "$t" "$STATE_DIR/$key.screen"; then
        rm -f -- "$t"
        return 1
    fi
    rm -f -- "$STATE_DIR/$key.captured"
}

# Remove the saved screen of state key $1, its window and its capture marker.
clear_state() {
    rm -f -- "$STATE_DIR/$1.screen" "$STATE_DIR/$1.window" "$STATE_DIR/$1.captured"
}

# Save file $2 as a new capture for session $1, window $3; print its path, or -
# when none could be written. An existing file is never replaced.
save_capture() {
    local name=$1 src=$2 win=$3 stamp base n path
    stamp=${DSMR_STALL_STAMP:-$(date -u +%Y%m%dT%H%M%SZ)}
    base=$CAPTURE_DIR/$stamp-$name-w$win
    if ensure_dir "$CAPTURE_DIR"; then
        for ((n = 0; n <= 99; n++)); do
            if ((n)); then path=$base-$n.ansi; else path=$base.ansi; fi
            if (umask 077; set -C; cat -- "$src" > "$path") 2>/dev/null; then
                printf '%s\n' "$path"
                return 0
            fi
        done
    fi
    note "cannot save the screen of $name window $win in $CAPTURE_DIR"
    printf -- '-\n'
}

# ---- match ------------------------------------------------------------------

# Per root, two match sets: windows with a Claude Code process in the
# foreground (C_*), and every window working in the root (A_*).
C_COUNT=() C_ADDR=() C_WIN=() C_IDS=()
A_COUNT=() A_ADDR=() A_WIN=() A_IDS=()
for ((i = 0; i < count; i++)); do
    C_COUNT[i]=0 C_ADDR[i]="" C_WIN[i]="" C_IDS[i]=""
    A_COUNT[i]=0 A_ADDR[i]="" A_WIN[i]="" A_IDS[i]=""
done

for s in "${socks[@]}"; do
    addr=unix:$s
    [[ -n ${LS_JSON[$addr]+x} ]] || continue
    while IFS= read -r row; do
        IFS=$'\t' read -r -a f <<<"$row"
        win=${f[0]} isc=${f[1]}
        for ((i = 0; i < count; i++)); do
            for ((k = 2; k < ${#f[@]}; k++)); do
                canon "${f[k]}"
                if [[ ${CANON[${f[k]}]} == "${R_PATH[i]}" ]]; then
                    A_COUNT[i]=$((A_COUNT[i] + 1))
                    A_ADDR[i]=$addr A_WIN[i]=$win
                    A_IDS[i]=${A_IDS[i]:+${A_IDS[i]},}$win
                    if [[ $isc == 1 ]]; then
                        C_COUNT[i]=$((C_COUNT[i] + 1))
                        C_ADDR[i]=$addr C_WIN[i]=$win
                        C_IDS[i]=${C_IDS[i]:+${C_IDS[i]},}$win
                    fi
                    break
                fi
            done
        done
    done < <(jq -r "$JQ_CLAUDE"'.[] | .tabs[]? | .windows[]?
        | [ (.id | tostring), (if any(.foreground_processes[]?; isclaude) then "1" else "0" end),
            (.cwd // ""), (.foreground_processes[]? | .cwd // "") ]
        | map(select(length > 0)) | @tsv' <<<"${LS_JSON[$addr]}")
done

# ---- read and classify ------------------------------------------------------

LINES=()
status=0
for ((i = 0; i < count; i++)); do
    name=${R_NAME[i]} key=${R_KEY[i]}
    # A window running Claude Code wins; a root with none falls back to any
    # window working there, which reports a session that exited to a shell.
    if ((C_COUNT[i] > 0)); then
        n=${C_COUNT[i]} addr=${C_ADDR[i]} win=${C_WIN[i]} ids=${C_IDS[i]}
    else
        n=${A_COUNT[i]} addr=${A_ADDR[i]} win=${A_WIN[i]} ids=${A_IDS[i]}
    fi
    case $n in
        0) LINES[i]="NOTAB $name"; continue ;;
        1) ;;
        *) LINES[i]="AMBIGUOUS $name windows=$ids"; continue ;;
    esac
    if ! kit "$addr" get-text --ansi --match "id:$win" > "$tmp/$i.1" 2>/dev/null; then
        LINES[i]="UNREADABLE $name window=$win"
        continue
    fi
    claude_screen_classify "$(<"$tmp/$i.1")" || true
    case $CLAUDE_SCREEN_CODE in
        idle|typed)
            clear_state "$key"
            LINES[i]="IDLE $name window=$win" ;;
        turn|agents|panel)
            clear_state "$key"
            LINES[i]="RUNNING $name window=$win" ;;
        *)
            saved=$STATE_DIR/$key.screen
            saved_win=""
            [[ -f $STATE_DIR/$key.window ]] && saved_win=$(cat -- "$STATE_DIR/$key.window" 2>/dev/null) || true
            if [[ ! -f $saved || $saved_win != "$win" ]]; then
                save_state "$key" "$tmp/$i.1" "$win" || note "cannot save the screen of $name in $STATE_DIR"
                LINES[i]="NOFRAME $name window=$win"
            elif ! same_screen "$saved" "$tmp/$i.1"; then
                save_state "$key" "$tmp/$i.1" "$win" || note "cannot save the screen of $name in $STATE_DIR"
                LINES[i]="CHANGING $name window=$win"
            elif ! saved_at=$(stat -c %Y -- "$saved" 2>/dev/null); then
                # A concurrent run replaced the saved screen between the test and the read.
                LINES[i]="NOFRAME $name window=$win"
            else
                now=$(date +%s)
                if awk -v a="$((now - saved_at))" -v m="$MIN_AGE" 'BEGIN { exit !(a >= m) }'; then
                    marker=$STATE_DIR/$key.captured
                    cap=""
                    [[ -f $marker ]] && cap=$(cat -- "$marker" 2>/dev/null) || true
                    if [[ -z $cap || ! -f $cap ]]; then
                        cap=$(save_capture "$name" "$tmp/$i.1" "$win")
                        if [[ $cap != - ]]; then
                            ( umask 077; printf '%s\n' "$cap" > "$marker" ) || note "cannot record the capture of $name in $STATE_DIR"
                        fi
                    fi
                    since=$(date -u -d "@$saved_at" +%Y-%m-%dT%H:%M:%SZ)
                    LINES[i]="STALLED $name window=$win since=$since capture=$cap"
                    status=1
                else
                    LINES[i]="NOFRAME $name window=$win"
                fi
            fi ;;
    esac
done

printf '%s\n' "${LINES[@]}"
exit "$status"
