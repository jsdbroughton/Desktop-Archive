# Desktop Archive Drive

A small macOS menu bar utility for a Google Drive archive. It invokes rclone's
Drive API remote named `stardotbmp` directly. Google Drive for desktop
does not need to run.

## Install and use

1. Configure an rclone Google Drive remote named `stardotbmp`. To migrate an
   existing `~/DesktopArchive`, run `python3 archive.py migrate --execute`
   from this source directory. That copies and checks while retaining local
   files. After inspecting the Drive result, run
   `python3 archive.py migrate --execute --clear-local` to clear verified local
   files. Do not enable the schedule while the first upload is still running.
2. Unzip the release and move `Desktop Archive Drive.app` to Applications.
   Open it. It has no Dock window; click the archive box in the menu bar to
   open its compact status popover. Select **Archive… → Desktop** once and allow
   Desktop access when macOS asks. The schedule uses that app identity.
3. Use the **Archive automatically** switch to enable the schedule. Enter a whole
   number of days (1–365) and choose **Save** to change the interval. The
   default is 7 days.
4. Use **Archive…** to choose Desktop, Downloads, or both for this run.
   This choice does not change the schedule. **Activity…** opens the full
   log. The popover shows the current transfer phase, amount, rate and ETA
   when available, then the last verification and next scheduled run.
   **Include Downloads in schedule** is optional and off by default. Turn it on
   to add untagged Downloads items older than seven days to automatic runs.
   Manual Downloads runs also apply the seven-day age rule. macOS may ask for
   Downloads access when you enable the schedule option or choose a manual run.
5. Turn on **Launch at login** if you want the menu bar app to appear when you sign
   in. macOS may ask you to approve it in **System Settings → General → Login
   Items & Extensions**. Untick it to stop launching the app at login.

**Open local archive** in the bottom row opens `~/DesktopArchive` in Finder
when files are staged there. The action is disabled when that folder does not
exist, as it normally will not after a verified transfer clears local files.

The app installs a per-user LaunchAgent that launches the app's own executable,
which starts the bundled worker. It wakes hourly and checks whether
the chosen interval has elapsed since the last successful run. It does not
need to remain open, but the Mac must be on and connected. A missed interval
is retried on the next hourly check. Turning off Automatic archive removes that job.
The login setting is separate: the schedule still works when the menu bar app
is closed or Launch at Login is off.
Uploads use up to six concurrent file transfers.
Terminal runs show a live rclone progress display with active filenames, speed
and completed bytes. Background runs write a compact activity update every
2 seconds to the log and status popover.

## What moves

Visible, untagged top-level Desktop items are moved into the local
`~/DesktopArchive/YYYY Month` folder. Hidden items, Finder-tagged items,
top-level symlinks and same-name collisions stay on the Desktop. The helper
places eligible Downloads items under `~/DesktopArchive/Downloads/YYYY Month`,
which appears at `stardotbmp:DesktopArchive/Downloads/YYYY Month`. It skips
hidden and tagged items, symlinks, partial downloads and any directory with
a recently modified item. The schedule option does not constrain manual runs.
Finder's `.DS_Store` and `.localized` metadata are ignored when checking
whether a folder is old enough; viewing a folder must not postpone its archive.
The same metadata is excluded from copy, verification and local cleanup so a
Finder update during transfer cannot make verification fail.
The helper
copies local archive files to `stardotbmp:DesktopArchive`, checks each file
against Drive, then removes matching local files. An error leaves the source
in the local archive. It never deletes remote files.

Finder tags, resource forks and other extended attributes are not preserved
in Drive. Symlinks within archived folders become `.rclonelink` files and need
rclone for restoration. Do not use the utility as a full macOS backup.

The app stores settings, logs and the helper under
`~/Library/Application Support/DesktopArchiveDrive/`. Its LaunchAgent is
`~/Library/LaunchAgents/com.jonathon.desktop-archive-drive.plist`.
The existing rclone remote and credentials remain in rclone's own config.

### Upgrading from 0.1

Quit the old menu bar app. Move the 0.2 app to Applications, replacing the old
copy if present, then open it. Select **Archive Now** to request Desktop access.
If macOS already denied it, enable Desktop access for Desktop Archive Drive in
**System Settings → Privacy & Security → Files and Folders**. Save the schedule
again; this replaces the old job that launched Python directly. The new app
has a Finder icon.

## Build from source

Run `sh build.sh` with Xcode command line tools installed. The built app is
under `build/`. The app is locally built and not Apple notarized. If macOS
asks, use Finder's **Open** action and review the prompt.

## Current limits

- The build and icon are validated locally. Desktop and Downloads runs have
  completed with Drive verification on this Mac.
- If macOS blocks Desktop access, use **System Settings → Privacy & Security →
  Files and Folders** to allow Desktop access for Desktop Archive Drive. Then
  choose **Archive… → Desktop** and inspect **Activity…**.
- Closing the menu bar app does not disable the scheduled job. Turn off
  **Archive automatically** to stop automatic runs.
