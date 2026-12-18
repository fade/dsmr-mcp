#!/usr/bin/env bash
#
# Out of band test of scripts/adopt-repo.sh, run by `make test-adopt-repo`.
#
# git, sbcl, and gsd-tools run for real in scratch repositories under a scratch
# HOME, XDG_CACHE_HOME, and git configuration, so no real planning bucket, hook
# directory, or config is written. The exclude report's core is a stub that
# replays the report recorded from the real entry (see the SOURCE file beside
# the fixture); it records its own argv and environment.
#
# Usage: tests/scripts/adopt-repo-test.sh

set -uo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
SCRIPT=${ADOPT_SCRIPT:-$REPO_ROOT/scripts/adopt-repo.sh}
REPORT_FIXTURE=$REPO_ROOT/tests/exclude/fixtures/exclude-record/report.out
PLAN=.planning
# Captured before HOME is replaced.
GSD_TOOLS=$HOME/.claude/gsd-core/bin/gsd-tools.cjs
ORIG_HOME=$HOME
# Count of trust backups in the original HOME; only the names are listed, no config is read.
count_orig_backups() { find "$ORIG_HOME" -maxdepth 1 -name '.claude.json.bak-adopt-*' | wc -l; }
BACKUPS_BEFORE=$(count_orig_backups)
REAL_SBCL=$(command -v sbcl || true)

