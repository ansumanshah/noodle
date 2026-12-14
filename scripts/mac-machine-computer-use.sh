#!/usr/bin/env bash
# Prepare a macOS machine folder for computer use (ADR 0035), offline, with the machine shut down.
#
#   scripts/mac-machine-computer-use.sh <machine.noodlemac> <noodle-computer binary> [--new-user NAME]
#
# Always: installs noodle-computer at /usr/local/libexec/noodle-computer and a LaunchAgent that runs it in the
# logged-in user's session, then grants it Accessibility, Post Event and Screen Recording in the guest's TCC database.
# With --new-user, on a guest that never finished Setup Assistant: creates an admin user with a random password
# (saved to <machine>/user-password, mode 0600), marks setup done and logs that user in automatically. Use that only
# for disposable test copies and agent bases; a person's own machine gets the helper and grants it in System Settings.
#
# Run it on a clone (`cp -c`), never on a machine that is running: it writes the guest's disk directly.
set -euo pipefail

usage() { echo "usage: $0 <machine.noodlemac> <noodle-computer> [--new-user NAME]" >&2; exit 2; }
[[ $# -ge 2 ]] || usage
machine=$(cd "$1" && pwd); helper=$2; shift 2
new_user=""
[[ ${1:-} == --new-user ]] && { new_user=${2:?}; shift 2; }
[[ $# -eq 0 ]] || usage
[[ $new_user =~ ^[a-z][a-z0-9]{0,15}$ || -z $new_user ]] || { echo "user names are lowercase letters and digits" >&2; exit 2; }
[[ -f $machine/Disk.img && -x $helper ]] || usage

# The app and noodle-machine hold this lock while the guest runs.
# A suspended machine resumes from its saved memory; writing its disk underneath would corrupt it.
for saved in SavedState.vzvmsave .restore-ready; do
  [[ ! -e $machine/$saved ]] || { echo "the machine is suspended ($saved); resume and shut it down first" >&2; exit 1; }
done
exec 9<>"$machine/Lock"
/usr/bin/python3 -c 'import fcntl,sys; fcntl.flock(9, fcntl.LOCK_EX | fcntl.LOCK_NB)' 2>/dev/null \
  || { echo "the machine is running; shut it down first" >&2; exit 1; }

work=$(mktemp -d /tmp/noodle-mac-prep.XXXXXX)
disks=()
cleanup() {
  for d in "${disks[@]}"; do diskutil eject "$d" >/dev/null 2>&1 || true; done
  rmdir "$work"/mnt/* "$work/mnt" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT

# Owners off: the guest's root-owned files become writable to this user, on this mount only.
mkdir -p "$work/mnt"
attach=$(hdiutil attach -owners off -nobrowse -mountroot "$work/mnt" -imagekey diskimage-class=CRawDiskImage "$machine/Disk.img")
while read -r dev _; do [[ $dev =~ ^/dev/disk[0-9]+$ ]] && disks+=("$dev"); done <<<"$attach"
data=$(awk -F'\t' '/\/Data$/ { gsub(/^[ \t]+|[ \t]+$/, "", $NF); print $NF }' <<<"$attach" | head -1)
[[ -n $data && -d $data/Library ]] || { echo "no Data volume in $machine/Disk.img" >&2; exit 1; }

# MARK: helper and LaunchAgent
# Sign a copy, so the caller's binary (perhaps Developer ID signed) is left as it is.
cp "$helper" "$work/noodle-computer"
helper="$work/noodle-computer"
codesign --force --sign "${NOODLE_SIGN_IDENTITY:--}" --identifier dev.getnoodle.computer --timestamp=none "$helper"
mkdir -p "$data/usr/local/libexec" "$data/Library/LaunchAgents"
install -m 0755 "$helper" "$data/usr/local/libexec/noodle-computer"
cat >"$data/Library/LaunchAgents/dev.getnoodle.computer.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>dev.getnoodle.computer</string>
  <key>ProgramArguments</key><array><string>/usr/local/libexec/noodle-computer</string></array>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
  <key>ProcessType</key><string>Interactive</string>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
</dict>
</plist>
PLIST
chmod 0644 "$data/Library/LaunchAgents/dev.getnoodle.computer.plist"

# MARK: TCC grants, tied to the binary's signature
csreq_hex=$(codesign -d -r- "$helper" 2>&1 | sed -n 's/^\(# \)\{0,1\}designated => //p' | csreq -r- -b /dev/stdout | xxd -p | tr -d '\n')
[[ -n $csreq_hex ]] || { echo "could not read the helper's signature requirement" >&2; exit 1; }
tcc="$data/Library/Application Support/com.apple.TCC/TCC.db"
[[ -f $tcc ]] || { echo "the guest has no TCC database yet; boot it once first" >&2; exit 1; }
for service in kTCCServiceAccessibility kTCCServicePostEvent kTCCServiceScreenCapture; do
  sqlite3 "$tcc" "INSERT OR REPLACE INTO access (service, client, client_type, auth_value, auth_reason, auth_version, csreq, flags)
    VALUES ('$service', '/usr/local/libexec/noodle-computer', 1, 2, 4, 1, X'$csreq_hex', 0);"
done

# MARK: optional first user
if [[ -n $new_user ]]; then
  [[ ! -e $data/private/var/db/.AppleSetupDone ]] || { echo "setup is already done in this guest; add users inside it" >&2; exit 1; }
  node="$data/private/var/db/dslocal/nodes/Default"
  chmod 700 "$node"
  password=$(/usr/bin/python3 -c 'import secrets; print(secrets.token_hex(10))')
  ds() { dscl -f "$node" localonly "$@"; }
  ds -create "/Local/Target/Users/$new_user"
  ds -create "/Local/Target/Users/$new_user" UniqueID 501
  ds -create "/Local/Target/Users/$new_user" PrimaryGroupID 20
  ds -create "/Local/Target/Users/$new_user" RealName "$new_user"
  ds -create "/Local/Target/Users/$new_user" UserShell /bin/zsh
  ds -create "/Local/Target/Users/$new_user" NFSHomeDirectory "/Users/$new_user"
  ds -create "/Local/Target/Users/$new_user" GeneratedUID "$(uuidgen)"
  ds -passwd "/Local/Target/Users/$new_user" "$password"
  ds -append /Local/Target/Groups/admin GroupMembership "$new_user"
  touch "$data/private/var/db/.AppleSetupDone"
  defaults write "$data/Library/Preferences/com.apple.loginwindow" autoLoginUser "$new_user"
  # /etc/kcpassword: the password XORed with Apple's fixed key, padded to 12 bytes. It is what auto login reads.
  printf '%s' "$password" | /usr/bin/python3 -c '
import sys
key = [125, 137, 82, 35, 210, 188, 221, 234, 163, 185, 31]
p = sys.stdin.buffer.read(); p += b"\0" * (12 - len(p) % 12)
sys.stdout.buffer.write(bytes(b ^ key[i % len(key)] for i, b in enumerate(p)))' >"$data/private/etc/kcpassword"
  chmod 0600 "$data/private/etc/kcpassword"
  (umask 077; printf '%s\n' "$password" >"$machine/user-password")
  echo "created $new_user; password in $machine/user-password"
fi
echo "prepared $machine: noodle-computer installed and granted"
