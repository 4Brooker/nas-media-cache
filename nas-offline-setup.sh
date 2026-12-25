#!/usr/bin/env bash
# System changes for nas-offline (the offline cache with local edits):
#
#   sudo ./nas-offline-setup.sh MOUNTPOINT
#       Moves the NFS mount in /etc/fstab from MOUNTPOINT to a hidden path next to it
#       (/mnt/nas -> /mnt/.nas-raw), and leaves MOUNTPOINT as an empty folder you own, where
#       nas-offline mounts the cache. Paths stay the same for XnView and other programs.
#       Also sets the softerr mount option (see --softerr).
#   sudo ./nas-offline-setup.sh --softerr MOUNTPOINT
#       For a setup made before this option was added: makes the NFS mount give an error after
#       a while when the NAS can't be reached, instead of freezing programs until it is back.
#   sudo ./nas-offline-setup.sh --drop-fscache MOUNTPOINT
#       Once the offline folders are loaded: turns off the old FS-Cache (nas-cache-setup.sh) and
#       deletes its files, as the offline cache replaces it.
#   sudo ./nas-offline-setup.sh --undo MOUNTPOINT
#       Stops the offline cache and moves the NFS mount back to MOUNTPOINT.
#
# Backup of /etc/fstab: /etc/fstab.bak-nas-offline
set -euo pipefail

usage() { sed -n '4,17p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }
mode=setup
case ${1:-} in
  --drop-fscache) mode=drop; shift ;;
  --undo) mode=undo; shift ;;
  --softerr) mode=softerr; shift ;;
  -*) usage ;;
esac
[[ $# -eq 1 ]] || usage
[[ $EUID -eq 0 ]] || { echo "Run with sudo"; exit 1; }
user=${SUDO_USER:-}
[[ -n $user && $user != root ]] || { echo "Run with sudo from your own account"; exit 1; }
uid=$(id -u "$user")
here=$(cd "$(dirname "$0")" && pwd)

mnt=$(realpath -m "$1")
raw=$(dirname "$mnt")/.$(basename "$mnt")-raw

fstab_entry() { awk -v m="$1" '$1 !~ /^#/ && $2 == m' /etc/fstab; }
# Sets field 2 (mount point) of the fstab entry for $1 to $2
fstab_move() {
  local tmp
  tmp=$(mktemp)
  awk -v from="$1" -v to="$2" '$1 !~ /^#/ && $2 == from { $2 = to } { print }' /etc/fstab > "$tmp"
  cat "$tmp" > /etc/fstab
  rm -f "$tmp"
}
# Removes the options in $2 (space-separated) from the fstab entry for $1 and adds option $3, if given
fstab_options() {
  local tmp
  tmp=$(mktemp)
  awk -v m="$1" -v drop=" $2 " -v add="${3:-}" '$1 !~ /^#/ && $2 == m {
      n = split($4, o, ","); s = ""
      for (i = 1; i <= n; i++) if (!index(drop, " " o[i] " ")) s = s (s == "" ? "" : ",") o[i]
      if (add != "") s = s (s == "" ? "" : ",") add
      $4 = (s == "" ? "defaults" : s)
    } { print }' /etc/fstab > "$tmp"
  cat "$tmp" > /etc/fstab
  rm -f "$tmp"
}
automount_unit() { systemd-escape -p --suffix=automount "$1"; }
mount_unit() { systemd-escape -p --suffix=mount "$1"; }
home=$(getent passwd "$user" | cut -d: -f6)
as_user() { runuser -u "$user" -- env HOME="$home" XDG_RUNTIME_DIR="/run/user/$uid" "$@"; }

# Unmounts the NFS share at $1 (and its automount); fails when it is in use
release() {
  systemctl stop "$(automount_unit "$1")" 2>/dev/null || true
  if mountpoint -q "$1" && ! umount "$1"; then
    echo "!! $1 is in use: close XnView, file managers and terminals in it, then try again."
    systemctl start "$(automount_unit "$1")" 2>/dev/null || true
    exit 1
  fi
  systemctl stop "$(mount_unit "$1")" 2>/dev/null || true
}

# Starts the NFS share at $1 again (automount or plain mount)
activate() {
  systemctl daemon-reload
  if [[ $(fstab_entry "$1") == *x-systemd.automount* ]]; then
    systemctl restart "$(automount_unit "$1")"
  else
    mount "$1"
  fi
  ls "$1" > /dev/null
  findmnt -no FSTYPE,OPTIONS -T "$1" | grep '^nfs' || { echo "!! $1 did not mount"; exit 1; }
}

stop_offline() {
  as_user systemctl --user stop nas-offline-sync.timer nas-offline-sync.service nas-offline-mount.service \
    2>/dev/null || true
  if mountpoint -q "$mnt"; then
    echo "!! The offline cache at $mnt is in use: close XnView and file managers, then try again."
    exit 1
  fi
}

case $mode in
setup)
  entry=$(fstab_entry "$mnt")
  [[ -n $entry ]] || { echo "No /etc/fstab entry for $mnt (already moved to $raw?)"; exit 1; }
  [[ $(awk '{print $3}' <<<"$entry") == nfs* ]] || { echo "$mnt is not an NFS mount in /etc/fstab"; exit 1; }
  [[ -z $(fstab_entry "$raw") ]] || { echo "$raw is already in /etc/fstab"; exit 1; }
  command -v rclone > /dev/null || { echo "Install rclone first (see README)"; exit 1; }

  echo "== Moving the NFS mount: $mnt -> $raw (backup: /etc/fstab.bak-nas-offline)"
  release "$mnt"
  cp -n /etc/fstab /etc/fstab.bak-nas-offline
  fstab_move "$mnt" "$raw"
  fstab_options "$raw" "hard soft softerr" softerr
  mkdir -p "$raw"
  activate "$raw"

  echo "== $mnt: empty folder for the offline cache, owned by $user"
  systemctl daemon-reload
  mkdir -p "$mnt"
  if [[ -n $(ls -A "$mnt") ]]; then
    echo "!! $mnt is not empty; move its contents away and run: chown $user: $mnt"
    exit 1
  fi
  chown "$user": "$mnt"
  echo
  echo "Done. Next, as $user:"
  echo "  1. in ~/.config/nas-offline.conf set MOUNT=$mnt and SOURCE=$raw"
  echo "  2. nas-offline install"
  ;;