# Isolation: no DSMR_ setting or git configuration from the calling shell.
for v in $(env | sed -n 's/^\(DSMR_[A-Za-z0-9_]*\)=.*/\1/p'); do unset "$v"; done
unset CL_SOURCE_REGISTRY GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
WORK=$(mktemp -d "${TMPDIR:-/tmp}/adopt-repo-test.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
WORK=$(cd "$WORK" && pwd -P)
export HOME=$WORK/home XDG_CACHE_HOME=$WORK/cache XDG_STATE_HOME=$WORK/state XDG_CONFIG_HOME=$WORK/config
export XDG_DATA_HOME=$WORK/data
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=$WORK/gitconfig
mkdir -p "$HOME" "$WORK/repos"
cat >"$GIT_CONFIG_GLOBAL" <<'EOF'
[user]
	name = Fixture
	email = fixture@example.invalid
[init]
	defaultBranch = main
[commit]
	gpgsign = false
EOF
# shellcheck source=../../scripts/planning-bucket.sh
source "$REPO_ROOT/scripts/planning-bucket.sh"

PASSED=0
FAILED=0
ok()   { printf '  ok    %s\n' "$1"; PASSED=$((PASSED + 1)); return 0; }
bad()  { printf '  FAIL  %s\n        %s\n' "$1" "${2:-}"; FAILED=$((FAILED + 1)); return 0; }
skip() { printf '  SKIP  %s\n' "$1"; return 0; }
note() { printf '\n%s\n' "$1"; }

# if/else rather than `cond && ok || bad`, which would also report the failure
# branch whenever the success branch returns non-zero.
try() {
    local label=$1 detail=$2
    shift 2
    if "$@"; then ok "$label"; else bad "$label" "$detail"; fi
}

OUT=$WORK/out
ERR=$WORK/err
RC=0
# run CMD...: capture stdout in $OUT, stderr in $ERR, status in $RC.
ALLOUT=$WORK/allout
: >"$ALLOUT"
run() { "$@" >"$OUT" 2>"$ERR"; RC=$?; cat "$OUT" "$ERR" >>"$ALLOUT"; }
adopt() { run "$SCRIPT" "$@"; }
has() { grep -qF -- "$2" "$1"; }
lacks() { ! grep -qF -- "$2" "$1"; }
# has_all FILE STRING...: FILE holds every STRING.
has_all() {
    local f=$1 s
    shift
    for s in "$@"; do has "$f" "$s" || return 1; done
}
# rc_has STATUS FILE STRING...: the last run exited STATUS and FILE holds every STRING.
rc_has() {
    local want=$1 f=$2
    shift 2
    [[ $RC -eq $want ]] && has_all "$f" "$@"
}
report() { printf '        rc=%s out: %s err: %s\n' "$RC" "$(tr '\n' '|' <"$OUT")" "$(tr '\n' '|' <"$ERR")"; }

# mkrepo NAME DISPOSITION [noignore]: a scratch repository with one commit, an
# .envrc recording DISPOSITION (none when empty), and, unless told otherwise,
# the planning link and .envrc in its exclude file.
mkrepo() {
    local d=$WORK/repos/$1
    mkdir -p "$d"
    git -C "$d" init -q
    printf 'x\n' >"$d/file"
    git -C "$d" add file
    git -C "$d" commit -qm init
    if [[ -n $2 ]]; then printf 'export DSMR_PROJECT_DISPOSITION=%s\n' "$2" >"$d/.envrc"; fi
    if [[ ${3:-ignore} == ignore ]]; then printf '%s\n.envrc\n' "$PLAN" >>"$d/.git/info/exclude"; fi
    printf '%s\n' "$d"
}

note "disposition"
R=$(mkrepo nodisp "")
for sub in check link gsd hooks prove-load lists; do
    adopt "$sub" --repo "$R"
    try "$sub refuses a repository with no recorded disposition" "$(report)" \
        rc_has 1 "$ERR" "no disposition recorded" "project-doctor"
done
R=$(mkrepo baddisp "mine")
adopt check --repo "$R"
try "an unrecognized disposition is refused" "$(report)" test "$RC" -eq 1
printf '# comment\nexport DSMR_PROJECT_DISPOSITION="forked"\n' >"$R/.envrc"
adopt check --repo "$R"
try "a quoted recorded value is read" "$(report)" has "$OUT" "disposition forked"
# shellcheck disable=SC2016  # the planted line must stay unexpanded
printf '%s\n' 'echo ran > "$HOME/sourced"' 'export DSMR_PROJECT_DISPOSITION=ours' >"$R/.envrc"
adopt check --repo "$R"
try "the .envrc is read as text and never sourced" "$(report)" test ! -e "$HOME/sourced"

note "link"
R=$(mkrepo noignore ours noignore)
cp "$R/.git/info/exclude" "$WORK/exclude.before"
BUCKET=$(hook_planning_dir "$R")
adopt link --repo "$R"
try "link refuses when the planning link is not ignored" "$(report)" test "$RC" -eq 1
try "the refusal created no link" "" test ! -e "$R/$PLAN" -a ! -L "$R/$PLAN"
try "the refusal created no bucket directory" "$BUCKET" test ! -e "$BUCKET"
try "the refusal left the exclude file unchanged" "" cmp -s "$WORK/exclude.before" "$R/.git/info/exclude"
printf '%s\n' "$PLAN" >>"$R/.git/info/exclude"
adopt link --repo "$R"
try "link refuses when .envrc is not ignored" "$(report)" rc_has 1 "$ERR" ".envrc"
try "that refusal created no bucket directory" "$BUCKET" test ! -e "$BUCKET"

R=$(mkrepo tracked ours)
mkdir -p "$R/$PLAN"
printf 'kept\n' >"$R/$PLAN/note"
git -C "$R" add -f -- "$PLAN/note"
adopt link --repo "$R"
try "link refuses a planning directory git tracks" "$(report)" rc_has 1 "$ERR" "tracks"
try "the tracked directory is untouched" "" has "$R/$PLAN/note" kept

R=$(mkrepo realdir ours)
mkdir -p "$R/$PLAN"
printf 'kept\n' >"$R/$PLAN/note"
adopt link --repo "$R"
try "link refuses a real planning directory" "$(report)" rc_has 1 "$ERR" "real directory"
try "the real directory is untouched" "" has "$R/$PLAN/note" kept

R=$(mkrepo wrongtarget ours)
mkdir -p "$WORK/elsewhere"
ln -s "$WORK/elsewhere" "$R/$PLAN"
adopt link --repo "$R"
try "link refuses a link to another target" "$(report)" test "$RC" -eq 1
try "the other link is untouched" "" test "$(readlink "$R/$PLAN")" = "$WORK/elsewhere"

R=$(mkrepo fresh ours)
BUCKET=$(hook_planning_dir "$R")
adopt link --repo "$R"
try "link succeeds in an ignoring repository" "$(report)" test "$RC" -eq 0
try "the link names the computed bucket" "$(readlink "$R/$PLAN")" test "$(readlink "$R/$PLAN")" = "$BUCKET"
try "the bucket lies under the scratch cache" "$BUCKET" test "${BUCKET#"$XDG_CACHE_HOME"/opencode/projects/}" != "$BUCKET"
try "the bucket directory exists" "$BUCKET" test -d "$BUCKET"
adopt link --repo "$R"
try "link twice reports already linked" "$(report)" rc_has 0 "$OUT" "already linked"
try "the second link leaves the target alone" "" test "$(readlink "$R/$PLAN")" = "$BUCKET"

note "gsd"
R=$(mkrepo gsdearly ours)
adopt gsd --repo "$R"
try "gsd before link refuses" "$(report)" rc_has 1 "$ERR" "link"
if [[ -r $GSD_TOOLS ]] && command -v node >/dev/null; then
    export DSMR_GSD_TOOLS=$GSD_TOOLS
    R=$(mkrepo gsdok ours)
    adopt link --repo "$R"
    adopt gsd --repo "$R"
    try "gsd after link reports healthy" "$(report)" rc_has 0 "$OUT" "gsd healthy"
    HEALTH=$(cd "$R" && node "$GSD_TOOLS" validate health 2>/dev/null)
    try "gsd-tools' own health answer is healthy" "$HEALTH" \
        grep -q '"status": "healthy"' <<<"$HEALTH"
    BUCKET=$(hook_planning_dir "$R")
    for f in PROJECT.md ROADMAP.md REQUIREMENTS.md STATE.md config.json; do
        try "the bucket holds $f" "$BUCKET" test -s "$BUCKET/$f"
    done
    adopt gsd --repo "$R"
    try "gsd run twice stays healthy" "$(report)" rc_has 0 "$OUT" "kept"

    for d in ours forked contributing; do
        R=$(mkrepo "disp-$d" "$d")
        adopt link --repo "$R" && adopt gsd --repo "$R"
        BUCKET=$(hook_planning_dir "$R")
        try "PROJECT.md records the $d disposition" "$(grep -n Disposition "$BUCKET/PROJECT.md")" \
            grep -qxF "Disposition: $d (DSMR_PROJECT_DISPOSITION in .envrc)" "$BUCKET/PROJECT.md"
        for other in ours forked contributing; do
            [[ $other == "$d" ]] && continue
            try "the $d PROJECT.md names no other disposition ($other)" "" lacks "$BUCKET/PROJECT.md" "$other"
        done
    done

    R=$(mkrepo keepstate ours)
    adopt link --repo "$R"
    BUCKET=$(hook_planning_dir "$R")
    printf -- '---\ngsd_state_version: "1.0"\nstatus: planning\n---\n\nHand-written marker line.\n' >"$BUCKET/STATE.md"
    cp "$BUCKET/STATE.md" "$WORK/state.before"
    adopt gsd --repo "$R"
    try "gsd keeps an existing STATE.md byte-identical" "$(report)" cmp -s "$WORK/state.before" "$BUCKET/STATE.md"
    try "gsd still reports healthy around a kept file" "$(report)" rc_has 0 "$OUT" "gsd healthy"
    unset DSMR_GSD_TOOLS
else
    skip "gsd cases: no gsd-tools at $GSD_TOOLS, or no node"
fi
R=$(mkrepo notools ours)
adopt link --repo "$R"
DSMR_GSD_TOOLS=$WORK/absent-tools.cjs adopt gsd --repo "$R"
try "gsd without gsd-tools exits 3 naming the places looked" "$(report)" \
    rc_has 3 "$ERR" "absent-tools.cjs" ".claude/gsd-core/bin/gsd-tools.cjs"

note "check"
R=$(mkrepo checked ours)
adopt check --repo "$R"
try "check prints the disposition line" "$(report)" has "$OUT" "disposition ours"
try "check prints the ignore lines" "$(report)" has_all "$OUT" "ignored $PLAN yes" "ignored .envrc yes"
try "check prints a missing planning link" "$(report)" has "$OUT" "planning missing"
try "check prints gsd absent" "$(report)" has "$OUT" "gsd absent"
try "check prints each hook missing" "$(report)" has_all "$OUT" "hooks commit-msg missing" "hooks pre-commit missing"
try "check prints head and origin" "$(report)" has_all "$OUT" "head yes" "origin no"
adopt link --repo "$R"
adopt check --repo "$R"
try "check prints a linked planning directory" "$(report)" has "$OUT" "planning link"
R2=$(mkrepo checked-noignore ours noignore)
adopt check --repo "$R2"
try "check prints not ignored" "$(report)" has_all "$OUT" "ignored $PLAN no" "ignored .envrc no"

note "hooks"
R=$(mkrepo hooksfresh ours)
adopt hooks --repo "$R"
try "hooks runs on a fresh repository" "$(report)" test "$RC" -eq 0
for h in dsmr-workproduct-lint.sh dsmr-shell-lint.sh commit-msg pre-commit; do
    try "hooks installs $h executable" "" test -x "$R/.git/hooks/$h"
    try "hooks installs $h identical to the shared one" "" cmp -s "$REPO_ROOT/scripts/githooks/$h" "$R/.git/hooks/$h"
done
adopt hooks --repo "$R"
try "hooks run twice leaves the same state" "$(report)" test "$RC" -eq 0
adopt check --repo "$R"
try "check reports each hook installed" "$(report)" \
    has_all "$OUT" "hooks dsmr-workproduct-lint.sh installed" "hooks dsmr-shell-lint.sh installed" \
                   "hooks commit-msg installed" "hooks pre-commit installed"

R=$(mkrepo hookskept ours)
printf '#!/bin/sh\nexit 0\n# local variant\n' >"$R/.git/hooks/pre-commit"
chmod 755 "$R/.git/hooks/pre-commit"
cp "$R/.git/hooks/pre-commit" "$WORK/pre-commit.before"
adopt hooks --repo "$R"
try "hooks keeps a different pre-commit and says so" "$(report)" \
    rc_has 0 "$OUT" "kept pre-commit (differs from the shared one)"
try "the planted pre-commit is byte-identical" "" cmp -s "$WORK/pre-commit.before" "$R/.git/hooks/pre-commit"
for h in dsmr-workproduct-lint.sh dsmr-shell-lint.sh commit-msg; do
    try "hooks still installs $h beside a kept pre-commit" "" cmp -s "$REPO_ROOT/scripts/githooks/$h" "$R/.git/hooks/$h"
done
adopt check --repo "$R"
try "check reports the kept pre-commit as differing" "$(report)" has "$OUT" "hooks pre-commit differs"

note "prove-load"
if [[ -n $REAL_SBCL ]]; then
    export DSMR_PROVE_LOAD_TIMEOUT=240
    # A scratch system: one .asd, one source file defining a package.
    mksystem() {
        local dir=$1 name=$2 marker=${3:-}
        mkdir -p "$dir"
        printf '(asdf:defsystem "%s" :components ((:file "%s")))\n' "$name" "$name" >"$dir/$name.asd"
        printf '(defpackage #:%s (:use #:cl))\n(in-package #:%s)\n%s\n' "$name" "$name" \
            "${marker:+(format t \"$marker~%\")}" >"$dir/$name.lisp"
    }
    R=$(mkrepo loadok ours)
    mksystem "$R" provesys
    adopt prove-load --repo "$R"
    try "prove-load exits 0 on a loadable system" "$(report)" rc_has 0 "$OUT" "loaded provesys from $R"
    printf '        recorded passing run: %s\n' "$(tr '\n' ' ' <"$OUT")"

    R=$(mkrepo loadbroken ours)
    mksystem "$R" provesys
    printf '(asdf:defsystem "provesys" :components ((:file "provesys"))\n' >"$R/provesys.asd"
    adopt prove-load --repo "$R"
    try "prove-load exits non-zero on a broken .asd" "$(report)" test "$RC" -ne 0
    try "the broken load names the failure" "$(report)" has "$ERR" "provesys"

    R=$(mkrepo loadfail ours)
    mksystem "$R" provesys
    printf '(error "planted load failure")\n' >>"$R/provesys.lisp"
    adopt prove-load --repo "$R"
    try "prove-load exits non-zero when the load signals" "$(report)" rc_has 1 "$ERR" "planted load failure"

    # A same-named decoy reachable through the inherited configuration. Its
    # load prints a marker.
    mksystem "$WORK/decoy/provesys" provesys DECOY-MARKER
    R=$(mkrepo loadprec ours)
    mksystem "$R" provesys
    CL_SOURCE_REGISTRY="$WORK/decoy//" adopt prove-load --repo "$R"
    try "the repository wins over a decoy in the inherited registry" "$(report)" rc_has 0 "$OUT" "loaded provesys from $R"
    try "the decoy's marker never printed" "$(report)" lacks "$OUT" DECOY-MARKER
    # Control: without the repository first, the same registry loads the decoy.
    CL_SOURCE_REGISTRY="$WORK/decoy//" "$REAL_SBCL" --noinform --non-interactive --no-userinit --no-sysinit \
        --eval '(require :asdf)' --eval '(asdf:load-system "provesys")' >"$OUT" 2>"$ERR"
    RC=$?
    try "control: the decoy prints its marker when it is the only source" "$(report)" has "$OUT" DECOY-MARKER

    R=$(mkrepo loadelsewhere ours)
    mksystem "$R" other
    CL_SOURCE_REGISTRY="$WORK/decoy//" adopt prove-load --repo "$R" --system provesys
    try "a system loaded from outside the repository exits 4" "$(report)" rc_has 4 "$ERR" "$WORK/decoy"

    R=$(mkrepo loadmany ours)
    mksystem "$R" one
    mksystem "$R" two
    adopt prove-load --repo "$R"
    try "prove-load refuses several .asd files and names them" "$(report)" rc_has 1 "$ERR" "one.asd" "two.asd"
    adopt prove-load --repo "$R" --system one
    try "--system chooses among them" "$(report)" rc_has 0 "$OUT" "loaded one from $R"

    R=$(mkrepo 'quo"te' ours)
    mksystem "$R" provesys
    adopt prove-load --repo "$R"
    try "a repository path holding a quote is refused" "$(report)" rc_has 1 "$ERR" "double quote"
    unset DSMR_PROVE_LOAD_TIMEOUT
else
    skip "prove-load cases: no sbcl on PATH"
fi

note "lists"
# The stub stands in for sbcl with the release core. It records its argv and the
# compare environment, copies the files that environment names, and replays the
# report recorded from the real entry (tests/exclude/fixtures/exclude-record).
STUB=$WORK/stub/sbcl
mkdir -p "$WORK/stub"
cat >"$STUB" <<'EOF'
#!/usr/bin/env bash
log=$STUB_LOG
printf '%s\n' "$@" >"$log.argv"
printf '%s\n' "${DSMR_EXCLUDE_COMPARE-unset}" >"$log.compare"
n=0
IFS=: read -r -a files <<<"${DSMR_EXCLUDE_COMPARE:-}"
for f in "${files[@]}"; do
    n=$((n + 1))
    cp -- "$f" "$log.file$n"
done
case ${STUB_STATUS:-0} in
    0) cat -- "$STUB_REPORT" ;;
    *) printf '%s\n' "$STUB_MESSAGE" >&2 ;;
