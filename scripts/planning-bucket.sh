# shellcheck shell=bash
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Planning bucket path, sourced by worktree-sister.sh and the repository
# adoption script. Sets no options and prints nothing when sourced; never
# executed.

# Print the planning directory the SessionStart hook computes for the project
# root DIR (a real path): <cache>/opencode/projects/<name>_<hash>/planning,
# where name is the lowercased basename cut to 32 characters of [a-z0-9-] and
# hash the first 8 hex digits of the SHA-256 of DIR.
hook_planning_dir() {
    local real=$1 name hash LC_ALL=C
    name=$(printf '%s' "${real##*/}" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9-' '-' | tr -s '-' |
           sed 's/^-//; s/-$//' | cut -c1-32)
    [[ -n $name ]] || name=project
    hash=$(printf '%s' "$real" | sha256sum | cut -c1-8)
    printf '%s/opencode/projects/%s_%s/planning\n' "${XDG_CACHE_HOME:-$HOME/.cache}" "$name" "$hash"
}
