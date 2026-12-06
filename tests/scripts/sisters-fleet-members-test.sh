#!/usr/bin/env bash
#
# Checks that the dsmr-mcp case of scripts/sisters.sh names the same members in
# --extra (read by the launcher) and in MEMBERS (read by the host check). A real
# run grants direnv consent only to MEMBERS entries, and the launcher refuses
# the whole fleet when an --extra repo lacks it. Reads the live
# file and runs two controls that must report a difference.
#
# Usage: bash tests/scripts/sisters-fleet-members-test.sh [FILE]
set -u
file=${1:-$(dirname "${BASH_SOURCE[0]}")/../../scripts/sisters.sh}
die() { echo "sisters-fleet-members-test: $*" >&2; exit 1; }
body=$(awk '$0 == "        ;;" {f=0} f; $0 == "    dsmr-mcp)" {f=1}' "$file")
[ -n "$body" ] || die "no dsmr-mcp case in $file"
a=$(grep -E '^[[:space:]]*args=\(' <<<"$body"); m=$(grep -E '^[[:space:]]*MEMBERS=\(' <<<"$body")
[ "$(grep -c . <<<"$a")" = 1 ] && [ "$(grep -c . <<<"$m")" = 1 ] || die "need one args= and one MEMBERS= line"
args=() MEMBERS=() extra=()
eval "$a"; eval "$m"
for ((i = 0; i < ${#args[@]}; i++)); do [ "${args[i]}" = --extra ] && IFS=, read -ra extra <<<"${args[i+1]}"; done
[ "${#extra[@]}" -gt 0 ] && [ "${#MEMBERS[@]}" -gt 0 ] || die "empty --extra or MEMBERS"
differ() { diff <(printf '%s\n' "$1" | sort) <(printf '%s\n' "$2" | sort) >/dev/null; [ $? = 1 ]; }
e=$(printf '%s\n' "${extra[@]}"); mm=$(printf '%s\n' "${MEMBERS[@]}")
differ "$e" "$mm" && { diff <(sort <<<"$e") <(sort <<<"$mm"); die "--extra and MEMBERS differ"; }
differ "$e" "$(printf '%s\n' "${MEMBERS[@]:1}")" || die "control did not fail: MEMBERS short"
differ "$(printf '%s\n' "${extra[@]:1}")" "$mm" || die "control did not fail: --extra short"
echo "ok: dsmr-mcp --extra and MEMBERS name the same ${#MEMBERS[@]} repositories"