esac
exit "${STUB_STATUS:-0}"
EOF
chmod 755 "$STUB"
printf 'global-one/\nglobal-two\n' >"$WORK/global-excludes"
git config --global core.excludesFile "$WORK/global-excludes"
printf 'module.exports = { AI_PATTERNS: ["hook-alpha/", "hook-beta.md"] };\n' >"$WORK/hook-module.js"
export STUB_LOG=$WORK/stublog STUB_REPORT=$REPORT_FIXTURE
export SBCL=$STUB DSMR_CORE=$WORK/fake.core DSMR_GIT_EXCLUSION_JS=$WORK/hook-module.js
R=$(mkrepo listsrepo ours)
adopt lists --repo "$R"
try "lists exits 0 on the recorded report" "$(report)" test "$RC" -eq 0
try "lists output equals the recorded report byte for byte" "" cmp -s "$REPORT_FIXTURE" "$OUT"
try "the entry was given the core" "$(cat "$STUB_LOG.argv" 2>&1)" has_all "$STUB_LOG.argv" "--core" "$WORK/fake.core"
try "the entry is exclude-record-main" "" has "$STUB_LOG.argv" "exclude-record-main"
try "the entry runs without user or system init" "" has_all "$STUB_LOG.argv" "--no-userinit" "--no-sysinit"
try "DSMR_EXCLUDE_COMPARE names the global excludes file first" "$(cat "$STUB_LOG.compare")" \
    test "$(cut -d: -f1 "$STUB_LOG.compare")" = "$WORK/global-excludes"
try "DSMR_EXCLUDE_COMPARE names a second file" "$(cat "$STUB_LOG.compare")" \
    test "$(awk -F: '{print NF}' "$STUB_LOG.compare")" -eq 2
try "the global excludes file reached the entry intact" "" cmp -s "$WORK/global-excludes" "$STUB_LOG.file1"
try "the session hook patterns reached the entry one per line" "$(cat "$STUB_LOG.file2" 2>&1)" \
    test "$(cat "$STUB_LOG.file2")" = "$(printf 'hook-alpha/\nhook-beta.md')"
try "the hook pattern file is removed afterwards" "" \
    test ! -e "$(cut -d: -f2 "$STUB_LOG.compare")"

