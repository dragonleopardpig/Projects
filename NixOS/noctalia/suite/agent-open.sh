#!/usr/bin/env bash
# Super+A and the AI widget's click: open the agent (agy) as an ordinary tiled
# window, or go to the one already open (on whatever workspace it is).
#
# Usage: agent-open.sh APP_ID LAUNCH_COMMAND
#
# There is no hide: closing the window ends agy, and the next open runs it with
# --continue (in LAUNCH_COMMAND), which resumes the same conversation.  A second
# press before the first launch's window appears does nothing, so a double click
# starts one agy, not two.
set -euo pipefail

app_id=$1
launch=$2
state="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/noctalia-agent-open"
pending_s=5

exec 9>"$state.lock"
flock -w 5 9 || exit 0

id=$(umbriel windows --json \
  | jq -r --arg app "$app_id" '[.[] | select(.app_id == $app)] | first | .id // empty')
if [ -n "$id" ]; then
  rm -f "$state.pending"
  exec umbriel msg "window-focus:$id"
fi

if [ -e "$state.pending" ] \
   && [ $(( $(date +%s) - $(stat -c %Y "$state.pending") )) -lt "$pending_s" ]; then
  exit 0
fi
touch "$state.pending"
# Through the compositor, so the window opens on the active workspace of the
# screen under the pointer and takes focus.
exec umbriel msg "spawn:$launch"