drop)
  entry=$(fstab_entry "$raw")
  [[ -n $entry ]] || { echo "No /etc/fstab entry for $raw: run the setup first"; exit 1; }
  echo "== Turning off FS-Cache (fsc) for $raw"
  stop_offline
  release "$raw"
  cp -n /etc/fstab /etc/fstab.bak-nas-offline
  fstab_options "$raw" fsc
  fstab_entry "$raw"
  activate "$raw"
  if systemctl list-unit-files cachefilesd.service > /dev/null 2>&1; then
    echo "== Stopping cachefilesd and deleting its cache"
    systemctl disable --now cachefilesd || true
    # The init script can report a failure while the daemon runs anyway: stop it directly too
    pkill -x cachefilesd 2> /dev/null || true
    for _ in {1..20}; do pgrep -x cachefilesd > /dev/null || break; sleep 0.5; done
    if pgrep -x cachefilesd > /dev/null; then
      echo "!! cachefilesd is still running; its cache was not deleted. Reboot and run this again."
      exit 1
    fi
    dir=$(awk '$1 == "dir" {print $2}' /etc/cachefilesd.conf 2>/dev/null)
    dir=${dir:-/var/cache/fscache}
    before=$(du -sh "$dir" 2>/dev/null | cut -f1)
    find "$dir" -mindepth 1 -delete
    echo "Freed $before from $dir"
  fi
  as_user systemctl --user start nas-offline-mount.service nas-offline-sync.timer
  echo "Done."
  ;;

softerr)
  entry=$(fstab_entry "$raw")
  [[ -n $entry ]] || { echo "No /etc/fstab entry for $raw: run the setup first"; exit 1; }
  echo "== Setting softerr for $raw"
  stop_offline
  release "$raw"
  cp -n /etc/fstab /etc/fstab.bak-nas-offline
  fstab_options "$raw" "hard soft softerr" softerr
  fstab_entry "$raw"
  activate "$raw"
  as_user systemctl --user start nas-offline-mount.service nas-offline-sync.timer
  echo "Done."
  ;;

undo)
  entry=$(fstab_entry "$raw")
  [[ -n $entry ]] || { echo "No /etc/fstab entry for $raw: nothing to undo"; exit 1; }
  if ! as_user "$here/nas-offline" pending; then
    echo "!! Edits are still waiting for upload. Wait for them (nas-offline status), then try again."
    exit 1
  fi
  echo "== Stopping the offline cache"
  as_user systemctl --user disable nas-offline-sync.timer nas-offline-mount.service 2>/dev/null || true
  stop_offline
  echo "== Moving the NFS mount back: $raw -> $mnt"
  release "$raw"
  fstab_move "$raw" "$mnt"
  # Programs now save straight to the NAS: wait for it instead of failing a save halfway
  fstab_options "$mnt" softerr
  rmdir "$raw" 2>/dev/null || true
  activate "$mnt"
  echo "Done. The offline cache files are still in the cache folder (default ~/.cache/nas-offline);"
  echo "delete them to free the space."
  ;;
esac
