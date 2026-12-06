#!/bin/sh
# Notification hook: raise a desktop notification only when a session needs
# the operator.
#
# Reads the hook input from stdin and forwards it through notify-send, with the
# session's directory name first in the summary. Idle and after-the-fact
# notices are dropped. A prompt that holds the session until answered is sent
# with urgency critical; everything else forwarded is sent with urgency normal.
# A type in no list is forwarded, so a new kind of prompt is never dropped
# unseen. Prints nothing on stdout and exits 0 on every path.
#
# notify-send runs detached and bounded by timeout(1) when present, so the hook
# returns at once even when the notification server never answers (libnotify
# alone waits up to 75 s, and Claude Code ends a hook at its timeout). The
# message, title, and type are escaped for the server's body markup.
#
# Install: copy to ~/.claude/hooks/ (make deploy), then in ~/.claude/settings.json
# add a Notification entry with NO matcher (a matcher list would hide a new
# type from the script), and set preferredNotifChannel so the built-in
# notification does not also fire:
#   "preferredNotifChannel": "notifications_disabled",
#   "hooks": {"Notification": [{"hooks": [{"type": "command",
#     "command": "sh ~/.claude/hooks/notification-filter.sh", "timeout": 10}]}]}
set -eu

# Types and when each fires: https://code.claude.com/docs/en/hooks, section
# "Notification input", checked against Claude Code 2.1.335. A type in no list
# is forwarded. Critical marks a prompt that holds the session until answered.
drop=" idle_prompt auth_success elicitation_complete elicitation_response agent_completed quota_auto_resume_fired "
critical=" permission_prompt elicitation_dialog elicitation_url_dialog agent_needs_input quota_auto_resume_stale "
normal=" auth_storage_failure quota_auto_resume_disabled plugin_notification "

# in_list WORD LIST: true when WORD is one of the words of LIST.
in_list() {
  for k in $2; do
    [ "$k" = "$1" ] && return 0
  done
  return 1
}

command -v notify-send >/dev/null 2>&1 || exit 0

in=$(cat) || in=
type='' cwd='' title='' msg=''
readable=''
# jq filter suffix that escapes the characters a notification body treats as markup.
esc=' | gsub("&";"&amp;") | gsub("<";"&lt;") | gsub(">";"&gt;")'
# Both jq calls read the first JSON value only, so input holding several is unreadable.
if command -v jq >/dev/null 2>&1 && printf '%s' "$in" | jq -en 'input | type == "object"' >/dev/null 2>&1; then
  readable=1
  # field NAME [FILTER]: a field that is missing or not a string reads as empty.
  field() { printf '%s' "$in" | jq -rn "input | if (.$1 | type) == \"string\" then (.$1${2:-}) else \"\" end" 2>/dev/null || true; }
  type=$(field notification_type "$esc")
  cwd=$(field cwd)
  title=$(field title "$esc")
  msg=$(field message "$esc")
else
  msg="(unreadable notification)"
fi

# Unreadable input is forwarded, so an unknown prompt is never dropped unseen.
urgency=normal
known=
if [ -n "$readable" ]; then
  in_list "$type" "$drop" && exit 0
  in_list "$type" "$critical" && { urgency=critical; known=1; }
  in_list "$type" "$normal" && known=1
fi

repo=$(basename -- "${cwd:-$PWD}" 2>/dev/null) || repo="Claude Code"
[ -n "$title" ] || title="Claude Code"
[ -n "$msg" ] || msg="(no message)"
if [ -z "$known" ]; then
  msg=$(printf '%s\ntype: %s' "$msg" "${type:-none}")
fi

bound=
command -v timeout >/dev/null 2>&1 && bound="timeout 5"
# shellcheck disable=SC2086 # $bound is a command prefix that must split into words
( $bound notify-send "--app-name=Claude Code" -u "$urgency" -- "$repo: $title" "$msg" </dev/null >/dev/null 2>&1 & )
exit 0
