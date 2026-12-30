#!/usr/bin/env python3
"""Archive Desktop and optionally older Downloads items to Google Drive.

The menu bar app installs this file as a per-user LaunchAgent helper.
Preview is read-only. Executed runs copy, check, then clear verified local files.
"""

import argparse
import datetime as dt
import fcntl
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path


HOME = Path.home()
DESKTOP = HOME / "Desktop"
DOWNLOADS = HOME / "Downloads"
ARCHIVE = HOME / "DesktopArchive"
SUPPORT = HOME / "Library/Application Support/DesktopArchiveDrive"
SETTINGS = SUPPORT / "settings.json"
STATUS = SUPPORT / "status.json"
LOCK = Path("/tmp") / f"desktop-archive-drive-{os.getuid()}.lock"
TAG_XATTR = "com.apple.metadata:_kMDItemUserTags"
DOWNLOAD_MIN_AGE = dt.timedelta(days=7)
INCOMPLETE_SUFFIXES = (".crdownload", ".download", ".part", ".partial", ".tmp")
FINDER_METADATA = {".DS_Store", ".localized"}


def read_json(path, default):
    try:
        return json.loads(path.read_text())
    except FileNotFoundError:
        return default


def write_json(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(value, indent=2) + "\n")
    tmp.replace(path)


def now():
    return dt.datetime.now(dt.timezone.utc)


def run(*args):
    print("+", " ".join(map(str, args)), flush=True)
    subprocess.run(args, check=True)


def tag_status(path):
    result = subprocess.run(["xattr", "-p", TAG_XATTR, str(path)], capture_output=True)
    if result.returncode == 0:
        return "tagged" if result.stdout else "untagged"
    if b"No such xattr" in result.stderr or b"No such attribute" in result.stderr:
        return "untagged"
    return "unknown"  # Leave unreadable items on the Desktop.


def desktop_candidates():
    return [p for p in sorted(DESKTOP.iterdir(), key=lambda p: p.name.lower())
            if not p.name.startswith(".") and not p.is_symlink()
            and tag_status(p) == "untagged"]


def stage_desktop(execute):
    destination = ARCHIVE / now().astimezone().strftime("%Y %B")
    candidates = desktop_candidates()
    print(f"Desktop: {len(candidates)} eligible items -> {destination}")
    staged = 0
    for src in candidates:
        target = destination / src.name
        if target.exists() or target.is_symlink():
            print(f"SKIP name collision: {src.name}")
            continue
        print(f"  {src.name}")
        if execute:
            destination.mkdir(parents=True, exist_ok=True)
            src.rename(target)
            staged += 1
    return staged


def settled_download(path, cutoff):
    """Require every item in a directory to be old enough to move safely."""
    if path.is_symlink() or path.name.lower().endswith(INCOMPLETE_SUFFIXES):
        return False
    try:
        if path.is_dir():
            children = [child for child in path.iterdir()
                        if child.name not in FINDER_METADATA]
            return bool(children) and all(settled_download(child, cutoff) for child in children)
        if dt.datetime.fromtimestamp(path.stat().st_mtime, dt.timezone.utc) > cutoff:
            return False
        return path.is_file()
    except OSError:
        return False


def stage_downloads(execute):
    cutoff = now() - DOWNLOAD_MIN_AGE
    destination = ARCHIVE / "Downloads" / now().astimezone().strftime("%Y %B")
    candidates = [p for p in sorted(DOWNLOADS.iterdir(), key=lambda p: p.name.lower())
                  if not p.name.startswith(".") and settled_download(p, cutoff)
                  and tag_status(p) == "untagged"]
    print(f"Downloads: {len(candidates)} eligible items (older than 7 days) -> {destination}")
    staged = 0
    for src in candidates:
        target = destination / src.name
        if target.exists() or target.is_symlink():
            print(f"SKIP name collision: {src.name}")
            continue
        print(f"  {src.name}")
        if execute:
            destination.mkdir(parents=True, exist_ok=True)
            src.rename(target)
            staged += 1
    return staged


def inventory():
    count = total = 0
    if not ARCHIVE.exists():
        return count, total
    for root, dirs, files in os.walk(ARCHIVE, followlinks=False):
        for name in files:
            if name in FINDER_METADATA:
                continue
            path = Path(root) / name
            count += 1
            if not path.is_symlink():
                total += path.stat().st_size
        # rclone --links stores symlinked directories as .rclonelink files.
        count += sum((Path(root) / name).is_symlink() for name in dirs)
    return count, total


