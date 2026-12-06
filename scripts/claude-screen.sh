# shellcheck shell=bash
#
# Claude Code screen classification, sourced by restart-session-in-place.sh
# and sister-stall-check.sh. Sets no options and prints nothing when sourced.
# Glyphs are matched as bytes: the caller exports LC_ALL=C.
#
# shellcheck disable=SC2034  # CLAUDE_SCREEN_CODE and CLAUDE_SCREEN_WHY are read by the caller

PROMPT_GLYPH=$'\xe2\x9d\xaf'
RULE_CH=$'\xe2\x94\x80'
ELLIPSIS=$'\xe2\x80\xa6'
NBSP=$'\xc2\xa0'

# Remove terminal escape sequences from stdin.
strip_ansi() {
    sed -E 's/\x1b\[[0-9;:?]*[A-Za-z]//g; s/\x1b\][^\x07\x1b]*(\x07|\x1b\\)//g'
}

# Remove escape sequences from stdin and drop text rendered dim (SGR 2): Claude
# Code paints its suggested next prompt that way, and it is not typed input.
visible_text() {
    awk '
    { s = $0; out = ""; dim = 0
      while (s != "") {
        if (match(s, /^\033\[[0-9;:]*m/)) {
            seq = substr(s, 3, RLENGTH - 3); s = substr(s, RLENGTH + 1)
            n = split(seq, p, ";")
            if (seq == "") dim = 0
            for (k = 1; k <= n; k++) {
                v = p[k]
                if (v ~ /:/) continue
                if (v == 38 || v == 48 || v == 58) { k += (p[k + 1] == 5) ? 2 : 4; continue }
                if (v == "" || v == 0 || v == 22) dim = 0
                else if (v == 2) dim = 1
            }
        } else if (match(s, /^\033\[[0-9;:?]*[A-Za-z]/)) {
            s = substr(s, RLENGTH + 1)
        } else if (match(s, /^\033\][^\007\033]*(\007|\033\\)/)) {
            s = substr(s, RLENGTH + 1)
        } else {
            if (!dim) out = out substr(s, 1, 1)
            s = substr(s, 2)
        }
      }
      print out }'
}

CLAUDE_SCREEN_CODE=""
CLAUDE_SCREEN_WHY=""

# claude_screen_classify RAW: succeed when RAW, the text of one
# `kitten @ get-text --ansi` read, shows Claude Code's own idle prompt: a rule
# line, one prompt line holding nothing but dim suggestion text, a rule line,
# and nothing below them but the two status lines. A bare prompt glyph with no
# such frame is a shell, and a panel below the frame means agents or tasks are
# in flight. Anything doubtful is not idle. Sets CLAUDE_SCREEN_CODE to one of:
#   idle     the idle prompt
#   noframe  no Claude Code prompt frame
#   turn     a turn is running
#   agents   background agents are running
#   panel    a task or agent panel is open
#   typed    the prompt holds typed input
# and CLAUDE_SCREEN_WHY to the reason for any code but idle.
claude_screen_classify() {
    local raw=$1 i j a b nb=0 line
    local -a rl=() pl=() rules=() ctx=()
    CLAUDE_SCREEN_CODE="" CLAUDE_SCREEN_WHY=""
    mapfile -t rl <<<"$raw"
    mapfile -t pl < <(strip_ansi <<<"$raw")
    for ((i = 0; i < ${#pl[@]}; i++)); do
        [[ ${pl[i]} =~ ^[[:space:]]*(${RULE_CH}){10,}[[:space:]]*$ ]] && rules+=("$i")
    done
    if ((${#rules[@]} < 2)); then
        CLAUDE_SCREEN_CODE=noframe CLAUDE_SCREEN_WHY="no Claude Code prompt frame on screen"
        return 1
    fi
    a=${rules[-2]} b=${rules[-1]}
    if ((b - a != 2)) || [[ ! ${pl[a + 1]} =~ ^[[:space:]]*${PROMPT_GLYPH} ]]; then
        CLAUDE_SCREEN_CODE=noframe CLAUDE_SCREEN_WHY="no Claude Code prompt frame on screen"
        return 1
    fi
    # The twelve non-blank lines above the frame, nearest first.
    for ((j = a - 1; j >= 0 && ${#ctx[@]} < 12; j--)); do
        [[ -n ${pl[j]//[[:space:]]/} ]] && ctx+=("${pl[j]}")
    done
    # A running turn draws a spinner line: a glyph, a word ending in an
    # ellipsis, then a parenthesized timer. A todo list can sit between it and
    # the frame, and a spinner-shaped line in the conversation reads as turn too.
    for line in "${ctx[@]}"; do
        if [[ $line =~ ^[[:space:]]*[^[:space:][:alnum:]]{1,4}[[:space:]]+[^\(\)]+${ELLIPSIS}[[:space:]]+\( ]]; then
            CLAUDE_SCREEN_CODE=turn CLAUDE_SCREEN_WHY="a turn is running"
            return 1
        fi
    done
    if ((${#ctx[@]})) && [[ ${ctx[0]} =~ Waiting\ for\ [0-9]+\ background\ agent ]]; then
        CLAUDE_SCREEN_CODE=agents CLAUDE_SCREEN_WHY="background agents are running"
        return 1
    fi
    for line in "${pl[@]:b+1}"; do
        [[ -n ${line//[[:space:]]/} ]] && nb=$((nb + 1))
    done
    if ((nb > 2)); then
        CLAUDE_SCREEN_CODE=panel CLAUDE_SCREEN_WHY="a task or agent panel is open"
        return 1
    fi
    line=$(visible_text <<<"${rl[a + 1]}")
    line=${line#*"$PROMPT_GLYPH"}
    line=${line//"$NBSP"/}
    line=${line//[[:space:]]/}
    if [[ -n $line ]]; then
        CLAUDE_SCREEN_CODE=typed CLAUDE_SCREEN_WHY="the prompt holds typed input"
        return 1
    fi
    CLAUDE_SCREEN_CODE=idle
    return 0
}

# jq: a foreground process is the claude session when argv[0] is claude, or when
# it is script(1) wrapping claude (optionally under "direnv exec DIR"). An
# argument that merely says "claude" (vim claude) does not count.
# shellcheck disable=SC2016  # jq program text; $ is not a shell expansion
JQ_CLAUDE='
def base: split("/") | map(select(length > 0)) | last // "";
def nz: if . == "" then "-" else . end;
def isclaude:
  (.cmdline // []) as $c
  | ($c[0] // "" | base) as $a0
  | if $a0 == "claude" then true
    elif $a0 == "script" then
      (($c | index("--")) as $d
       | if $d == null then false
         else ($c[$d + 1:]) as $r
           | (if ($r[0] // "" | base) == "direnv" and ($r[1] // "") == "exec" then $r[3:] else $r end)
           | ((.[0] // "") | base) == "claude"
         end)
    else false end;
'
