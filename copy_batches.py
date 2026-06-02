#!/usr/bin/env python3
"""
Copy each GoPro recording session into its own numbered directory.

GoPro file numbers increment continuously across folders (100GOPRO → 101GOPRO
→ …) and never reset between sessions unless the SD card is formatted. This
means multiple independent recording sessions can share the same folder tree,
with their files interleaved by folder but distinguishable by sequence number.

This script re-runs the same greedy chain-detection used in gopro_batch.py
(with X0000-skip handling: GoPro never writes GXXX0000.JPG, so a gap of 2 at
a X9999 → Y0001 boundary is treated as continuous rather than a session break)
and copies each detected session into /Volumes/Min/Batches/<n>.

Copying is done with one rsync --files-from call per (batch, source-folder)
pair rather than one cp per file, which is significantly faster for large
batches while remaining explicit about exactly which files are transferred.
"""

import argparse
import csv
import os
import re
import subprocess
import sys
import tempfile

DEST_BASE = "/Volumes/Min/Batches"
CSV_PATH = os.path.join(os.path.dirname(__file__), "metadata.june.csv")


def load_files(csv_path):
    files = []
    with open(csv_path, newline="", encoding="utf-8") as f:
        reader = csv.reader(f)
        next(reader)  # skip header
        for row in reader:
            if len(row) < 3:
                continue
            directory, filename = row[1], row[2]
            m = re.match(r"G(\d+)\.JPG$", filename, re.IGNORECASE)
            if not m:
                continue
            seq = int(m.group(1))
            fm = re.search(r"(\d{3})GOPRO", directory)
            if not fm:
                continue
            folder_num = int(fm.group(1))
            files.append((folder_num, seq, filename, directory))
    return files


def detect_sessions(files):
    unvisited = {(f, s): (fn, d) for f, s, fn, d in files}
    sorted_keys = sorted(unvisited)
    sessions = []

    for start_key in sorted_keys:
        if start_key not in unvisited:
            continue
        session = [start_key]
        del unvisited[start_key]
        folder, seq = start_key

        while True:
            found = None
            # Try seq+1 in same folder, then next folder.
            # At X9999 boundaries also try seq+2 (GoPro skips GXXX0000).
            candidates = [(folder, seq + 1), (folder + 1, seq + 1)]
            if seq % 10000 == 9999:
                candidates += [(folder, seq + 2), (folder + 1, seq + 2)]
            for nf, ns in candidates:
                if (nf, ns) in unvisited:
                    found = (nf, ns)
                    break
            if found:
                session.append(found)
                del unvisited[found]
                folder, seq = found
            else:
                break

        sessions.append(session)

    return sessions, {(f, s): (fn, d) for f, s, fn, d in files}


def files_by_source_dir(session, key_map):
    """Return {source_dir: [filename, ...]} for the files in this session."""
    by_dir = {}
    for key in session:
        fn, d = key_map[key]
        by_dir.setdefault(d, []).append(fn)
    return by_dir


def run_rsync(src_dir, filenames, dest_dir, dry_run):
    """Run one rsync call for all filenames from src_dir into dest_dir."""
    with tempfile.NamedTemporaryFile(mode="w", suffix=".txt", delete=False) as tmp:
        tmp.write("\n".join(filenames))
        tmp_path = tmp.name

    try:
        cmd = [
            "rsync",
            "--files-from", tmp_path,
            "--archive",
            "--no-relative",
        ]
        if dry_run:
            cmd.append("--dry-run")
        cmd += [src_dir + "/", dest_dir + "/"]

        result = subprocess.run(cmd, capture_output=True, text=True)
        if result.returncode != 0:
            print(f"  ERROR from rsync: {result.stderr.strip()}", file=sys.stderr)
        elif dry_run and result.stdout.strip():
            for line in result.stdout.strip().splitlines():
                print(f"    {line}")
    finally:
        os.unlink(tmp_path)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dest", default=DEST_BASE,
                        help=f"Destination base path (default: {DEST_BASE})")
    parser.add_argument("--dry-run", action="store_true",
                        help="Show what would be copied, write nothing")
    parser.add_argument("--batches", type=str, default=None,
                        help="Comma-separated batch numbers to copy (default: all)")
    args = parser.parse_args()

    files = load_files(CSV_PATH)
    sessions, key_map = detect_sessions(files)

    requested = None
    if args.batches:
        requested = set(int(x) for x in args.batches.split(","))

    print(f"Detected {len(sessions)} batches from {len(files)} files.")
    if args.dry_run:
        print("DRY RUN — no files will be written.\n")

    for batch_num, session in enumerate(sessions, 1):
        if requested and batch_num not in requested:
            continue

        dest_dir = os.path.join(args.dest, str(batch_num))
        start_fn = key_map[session[0]][0]
        end_fn = key_map[session[-1]][0]
        print(f"Batch {batch_num}: {len(session):>6} files  "
              f"{start_fn} → {end_fn}  →  {dest_dir}")

        if not args.dry_run:
            os.makedirs(dest_dir, exist_ok=True)

        by_dir = files_by_source_dir(session, key_map)
        for src_dir in sorted(by_dir):
            filenames = sorted(by_dir[src_dir])
            folder_name = os.path.basename(src_dir)
            print(f"  {folder_name}: {len(filenames)} files")
            run_rsync(src_dir, filenames, dest_dir, args.dry_run)

    print("\nDone.")


if __name__ == "__main__":
    main()