STUB_STATUS=2 STUB_MESSAGE="section missing: planted" adopt lists --repo "$R"
try "an entry status of 2 is the script's 2 with the message" "$(report)" rc_has 2 "$ERR" "section missing: planted"
STUB_STATUS=3 STUB_MESSAGE="stub says none" adopt lists --repo "$R"
try "an entry status of 3 is the script's 3 naming the record variable" "$(report)" rc_has 3 "$ERR" "DSMR_EXCLUDE_RECORD"
STUB_STATUS=9 STUB_MESSAGE="stub crash" adopt lists --repo "$R"
try "any other entry status is a failure" "$(report)" rc_has 1 "$ERR" "exited 9"

DSMR_GIT_EXCLUSION_JS=$WORK/absent.js adopt lists --repo "$R"
try "an absent hook module is skipped with a note" "$(report)" rc_has 0 "$ERR" "absent.js"
try "then only the global excludes file is compared" "$(cat "$STUB_LOG.compare")" \
    test "$(cat "$STUB_LOG.compare")" = "$WORK/global-excludes"
git config --global --unset core.excludesFile
adopt lists --repo "$R"
try "with no global excludes file the hook list alone is compared" "$(cat "$STUB_LOG.compare")" \
    test "$(awk -F: '{print NF}' "$STUB_LOG.compare")" -eq 1
unset SBCL DSMR_CORE DSMR_GIT_EXCLUSION_JS STUB_LOG STUB_REPORT

note "trust"
# Every trust case runs against a scratch config under the scratch HOME. The
# project entries are built from the key names recorded from a real trusted
# entry (tests/scripts/fixtures/claude-trust/SOURCE); the values are
# placeholders. The sentinel stands for a secret that must never be printed.
KEYS=$REPO_ROOT/tests/scripts/fixtures/claude-trust/project-entry-keys.txt
SENTINEL=TOKEN-SENTINEL
REAL_JQ=$(command -v jq || true)
if [[ -z $REAL_JQ ]]; then
    skip "trust cases: no jq on PATH"
else
    # mkconfig FILE [REPO]: two other project entries, secret-bearing blocks, other
    # top-level keys, and (when REPO is given) its entry with the flag false.
    mkconfig() {
        mkdir -p "$(dirname -- "$1")"
        (
            umask 077
            jq -n --rawfile keys "$KEYS" --arg s "$SENTINEL" --arg other "$WORK/repos/other-project" --arg repo "${2:-}" '
                ($keys | split("\n") | map(select(length > 0))) as $names
                | ($names | map({(.): "recorded"}) | add) as $base
                | {numStartups: 7, theme: "dark", mcpServers: {svc: {env: {API_TOKEN: $s}}},
                   projects: ({($other): ($base + {hasTrustDialogAccepted: true, mcpServers: {svc: {env: {API_TOKEN: $s}}}}),
                               "/scratch/untrusted": ($base + {hasTrustDialogAccepted: false})}
                              + (if $repo == "" then {} else {($repo): ($base + {hasTrustDialogAccepted: false})} end))}' >"$1"
        )
    }
    mode_of() { stat -c %a -- "$1"; }
    backups_of() { find "$(dirname -- "$1")" -maxdepth 1 -name "${1##*/}.bak-adopt-*"; }
    # outside_same A B KEY: the documents agree outside KEY's entry.
    outside_same() {
        [[ $(jq -S --arg k "$3" 'del(.projects[$k])' "$1") == "$(jq -S --arg k "$3" 'del(.projects[$k])' "$2")" ]]
    }
    entry_rest_same() {
        [[ $(jq -S --arg k "$3" '.projects[$k] | del(.hasTrustDialogAccepted)' "$1") == "$(jq -S --arg k "$3" '.projects[$k] | del(.hasTrustDialogAccepted)' "$2")" ]]
    }
    flag_of() { jq -r --arg k "$2" '.projects[$k].hasTrustDialogAccepted' "$1"; }

    R=$(mkrepo trustours ours)
    CFG=$WORK/cfg-ours/.claude.json
    mkconfig "$CFG" "$R"
    cp -- "$CFG" "$WORK/cfg-ours.before"
    adopt trust --repo "$R" --claude-config "$CFG"
    try "trust exits 0 and reports the key set" "$(report)" rc_has 0 "$OUT" "trust $R set"
    try "the flag is true afterwards" "$(flag_of "$CFG" "$R")" test "$(flag_of "$CFG" "$R")" = true
    try "everything outside the repository's entry is unchanged" "" outside_same "$WORK/cfg-ours.before" "$CFG" "$R"
    try "the entry's other keys are unchanged" "" entry_rest_same "$WORK/cfg-ours.before" "$CFG" "$R"
    try "the other trusted entry is still trusted" "" \
        test "$(flag_of "$CFG" "$WORK/repos/other-project")" = true
    try "the untrusted entry is still untrusted" "" test "$(flag_of "$CFG" /scratch/untrusted)" = false
    try "one backup exists" "$(backups_of "$CFG")" test "$(backups_of "$CFG" | wc -l)" -eq 1
    BAK=$(backups_of "$CFG" | head -n 1)
    try "the backup is mode 600" "$(mode_of "$BAK")" test "$(mode_of "$BAK")" = 600
    try "the backup holds the original bytes" "" cmp -s "$WORK/cfg-ours.before" "$BAK"
    try "the config stays mode 600" "$(mode_of "$CFG")" test "$(mode_of "$CFG")" = 600
    try "no temporary file is left beside the config" "" \
        test "$(find "$(dirname -- "$CFG")" -maxdepth 1 -name '.claude.json.adopt-*' | wc -l)" -eq 0
    adopt trust --repo "$R" --claude-config "$CFG"
    try "a second run reports already trusted" "$(report)" rc_has 0 "$OUT" "already trusted"
    try "the second run wrote no new backup" "" test "$(backups_of "$CFG" | wc -l)" -eq 1
    adopt check --repo "$R" --claude-config "$CFG"
    try "check reports trust yes" "$(report)" has "$OUT" "trust yes"

    R=$(mkrepo trustforked forked)
    CFG=$WORK/cfg-forked/.claude.json
    mkconfig "$CFG"
    cp -- "$CFG" "$WORK/cfg-forked.before"
    adopt check --repo "$R" --claude-config "$CFG"
    try "check reports trust no for an absent entry" "$(report)" has "$OUT" "trust no"
    adopt trust --repo "$R" --claude-config "$CFG"
    try "trust creates the entry for a forked repository" "$(report)" rc_has 0 "$OUT" "trust $R set"
    try "the created entry holds the flag true" "" test "$(flag_of "$CFG" "$R")" = true
    try "the document outside the new entry is unchanged" "" outside_same "$WORK/cfg-forked.before" "$CFG" "$R"

    R=$(mkrepo trustcontrib contributing)
    CFG=$WORK/cfg-contrib/.claude.json
    mkconfig "$CFG" "$R"
    cp -- "$CFG" "$WORK/cfg-contrib.before"
    adopt trust --repo "$R" --claude-config "$CFG"
    try "trust refuses a contributing repository" "$(report)" rc_has 1 "$ERR" "contributing"
    try "the config is byte-identical after the refusal" "" cmp -s "$WORK/cfg-contrib.before" "$CFG"
    try "the refusal wrote no backup" "" test "$(backups_of "$CFG" | wc -l)" -eq 0
    adopt check --repo "$R" --claude-config "$CFG"
    try "check reports trust no for the contributing repository" "$(report)" has "$OUT" "trust no"

    R=$(mkrepo trustnofile ours)
    adopt trust --repo "$R" --claude-config "$WORK/absent/.claude.json"
    try "trust refuses a config that does not exist" "$(report)" rc_has 1 "$ERR" "no Claude Code config"
    adopt check --repo "$R" --claude-config "$WORK/absent/.claude.json"
    try "check reports trust unknown with no config" "$(report)" has "$OUT" "trust unknown"
    mkdir -p "$WORK/cfg-bad"
    printf '{ not json %s\n' "$SENTINEL" >"$WORK/cfg-bad/.claude.json"
    adopt trust --repo "$R" --claude-config "$WORK/cfg-bad/.claude.json"
    try "trust refuses an unparsable config" "$(report)" rc_has 1 "$ERR" "valid JSON"

    # A jq wrapper changes the config once, right after the build, as a running
    # session rewriting it would.
    R=$(mkrepo trustrace ours)
    CFG=$WORK/cfg-race/.claude.json
    mkconfig "$CFG" "$R"
    mkdir -p "$WORK/wrap"
    cat >"$WORK/wrap/jq" <<'EOF'
