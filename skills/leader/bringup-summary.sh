#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# bringup-summary.sh [-h|--help] [LEADER]
#
# One report for a leader's bring-up: own repository position, the record's phase and next step, the
# fleet roster with park state and watch liveness, drift, worktree sisters,
# open blocks, stall state, and the host bus service.
#
# Read-only. It writes no file, arms no watcher, drains no bus, and calls no MCP
# or bus verb: the bus watcher is asked only --check-live and --host-status,
# git status runs with --no-optional-locks so it cannot refresh an index, and gh
# is asked only for the open pull request count. The stall check it runs saves
# screens under its own state directory; that is that tool's mechanism.
#
# LEADER defaults to the name of the current git work tree.
#
# Environment (each has a default):
#   DSMR_FLEET_MEMBER    fleet-member.sh (~/.local/bin, else on PATH)
#   DSMR_SISTERS         sisters.sh (~/.local/bin, else on PATH); asked only
#                        for its dry run, which starts nothing
#   DSMR_BUS_WATCH      dsmr-bus-watch (~/.local/bin)
#   DSMR_STALL_CHECK     sister-stall-check.sh (~/.local/bin)
#   DSMR_GSD_DRIFT       gsd-drift.sh beside this script
#   DSMR_WORKTREE_STATUS worktree-sister-status.sh beside this script
#   DSMR_FLEET_MAP       the fleet map (else the config's map line, else
#                        docs/CONSTELLATION.org in the leader's work tree)
#   GH                   gh
#   DSMR_FLEET_CONFIG_DIR and LISP_WORKSPACE pass through to fleet-member.sh.
#
# Output: one line per finding, a keyword first and two spaces of indent on
# detail lines. A line that needs the leader's attention starts with "! ".
# Repositories reached by several spellings print once. Agent-bearing
# repositories outside the config and the map, and map rows of another fleet,
# are counted on one "others" line and never flagged. Blocks: a stanza is a
# paragraph (blank lines and code fences separate paragraphs) whose first line,
# after whitespace and quote marks, begins with "BLOCKED:". It is open unless a
# status line discharges it: a line inside it, or a heading straight above it,
# whose first word is DISCHARGED, RESOLVED and the like. Words elsewhere in a
# line never discharge. With no open stanza, a zero-open statement in the first
# 12 lines makes a file clear, else it is unclassified and named (only
# counted for a disabled or map-only member). Open stanzas
# under a zero-open statement are a conflict, reported once per file. Text
# taken from files is truncated and stripped of control characters.
#
# Exit status: 0 nothing needs attention, 1 at least one "! " line, 2 usage
# error or not a git work tree.

set -uo pipefail
export LC_ALL=C GIT_OPTIONAL_LOCKS=0

PLAN=.planning
# Field separator for records between awk and read: not whitespace, so an empty
# field keeps its position.
US=$'\037'
# The words that discharge a stanza when one opens a status line.
DISCHARGE_WORDS='DISCHARGED RESOLVED CLEARED LIFTED SPENT WITHDRAWN CLOSED SETTLED SUPERSEDED FIXED STRUCK WAS'

usage() {
    cat >&2 <<'EOF'
usage: bringup-summary.sh [-h|--help] [LEADER]

Print the leader's bring-up report. Read-only. Exit 0 when nothing needs
attention, 1 when a line starting with "! " does, 2 on a usage error.
EOF
}

LEADER_ARG=''
while (($#)); do
    case $1 in
        -h|--help) usage; exit 0 ;;
        -*) usage; exit 2 ;;
        *) [[ -z $LEADER_ARG ]] || { usage; exit 2; }; LEADER_ARG=$1; shift ;;
    esac
done

