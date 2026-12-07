#!/usr/bin/env bash
# Record the answers of `direnv exec DIR printenv DSMR_BUS_AGENT` for the three
# states fleet-member.sh tells apart, into the directory named by $1.
#
#   tests/scripts/fixtures/direnv/capture.sh tests/scripts/fixtures/direnv
#
# Output: NAME.out (stdout), NAME.err (stderr), NAME.rc (exit status), for
# allowed-set, allowed-unset, and blocked. The scratch directory in the paths
# on stderr is replaced by @DIR@.

set -euo pipefail

out=${1:?usage: capture.sh OUTDIR}
mkdir -p -- "$out"
out=$(cd -- "$out" && pwd -P)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/direnv-capture.XXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
scratch=$(cd -- "$scratch" && pwd -P)

# A private allow list and configuration: the operator's direnv state is never
# read or changed.
export XDG_DATA_HOME=$scratch/data XDG_CONFIG_HOME=$scratch/conf
unset DIRENV_LOG_FORMAT DSMR_BUS_AGENT
mkdir -p -- "$XDG_DATA_HOME" "$XDG_CONFIG_HOME" "$scratch/set" "$scratch/unset" "$scratch/blocked"
printf 'export DSMR_BUS_AGENT=captured-agent\n' >"$scratch/set/.envrc"
printf 'export FOO=1\n' >"$scratch/unset/.envrc"
printf 'export DSMR_BUS_AGENT=blocked-agent\n' >"$scratch/blocked/.envrc"
direnv allow "$scratch/set"
direnv allow "$scratch/unset"

capture() {
    local dir=$1 name=$2 rc=0
    direnv exec "$scratch/$dir" printenv DSMR_BUS_AGENT >"$out/$name.out" 2>"$out/$name.err.raw" || rc=$?
    printf '%s\n' "$rc" >"$out/$name.rc"
    sed "s|$scratch/$dir|@DIR@|g" "$out/$name.err.raw" >"$out/$name.err"
    rm -f -- "$out/$name.err.raw"
}
capture set allowed-set
capture unset allowed-unset
capture blocked blocked
