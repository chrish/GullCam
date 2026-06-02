"""
Detect continuous recording sessions (batches) from GoPro EXIF metadata.

GoPro cameras number files sequentially (G001XXXX.JPG) and fill folders in
order (100GOPRO → 101GOPRO → …). A single recording session produces an
unbroken run of incrementing file numbers, possibly spanning several folders.
When the camera is stopped, photos are dumped, and a new session starts, the
counter continues from where it left off — but the same counter range may
appear again if the SD card was formatted between uses.

This script reads metadata.june.csv (produced by extract_gopro_metadata.sh),
walks every file in (folder, sequence) order, and groups them into sessions
using a greedy chain: each file's successor is the next seq number in the same
folder, or in the next folder if the current one is exhausted. The result is
written to gopro_batch_output.txt as one line per batch.
"""
import csv
import re
import os
from collections import defaultdict

path = 'metadata.june.csv'
rows = []
with open(path, newline='') as f:
    reader = csv.DictReader(f)
    for r in reader:
        fn = r['FileName']
        d = r['Directory']
        m = re.match(r'G(\d{7})\.JPG$', fn, re.IGNORECASE)
        if not m:
            continue
        rows.append((d, int(m.group(1))))

rows.sort(key=lambda x: (x[0], x[1]))
bydir = defaultdict(list)
for d, seq in rows:
    bydir[d].append(seq)

dirs = sorted(bydir.keys())
seqs_by_dir = {d: set(seqs) for d, seqs in bydir.items()}
flat = [(d, seq) for d in dirs for seq in sorted(seqs_by_dir[d])]
used = set()
batches = []
for d0, seq0 in flat:
    if (d0, seq0) in used:
        continue
    curr = (d0, seq0)
    used.add(curr)
    while True:
        nextseq = curr[1] + 1
        found = None
        for d in dirs[dirs.index(curr[0]):]:
            if nextseq in seqs_by_dir[d] and (d, nextseq) not in used:
                found = (d, nextseq)
                break
        if not found:
            break
        used.add(found)
        curr = found
    batches.append((d0, seq0, curr[0], curr[1]))

batches.sort(key=lambda b: (dirs.index(b[0]), b[1]))
with open('gopro_batch_output.txt', 'w') as out:
    out.write('batch_count %d\n' % len(batches))
    for i, (d0, s0, d1, e1) in enumerate(batches, 1):
        count = 0
        seq = s0
        dindex = dirs.index(d0)
        d = d0
        while True:
            if seq in seqs_by_dir[d]:
                count += 1
                seq += 1
                continue
            found = False
            for d2 in dirs[dindex + 1:]:
                if seq in seqs_by_dir[d2]:
                    d = d2
                    dindex = dirs.index(d2)
                    found = True
                    break
            if not found:
                break
        out.write('%d,%s,%d,%s,%d,%d\n' % (i, os.path.basename(d0), s0, os.path.basename(d1), e1, count))