#!/usr/bin/env bash
"$WRAP_REAL_JQ" "$@"
rc=$?
if [[ $* == *'hasTrustDialogAccepted: true'* ]]; then
    echo build >>"$WRAP_LOG"
    if [[ ! -e $WRAP_FLAG ]]; then
        : >"$WRAP_FLAG"
        umask 077
        "$WRAP_REAL_JQ" '. + {concurrentChange: "kept"}' "$WRAP_TARGET" >"$WRAP_TARGET.new" && mv -f "$WRAP_TARGET.new" "$WRAP_TARGET"
    fi
fi
exit "$rc"
EOF
    chmod 755 "$WORK/wrap/jq"
    export WRAP_REAL_JQ=$REAL_JQ WRAP_LOG=$WORK/wrap.log WRAP_FLAG=$WORK/wrap.flag WRAP_TARGET=$CFG
    : >"$WRAP_LOG"
    rm -f "$WRAP_FLAG"
    PATH=$WORK/wrap:$PATH adopt trust --repo "$R" --claude-config "$CFG"
    try "trust succeeds after a concurrent change" "$(report)" rc_has 0 "$OUT" "trust $R set"
    try "the rewrite was built twice (one retry)" "$(cat "$WRAP_LOG")" test "$(wc -l <"$WRAP_LOG")" -eq 2
    try "the concurrent change survived (no lost update)" "" \
        test "$(jq -r '.concurrentChange' "$CFG")" = kept
    try "the flag is true after the retry" "" test "$(flag_of "$CFG" "$R")" = true
    try "the config stays mode 600 after the retry" "$(mode_of "$CFG")" test "$(mode_of "$CFG")" = 600
    unset WRAP_REAL_JQ WRAP_LOG WRAP_FLAG WRAP_TARGET

    # A chmod wrapper changes the config once, in the window between the last
    # identity check and the rename: the first chmod --reference of the run.
    R=$(mkrepo trustwindow ours)
    CFG=$WORK/cfg-window/.claude.json
    mkconfig "$CFG" "$R"
    mkdir -p "$WORK/wrapc"
    cat >"$WORK/wrapc/chmod" <<'EOF'
#!/usr/bin/env bash
if [[ $1 == --reference=* && ! -e $WRAPC_FLAG ]]; then
    : >"$WRAPC_FLAG"
    "$WRAPC_REAL_JQ" '. + {lateChange: "kept"}' "$WRAPC_TARGET" >"$WRAPC_TARGET.new" && mv -f "$WRAPC_TARGET.new" "$WRAPC_TARGET"
fi
exec /usr/bin/chmod "$@"
EOF
    chmod 755 "$WORK/wrapc/chmod"
    export WRAPC_REAL_JQ=$REAL_JQ WRAPC_FLAG=$WORK/wrapc.flag WRAPC_TARGET=$CFG
    rm -f "$WRAPC_FLAG"
    PATH=$WORK/wrapc:$PATH adopt trust --repo "$R" --claude-config "$CFG"
    try "trust succeeds after a change just before the rename" "$(report)" rc_has 0 "$OUT" "trust $R set"
    try "the late change survived (no lost update)" "" test "$(jq -r '.lateChange' "$CFG")" = kept
    try "the flag is true after the retry" "" test "$(flag_of "$CFG" "$R")" = true
    unset WRAPC_REAL_JQ WRAPC_FLAG WRAPC_TARGET

    # A config that is a symlink stays a symlink; its target is rewritten.
    R=$(mkrepo trustlink ours)
    mkdir -p "$WORK/cfg-link-real" "$WORK/cfg-link"
    mkconfig "$WORK/cfg-link-real/dotfiles-claude.json" "$R"
    ln -s "$WORK/cfg-link-real/dotfiles-claude.json" "$WORK/cfg-link/.claude.json"
    adopt trust --repo "$R" --claude-config "$WORK/cfg-link/.claude.json"
    try "trust through a symlink exits 0" "$(report)" rc_has 0 "$OUT" "trust $R set"
    try "the config path is still a symlink" "$(ls -l "$WORK/cfg-link/.claude.json")" test -L "$WORK/cfg-link/.claude.json"
    try "the symlink still points at the same target" "$(readlink "$WORK/cfg-link/.claude.json")" \
        test "$(readlink "$WORK/cfg-link/.claude.json")" = "$WORK/cfg-link-real/dotfiles-claude.json"
    try "the target holds the flag true" "" test "$(flag_of "$WORK/cfg-link-real/dotfiles-claude.json" "$R")" = true
    try "the target stays mode 600" "" test "$(mode_of "$WORK/cfg-link-real/dotfiles-claude.json")" = 600
    # The backup sits beside the path as named, never beside the target.
    try "the backup is beside the symlink" "" test "$(backups_of "$WORK/cfg-link/.claude.json" | wc -l)" -eq 1
    try "no backup lands beside the symlink's target" "" test "$(backups_of "$WORK/cfg-link-real/dotfiles-claude.json" | wc -l)" -eq 0
    try "nothing but the target is left in the target's directory" "$(ls -A "$WORK/cfg-link-real")" \
        test "$(ls -A "$WORK/cfg-link-real")" = dotfiles-claude.json
    try "the backup is mode 600" "" test "$(mode_of "$(backups_of "$WORK/cfg-link/.claude.json")")" = 600

    try "no case printed the secret" "" lacks "$ALLOUT" "$SENTINEL"
    BACKUPS_AFTER=$(count_orig_backups)
    printf '        original-HOME trust backups before %s, after %s\n' "$BACKUPS_BEFORE" "$BACKUPS_AFTER"
    try "the original HOME gained no trust backup (the scratch redirect held)" "" \
        test "$BACKUPS_BEFORE" -eq "$BACKUPS_AFTER"
fi

