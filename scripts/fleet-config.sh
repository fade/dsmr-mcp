# shellcheck shell=bash
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Fleet config grammar, sourced by sisters.sh and the fleet membership
# scripts. Sets no options and prints nothing when sourced; never executed.
#
# A fleet config, LEADER.conf, is read as data one line at a time and never
# sourced:
#
#   - A # starts a comment that runs to the end of the line.
#   - A line "# member NAME" is a disabled member; the writers emit this form.
#     The older "#NAME" (one token, no space after the #) is still read when
#     NAME is a repository name, an absolute path, or a ~/ path, so a comment
#     such as #TODO reads as a disabled member of a repository that does not
#     exist: fleet-member.sh lists it as unresolvable-disabled, not as a member.
#     Prose comments carry a space after the #, as in "# Disabled:".
#   - A line holding one field is a member: a name under the workspace, an
#     absolute path, or a ~/ path.
#   - A line holding two fields whose first is one of these keys is a directive:
#       dir PATH         fleet directory: a name under the workspace, an
#                        absolute path, or a ~/ path (default: the workspace)
#       scan yes|no      also start every sister in dir (default no); yes
#                        needs a dir line
#       exclude NAME     leave NAME out of the scan; repeatable; needs scan yes
#       stagger MIN-MAX  seconds between session starts
#       bus TAG          the fleet's bus (default: the file name without .conf,
#                        which is the leader's name)
#       map PATH         the fleet's map file, an absolute or ~/ path
#       recall on|off    start each session with DSMR_RECALL=1, which turns on
#                        the subagent-routing mod's recall and identification
#                        hold (default off)
#       owner NAME       the GitHub account or organization that
#                        adopt-repo.sh github --fleet creates a member's
#                        repository under (default none, which leaves gh's own
#                        default, the account it is signed in to)
#     Each key except exclude appears at most once.
#   - Any other line holding more than one field is an error.
#
# fc_read checks the grammar only. Whether a member directory exists or is a
# sister is the caller's check.
#
# shellcheck disable=SC2034  # the FC_ results are read by the sourcing script

FC_KEYS=(dir scan exclude stagger bus map recall owner)

# fc_valid_owner VALUE: succeed when VALUE is a GitHub account or organization
# name: letters, digits, and hyphens, starting and ending with a letter or
# digit. This keeps a value from reaching gh as an option or a second path
# segment.
fc_valid_owner() {
    [[ $1 =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?$ ]]
}

# fc_is_key WORD: succeed when WORD is a directive key.
fc_is_key() {
    local k
    for k in "${FC_KEYS[@]}"; do
        [[ $1 == "$k" ]] && return 0
    done
    return 1
}

# fc_resolve_entry ENTRY WORKSPACE: print the absolute directory a member or
# dir entry names, trailing slashes dropped. On a malformed entry print the
# reason and return 1. Does not check that the directory exists.
fc_resolve_entry() {
    local entry=$1 ws=$2
    while [[ $entry == */ && $entry != / ]]; do entry=${entry%/}; done
    if [[ $entry == /* ]]; then
        printf '%s\n' "$entry"
    elif [[ $entry == \~/* ]]; then
        printf '%s\n' "$HOME/${entry:2}"
    elif [[ $entry != */* && $entry != \~* && $entry != . && $entry != .. ]]; then
        printf '%s\n' "$ws/$entry"
    else
        printf '%s: not a name, an absolute path, or a ~/ path\n' "$entry"
        return 1
    fi
}

# _fc_err LINE MESSAGE: print one config error to stderr. Called from fc_read,
# whose local file names the config.
_fc_err() {
    printf '%s: %s:%s: %s\n' "${FC_PROG:-fleet-config.sh}" "$file" "$1" "$2" >&2
}

# _fc_disabled_token TEXT: succeed and set _FC_DTOK to the member token when
# the trimmed comment line TEXT is a disabled member: "# member TOKEN" (the form
# the writers emit) or the older "#TOKEN" with TOKEN a repository name, an
# absolute path, or a ~/ path. A comment such as a rule of dashes is not a
# member.
_FC_DTOK=
_fc_disabled_token() {
    local re_new='^#[[:space:]]*member[[:space:]]+([^[:space:]#]+)$'
    local re_old='^#([A-Za-z0-9][A-Za-z0-9._-]*|/[^[:space:]#]+|~/[^[:space:]#]+)$'
    _FC_DTOK=
    if [[ $1 =~ $re_new ]] || [[ $1 =~ $re_old ]]; then
        _FC_DTOK=${BASH_REMATCH[1]}
        return 0
    fi
    return 1
}