top=$(git rev-parse --show-toplevel 2>/dev/null) || {
    printf 'bringup-summary.sh: not inside a git work tree\n' >&2
    exit 2
}
LEADER=${LEADER_ARG:-${top##*/}}

SELF=$(readlink -f -- "${BASH_SOURCE[0]}")
HERE=${SELF%/*}
if [[ -n ${DSMR_FLEET_MEMBER:-} ]]; then
    FLEET_MEMBER=$DSMR_FLEET_MEMBER
elif [[ -x $HOME/.local/bin/fleet-member.sh ]]; then
    FLEET_MEMBER=$HOME/.local/bin/fleet-member.sh
else
    FLEET_MEMBER=fleet-member.sh
fi
if [[ -n ${DSMR_SISTERS:-} ]]; then
    SISTERS=$DSMR_SISTERS
elif [[ -x $HOME/.local/bin/sisters.sh ]]; then
    SISTERS=$HOME/.local/bin/sisters.sh
else
    SISTERS=sisters.sh
fi
BUS_WATCH=${DSMR_BUS_WATCH:-$HOME/.local/bin/dsmr-bus-watch}
STALL_CHECK=${DSMR_STALL_CHECK:-$HOME/.local/bin/sister-stall-check.sh}
GSD_DRIFT=${DSMR_GSD_DRIFT:-$HERE/gsd-drift.sh}
WORKTREE_STATUS=${DSMR_WORKTREE_STATUS:-$HERE/worktree-sister-status.sh}
GH=${GH:-gh}

attn=0
say()  { printf '%s\n' "$*"; }
warn() { attn=$((attn + 1)); printf '! %s\n' "$*"; }
# row FLAG TEXT: a roster-style line, flagged when FLAG is 1.
row() {
    if [[ $1 == 1 ]]; then warn "$2"; else say "  $2"; fi
}

# Text from a file reaches the output only through these two.
clean() { tr -d '\000-\010\013-\037\177'; }
tidy() { printf '%s\n' "$2" | clean | awk -v n="$1" '{ if (length($0) > n) print substr($0, 1, n - 3) "..."; else print }'; }

phys_of() { readlink -f -- "$1" 2>/dev/null || readlink -m -- "$1" 2>/dev/null || printf '%s\n' "$1"; }

# dedupe_paths: PHYSICAL TAB NAME TAB PATH records in, the first spelling of
# each physical directory out.
dedupe_paths() { awk -F'\t' '!seen[$1]++'; }

# records NAME PATH lines (tab separated) in, dedupe records out.
to_records() {
    local name path
    while IFS=$'\t' read -r name path; do
        [[ -n $name ]] || continue
        printf '%s\t%s\t%s\n' "$(phys_of "$path")" "$name" "$path"
    done
}

# park_state DIR: PS_STATE, PS_PARKED, PS_LIVE, PS_FILE.
park_state() {
    local d=$1 n
    PS_FILE=$d/$PLAN/PARK.md
    PS_PARKED=-
    if ! PS_LIVE=$(git -C "$d" rev-parse HEAD 2>/dev/null); then
        PS_STATE=NO-GIT PS_LIVE=-
        return 0
    fi
    if [[ ! -e $PS_FILE ]]; then PS_STATE=NO-PARK-FILE; return 0; fi
    n=$(grep -c '^sha:' "$PS_FILE" 2>/dev/null) || n=0
    if ((n == 0)); then PS_STATE=NO-PARK-FILE; return 0; fi
    if ((n > 1)); then PS_STATE=SCHEMA; return 0; fi
    PS_PARKED=$(awk '/^sha:/ { print $2; exit }' "$PS_FILE" | clean)
    if ((${#PS_PARKED} >= 7)) && [[ ${PS_LIVE#"$PS_PARKED"} != "$PS_LIVE" ]]; then
        PS_STATE=OK
    else
        PS_STATE=MISMATCH
    fi
    [[ -n $PS_PARKED ]] || PS_PARKED=-
}

# block_awk DISCHARGE_WORDS FILE: US-separated records. S: an open stanza (its
# BLOCKED line and NEEDS line), at most two, only for a file read as open. C:
# the class (empty, clear, unclassified, open, conflict), the line count, the
# number of open stanzas, and the zero-open statement of the head, if any.
block_awk() {
    awk -v dis="$1" -v us="$US" '
function zero(l) {
    return (l ~ /(^|[^0-9])0 open/ || l ~ /no blocks? (is|are) open/ || l ~ /no blocks? open/ ||
            l ~ /no outstanding blocks?/ || l ~ /no open blocks?/ || l ~ /nothing (is|else is) blocked/ ||
            l ~ /nothing blocks/ || l ~ /open blocks: *0/ || l ~ /zero open/ || l ~ /^no blocks\./)
}
function cut(s) { return (length(s) > 160) ? substr(s, 1, 157) "..." : s }
# Leading whitespace and quote marks off.
function unquote(s) { sub(/^([[:space:]]|>)+/, "", s); return s }
# A status line opens with a discharge word, once markup and symbols are off.
function is_status(s,   w) {
    sub(/^[^A-Za-z0-9]+/, "", s)
    if (!match(s, /^[A-Za-z]+/)) return 0
    w = toupper(substr(s, 1, RLENGTH))
    return (index(" " dis " ", " " w " ") > 0)
}
{
    gsub(us, "")
    gsub(/\t/, " ")
    nlines++
    q = unquote($0)
    if (nlines <= 12 && zero(tolower($0)) && zerotxt == "") zerotxt = q
    if ($0 ~ /^[[:space:]]*$/ || $0 ~ /^[[:space:]]*(```|~~~)[[:alnum:]_-]*[[:space:]]*$/) { inpara = 0; next }
    nonblank = 1
    # A BLOCKED: line opens a stanza even with no blank line above it.
    if (!inpara || q ~ /^BLOCKED:/) {
        inpara = 1; np++
        stanza[np] = (q ~ /^BLOCKED:/)
        bl[np] = q; needs[np] = ""
        disc[np] = (prevhead && is_status(prevline))
    }
    if (stanza[np]) {
        if (needs[np] == "" && q ~ /^NEEDS:/) needs[np] = q
        if (is_status($0)) disc[np] = 1
    }
    prevline = $0; prevhead = (q ~ /^#/)
}
END {
    nopen = 0
    for (i = 1; i <= np; i++) {
        if (!stanza[i] || disc[i]) continue
        nopen++
        if (nopen <= 2) { sb[nopen] = cut(bl[i]); sn[nopen] = cut(needs[i]) }
    }
    if (!nonblank) cls = "empty"
    else if (nopen > 0) cls = (zerotxt != "") ? "conflict" : "open"
    else cls = (zerotxt != "") ? "clear" : "unclassified"
    if (cls == "open") {
        for (i = 1; i <= nopen && i <= 2; i++) printf "S%s%s%s%s\n", us, sb[i], us, sn[i]
    }
    printf "C%s%s%s%d%s%d%s%s\n", us, cls, us, nlines, us, nopen, us, substr(zerotxt, 1, 80)
}' "$2"
}

# ---------------------------------------------------------------- fleet list
list_all=$( { "$FLEET_MEMBER" list "$LEADER" 2>&1; printf 'rc=%s\n' "$?"; } )
list_rc=${list_all##*rc=}
FLEET_BUS=$LEADER
CONFIG_PATH=none
LIST_DIR=''
MAP_VALUE=none
members_run='' members_all='' disabled_names='' list_ok=1
if [[ $list_rc != 0 ]]; then
    list_ok=0
    list_err=$(printf '%s\n' "$list_all" | sed -n '1p')
else
    # The last field takes the rest of the line, so a path may hold spaces.
    while read -r k a b; do
        case $k in
            fleet) CONFIG_PATH=${b#from } ;;
            dir) LIST_DIR=$a ;;
            bus) FLEET_BUS=$a ;;
            map) MAP_VALUE=$a ;;
            active|scanned)
                members_run+="$a"$'\t'"$b"$'\n'
                members_all+="$a"$'\t'"$b"$'\n' ;;
            disabled|excluded)
                members_all+="$a"$'\t'"$b"$'\n'
                disabled_names+="${disabled_names:+ }$a" ;;
        esac
    done <<<"$list_all"
fi

# Membership from the launcher's dry run: only the launcher expands a fleet's
# directory scan. The member section runs from the "members of fleet" line to
# the first blank line; the rest of the output (host check, launch commands) is
# ignored. The second argument makes the launcher print and start nothing.
launcher_members='' members_note=''
launcher_out=$(DSMR_SKIP_PREFLIGHT=1 timeout 15 "$SISTERS" "$LEADER" show 2>/dev/null </dev/null) || launcher_out=''
if [[ -n $launcher_out ]]; then
    launcher_members=$(printf '%s\n' "$launcher_out" | clean | awk -v fleet="$LEADER" '
$0 ~ "^sisters\\.sh: members of fleet " fleet " from " { inside = 1; next }
!inside { next }
/^$/ { exit }
/^sisters\.sh: and every repository in / { next }
/^  [^ ]/ {
    s = substr($0, 3)
    n = index(s, " ")
    if (n == 0) next
    p = substr(s, n + 1); sub(/^ +/, "", p)
    if (p != "") printf "%s\t%s\n", substr(s, 1, n - 1), p
}')
fi
if [[ -n $launcher_members ]]; then
    members_src=launcher
    members_run=$launcher_members$'\n'$members_run
    members_all=$launcher_members$'\n'$members_all
elif ((list_ok)); then
    members_src=fleet-member
    members_note='members: launcher dry run gave no member list; the roster comes from fleet-member.sh and may omit scanned members'
else
    members_src=none
fi
have_members=0
[[ $members_src == none ]] || have_members=1

MAP=${DSMR_FLEET_MAP:-}
if [[ -z $MAP ]]; then
    if [[ $MAP_VALUE != none ]]; then
        MAP=${MAP_VALUE/#\~\//$HOME/}
    elif [[ -f $top/docs/CONSTELLATION.org ]]; then
        MAP=$top/docs/CONSTELLATION.org
    fi
fi
[[ -n $MAP && -f $MAP ]] || MAP=''

say "summary leader=$LEADER bus=$FLEET_BUS config=$CONFIG_PATH map=${MAP:-none} members=$members_src"
[[ -z $members_note ]] || warn "$members_note"

# ------------------------------------------------------------------ own repo
h=$(git -C "$top" rev-parse --short=7 HEAD 2>/dev/null || echo '?')
branch=$(git -C "$top" branch --show-current 2>/dev/null)
dirty=$(git -C "$top" --no-optional-locks status --porcelain --untracked-files=no 2>/dev/null | wc -l)
unpushed_main='?'
for b in main master; do
    if git -C "$top" rev-parse --verify -q "refs/heads/$b" >/dev/null 2>&1 &&
        git -C "$top" rev-parse --verify -q "refs/remotes/origin/$b" >/dev/null 2>&1; then
        unpushed_main=$(git -C "$top" rev-list --count "origin/$b..$b" 2>/dev/null) || unpushed_main='?'
        break
    fi
done
# Commits on any local branch that no remote-tracking branch holds.
unpushed=$(git -C "$top" log --branches --not --remotes --oneline 2>/dev/null | wc -l) || unpushed='?'
unpushed=${unpushed//[[:space:]]/}
prs=$(cd "$top" && timeout 20 "$GH" pr list --state open --json number --jq length 2>/dev/null </dev/null) || prs='?'
[[ $prs =~ ^[0-9]+$ ]] || prs='?'
say "repo $LEADER head=$h branch=${branch:-(detached)} dirty=${dirty//[[:space:]]/} unpushed=$unpushed unpushed-main=$unpushed_main (since last fetch) prs=$prs"

# ------------------------------------------------------------------- record
sf=$top/$PLAN/STATE.md
if [[ ! -e $sf ]]; then
    say "state none"
else
    state_out=$(awk -v us="$US" '
function val(s) {
    gsub(us, "", s)
    sub(/^[^:]*:[[:space:]]*/, "", s); sub(/[[:space:]]+$/, "", s)
    if (s ~ /^".*"$/) s = substr(s, 2, length(s) - 2)
    return s
}
NR == 1 && $0 == "---" { infm = 1; hasfm = 1; next }
infm && $0 == "---" { infm = 0; next }
infm && /^current_phase:/ { phase = val($0) }
infm && /^status:/ { status = val($0) }
infm && /^milestone:/ { milestone = val($0) }
/^## / {
    if (inpos) { inpos = 0; cnt = NR - pos }
    if ($0 ~ /^## Current Position[[:space:]]*$/ && !pos) { pos = NR; inpos = 1; next }
}
inpos && /^Phase:/ && p1 == "" { p1 = $0 }
inpos && /^Plan:/ && p2 == "" { p2 = $0 }
inpos && /^Status:/ && p3 == "" { p3 = $0 }
END {
    if (inpos) cnt = NR - pos + 1
    printf "F%s%d%s%s%s%s%s%s%s%d%s%d\n", us, hasfm, us, phase, us, status, us, milestone, us, pos, us, cnt
    if (p1 != "") { gsub(us, "", p1); printf "D%s%s\n", us, p1 }
    if (p2 != "") { gsub(us, "", p2); printf "D%s%s\n", us, p2 }
    if (p3 != "") { gsub(us, "", p3); printf "D%s%s\n", us, p3 }
}' "$sf")
    kb=$(( ($(wc -c <"$sf") + 1023) / 1024 ))
    details=''
    IFS=$US read -r _k hasfm phase status milestone pos cnt <<<"$(printf '%s\n' "$state_out" | sed -n '1p')"
    while IFS=$US read -r _k line; do
        [[ $_k == D ]] || continue
        details+="$line"$'\n'
    done <<<"$state_out"
    if [[ ${hasfm:-0} == 1 ]]; then
        pos_txt=''
        [[ ${pos:-0} -gt 0 ]] && pos_txt=" position=L$pos+$cnt"
        say "state phase=$(tidy 40 "${phase:--}") status=$(tidy 40 "${status:--}") milestone=$(tidy 40 "${milestone:--}")$pos_txt size=${kb}KB"
        while IFS= read -r line; do
            [[ -n $line ]] && say "  $(tidy 160 "$line")"
        done <<<"$details"
    else
        say "state no-frontmatter (read the head of STATE.md: it may name where state lives)"
    fi
fi

park_state "$top"
if [[ $PS_STATE == NO-GIT ]]; then
    say "park NO-GIT"
else
    written=$(awk '/^written:/ { print $2; exit }' "$PS_FILE" 2>/dev/null | clean)
    nxt=''
    [[ -e $PS_FILE ]] && nxt=$(awk '
/^sha:/ { s = 1 }
/^next:/ { if (s) { sub(/^next:[[:space:]]*/, ""); print; found = 1; exit } if (first == "") first = $0 }
END { if (!found && first != "") { sub(/^next:[[:space:]]*/, "", first); print first } }' "$PS_FILE")
    say "park $PS_STATE written=$(tidy 40 "${written:--}") next: $(tidy 300 "$nxt")"
fi

if [[ -e $top/$PLAN/CURRENT-CONTEXT.md ]]; then
    say "context CURRENT-CONTEXT.md $(wc -l <"$top/$PLAN/CURRENT-CONTEXT.md" | tr -d '[:space:]') lines"
fi

# --------------------------------------------------------------- routing mod
if ! command -v jq >/dev/null 2>&1; then
    say "routing-mod unknown: jq not found"
elif ! jq -e --arg want "$HOME/.claude/mods/subagent-routing" \
    '(.["env"]["CLAUDE_CODE_PLUGIN_DIRS"] // "") | split(":") | map(sub("^\\s+"; "") | sub("/?\\s*$"; ""))
   | any(. == $want or . == "~/.claude/mods/subagent-routing")' "$HOME/.claude/settings.json" >/dev/null 2>&1; then
    warn "routing mod not enabled: CLAUDE_CODE_PLUGIN_DIRS has no ~/.claude/mods/subagent-routing entry"
else
    missing=''
    for f in hooks/hooks.json hooks/register.ts; do
        [[ -f $HOME/.claude/mods/subagent-routing/$f ]] || { missing=$HOME/.claude/mods/subagent-routing/$f; break; }
    done
    if [[ -n $missing ]]; then
        warn "routing mod not installed: $missing"
    else
        say "routing-mod ok"
    fi
fi

# ------------------------------------------------------------- fleet members
M_NAME=() M_PATH=()
missing_lines=()
if ((have_members)); then
    recs=$(printf '%s' "$members_run" | to_records | dedupe_paths)
    while IFS=$'\t' read -r phys name path; do
        [[ -n $name ]] || continue
        if [[ -d $path ]]; then
            M_NAME+=("$name"); M_PATH+=("$path")
        else
            missing_lines+=("missing-on-disk $name $path")
        fi
    done <<<"$recs"
fi

# ----------------------------------------------------------------- own drift
dr=$("$GSD_DRIFT" "$top" 2>/dev/null)
dr_last=$(printf '%s\n' "$dr" | grep -E '^(drift=|NO-GSD|NO-GIT)' | tail -n 1)
case $dr_last in
    drift=*) say "drift $dr_last" ;;
    NO-GSD*) say "drift NO-GSD" ;;
    NO-GIT*) say "drift NO-GIT" ;;
    *) say "drift unknown" ;;