note "gitignore and first-commit"
COPYLEFT=$(printf '\xf0\x9f\x84\xaf')
COPYRIGHT=$(printf '\xc2\xa9')
YEAR=$(date +%Y)
FOOT_COPYLEFT="$COPYLEFT Fixture <fixture@example.invalid>, $YEAR"
FOOT_COPYRIGHT="$COPYRIGHT Fixture <fixture@example.invalid>, $YEAR"
agpl_licence() { printf 'GNU AFFERO GENERAL PUBLIC LICENSE\nVersion 3, 19 November 2007\n' >"$1/LICENSE"; }
mit_licence() { printf 'MIT License\n\nPermission is hereby granted, free of charge\n' >"$1/LICENSE"; }

# mkgi NAME DISPOSITION LICENCE: a repository whose tracked .gitignore holds
# *.fasl, .claude/ and CLAUDE.md, with the last two also in the local exclude.
mkgi() {
    local d
    d=$(mkrepo "$1" "$2")
    printf '*.fasl\n.claude/\nCLAUDE.md\n' >"$d/.gitignore"
    git -C "$d" add .gitignore
    git -C "$d" commit -qm 'add ignores'
    printf '.claude/\nCLAUDE.md\n' >>"$d/.git/info/exclude"
    "${3}_licence" "$d"
    printf '%s\n' "$d"
}
# mkunborn NAME DISPOSITION: a repository with no commit, an .envrc, and the
# planning link, .envrc and CLAUDE.md in the local exclude.
mkunborn() {
    local d=$WORK/repos/$1
    mkdir -p "$d"
    git -C "$d" init -q
    printf 'export DSMR_PROJECT_DISPOSITION=%s\n' "$2" >"$d/.envrc"
    printf '%s\n.envrc\nCLAUDE.md\n' "$PLAN" >>"$d/.git/info/exclude"
    printf 'code\n' >"$d/a.txt"
    printf '%s\n' "$d"
}
# The git template's exclude file, which first-commit reads (with the
# apparatus paths it names itself) before staging.
EXCL_TEMPLATE=$WORK/exclude-template
printf '# patterns every repository carries\n.planning/\n.planning\n.claude/\nCLAUDE.md\nCONTEXT-HANDOFF.md\ngraphify-out/\n' >"$EXCL_TEMPLATE"
export DSMR_GIT_EXCLUDE_TEMPLATE=$EXCL_TEMPLATE
LINES=$WORK/leak-lines
printf '.claude/\nCLAUDE.md\n' >"$LINES"
msg_of() { git -C "$1" log -1 --format=%B "$2"; }

R=$(mkgi gi-agpl ours agpl)
START_HEAD=$(git -C "$R" rev-parse HEAD)
cp -- "$R/.gitignore" "$WORK/gi.before"
adopt gitignore --repo "$R" --lines-from "$LINES"
try "gitignore reports the branch and commit" "$(report)" rc_has 0 "$OUT" "branch local-ignores commit"
try "the branch's .gitignore keeps *.fasl only" "$(git -C "$R" show local-ignores:.gitignore)" \
    test "$(git -C "$R" show local-ignores:.gitignore)" = '*.fasl'
try "the repository is back on the starting branch" "$(git -C "$R" branch --show-current)" \
    test "$(git -C "$R" branch --show-current)" = main
try "the starting branch's HEAD is unchanged" "" test "$(git -C "$R" rev-parse main)" = "$START_HEAD"
try "the starting branch's .gitignore is unchanged on disk" "" cmp -s "$WORK/gi.before" "$R/.gitignore"
try "the fix is one commit on the branch" "" test "$(git -C "$R" rev-list --count main..local-ignores)" -eq 1
try "the commit message is the subject, a blank line, and the copyleft footer" "$(msg_of "$R" local-ignores)" \
    test "$(msg_of "$R" local-ignores)" = "$(printf 'chore: keep machine-local ignores out of the tracked tree\n\n%s\n' "$FOOT_COPYLEFT")"
try "nothing is pushed: the repository has no remote" "" test -z "$(git -C "$R" remote)"
try "the working tree stays clean of the fix" "" test -z "$(git -C "$R" status --porcelain --untracked-files=no)"

R=$(mkgi gi-mit ours mit)
adopt gitignore --repo "$R" --lines-from "$LINES"
try "an MIT licence gives the copyright footer" "$(msg_of "$R" local-ignores)" \
    test "$(msg_of "$R" local-ignores | tail -n 2 | head -n 1)" = "$FOOT_COPYRIGHT"

R=$(mkgi gi-only ours agpl)
printf '# machine-local\n.claude/\nCLAUDE.md\n' >"$R/.gitignore"
git -C "$R" add .gitignore
git -C "$R" commit -qm 'only ours'
adopt gitignore --repo "$R" --lines-from "$LINES"
try "a file with only our patterns left is removed with git rm" "$(report)" rc_has 0 "$OUT" "branch local-ignores"
try "the branch no longer tracks .gitignore" "" test -z "$(git -C "$R" ls-tree --name-only local-ignores -- .gitignore)"
try "the starting branch still tracks it" "" test -n "$(git -C "$R" ls-tree --name-only main -- .gitignore)"

R=$(mkgi gi-notexcluded ours agpl)
printf '.planning\n.envrc\n.claude/\n' >"$R/.git/info/exclude"
adopt gitignore --repo "$R" --lines-from "$LINES"
try "a line missing from the local exclude refuses naming it" "$(report)" rc_has 1 "$ERR" "CLAUDE.md" "local exclude"
try "that refusal created no branch" "" test -z "$(git -C "$R" branch --list local-ignores)"
try "that refusal left the starting branch checked out" "" test "$(git -C "$R" branch --show-current)" = main

R=$(mkgi gi-absent ours agpl)
printf '.claude/\nmissing-line\n' >"$WORK/lines-absent"
adopt gitignore --repo "$R" --lines-from "$WORK/lines-absent"
try "a line absent from .gitignore refuses" "$(report)" rc_has 1 "$ERR" "missing-line"

R=$(mkgi gi-contrib contributing agpl)
adopt gitignore --repo "$R" --lines-from "$LINES"
try "gitignore refuses a contributing repository" "$(report)" rc_has 1 "$ERR" "contributing"
try "the contributing refusal created no branch" "" test -z "$(git -C "$R" branch --list local-ignores)"

R=$(mkgi gi-exists ours agpl)
git -C "$R" branch local-ignores
adopt gitignore --repo "$R" --lines-from "$LINES"
try "gitignore refuses an existing branch name" "$(report)" rc_has 1 "$ERR" "local-ignores exists"
git -C "$R" branch -q -D local-ignores
adopt gitignore --repo "$R" --lines-from "$LINES" --branch tidy-ignores
try "--branch names the fix branch" "$(report)" rc_has 0 "$OUT" "branch tidy-ignores commit"

R=$(mkgi gi-staged ours agpl)
printf 'x\n' >"$R/staged-file"
git -C "$R" add staged-file
adopt gitignore --repo "$R" --lines-from "$LINES"
try "gitignore refuses a repository with staged changes" "$(report)" rc_has 1 "$ERR" "staged"

R=$(mkrepo gi-untracked ours)
printf '*.fasl\n' >"$R/.gitignore"
adopt gitignore --repo "$R" --lines-from "$LINES"
try "gitignore refuses when .gitignore is not tracked" "$(report)" rc_has 1 "$ERR" "does not track"

