#!/bin/zsh
# send-image.sh — find a way to send a screenshot over iMessage that actually arrives.
# AppleScript's `send (POSIX file …)` often shows progress and then "Not Delivered".
#
# Usage: ./prototypes/look/send-image.sh <a|b|c> <handle> <image.png>
#   a  AppleScript send, after copying the file into ~/Library/Messages/Attachments/Hark
#   b  AppleScript send to the *chat* rather than the participant
#   c  paste: image → clipboard, open the chat, ⌘V, Return
#      (needs Accessibility for your terminal; Messages comes to the front briefly)
set -euo pipefail
[[ $# -eq 3 ]] || { echo "usage: send-image.sh <a|b|c> <handle> <image.png>" >&2; exit 64; }
method=$1 handle=$2 image=${3:A}
[[ -f $image ]] || { echo "No such file: $image" >&2; exit 1; }

case $method in
a)
  dir="$HOME/Library/Messages/Attachments/Hark"
  mkdir -p "$dir"
  cp "$image" "$dir/"
  osascript - "$handle" "$dir/${image:t}" <<'EOF'
on run {theHandle, thePath}
  tell application "Messages"
    send (POSIX file thePath) to participant theHandle of (1st account whose service type = iMessage)
  end tell
end run
EOF
  ;;
b)
  osascript - "$handle" "$image" <<'EOF'
on run {theHandle, thePath}
  tell application "Messages"
    set svc to 1st account whose service type = iMessage
    set theChat to 1st chat whose id ends with theHandle
    send (POSIX file thePath) to theChat
  end tell
end run
EOF
  ;;
c)
  osascript - "$handle" "$image" <<'EOF'
on run {theHandle, thePath}
  set the clipboard to (read (POSIX file thePath) as «class PNGf»)
  open location "imessage://" & theHandle
  delay 1.5
  tell application "System Events"
    keystroke "v" using command down
    delay 0.8
    key code 36 -- Return
  end tell
end run
EOF
  ;;
*) echo "method must be a, b or c" >&2; exit 64 ;;
esac
echo "Method $method: handed $image to Messages. Check whether it arrives."