esac
while IFS= read -r line; do
    case $line in
        OFF-PROCESS*) warn "$(tidy 200 "$line")" ;;
        UNACCOUNTED*) say "  $(tidy 200 "$line")" ;;
    esac
done <<<"$dr"

[[ -x $GSD_DRIFT ]] || warn "drift unavailable: $(tidy 200 "$GSD_DRIFT") is not an executable file"
drift_parts='' drift_n=0 drift_unk=0 drift_nogsd=0
for ((i = 0; i < ${#M_NAME[@]}; i++)); do
    [[ ${M_PATH[i]} -ef $top ]] && continue
    drift_n=$((drift_n + 1))
    d=$("$GSD_DRIFT" "${M_PATH[i]}" 2>/dev/null)
    c=$(printf '%s\n' "$d" | sed -n 's/^drift=\([0-9][0-9]*\) .*/\1/p' | tail -n 1)
    if [[ -n $c ]]; then
        [[ $c == 0 ]] || drift_parts+="${drift_parts:+ }${M_NAME[i]}=$c"
    elif grep -q '^NO-GSD' <<<"$d"; then
        drift_nogsd=$((drift_nogsd + 1))
    else
        drift_unk=$((drift_unk + 1))
    fi
done
drift_extra=''
((drift_nogsd == 0)) || drift_extra+=", $drift_nogsd NO-GSD"
((drift_unk == 0)) || drift_extra+=", $drift_unk without an answer"
drift_extra=${drift_extra#, }
if [[ -n $drift_parts ]]; then
    say "drift-sisters $drift_parts (gsd-drift.sh ROOT for detail; dispatch it to her)${drift_extra:+ ($drift_extra)}"
elif ((drift_n > 0 && drift_unk == drift_n)); then
    warn "drift-sisters unknown across $drift_n (gsd-drift.sh gave no answer for any)"
else
    say "drift-sisters 0 across $drift_n${drift_extra:+ ($drift_extra)}"
fi

# -------------------------------------------------------------------- roster
R_FLAG=() R_TEXT=()
need=0
for ((i = 0; i < ${#M_NAME[@]}; i++)); do
    name=${M_NAME[i]} path=${M_PATH[i]}
    park_state "$path"
    flag=0
    [[ $PS_STATE == OK ]] || flag=1
    ans=$(timeout 15 "$BUS_WATCH" --check-live --bus "$FLEET_BUS" --agent "$name" --namespace "$path/" 2>/dev/null </dev/null | sed -n '1p')
    wfirst='' wbus='' wreaders='' wpark='' wdeaf='' wverbs=''
    read -r -a toks <<<"$ans"
    if ((${#toks[@]} > 0)); then
        wfirst=${toks[0]}
        for tok in "${toks[@]:1}"; do
            case $tok in
                bus=*) wbus=${tok#bus=} ;;
                readers=*) wreaders=${tok#readers=} ;;
                parked=*) wpark=${tok#parked=} ;;
                deaf=*) wdeaf=${tok#deaf=} ;;
                verbs=*) wverbs=${tok#verbs=} ;;
            esac
        done
    fi
    wtxt="watch=${wfirst:-unknown}"
    [[ -n $wbus ]] && wtxt+=" bus=$wbus"
    [[ -n $wreaders ]] && wtxt+=" readers=$wreaders"
    [[ -n $wpark ]] && wtxt+=" watch-parked=$wpark"
    [[ -n $wdeaf ]] && wtxt+=" deaf=$wdeaf"
    [[ -n $wverbs ]] && wtxt+=" verbs=$wverbs"
    case $wfirst in
        live) : ;;
        dead|stale) [[ $wpark == 1 ]] || { flag=1; wtxt+=" NOT-LIVE"; } ;;
        *) flag=1; wtxt+=" NO-ANSWER" ;;
    esac
    [[ -z $wdeaf ]] || { flag=1; wtxt+=" DEAF"; }
    [[ $wverbs != absent ]] || { flag=1; wtxt+=" NO-VERBS"; }
    if [[ -n $wbus && $wbus != "$FLEET_BUS" ]]; then flag=1; wtxt+=" WRONG-BUS"; fi
    ((flag)) && need=$((need + 1))
    R_FLAG+=("$flag")
    pdisp=$PS_PARKED
    [[ $pdisp == - || $pdisp =~ ^[0-9a-f]{7,40}$ ]] || pdisp='?'
    R_TEXT+=("$(printf '%-18s %-12s parked=%.12s live=%.12s %s' "$name" "$PS_STATE" "$pdisp" "$PS_LIVE" "$wtxt" | clean)")
done

if ((have_members)); then
    say "roster ${#M_NAME[@]} members ($need need attention)"
    for ((i = 0; i < ${#R_TEXT[@]}; i++)); do row "${R_FLAG[i]}" "${R_TEXT[i]}"; done
    ((list_ok)) || say "fleet-member.sh list $LEADER failed (exit $list_rc: $(tidy 160 "${list_err:-}")); disabled members unknown"
else
    warn "fleet: fleet-member.sh list $LEADER failed (exit $list_rc: $(tidy 160 "${list_err:-}"))"
fi
for ((i = 0; i < ${#missing_lines[@]}; i++)); do warn "$(tidy 300 "${missing_lines[i]}")"; done
[[ -z $disabled_names ]] || say "disabled $disabled_names"

# Worktree sisters.
for ((i = 0; i < ${#M_NAME[@]}; i++)); do
    [[ -d ${M_PATH[i]}/$PLAN/sisters ]] || continue
    registered=$(find "${M_PATH[i]}/$PLAN/sisters/" -mindepth 2 -maxdepth 2 -name WORKTREE 2>/dev/null | wc -l)
    ((registered > 0)) || continue
    wt_rc=0
    wt_out=$("$WORKTREE_STATUS" "${M_PATH[i]}" 2>/dev/null | clean; exit "${PIPESTATUS[0]}") || wt_rc=$?
    wt_seen=0
    while read -r sname sstate swt sbranch _ _ sleft; do
        [[ $sstate =~ ^(OK|MISMATCH|SCHEMA|NO-PARK-FILE|NO-WORKTREE)$ && $swt == worktree=* ]] || continue
        wt_seen=$((wt_seen + 1))
        f=1; [[ $sstate == OK ]] && f=0
        row "$f" "wt ${M_NAME[i]}/$(tidy 80 "$sname") $sstate $(tidy 120 "${sbranch:-branch=-}") $(tidy 40 "${sleft:-left=-}")"
    done <<<"$wt_out"
    if ((wt_rc >= 2 || wt_seen == 0)); then
        warn "wt ${M_NAME[i]}: worktree-sister-status.sh answered no sister line (exit $wt_rc); $registered registered"
    fi
done

# ----------------------------------------------------------- map and others
declare -A known_name=() known_phys=() map_this=() map_row=()
other_rows=0
if ((have_members)); then
    while IFS=$'\t' read -r phys name path; do
        [[ -n $name ]] || continue
        known_name[$name]=1; known_phys[$phys]=1
    done <<<"$(printf '%s' "$members_all" | to_records)"
fi
known_phys[$(phys_of "$top")]=1
if [[ -n $MAP ]]; then
    while IFS=$US read -r mname mroot mbus mcols; do
        [[ -n $mname ]] || continue
        mroot=${mroot/#\~\//$HOME/}
        [[ -z $mroot ]] || known_phys[$(phys_of "$mroot")]=1
        map_row[$mname]=$mroot
        if [[ $mcols == 4 && $mbus == "$FLEET_BUS" ]]; then
            map_this[$mname]=1
        else
            other_rows=$((other_rows + 1))
        fi
    done < <(awk -F'|' -v us="$US" '
# Only the first table under a "* Members" heading, as fleet-member.sh reads it.
!done && !inm {
    if ($0 ~ /^\*+[[:space:]]+Members([[:space:]]+:[^[:space:]]+:)?[[:space:]]*$/) inm = 1
    next
}
inm && /^\*/ { inm = 0; done = 1; next }
inm && /^[[:space:]]*\|/ {
    started = 1
    if ($0 !~ /^\| *=[A-Za-z0-9_-]+= *\|/) next
    gsub(us, "")
    n = $2; gsub(/[ =]/, "", n)
    r = $3; gsub(/^[ \t]+|[ \t]+$/, "", r)
    b = (NF >= 6) ? $5 : ""; gsub(/[ `=~]/, "", b)
    printf "%s%s%s%s%s%s%d\n", n, us, r, us, b, us, (NF >= 6) ? 4 : NF - 2
    next
}
inm && started { inm = 0; done = 1 }' "$MAP")
fi
if ((list_ok)); then
    mo=''
    for n in "${!map_this[@]}"; do
        [[ -n ${known_name[$n]:-} ]] || mo+="$n "
    done
    mo=$(printf '%s\n' "$mo" | tr ' ' '\n' | sed '/^$/d' | sort | tr '\n' ' ')
    [[ -z $mo ]] || warn "map-only ${mo% } (in the map for this bus, not in the config)"
fi

scan_roots=("$(dirname "$top")")
[[ -z ${LISP_WORKSPACE:-} ]] || scan_roots+=("$LISP_WORKSPACE")
[[ -z $LIST_DIR ]] || scan_roots+=("$LIST_DIR")
scan_recs=''
for sr in "${scan_roots[@]}"; do
    [[ -d $sr ]] || continue
    while IFS= read -r d; do
        [[ -n $d ]] || continue
        [[ -e $d/.git && -e $d/$PLAN/PARK.md ]] || continue
        scan_recs+="${d##*/}"$'\t'"$d"$'\n'
    done < <(find "$sr/" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort)
done
outside=0
while IFS=$'\t' read -r phys name path; do
    [[ -n $name ]] || continue
    [[ -n ${known_phys[$phys]:-} ]] || outside=$((outside + 1))
done <<<"$(printf '%s' "$scan_recs" | to_records | dedupe_paths)"
say "others $outside agent-bearing repos outside the config and the map, $other_rows map rows on another fleet (not findings)"

# -------------------------------------------------------------------- blocks
B_OPEN=0 B_CONF=0 B_CLEAR=0 B_UNCL=0 B_UNCL_Q=0 B_UNCL_TXT='' B_OPEN_LINES=''
# classify_file LABEL FILE QUIET: a file of a disabled or map-only member
# (QUIET 1) is named only when it is open or in conflict; its unclassified
# state is counted.
classify_file() {
    local label=$1 file=$2 quiet=${3:-0} kind a b c d shown=0
    local -a s_asks=()
    [[ -s $file ]] || return 0
    while IFS=$US read -r kind a b c d; do
        case $kind in
            S) s_asks+=("$a" "$b") ;;
            C)
                case $a in
                    clear|empty) B_CLEAR=$((B_CLEAR + 1)) ;;
                    unclassified)
                        if ((quiet)); then
                            B_UNCL_Q=$((B_UNCL_Q + 1))
                        else
                            B_UNCL=$((B_UNCL + 1))
                            B_UNCL_TXT+="${B_UNCL_TXT:+, }$label $file $b lines"
                        fi ;;
                    open)
                        B_OPEN=$((B_OPEN + c))
                        while ((shown < ${#s_asks[@]})); do
                            B_OPEN_LINES+="! OPEN $label: $(tidy 160 "${s_asks[shown]}")"$'\n'
                            B_OPEN_LINES+="!   $(tidy 160 "${s_asks[shown + 1]}")"$'\n'
                            shown=$((shown + 2))
                        done
                        ((c <= 2)) || B_OPEN_LINES+="!   (+$((c - 2)) more)"$'\n' ;;
                    conflict)
                        B_CONF=$((B_CONF + 1))
                        B_OPEN_LINES+="! blocks-conflict $label: head says \"$(tidy 60 "$d")\" but $c BLOCKED: stanzas carry no discharge line; owner should mark them"$'\n' ;;
                esac ;;
        esac
    done < <(block_awk "$DISCHARGE_WORDS" "$file")
}

# Every member of record: the roster's, then the disabled and excluded ones the
# config or the launcher names, then the map's members of this bus the config
# lacks. Each directory once.
BL_NAME=() BL_PATH=() BL_QUIET=()
declare -A bl_seen=()
add_block_root() { # NAME PATH QUIET
    local p
    [[ -d $2 ]] || return 0
    p=$(phys_of "$2")
    [[ -z ${bl_seen[$p]:-} ]] || return 0
    bl_seen[$p]=1
    BL_NAME+=("$1"); BL_PATH+=("$2"); BL_QUIET+=("$3")
}
for ((i = 0; i < ${#M_NAME[@]}; i++)); do add_block_root "${M_NAME[i]}" "${M_PATH[i]}" 0; done
if ((have_members)); then
    while IFS=$'\t' read -r _p bname bpath; do
        [[ -n $bname ]] || continue
        add_block_root "$bname(disabled)" "$bpath" 1
    done <<<"$(printf '%s' "$members_all" | to_records | dedupe_paths)"
fi
for n in "${!map_this[@]}"; do
    [[ -z ${known_name[$n]:-} && -n ${map_row[$n]:-} ]] && add_block_root "$n(map-only)" "${map_row[$n]}" 1
done
for ((i = 0; i < ${#BL_NAME[@]}; i++)); do
    classify_file "${BL_NAME[i]}" "${BL_PATH[i]}/$PLAN/BLOCKED.md" "${BL_QUIET[i]}"
    while IFS= read -r bf; do
        [[ -n $bf ]] || continue
        sname=${bf%/BLOCKED.md}; sname=${sname##*/}
        classify_file "${BL_NAME[i]}/$sname" "$bf" "${BL_QUIET[i]}"
    done < <(find "${BL_PATH[i]}/$PLAN/sisters/" -mindepth 2 -maxdepth 2 -name BLOCKED.md 2>/dev/null | sort)
done
paren="$B_CLEAR clear"
((B_UNCL == 0)) || paren+=", $B_UNCL unclassified: $B_UNCL_TXT"
((B_UNCL_Q == 0)) || paren+=", $B_UNCL_Q unclassified among disabled and map-only members"
if ((B_OPEN == 0 && B_CONF == 0)); then
    say "blocks 0 open ($paren)"
else
    conf_txt=''
    ((B_CONF == 0)) || conf_txt=", $B_CONF in conflict"
    warn "blocks $B_OPEN open$conf_txt ($paren)"
    printf '%s' "$B_OPEN_LINES" | clean
    attn=$((attn + B_OPEN + B_CONF))
fi

# --------------------------------------------------------------------- stall
if ((${#M_NAME[@]} > 0)); then
    roots=()
    for ((i = 0; i < ${#M_NAME[@]}; i++)); do
        [[ ${M_PATH[i]} -ef $top ]] || roots+=("${M_PATH[i]}")
    done
    stall_out='' stall_err=''
    stall_rc=0
    stall_errf=$(mktemp) || stall_errf=/dev/null
    trap '[[ $stall_errf == /dev/null ]] || rm -f "$stall_errf"' EXIT
    if ((${#roots[@]} > 0)); then
        stall_out=$(timeout 60 "$STALL_CHECK" "${roots[@]}" 2>"$stall_errf" </dev/null) || stall_rc=$?
        stall_err=$(sed -n '1p' "$stall_errf" 2>/dev/null)
    fi
    if ((stall_rc == 2 || stall_rc == 3 || stall_rc == 4 || stall_rc == 124 || stall_rc == 126 || stall_rc == 127)); then
        # Lines printed before the failure still count: a stall found is a finding.
        while read -r skind rest; do
            case $skind in
                STALLED|UNREADABLE|AMBIGUOUS) warn "stall $(tidy 200 "$skind $rest")" ;;
            esac
        done <<<"$stall_out"
        say "stall unavailable (exit $stall_rc: $(tidy 160 "${stall_err:-$(printf '%s\n' "$stall_out" | sed -n '1p')}"))"
    elif ((${#roots[@]} > 0)); then
        declare -A sc=()
        quiet=0
        while read -r skind rest; do
            case $skind in
                IDLE|RUNNING|NOFRAME|CHANGING|NOTAB) sc[$skind]=$(( ${sc[$skind]:-0} + 1 )); quiet=$((quiet + 1)) ;;
                STALLED|UNREADABLE|AMBIGUOUS) warn "stall $(tidy 200 "$skind $rest")" ;;
            esac
        done <<<"$stall_out"
        parts=''
        for s in IDLE RUNNING NOFRAME CHANGING NOTAB; do
            [[ -z ${sc[$s]:-} ]] || parts+="${parts:+, }$s ${sc[$s]}"
        done
        say "stall $quiet quiet${parts:+ ($parts)}"
    fi
fi

# ---------------------------------------------------------------------- host
host_out=$(timeout 20 "$BUS_WATCH" --host-status 2>/dev/null </dev/null)
if [[ -z $host_out ]]; then
    warn "host unavailable: no answer from $BUS_WATCH --host-status"
else
    hsvc='' hbeat='' hmem='' nbus=0 hex=()
    while read -r hk rest; do
        case $hk in
            service)
                read -r -a htoks <<<"$rest"
                for tok in "${htoks[@]}"; do
                    case $tok in
                        state=*) hsvc=${tok#state=} ;;
                        beat-age=*) hbeat=${tok#beat-age=} ;;
                    esac
                done ;;
            memory)
                read -r -a htoks <<<"$rest"
                for tok in "${htoks[@]}"; do
                    case $tok in state=*) hmem=${tok#state=} ;; esac
                done ;;
            bus)
                nbus=$((nbus + 1))
                read -r -a htoks <<<"$rest"
                bname=${htoks[0]:-?}
                for tok in "${htoks[@]:1}"; do
                    case $tok in
                        owner=host) : ;;
                        owner=*) hex+=("bus $bname $tok") ;;
                    esac
                done ;;
        esac
    done <<<"$host_out"
    if [[ $hsvc == not-installed ]]; then
        say "host not-installed"
    else
        [[ $hsvc == alive ]] || hex+=("service state=${hsvc:-unknown}")
        [[ -z $hmem || $hmem == ok ]] || hex+=("memory state=$hmem")
        if ((${#hex[@]} == 0)); then
            say "host alive buses=$nbus beat-age=${hbeat:--} memory=${hmem:-ok}"
        else
            for x in "${hex[@]}"; do warn "host $x"; done
        fi
    fi
fi

((attn == 0)) || exit 1
exit 0
