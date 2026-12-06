#!/bin/bash
# Read-only: which provisioning profiles for Atlas's app ID are on the Mac, and whether they include Time Sensitive.
for dir in "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles" "$HOME/Library/MobileDevice/Provisioning Profiles"; do
  [ -d "$dir" ] || continue
  for f in "$dir"/*; do
    plist=$(security cms -D -i "$f" 2>/dev/null) || continue
    name=$(/usr/libexec/PlistBuddy -c "Print :Name" /dev/stdin <<<"$plist" 2>/dev/null)
    case "$name" in *noodle*|*Wildcard*|*"*"*) ;; *) continue ;; esac
    created=$(/usr/libexec/PlistBuddy -c "Print :CreationDate" /dev/stdin <<<"$plist" 2>/dev/null)
    appid=$(/usr/libexec/PlistBuddy -c "Print :Entitlements:application-identifier" /dev/stdin <<<"$plist" 2>/dev/null)
    ts=$(grep -c "usernotifications.time-sensitive" <<<"$plist")
    echo "$dir/$(basename "$f") | $name | $appid | created $created | time-sensitive: $ts"
  done
done