R=$(mkunborn fc-agpl ours)
printf 'secret\n' >"$R/CLAUDE.md"
agpl_licence "$R"
adopt first-commit --repo "$R"
try "first-commit reports the commit" "$(report)" rc_has 0 "$OUT" "first commit"
try "the repository has exactly one commit" "" test "$(git -C "$R" rev-list --count HEAD)" -eq 1
try "the message is the default subject, a blank line, and the copyleft footer" "$(msg_of "$R" HEAD)" \
    test "$(msg_of "$R" HEAD)" = "$(printf 'chore: initial commit\n\n%s\n' "$FOOT_COPYLEFT")"
try "the commit's tree holds the code and the licence" "$(git -C "$R" ls-tree -r --name-only HEAD)" \
    test "$(git -C "$R" ls-tree -r --name-only HEAD | tr '\n' ' ')" = "LICENSE a.txt "
try "the planted excluded file is not in the tree" "" test -z "$(git -C "$R" ls-tree -r --name-only HEAD -- CLAUDE.md .envrc)"
adopt first-commit --repo "$R"
try "first-commit with a HEAD refuses" "$(report)" rc_has 1 "$ERR" "already has a commit"
try "the refusal made no second commit" "" test "$(git -C "$R" rev-list --count HEAD)" -eq 1

R=$(mkunborn fc-mit forked)
mit_licence "$R"
adopt first-commit --repo "$R" --subject 'feat: start the project'
try "first-commit takes a subject and the copyright footer" "$(msg_of "$R" HEAD)" \
    test "$(msg_of "$R" HEAD)" = "$(printf 'feat: start the project\n\n%s\n' "$FOOT_COPYRIGHT")"

R=$(mkunborn fc-staged ours)
printf 'secret\n' >"$R/CLAUDE.md"
git -C "$R" add -f CLAUDE.md
adopt first-commit --repo "$R"
try "a staged path the exclude ignores refuses naming it" "$(report)" rc_has 1 "$ERR" "CLAUDE.md"
try "that refusal left no commit" "" test -z "$(git -C "$R" rev-list --all)"
try "that refusal left nothing staged" "" test -z "$(git -C "$R" ls-files)"

R=$(mkunborn fc-leak ours)
printf '%s\n.envrc\n' "$PLAN" >"$R/.git/info/exclude"
printf 'secret\n' >"$R/CLAUDE.md"
printf 'handoff\n' >"$R/CONTEXT-HANDOFF.md"
mkdir -p "$R/.claude"
printf '{}\n' >"$R/.claude/settings.local.json"
adopt first-commit --repo "$R"
try "first-commit refuses untracked files the exclude set covers" "$(report)" rc_has 1 "$ERR" "CLAUDE.md"
try "the refusal names the handoff file" "$ERR" has "$ERR" "CONTEXT-HANDOFF.md"
try "the refusal names the settings file" "$ERR" has "$ERR" ".claude/settings.local.json"
try "the refusal names the doctor's repair" "$ERR" has "$ERR" "project-doctor"
try "the refusal left no commit" "" test -z "$(git -C "$R" rev-list --all)"
try "the refusal left nothing staged" "" test -z "$(git -C "$R" ls-files)"
printf '.claude/\nCLAUDE.md\nCONTEXT-HANDOFF.md\n' >>"$R/.git/info/exclude"
adopt first-commit --repo "$R"
try "once the exclude carries the set, first-commit commits" "$(report)" rc_has 0 "$OUT" "first commit"
try "the tree holds only the code" "$(git -C "$R" ls-tree -r --name-only HEAD)" \
    test "$(git -C "$R" ls-tree -r --name-only HEAD | tr '\n' ' ')" = "a.txt "
# The check covers the template and the doctor's apparatus paths for an
# owned repository (.envrc and the Slynk port file the doctor adds); the
# exclude record is not read.
R=$(mkunborn fc-slynk-port ours)
printf '%s\n.envrc\nCLAUDE.md\n' "$PLAN" >"$R/.git/info/exclude"
printf '4005\n' >"$R/.dsmr-slynk.port"
adopt first-commit --repo "$R"
try "first-commit refuses an untracked Slynk port file" "$(report)" rc_has 1 "$ERR" ".dsmr-slynk.port"
try "that refusal left no commit" "" test -z "$(git -C "$R" rev-list --all)"
try "that refusal left nothing staged" "" test -z "$(git -C "$R" ls-files)"
printf '.dsmr-slynk.port\n' >>"$R/.git/info/exclude"
adopt first-commit --repo "$R"
try "once the port file is excluded, first-commit commits" "$(report)" rc_has 0 "$OUT" "first commit"
try "the port file is not in the commit" "$(git -C "$R" ls-tree -r --name-only HEAD)" \
    test "$(git -C "$R" ls-tree -r --name-only HEAD | tr '\n' ' ')" = "a.txt "
R=$(mkunborn fc-notemplate ours)
DSMR_GIT_EXCLUDE_TEMPLATE=$WORK/no-such-template adopt first-commit --repo "$R"
try "first-commit refuses when the pattern template is missing" "$(report)" rc_has 1 "$ERR" "no-such-template"
try "that refusal left no commit" "" test -z "$(git -C "$R" rev-list --all)"

R=$(mkunborn fc-contrib contributing)
adopt first-commit --repo "$R"
try "first-commit refuses a contributing repository" "$(report)" rc_has 1 "$ERR" "contributing"
try "that refusal staged nothing" "" test -z "$(git -C "$R" ls-files)"

R=$(mkunborn fc-noenvrc ours)
printf '%s\n' "$PLAN" >"$R/.git/info/exclude"
adopt first-commit --repo "$R"
try "first-commit refuses when .envrc is not ignored" "$(report)" rc_has 1 "$ERR" ".envrc"

R=$(mkunborn fc-hooks ours)
agpl_licence "$R"
adopt hooks --repo "$R"
adopt first-commit --repo "$R"
try "first-commit passes the installed commit hooks" "$(report)" rc_has 0 "$OUT" "first commit"

note "github"
# The stub stands in for gh: it appends its argv to a log (one line per call)
# and exits with GH_STUB_STATUS. No test reaches the real gh. gh's own output is
# not recorded here: no capture of a successful or refused `gh repo create`
# exists, and the script reads only gh's exit status.
GH_STUB=$WORK/stub/gh
mkdir -p "$WORK/stub"
cat >"$GH_STUB" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$GH_STUB_LOG"
exit "${GH_STUB_STATUS:-0}"
EOF
chmod 755 "$GH_STUB"
export GH_STUB_LOG=$WORK/gh.calls
calls() { if [[ -e $GH_STUB_LOG ]]; then wc -l <"$GH_STUB_LOG"; else echo 0; fi; }

rm -f "$GH_STUB_LOG"
R=$(mkrepo ghours ours)
DSMR_GH=$GH_STUB adopt github --repo "$R"
try "github calls the stub once for a repository of ours" "$(report)" test "$RC" -eq 0 -a "$(calls)" -eq 1
try "the call asks for a private repository named for the directory" "$(cat "$GH_STUB_LOG")" \
    has_all "$GH_STUB_LOG" "repo create ghours" "--private" "--source $R" "--remote origin"
try "github with no owner keeps the old argv" "$(cat "$GH_STUB_LOG")" \
    grep -q '^repo create ghours --private ' "$GH_STUB_LOG"
try "the stub's argv file exists (the stub, not the real gh, ran)" "" test -s "$GH_STUB_LOG"

