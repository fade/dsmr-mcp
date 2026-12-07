#!/usr/bin/env bash
# Record the answers of `direnv exec DIR printenv DSMR_BUS_AGENT` and of
# `direnv status` run in DIR, for the states fleet-member.sh tells apart, into
# the directory named by $1.
#
#   tests/scripts/fixtures/direnv/capture.sh tests/scripts/fixtures/direnv
#
# Output: NAME.out (stdout), NAME.err (stderr), NAME.rc (exit status) of the
# exec, and NAME.status (the status text), for allowed-set, allowed-unset,
# blocked, failed-long, failed-noeol, and denied; and none.status, the status
# in a directory with no .envrc. The scratch directory in the paths on stderr
# and in the status is replaced by @DIR@ for the repository and @SCRATCH@ for
# the rest.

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
unset DIRENV_LOG_FORMAT DSMR_BUS_AGENT DIRENV_DIFF DIRENV_DIR DIRENV_FILE DIRENV_WATCHES
mkdir -p -- "$XDG_DATA_HOME" "$XDG_CONFIG_HOME" "$scratch/set" "$scratch/unset" "$scratch/blocked" "$scratch/long" "$scratch/denied" "$scratch/noeol"
printf 'export DSMR_BUS_AGENT=captured-agent\n' >"$scratch/set/.envrc"
printf 'export FOO=1\n' >"$scratch/unset/.envrc"
printf 'export DSMR_BUS_AGENT=blocked-agent\n' >"$scratch/blocked/.envrc"
# An allowed .envrc that logs more than 3000 bytes to stderr and then fails:
# direnv's own error line comes last.
cat >"$scratch/long/.envrc" <<'RC'
export DSMR_BUS_AGENT=long-agent
for i in $(seq 60); do echo "building dependency $i of 60 ..................." >&2; done
exit 1
RC
printf 'export DSMR_BUS_AGENT=denied-agent\n' >"$scratch/denied/.envrc"
# An allowed .envrc whose last stderr output has no newline before it fails:
# direnv's error line lands mid-line.
cat >"$scratch/noeol/.envrc" <<'RC'
export DSMR_BUS_AGENT=noeol-agent
printf 'fetching 100%%' >&2
exit 1
RC
direnv allow "$scratch/noeol"
direnv allow "$scratch/set"
direnv allow "$scratch/unset"
direnv allow "$scratch/long"
direnv deny "$scratch/denied"

capture() {
    local dir=$1 name=$2 rc=0
    direnv exec "$scratch/$dir" printenv DSMR_BUS_AGENT >"$out/$name.out" 2>"$out/$name.err.raw" || rc=$?
    printf '%s\n' "$rc" >"$out/$name.rc"
    sed "s|$scratch/$dir|@DIR@|g" "$out/$name.err.raw" >"$out/$name.err"
    rm -f -- "$out/$name.err.raw"
    (cd -- "$scratch/$dir" && direnv status) | sed -e "s|$scratch/$dir|@DIR@|g" -e "s|$scratch|@SCRATCH@|g" >"$out/$name.status"
}
capture set allowed-set
capture unset allowed-unset
capture blocked blocked
capture long failed-long
capture denied denied
capture noeol failed-noeol
mkdir -p -- "$scratch/none"
(cd -- "$scratch/none" && direnv status) | sed -e "s|$scratch/none|@DIR@|g" -e "s|$scratch|@SCRATCH@|g" >"$out/none.status"