def preflight(remote):
    if not shutil.which("rclone"):
        raise RuntimeError("rclone is missing from PATH")
    run("rclone", "lsd", f"{remote}:", "--max-depth", "1")
    run("rclone", "about", f"{remote}:")


def transfer(remote, execute, clear_local):
    count, total = inventory()
    print(f"Local archive: {count} entries, {total / 1024**3:.2f} GiB")
    if not count:
        return
    dest = f"{remote}:DesktopArchive"
    # Finder changes metadata while folders are viewed. It is not archival content.
    filters = ["--exclude", ".DS_Store", "--exclude", "**/.DS_Store",
               "--exclude", ".localized", "--exclude", "**/.localized"]
    common = ["--checksum", "--links", "--immutable", "--transfers", "6", *filters]
    progress = (["--progress", "--stats", "5s"] if sys.stderr.isatty()
                else ["--stats", "2s", "--stats-one-line",
                      "--stats-log-level", "NOTICE"])
    if not execute:
        print(f"Would copy to {dest}, verify, then "
              + ("clear verified local files" if clear_local else "retain local files"))
        return
    run("rclone", "copy", str(ARCHIVE), dest, *common, *progress)
    run("rclone", "check", str(ARCHIVE), dest,
        "--one-way", "--links", "--checkers", "4", *filters, *progress)
    print("Remote filenames, sizes and hashes match the local archive.")
    if clear_local:
        run("rclone", "move", str(ARCHIVE), dest, *common,
            "--delete-empty-src-dirs", *progress)
        prune_finder_metadata()
        print("Verified local files cleared.")


def prune_finder_metadata():
    """Remove only metadata left in otherwise empty staging directories."""
    if not ARCHIVE.exists():
        return
    for root, _, _ in os.walk(ARCHIVE, topdown=False, followlinks=False):
        folder = Path(root)
        entries = list(folder.iterdir())
        if entries and all(p.is_file() and not p.is_symlink()
                           and p.name in FINDER_METADATA for p in entries):
            for path in entries:
                path.unlink()
        if not any(folder.iterdir()):
            folder.rmdir()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("auto", "run", "migrate"))
    parser.add_argument("--execute", action="store_true")
    parser.add_argument("--clear-local", action="store_true")
    parser.add_argument("--source", choices=("desktop", "downloads", "both"),
                        help="One-shot source selection; scheduled runs use settings")
    args = parser.parse_args()
    settings = read_json(SETTINGS, {})
    remote = settings.get("remote", "stardotbmp")
    period = int(settings.get("period_days", 7))
    if not 1 <= period <= 365:
        raise ValueError("period_days must be between 1 and 365")
    if args.mode == "auto":
        if not settings.get("enabled", False):
            print("Schedule disabled")
            return
        previous = read_json(STATUS, {}).get("last_success")
        if previous and now() - dt.datetime.fromisoformat(previous) < dt.timedelta(days=period):
            print(f"Not due yet (every {period} days)")
            return
    with LOCK.open("w") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print("Another archive run is active; retry next hour")
            return
        started = now().isoformat()
        if args.execute:
            previous = read_json(STATUS, {})
            write_json(STATUS, {**previous, "last_started": started,
                                "last_result": "Running"})
            print(f"Archive run started: {started}", flush=True)
        try:
            if args.execute:
                preflight(remote)
            if args.mode != "migrate":
                source = args.source or ("both" if settings.get("archive_downloads", False)
                                         else "desktop")
                if source in ("desktop", "both"):
                    stage_desktop(args.execute)
                if source in ("downloads", "both"):
                    stage_downloads(args.execute)
            transfer(remote, args.execute, args.clear_local)
        except Exception as exc:
            if args.execute:
                previous = read_json(STATUS, {})
                write_json(STATUS, {**previous, "last_result": f"Failed: {exc}"})
            raise
        if args.execute:
            previous = read_json(STATUS, {})
            write_json(STATUS, {**previous, "last_success": now().isoformat(),
                                "last_result": "Verified and archived"})


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, RuntimeError, subprocess.CalledProcessError) as exc:
        print(f"Archive stopped: {exc}", file=sys.stderr)
        sys.exit(1)
