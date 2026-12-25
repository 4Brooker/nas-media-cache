# nas-media-cache

Fast photo and video previews from a NAS over a slow or high-latency link (e.g. NFS over Tailscale/VPN), on Linux.

Viewers like XnView MP only preload the next image in memory, so every photo or video on a remote NFS share is fetched over the network again each time you open it. This project adds a buffer underneath:

- **Local disk cache (FS-Cache)**: every file read from the NAS is kept on your local disk. Opening it again is instant, even after a reboot.
- **16 MB read-ahead**: videos and large photos are fetched ahead of where you are, like a streaming buffer (the kernel default is 128 KB).
- **Attribute caching**: folder listings are cached for 60 seconds, so browsing feels faster.
- **`nas-prefetch`**: load a whole folder into the cache in advance, with a progress window, so the first view is fast too.

It works below the viewer, so it helps XnView MP, file managers, video players and anything else that reads from the mount.

## Requirements

- Debian/Ubuntu-based Linux (the setup script uses `apt`)
- The NAS mounted over NFS, with an entry in `/etc/fstab`
- `zenity` for the progress window (preinstalled on most desktops)
- `python3` (preinstalled on Debian/Ubuntu/Mint)

## Install

```bash
git clone https://github.com/4Brooker/nas-media-cache.git
cd nas-media-cache

# One-time setup of the cache for your NFS mount (close viewers/file managers using it first)
sudo ./nas-cache-setup.sh /mnt/nas

# Install the prefetch command
cp nas-prefetch ~/.local/bin/
```

`nas-cache-setup.sh`:

1. installs and starts `cachefilesd` (cache in `/var/cache/fscache`)
2. adds `fsc,actimeo=60` to the mount's options in `/etc/fstab` (backup: `/etc/fstab.bak-nas-cache`)
3. adds a udev rule that sets 16 MB read-ahead on NFS mounts
4. remounts the share and prints the result

Check that the cache is filling after browsing some files:

```bash
sudo du -sh /var/cache/fscache
```

## Prefetching folders

```bash
nas-prefetch /mnt/nas/Photos/2025          # one folder
nas-prefetch -r /mnt/nas/Photos/2025       # including subfolders
nas-prefetch -i /mnt/nas/Photos/2025       # photos only, skip videos
nas-prefetch -n 50 /mnt/nas/Photos/2025    # only the first 50 files
nas-prefetch -g /mnt/nas/Photos/2025       # progress window instead of terminal output
nas-prefetch -b 50% /mnt/nas/Photos/2025   # use at most half of the available bandwidth
nas-prefetch -b 5M /mnt/nas/Photos/2025    # at most 5 MiB/s (also: 40Mbit, 500K, off)
```

