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
#   - A line holding only #NAME (one token, no space after the #) is a disabled
#     member. Prose comments carry a space after the #, as in "# Disabled:".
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
#     Each key except exclude appears at most once.
#   - Any other line holding more than one field is an error.
#
# fc_read checks the grammar only. Whether a member directory exists or is a
# sister is the caller's check.
#
# shellcheck disable=SC2034  # the FC_ results are read by the sourcing script

FC_KEYS=(dir scan exclude stagger bus map)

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

# fc_read FILE WORKSPACE: parse FILE into the FC_ results.
#
#   FC_DIR             resolved fleet directory
#   FC_SCAN            1 for scan yes, else 0
#   FC_EXCLUDES        excluded names, in file order
#   FC_STAGGER         MIN-MAX, or empty
#   FC_BUS             bus tag
#   FC_MAP             map file with ~/ expanded, or empty
#   FC_ENTRIES         active member entries, trailing slashes dropped
#   FC_ENTRY_LINES     line number of each entry
#   FC_DISABLED        disabled member tokens (#NAME lines)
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
        if [[ $text =~ ^#([^[:space:]#]+)$ ]]; then
            FC_DISABLED+=("${BASH_REMATCH[1]}")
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
                    _fc_err "$lineno" "stagger wants MIN-MAX in whole seconds, minimum first, e.g. 3-10: $value"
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