# fc_read FILE WORKSPACE: parse FILE into the FC_ results.
#
#   FC_DIR             resolved fleet directory
#   FC_SCAN            1 for scan yes, else 0
#   FC_EXCLUDES        excluded names, in file order
#   FC_STAGGER         MIN-MAX, or empty
#   FC_BUS             bus tag
#   FC_MAP             map file with ~/ expanded, or empty
#   FC_RECALL          on or off
#   FC_OWNER           GitHub owner, or empty
#   FC_ENTRIES        active member entries, trailing slashes dropped
#   FC_ENTRY_LINES     line number of each entry
#   FC_DISABLED        disabled member tokens ("# member NAME" and #NAME lines)
#   FC_DISABLED_LINES  line number of each disabled token
#   FC_DIRECTIVE_COUNT number of directive lines
#
# On the first error print "FC_PROG: FILE:LINE: message" to stderr and return 1.
fc_read() {
    local file=$1 ws=$2
    local raw line text key value r lineno=0 first_exclude=0
    local -a fields
    local -A key_line=() exclude_line=()

    FC_DIR=$ws
    FC_SCAN=0
    FC_EXCLUDES=()
    FC_STAGGER=
    FC_BUS=${file##*/}
    FC_BUS=${FC_BUS%.conf}
    FC_MAP=
    FC_RECALL=off
    FC_OWNER=
    FC_ENTRIES=()
    FC_ENTRY_LINES=()
    FC_DISABLED=()
    FC_DISABLED_LINES=()
    FC_DIRECTIVE_COUNT=0

    if [[ ! -f $file || ! -r $file ]]; then
        printf '%s: %s: missing or unreadable\n' "${FC_PROG:-fleet-config.sh}" "$file" >&2
        return 1
    fi

    while IFS= read -r raw || [[ -n $raw ]]; do
        lineno=$((lineno + 1))
        raw=${raw%$'\r'}
        text=${raw#"${raw%%[![:space:]]*}"}
        text=${text%"${text##*[![:space:]]}"}
        if _fc_disabled_token "$text"; then
            FC_DISABLED+=("$_FC_DTOK")
            FC_DISABLED_LINES+=("$lineno")
            continue
        fi
        line=${raw%%#*}
        read -ra fields <<<"$line"
        ((${#fields[@]} > 0)) || continue
        if ((${#fields[@]} == 1)); then
            value=${fields[0]}
            while [[ $value == */ && $value != / ]]; do value=${value%/}; done
            FC_ENTRIES+=("$value")
            FC_ENTRY_LINES+=("$lineno")
            continue
        fi
        text=${line#"${line%%[![:space:]]*}"}
        text=${text%"${text##*[![:space:]]}"}
        key=${fields[0]}
        if ! fc_is_key "$key"; then
            _fc_err "$lineno" "more than one field: $text (a directive starts with one of: ${FC_KEYS[*]})"
            return 1
        fi
        if ((${#fields[@]} != 2)); then
            _fc_err "$lineno" "$key takes one value: $text"
            return 1
        fi
        value=${fields[1]}
        if [[ $key != exclude && -n ${key_line[$key]-} ]]; then
            _fc_err "$lineno" "second $key line; the first is line ${key_line[$key]}"
            return 1
        fi
        key_line[$key]=$lineno
        FC_DIRECTIVE_COUNT=$((FC_DIRECTIVE_COUNT + 1))
        case $key in
            dir)
                if ! r=$(fc_resolve_entry "$value" "$ws"); then
                    _fc_err "$lineno" "dir $r"
                    return 1
                fi
                FC_DIR=$r
                ;;
            scan)
                case $value in
                    yes) FC_SCAN=1 ;;
                    no) FC_SCAN=0 ;;
                    *) _fc_err "$lineno" "scan takes yes or no: $value"; return 1 ;;
                esac
                ;;
            exclude)
                if [[ $value == */* || $value == *,* || $value == \~* || $value == . || $value == .. ]]; then
                    _fc_err "$lineno" "exclude takes a repository name, not a path or a list: $value"
                    return 1
                fi
                if [[ -n ${exclude_line[$value]-} ]]; then
                    _fc_err "$lineno" "exclude $value: same as line ${exclude_line[$value]}"
                    return 1
                fi
                exclude_line[$value]=$lineno
                ((first_exclude)) || first_exclude=$lineno
                FC_EXCLUDES+=("$value")
                ;;
            stagger)
                if [[ ! $value =~ ^([0-9]+)-([0-9]+)$ ]] || ((10#${BASH_REMATCH[1]} > 10#${BASH_REMATCH[2]})); then
                    _fc_err "$lineno" "stagger takes MIN-MAX in whole seconds, minimum first, e.g. 3-10: $value"
                    return 1
                fi
                FC_STAGGER=$value
                ;;
            bus)
                if [[ ! $value =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
                    _fc_err "$lineno" "bus takes a name of letters, digits, dots, underscores, and hyphens: $value"
                    return 1
                fi
                FC_BUS=$value
                ;;
            map)
                if [[ $value == /* ]]; then
                    FC_MAP=$value
                elif [[ $value == \~/* ]]; then
                    FC_MAP=$HOME/${value:2}
                else
                    _fc_err "$lineno" "map takes an absolute or ~/ path: $value"
                    return 1
                fi
                ;;
            recall)
                case $value in
                    on|off) FC_RECALL=$value ;;
                    *) _fc_err "$lineno" "recall takes on or off: $value"; return 1 ;;
                esac
                ;;
            owner)
                if ! fc_valid_owner "$value"; then
                    _fc_err "$lineno" "owner takes a GitHub account or organization name of letters, digits, and hyphens: $value"
                    return 1
                fi
                FC_OWNER=$value
                ;;
        esac
    done <"$file"

    if ((FC_SCAN)) && [[ -z ${key_line[dir]-} ]]; then
        _fc_err "${key_line[scan]}" "scan yes needs a dir line naming the directory to scan"
        return 1
    fi
    if ((!FC_SCAN && first_exclude)); then
        _fc_err "$first_exclude" "exclude needs scan yes: without a scan there is nothing to exclude from"
        return 1
    fi
    return 0
}

# Writers. Every edit of a config or map file takes the file's lock, keeps a
# backup under the state directory, validates the new text, and replaces the
# file with one rename. Nothing edits a file in place.

# Temporary files not yet installed or removed; a caller's EXIT trap removes
# them.
FC_TMPS=()

# fc_state_dir: print the directory holding backups and locks.
fc_state_dir() {
    printf '%s\n' "${XDG_STATE_HOME:-$HOME/.local/state}/dsmr-mcp/fleet-backups"
}

# fc_lock FILE: take an exclusive lock for FILE, waiting up to 10 seconds. The
# lock file sits in the state directory so no file appears beside FILE. Hold
# one lock at a time; fc_unlock releases it.
fc_lock() {
    local dir
    dir=$(fc_state_dir)
    mkdir -p -- "$dir" || return 1
    exec {FC_LOCK_FD}>"$dir/.${1##*/}.lock" || return 1
    if ! flock -w 10 "$FC_LOCK_FD"; then
        printf '%s: %s: another edit holds the lock; wait and retry\n' "${FC_PROG:-fleet-config.sh}" "$1" >&2
        exec {FC_LOCK_FD}>&-
        return 1
    fi
}

# fc_unlock: release the lock fc_lock took.
fc_unlock() {
    exec {FC_LOCK_FD}>&-
}

# fc_backup FILE: copy FILE into the state directory as BASENAME.UTC-STAMP and
# print the copy's path. A second backup in the same second takes a suffix.
fc_backup() {
    local file=$1 dir dest stamp n=0
    dir=$(fc_state_dir)
    mkdir -p -- "$dir" || return 1
    stamp=$(date -u +%Y%m%dT%H%M%SZ)
    dest=$dir/${file##*/}.$stamp
    while [[ -e $dest ]]; do
        n=$((n + 1))
        dest=$dir/${file##*/}.$stamp.$n
    done
    cp -p -- "$file" "$dest" || return 1
    printf '%s\n' "$dest"
}

# _fc_shape_ok SOURCE TMP SHRINK: succeed when TMP is empty or ends in a
# newline and holds at least as many lines as SOURCE less SHRINK. A short or
# truncated write fails this even when the grammar still parses.
_fc_shape_ok() {
    local src_n tmp_n
    src_n=$(grep -c '' -- "$1") || src_n=0
    tmp_n=$(grep -c '' -- "$2") || tmp_n=0
    ((tmp_n >= src_n - $3)) || return 1
    [[ ! -s $2 ]] || [[ -z $(tail -c 1 -- "$2" | tr -d '\n') ]]
}

# fc_write_lines TMP LINE...: write each LINE and a newline to TMP; fail on any
# write error. No lines leaves TMP empty.
fc_write_lines() {
    local tmp=$1
    shift
    if (($#)); then
        printf '%s\n' "$@" >"$tmp" || return 1
    else
        : >"$tmp" || return 1
    fi
}

# fc_replace FILE TMP VALIDATOR [SHRINK]: with FILE's lock held, check TMP by
# running VALIDATOR TMP and by its shape (it may lose at most SHRINK lines of
# FILE, default 1), back FILE up, and rename TMP over FILE. TMP is removed when
# a check fails. FC_BACKUP names the backup.
fc_replace() {
    local file=$1 tmp=$2 validator=$3 shrink=${4:-1} real
    if ! _fc_shape_ok "$file" "$tmp" "$shrink"; then
        printf '%s: %s: the edited text is truncated or short a line; the file is unchanged\n' "${FC_PROG:-fleet-config.sh}" "$file" >&2
        rm -f -- "$tmp"
        return 1
    fi
    if ! "$validator" "$tmp"; then
        printf '%s: %s: the edited text does not parse; the file is unchanged\n' "${FC_PROG:-fleet-config.sh}" "$file" >&2
        rm -f -- "$tmp"
        return 1
    fi
    if ! FC_BACKUP=$(fc_backup "$file"); then
        printf '%s: %s: cannot write a backup under %s; the file is unchanged\n' "${FC_PROG:-fleet-config.sh}" "$file" "$(fc_state_dir)" >&2
        rm -f -- "$tmp"
        return 1
    fi
    # Replace the file a symlink points at, so the link survives.
    real=$(readlink -f -- "$file") || real=$file
    chmod --reference="$real" -- "$tmp" 2>/dev/null || chmod 644 -- "$tmp"
    mv -f -- "$tmp" "$real"
}

# fc_track PATH: have the caller's EXIT trap remove PATH.
fc_track() {
    FC_TMPS+=("$1")
}

# fc_mktmp FILE: create a temporary file beside FILE and set FC_TMP to its
# path. Called directly, never in a command substitution, so FC_TMPS records it.
fc_mktmp() {
    local real
    real=$(readlink -f -- "$1") || return 1
    FC_TMP=$(mktemp "${real%/*}/.${real##*/}.XXXXXX") || return 1
    FC_TMPS+=("$FC_TMP")
}

# Workspace the config validator resolves against.
FC_VALIDATE_WS=

# _fc_validate_config FILE: succeed when fc_read accepts FILE.
_fc_validate_config() {
    (fc_read "$1" "$FC_VALIDATE_WS") >/dev/null
}

# _fc_classify LINE WORKSPACE TARGET: set _FC_KIND to active or disabled and
# _FC_TOKEN to the member token when LINE names the directory TARGET, else
# leave _FC_KIND empty.
_fc_classify() {
    local raw=${1%$'\r'} ws=$2 target=$3 text line tok kind r
    local -a fields
    _FC_KIND=
    _FC_TOKEN=
    text=${raw#"${raw%%[![:space:]]*}"}
    text=${text%"${text##*[![:space:]]}"}
    if _fc_disabled_token "$text"; then
        tok=$_FC_DTOK
        kind=disabled
    else
        line=${raw%%#*}
        read -ra fields <<<"$line"
        ((${#fields[@]} == 1)) || return 0
        tok=${fields[0]}
        kind=active
    fi
    while [[ $tok == */ && $tok != / ]]; do tok=${tok%/}; done
    r=$(fc_resolve_entry "$tok" "$ws") || return 0
    [[ $(readlink -m -- "$r") == "$target" ]] || return 0
    _FC_KIND=$kind
    _FC_TOKEN=$tok
}

# fc_member_state FILE WORKSPACE ENTRY: set FC_STATE to active, disabled, or
# absent, by whether FILE holds a member line, a disabled-member line ("# member
# NAME" or #NAME), or neither that resolves to the directory ENTRY names. Reads
# without the lock.
fc_member_state() {
    local file=$1 ws=$2 entry=$3 target line found_disabled=0
    target=$(fc_resolve_entry "$entry" "$ws") || {
        printf '%s: %s\n' "${FC_PROG:-fleet-config.sh}" "$target" >&2
        return 1
    }
    target=$(readlink -m -- "$target")
    FC_STATE=absent
    while IFS= read -r line || [[ -n $line ]]; do
        _fc_classify "$line" "$ws" "$target"
        if [[ $_FC_KIND == active ]]; then
            FC_STATE=active
            return 0
        fi
        [[ $_FC_KIND == disabled ]] && found_disabled=1
    done <"$file"
    if ((found_disabled)); then FC_STATE=disabled; fi
    return 0
}

# fc_set_member_state FILE WORKSPACE ENTRY STATE: make FILE say STATE (active,
# disabled, or absent) about the member ENTRY names. A disabled line becomes
# an active one and back with its own token; an absent member is appended as
# ENTRY. Sets FC_RESULT to STATE, or to "already STATE" when the file needed
# no change and was not touched. Disabling a directory the file does not name
# fails.
fc_set_member_state() {
    local file=$1 ws=$2 entry=$3 state=$4 target tmp rc=0
    case $state in
        active|disabled|absent) ;;
        *) printf '%s: not a member state: %s\n' "${FC_PROG:-fleet-config.sh}" "$state" >&2; return 2 ;;
    esac
    target=$(fc_resolve_entry "$entry" "$ws") || {
        printf '%s: %s\n' "${FC_PROG:-fleet-config.sh}" "$target" >&2
        return 1
    }
    target=$(readlink -m -- "$target")
    FC_VALIDATE_WS=$ws
    fc_lock "$file" || return 1
    _fc_set_member_locked "$file" "$ws" "$entry" "$state" "$target" || rc=$?
    fc_unlock
    return "$rc"
}

# _fc_set_member_locked FILE WORKSPACE ENTRY STATE TARGET: the edit, with the
# lock held.
_fc_set_member_locked() {
    local file=$1 ws=$2 entry=$3 state=$4 target=$5
    local line tmp seen_active=0 seen_disabled=0 changed=0 dropped=0
    local -a lines out
    mapfile -t lines <"$file"
    out=()
    for line in "${lines[@]}"; do
        _fc_classify "$line" "$ws" "$target"
        case $_FC_KIND in
            active)
                seen_active=1
                case $state in
                    disabled) out+=("# member $_FC_TOKEN"); changed=1 ;;
                    absent) changed=1; dropped=$((dropped + 1)) ;;
                    *) out+=("$line") ;;
                esac
                ;;
            disabled)
                seen_disabled=1
                case $state in
                    active) out+=("$_FC_TOKEN"); changed=1 ;;
                    absent) changed=1; dropped=$((dropped + 1)) ;;
                    *) out+=("$line") ;;
                esac
                ;;
            *) out+=("$line") ;;
        esac
    done
    case $state in
        active)
            if ((seen_active)); then
                changed=0
            elif ((!seen_disabled)); then
                out+=("$entry")
                changed=1
            fi
            ;;
        disabled)
            if ((!seen_active)); then
                if ((!seen_disabled)); then
                    printf '%s: %s: no line names %s\n' "${FC_PROG:-fleet-config.sh}" "$file" "$entry" >&2
                    return 1
                fi
                changed=0
            fi
            ;;
    esac
    if ((!changed)); then
        FC_RESULT="already $state"
        return 0
    fi
    fc_mktmp "$file" || return 1
    tmp=$FC_TMP
    if ! fc_write_lines "$tmp" ${out[@]+"${out[@]}"}; then
        printf '%s: %s: cannot write the edited copy; the file is unchanged\n' "${FC_PROG:-fleet-config.sh}" "$file" >&2
        rm -f -- "$tmp"
        return 1
    fi
    fc_replace "$file" "$tmp" _fc_validate_config "$((dropped > 1 ? dropped : 1))" || return 1
    FC_RESULT=$state
}

# fc_add_exclude FILE WORKSPACE NAME [ENTRY]: append an "exclude NAME" directive
# so the fleet's scan leaves the repository NAME out. With ENTRY (the token
# that resolves to her directory) it appends "# member ENTRY" in the same write,
# so she stays a disabled member of record. Sets FC_RESULT to excluded, or to
# "already excluded" when the file names NAME and was not touched. Fails when
# the file does not scan: exclude needs scan yes.
fc_add_exclude() {
    local file=$1 ws=$2 name=$3 entry=${4:-} rc=0
    FC_VALIDATE_WS=$ws
    fc_lock "$file" || return 1
    _fc_add_exclude_locked "$file" "$name" "$entry" || rc=$?
    fc_unlock
    return "$rc"
}

_fc_add_exclude_locked() {
    local file=$1 name=$2 entry=${3:-} x tmp
    local -a lines
    fc_read "$file" "$FC_VALIDATE_WS" || return 1
    ((FC_SCAN)) || {
        printf '%s: %s: the fleet does not scan, so there is nothing to exclude from\n' "${FC_PROG:-fleet-config.sh}" "$file" >&2
        return 1
    }
    for x in "${FC_EXCLUDES[@]}"; do
        if [[ $x == "$name" ]]; then
            FC_RESULT="already excluded"
            return 0
        fi
    done
    mapfile -t lines <"$file"
    lines+=("exclude $name")
    # The exclude line alone names a repository the fleet skips, not a member;
    # the disabled-member line is the record that she was one. A second one is
    # never written beside a line that already names her.
    if [[ -n $entry ]] && ! _fc_names_disabled "$file" "$FC_VALIDATE_WS" "$entry"; then
        lines+=("# member $entry")
    fi
    fc_mktmp "$file" || return 1
    tmp=$FC_TMP
    if ! fc_write_lines "$tmp" "${lines[@]}"; then
        printf '%s: %s: cannot write the edited copy; the file is unchanged\n' "${FC_PROG:-fleet-config.sh}" "$file" >&2
        rm -f -- "$tmp"
        return 1
    fi
    fc_replace "$file" "$tmp" _fc_validate_config 0 || return 1
    FC_RESULT=excluded
}

# _fc_names_disabled FILE WORKSPACE ENTRY: succeed when FILE holds a disabled
# member line that resolves to the directory ENTRY names. Sets no FC_ result.
_fc_names_disabled() {
    local file=$1 ws=$2 entry=$3 target line
    target=$(fc_resolve_entry "$entry" "$ws") || return 1
    target=$(readlink -m -- "$target")
    while IFS= read -r line || [[ -n $line ]]; do
        _fc_classify "$line" "$ws" "$target"
        [[ $_FC_KIND != disabled ]] || return 0
    done <"$file"
    return 1
}

# fc_remove_exclude FILE WORKSPACE NAME ENTRY: delete the "exclude NAME" line
# and every disabled-member line that resolves to the directory ENTRY names, in
# one write, so the scan starts her again. Sets FC_RESULT to removed, or to
# "already absent" when the file held neither and was not touched.
fc_remove_exclude() {
    local file=$1 ws=$2 name=$3 entry=$4 rc=0
    FC_VALIDATE_WS=$ws
    fc_lock "$file" || return 1
    _fc_remove_exclude_locked "$file" "$ws" "$name" "$entry" || rc=$?
    fc_unlock
    return "$rc"
}

_fc_remove_exclude_locked() {
    local file=$1 ws=$2 name=$3 entry=$4 target raw line dropped=0 tmp
    local -a lines out fields
    target=$(fc_resolve_entry "$entry" "$ws") || {
        printf '%s: %s\n' "${FC_PROG:-fleet-config.sh}" "$target" >&2
        return 1
    }
    target=$(readlink -m -- "$target")
    mapfile -t lines <"$file"
    out=()
    for raw in "${lines[@]}"; do
        _fc_classify "$raw" "$ws" "$target"
        if [[ $_FC_KIND == disabled ]]; then
            dropped=$((dropped + 1))
            continue
        fi
        line=${raw%%#*}
        read -ra fields <<<"$line"
        if ((${#fields[@]} == 2)) && [[ ${fields[0]} == exclude && ${fields[1]} == "$name" ]]; then
            dropped=$((dropped + 1))
            continue
        fi
        out+=("$raw")
    done
    if ((!dropped)); then
        FC_RESULT="already absent"
        return 0
    fi
    fc_mktmp "$file" || return 1
    tmp=$FC_TMP
    if ! fc_write_lines "$tmp" ${out[@]+"${out[@]}"}; then
        printf '%s: %s: cannot write the edited copy; the file is unchanged\n' "${FC_PROG:-fleet-config.sh}" "$file" >&2
        rm -f -- "$tmp"
        return 1
    fi
    fc_replace "$file" "$tmp" _fc_validate_config "$dropped" || return 1
    FC_RESULT=removed
}