for d in forked contributing; do
    rm -f "$GH_STUB_LOG"
    R=$(mkrepo "gh$d" "$d")
    DSMR_GH=$GH_STUB adopt github --repo "$R"
    try "github refuses a $d repository" "$(report)" rc_has 1 "$ERR" "ours only"
    try "the $d refusal made no gh call" "" test "$(calls)" -eq 0
done

rm -f "$GH_STUB_LOG"
R=$(mkrepo ghorigin ours)
git -C "$R" remote add origin "$WORK/nowhere.git"
DSMR_GH=$GH_STUB adopt github --repo "$R"
try "github refuses a repository that has an origin" "$(report)" rc_has 1 "$ERR" "origin"
try "the origin refusal made no gh call" "" test "$(calls)" -eq 0

R=$(mkunborn ghunborn ours)
DSMR_GH=$GH_STUB adopt github --repo "$R"
try "github refuses a repository with no commit" "$(report)" rc_has 1 "$ERR" "no commit"
try "the no-commit refusal made no gh call" "" test "$(calls)" -eq 0

rm -f "$GH_STUB_LOG"
R=$(mkrepo ghrefused ours)
GH_STUB_STATUS=1 DSMR_GH=$GH_STUB adopt github --repo "$R"
try "a gh refusal exits 1 and says nothing was retried" "$(report)" rc_has 1 "$ERR" "gh refused (exit 1)" "nothing was retried"
try "a gh refusal means exactly one gh call" "$(cat "$GH_STUB_LOG")" test "$(calls)" -eq 1

DSMR_GH=$WORK/stub/absent-gh adopt github --repo "$R"
try "an unusable DSMR_GH exits 3" "$(report)" rc_has 3 "$ERR" "absent-gh"

note "github owner"
FLEETDIR=$XDG_CONFIG_HOME/dsmr-mcp/fleet
mkdir -p "$FLEETDIR"
first_gh_line() { head -n 1 "$GH_STUB_LOG"; }
# gh_once_starts PREFIX: the last run succeeded and made one gh call whose line starts with PREFIX.
gh_once_starts() { [[ $RC -eq 0 && $(calls) -eq 1 && $(first_gh_line) == "$1"* ]]; }
# refused_before_gh FILE STRING: the last run exited 2 with STRING in FILE and made no gh call.
refused_before_gh() { rc_has 2 "$1" "$2" && [[ $(calls) -eq 0 ]]; }

rm -f "$GH_STUB_LOG"
R=$(mkrepo ghowner ours)
DSMR_GH=$GH_STUB adopt github --repo "$R" --owner acme-org
try "github creates the repository under the owner --owner names" "$(report) $(cat "$GH_STUB_LOG" 2>/dev/null)" \
    test "$RC" -eq 0 -a "$(calls)" -eq 1 -a "$(first_gh_line)" = "repo create acme-org/ghowner --private --source $R --remote origin --push"
try "the owner run says where the repository went" "$(report)" \
    has_all "$OUT" "created private GitHub repository acme-org/ghowner" "owner acme-org"

printf 'owner acme-fleet\n' >"$FLEETDIR/tfleet.conf"
printf 'bus tfleet2\n' >"$FLEETDIR/tfleet2.conf"
R=$(mkrepo ghfleet ours)
rm -f "$GH_STUB_LOG"
DSMR_GH=$GH_STUB adopt github --repo "$R" --fleet tfleet
try "github takes the owner from the fleet config --fleet names" "$(report) $(cat "$GH_STUB_LOG" 2>/dev/null)" \
    gh_once_starts "repo create acme-fleet/ghfleet --private"

R=$(mkrepo ghfleetwin ours)
rm -f "$GH_STUB_LOG"
DSMR_GH=$GH_STUB adopt github --repo "$R" --fleet tfleet --owner acme-org
try "--owner wins over the fleet config" "$(report) $(cat "$GH_STUB_LOG" 2>/dev/null)" \
    gh_once_starts "repo create acme-org/ghfleetwin --private"

R=$(mkrepo ghfleetnone ours)
rm -f "$GH_STUB_LOG"
DSMR_GH=$GH_STUB adopt github --repo "$R" --fleet tfleet2
try "a fleet config with no owner line leaves gh's default" "$(report) $(cat "$GH_STUB_LOG" 2>/dev/null)" \
    gh_once_starts "repo create ghfleetnone --private"
try "a fleet config with no owner line says owner none" "$(report)" has "$OUT" "owner none"

R=$(mkrepo ghownerbad ours)
for bad_owner in a/b -x ''; do
    rm -f "$GH_STUB_LOG"
    DSMR_GH=$GH_STUB adopt github --repo "$R" --owner "$bad_owner"
    try "an owner that is not a GitHub name is refused before gh runs: '$bad_owner'" "$(report)" \
        test "$RC" -eq 2 -a "$(calls)" -eq 0
    try "the refusal is the owner check: '$bad_owner'" "$(report)" has "$ERR" "GitHub account or organization"
done

rm -f "$GH_STUB_LOG"
DSMR_GH=$GH_STUB adopt github --repo "$R" --fleet nosuch
try "a missing fleet config is refused" "$(report)" \
    refused_before_gh "$ERR" "$FLEETDIR/nosuch.conf"

printf 'owner bad/name\n' >"$FLEETDIR/badowner.conf"
DSMR_GH=$GH_STUB adopt github --repo "$R" --fleet badowner
try "a malformed owner line is refused" "$(report)" \
    refused_before_gh "$ERR" "badowner.conf:1:"

printf 'owner one\nowner two\n' >"$FLEETDIR/twoowner.conf"
DSMR_GH=$GH_STUB adopt github --repo "$R" --fleet twoowner
try "a second owner line is refused" "$(report)" \
    refused_before_gh "$ERR" "second owner"

DSMR_GH=$GH_STUB adopt check --repo "$R" --owner acme-org
try "--owner applies to github only" "$(report)" rc_has 2 "$ERR" "github only"

note "github owner from an installed copy"
PFX=$WORK/prefix
make -s -C "$REPO_ROOT" install-adopt-repo PREFIX="$PFX" BINDIR="$PFX/bin" LIBDIR="$PFX/lib/dsmr-mcp" >/dev/null 2>&1
try "install-adopt-repo carries fleet-config.sh into the library directory" "" \
    cmp -s "$REPO_ROOT/scripts/fleet-config.sh" "$PFX/lib/dsmr-mcp/fleet-config.sh"
try "check-adopt-repo reports fleet-config.sh matching" "" \
    has_all <(make -s -C "$REPO_ROOT" check-adopt-repo PREFIX="$PFX" BINDIR="$PFX/bin" LIBDIR="$PFX/lib/dsmr-mcp" 2>&1) "match: $PFX/lib/dsmr-mcp/fleet-config.sh"
R=$(mkrepo ghinstalled ours)
rm -f "$GH_STUB_LOG"
DSMR_GH=$GH_STUB run "$PFX/bin/adopt-repo.sh" github --repo "$R" --owner acme-org
try "the installed adopt-repo.sh finds fleet-config.sh under ../lib/dsmr-mcp" "$(report)" \
    test "$RC" -eq 0 -a "$(calls)" -eq 1
unset GH_STUB_LOG

printf '\n%s passed, %s failed\n' "$PASSED" "$FAILED"
[[ $FAILED -eq 0 ]]