Passing a file instead of a folder prefetches the folder it is in. When started outside a terminal (e.g. from a viewer's menu) it shows a progress window automatically. The window shows which folder is being fetched (useful with `-r`), the number of files and data done, the speed and the time left.

**Pause** freezes the prefetch and asks whether to resume or stop, with "Resume" as the default. Closing the window does the same. Files loaded so far stay cached either way, and time spent paused does not count towards the speed or time-left estimate. With a percentage limit, Resume measures the maximum speed again, since the network may have changed while the prefetch was paused. In a terminal, pause with Ctrl+Z and continue with `fg`.

Prefetching costs as much time and data as viewing the files once, so on a slow link use `-i` or `-n` for large video folders.

### Bandwidth limit

By default prefetching uses at most 50% of the measured maximum speed, to leave room for other traffic (video calls, streaming, other people on the network). Use `-b off` for full speed, or set a different limit:

- **A fixed rate**, e.g. `5M` (MiB/s), `500K` or `40Mbit`.
- **A percentage**, e.g. `50%`. Prefetching first runs at full speed for 15 seconds or 10 files, whichever comes first, to measure the maximum speed. After that it is limited to that percentage of the measurement. The speed is measured from the NFS mount's network counter, so files that are already cached don't inflate it. If less than 1 MiB came over the network, the measurement starts over. The maximum speed is measured again every 20 minutes (`REMEASURE_MINUTES`), so a long prefetch follows changes in the connection, and a measurement taken at a bad moment (e.g. right after login) doesn't slow down the whole run. Each new measurement briefly runs at full speed again.

The limit covers all files read at the same time together. The progress window shows the active limit. Measurements count other traffic on the same NAS mount too, such as browsing photos while it measures.

### Settings

Defaults go in `~/.config/nas-prefetch.conf`. This is useful when prefetch is started from XnView, where you can't pass options. Command-line options override the file.

```bash
BANDWIDTH=50%       # off, a percentage, or a fixed rate like 5M or 40Mbit
MEASURE_SECONDS=15  # percentage limit: measure the maximum speed for this many seconds...
MEASURE_FILES=10    # ...or this many files, whichever comes first
REMEASURE_MINUTES=20  # percentage limit: measure again after this many minutes (0: only at the start)
PARALLEL=4          # files read at the same time
```

### XnView MP integration

1. Right-click any photo → **Open with → Configure programs...**
2. Add a program named `Prefetch folder` with path `/home/<you>/.local/bin/nas-prefetch`

Right-clicking a photo → **Open with → Prefetch folder** now loads its whole folder into the cache.

## How the cache behaves

- **Cached files are not removed when you prefetch more.** The cache keeps everything until free disk space drops below 7%. It then removes the least recently used files until 10% is free, and stops caching at 3% free. Thresholds are set in `/etc/cachefilesd.conf`.
- **Edits go straight to the NAS.** The cache only speeds up reads. Saved files are written to the NAS, and stale cached copies are discarded.
- **Changes from other devices** can take up to 60 seconds to show up, because of the attribute caching.
- **Suspend is fine**: a running prefetch freezes and continues after resume. After a reboot, run it again. Files already cached are skipped through in seconds.

## Offline folders with local edits (`nas-offline`)

With FS-Cache, every save goes straight to the NAS. Writing a rating or label into a 25 MB photo makes XnView wait until the whole file has been uploaded. `nas-offline` replaces the FS-Cache setup with an [rclone](https://rclone.org) mount that has a full local cache:

- **Saving is instant.** Edits are stored locally and uploaded in the background, `SYNC` (default 5 minutes) after the last change to a file. A burst of edits to one photo becomes a single upload.
- **Edits survive a crash or shutdown.** Files waiting for upload stay in the cache and are uploaded after the next start. The cache never removes them before they have been uploaded.
- **Chosen folders stay offline.** They are loaded into the cache and kept there, even when browsing other folders fills it up. You can pick whole folders, date ranges, the last N months, or the newest N GB.
- **Paths stay the same.** The cache takes over the old mount point, and the NFS share moves to a hidden path next to it (`/mnt/nas` → `/mnt/.nas-raw`). XnView keeps its catalog, ratings and labels.

### Install

Requires a recent rclone: the version in Ubuntu 24.04 / Mint 22 `apt` (1.60) is too old. Tested with 1.76. Install the current one with:

```bash
sudo -v ; curl https://rclone.org/install.sh | sudo bash
```

Then:

```bash
cp nas-offline nas-prefetch ~/.local/bin/
cp nas-offline.conf.example ~/.config/nas-offline.conf   # then edit it, see below

# Close XnView and file managers that use the share, then:
sudo ./nas-offline-setup.sh /mnt/nas    # moves the NFS mount to /mnt/.nas-raw
nas-offline install                     # starts the mount and the sync timer
nas-offline sync -g                     # first load of the offline folders, with a progress window
```

`nas-offline install` adds three systemd user units: the mount (`nas-offline-mount.service`), which starts at login once the NAS is reachable, and a timer that loads the offline folders every `SYNC`, skipping runs while the NAS can't be reached. Run `install` again after changing `CACHE_*`, `SYNC` or the paths.

### Coming from the FS-Cache setup

The rclone cache is separate from FS-Cache, but files already in FS-Cache don't have to be downloaded again: the offline cache reads them through the NFS mount, which serves them from the local FS-Cache copy. Both caches need disk space until the switch is complete:

1. Set `CACHE_MIN_FREE=5%` for now. That is below the point where cachefilesd starts removing its files (7% free). As the new cache grows, cachefilesd frees space by removing its least recently used files, and the room for offline folders grows with each sync.
2. Once `nas-offline status` shows your offline folders at 100%, turn off FS-Cache. This deletes its files:
   ```bash
   sudo ./nas-offline-setup.sh --drop-fscache /mnt/nas
   ```
3. Set `CACHE_MIN_FREE` back to `10%` if you like, and run `nas-offline install`.

**Timeshift (and other system snapshots):** `/var/cache/fscache` is not excluded from Timeshift by default, so snapshots taken while FS-Cache was active can hold a full copy of it, tens of GB that `--drop-fscache` does not free. Check with:

```bash
sudo du -shc /timeshift/snapshots/*/localhost/var/cache/fscache
```

Remove those folders from the snapshots (they only hold copies of NAS files), or delete the snapshots in Timeshift, and add `/var/cache/fscache/**` to Timeshift's filters. The offline cache itself is in your home folder, which Timeshift skips by default.

### Using it

Keep using the same folder as before (`/mnt/nas`) in XnView MP, your file manager and other programs. Never work in `/mnt/.nas-raw`: that bypasses the cache, and an edit there can be overwritten by a pending upload of the same file.

- **Offline folders** open from the local disk, also when the connection to the NAS drops. Ratings, color labels, categories and other edits save instantly and are uploaded `SYNC` after the last change.
- **Other folders on the NAS** are all there too and work the same way, except that a file is fetched from the NAS the first time you open it. It stays in the cache while there is room, and the least recently used ones are removed when the cache is full. Saving is instant here as well, and files waiting for upload are never removed.
- **To keep another folder offline**, add an `offline` line to `~/.config/nas-offline.conf`. It is loaded at the next sync. `nas-offline status` shows whether everything fits; if not, raise `CACHE_MAX` and run `nas-offline install`.
- **To view a folder quickly just once**, use **Open with → Prefetch folder** (see [XnView MP integration](#xnview-mp-integration)). It loads the folder into the cache without keeping it there permanently.
- **Copying many files to or from the NAS** works, but is faster on the NAS itself or through its web interface, since everything copied in is uploaded once more.

### Settings

`~/.config/nas-offline.conf` (see `nas-offline.conf.example`):

```bash
MOUNT=/mnt/nas              # where the NAS appears
SOURCE=/mnt/.nas-raw        # the NFS mount underneath
CACHE_MAX=40G               # most the cache may use: a size, or a percentage of the disk (25%)
CACHE_MIN_FREE=10%          # always leave this much of the disk free: a percentage or a size
BROWSE_RESERVE=10%          # part of CACHE_MAX kept for browsing outside the offline folders
SYNC=5m                     # upload delay after the last edit, and how often folders are refreshed
BANDWIDTH=50%               # limit for loading offline folders (as nas-prefetch -b)

offline "Photos" LAST=12m                         # the last 12 months, moving along by itself
offline "Photos" FROM=dec-25 TO=jan-26            # 1 Dec 2025 - 31 Jan 2026
offline "Photos" FROM=2019 TO=2020 PHOTOS_ONLY=yes
offline "Work" NEWEST=5G                          # the newest 5 GB
```

- **Folders** are relative to `MOUNT`, and subfolders are included. Lines for the same folder with different ranges add up.
- **Dates** can be written as `2025`, `2025-12`, `2025-12-03`, `dec-25` or `dec-2025`. Dutch month names work too (`mrt-26`, `okt-25`). `FROM` takes the first day of a year or month and `TO` the last day. `LAST` takes days, weeks, months or years: `30d`, `8w`, `12m`, `2y`.
- **Date ranges use the date at the start of the file name** (`2025-12-03_14-42-02_pixel.jpg`). Files without one are left out. Folders named after a year outside the range are skipped without being listed, which saves time over a slow link.
- **When the offline folders don't fit**, the newest files are kept, and `nas-offline status` shows how far back that reaches. `NEWEST` and the "newest first" order use the date in the file name, or the file's modification time when there is none.

### Commands

```bash
nas-offline              # status: cache use, files waiting for upload, how much of each folder is offline
nas-offline --rescan     # the same, after listing the folders again
nas-offline sync [-g]    # load the offline folders now (-g: progress window)
nas-offline reachable    # whether the NAS can be reached now (exit status 1 if not)
nas-offline uninstall    # remove the systemd units (refuses while uploads are pending)
```

### How it behaves

- **Changes made on other devices** show up at the next sync (every `SYNC`), or later if the NFS mount caches attributes for longer (`actimeo` in `/etc/fstab`, in seconds). If a photo is changed on the NAS while your own edit of it is still waiting for upload, your upload wins.
- **Uploads are not bandwidth-limited.** rclone cannot limit uploads separately when the source is a local folder, and limiting everything would slow down browsing. Only edited files are uploaded.
- **Offline files are kept by marking them as recently used.** rclone removes the least recently used files when the cache is full. When the cache is over 80% full, each sync reads one byte of every offline file, so other files are removed first. The `BROWSE_RESERVE` keeps the offline folders from taking the whole cache.
- **Syncs only run while the NAS can be reached.** Before each sync, `nas-offline` connects to the NAS's NFS port (2049) and skips the run if there's no answer within 3 seconds. Without that, listing the offline folders would hang until the connection came back. The timer tries again `SYNC` later. Offline folders and pending uploads are unaffected: rclone keeps trying failed uploads itself.
- **Folder listings are kept until the next successful sync.** Browsing offline folders therefore never waits for the NAS. Each sync refreshes the folders that hold offline files, and has the other folders read again when you next open them.
- **If the connection drops while you browse other folders**, files that are not cached give an error after about 20 seconds (with `timeo=30`; NFS's default takes minutes) instead of freezing the program, because the NFS mount uses `softerr`. A folder opened during that time can look empty until the first sync after the connection is back. For a setup made before `softerr` was added, run `sudo ./nas-offline-setup.sh --softerr /mnt/nas` once.
- **If the NAS can't be reached at login**, the mount waits up to 10 minutes and then retries every 30 seconds. Until it is up, the mount point is an empty folder.

### Undo

```bash
sudo ./nas-offline-setup.sh --undo /mnt/nas   # refuses while edits are waiting for upload
```

This stops the offline cache and moves the NFS mount back. The cache files stay in `~/.cache/nas-offline` until you delete them.

## Undo

```bash
sudo cp /etc/fstab.bak-nas-cache /etc/fstab
sudo rm /etc/udev/rules.d/99-nfs-readahead.rules
sudo apt remove cachefilesd
```

Then remount the share or reboot.

## License

MIT
