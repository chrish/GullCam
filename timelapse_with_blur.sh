#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<EOF
Usage: $0 [options]

Create a timelapse movie from an image sequence while blurring the top portion of each frame.

By default, images are read from batch directories under --batches-dir in numerical order
(1, 2, 3, …). Use --input to override with an explicit pattern instead.

Options:
  --batches-dir DIR       Root directory containing numbered batch folders (default: /Volumes/Min/Batches)
  --input PATTERN         Override batch dirs with an explicit glob or printf pattern,
                          e.g. "/Volumes/Min/Sekv/*.JPG" or "/Volumes/Min/Sekv/%04d.JPG"
  --output FILE           Output video file (default: /Volumes/Min/Render/_film.mp4)
  --duration SECONDS      Seconds per image in the timelapse (default: 0.1)
  --fps N                 Optional alias for 1/SECONDS
  --test                  Encode only the first 1000 frames
  --frames N              Number of frames in test mode (default: 1000)
  --shorttest             Shortcut: --test --frames 100
  --longertest            Shortcut: --test --frames 5000
  --blur-fraction F       Fraction of image height to blur at top (default: 0.31)
  --blur-radius R         Box blur radius (default: 20)
  --blur-power P          Box blur power (default: 1)
  --sort-by MODE          Sort files within each batch by filename or date (default: filename)
  --encoder MODE          'fast' uses h264_videotoolbox (Apple HW, ~10x faster, default)
                          'quality' uses libx264 (software, better compression efficiency)
  --verbose               Print debug information and generated ffmpeg concat list
  --help                  Show this message and exit

Examples:
  $0                                               # all batches, fast encoder
  $0 --test                                        # first 1000 frames across batches
  $0 --encoder quality                             # final render with libx264
  $0 --input '/Volumes/Min/Sekv/*.JPG'             # explicit pattern, bypass batches
  $0 --batches-dir /Volumes/Other/Batches --test
EOF
}

if [[ ${#@} -eq 0 ]]; then
  usage
  exit 1
fi

BATCHES_DIR="/Volumes/Min/Batches"
INPUT_PATTERN=""
INPUT_EXPLICIT=0
OUTPUT_FILE=""
DURATION=0.1
TEST_MODE=0
TEST_FRAMES=1000
BLUR_FRACTION=0.31
BLUR_RADIUS=20
BLUR_POWER=1
SORT_BY="filename"
ENCODER="fast"
RENDER_DIR="/Volumes/Min/Render"
VERBOSE=0

set_duration_from_fps() {
  local fps_value="$1"
  if [[ -z "$fps_value" || "$fps_value" == "0" ]]; then
    echo "Error: --fps must be a non-zero number." >&2
    exit 1
  fi
  DURATION=$(awk "BEGIN {printf \"%.6f\", 1/$fps_value}")
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --batches-dir)
      BATCHES_DIR="$2"
      shift 2
      ;;
    --input)
      INPUT_PATTERN="$2"
      INPUT_EXPLICIT=1
      shift 2
      ;;
    --output)
      OUTPUT_FILE="$2"
      shift 2
      ;;
    --duration)
      DURATION="$2"
      shift 2
      ;;
    --fps)
      set_duration_from_fps "$2"
      shift 2
      ;;
    --test)
      TEST_MODE=1
      shift
      ;;
    --shorttest)
      TEST_MODE=1
      TEST_FRAMES=100
      shift
      ;;
    --longertest)
      TEST_MODE=1
      TEST_FRAMES=5000
      shift
      ;;
    --frames)
      TEST_FRAMES="$2"
      shift 2
      ;;
    --blur-fraction)
      BLUR_FRACTION="$2"
      shift 2
      ;;
    --blur-radius)
      BLUR_RADIUS="$2"
      shift 2
      ;;
    --blur-power)
      BLUR_POWER="$2"
      shift 2
      ;;
    --sort-by)
      SORT_BY="$2"
      shift 2
      ;;
    --encoder)
      ENCODER="$2"
      shift 2
      ;;
    --verbose)
      VERBOSE=1
      shift
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1"
      usage
      exit 1
      ;;
  esac
done

if [[ -z "$OUTPUT_FILE" ]]; then
  OUTPUT_FILE="$RENDER_DIR/_film.mp4"
elif [[ "$OUTPUT_FILE" != */* ]]; then
  OUTPUT_FILE="$RENDER_DIR/$OUTPUT_FILE"
fi

# Append timestamp to filename for versioning
TIMESTAMP=$(date +'%F.%H-%M-%S')
OUT_DIR=$(dirname "$OUTPUT_FILE")
OUT_BASE=$(basename "$OUTPUT_FILE")
if [[ "$OUT_BASE" == *.* ]]; then
  NAME="${OUT_BASE%.*}"
  EXT="${OUT_BASE##*.}"
  OUTPUT_FILE="$OUT_DIR/${NAME}.${TIMESTAMP}.${EXT}"
else
  OUTPUT_FILE="$OUT_DIR/${OUT_BASE}.${TIMESTAMP}"
fi

mkdir -p "$(dirname "$OUTPUT_FILE")"

if ! command -v ffmpeg >/dev/null 2>&1; then
  echo "Error: ffmpeg is required but not installed or not in PATH." >&2
  exit 1
fi

if [[ "$DURATION" == "0" ]]; then
  echo "Error: --duration must be greater than zero." >&2
  exit 1
fi

if [[ "$SORT_BY" != "filename" && "$SORT_BY" != "date" ]]; then
  echo "Error: --sort-by must be 'filename' or 'date'." >&2
  exit 1
fi

case "$ENCODER" in
  fast)
    VIDEO_CODEC=("h264_videotoolbox")
    echo "Encoder: h264_videotoolbox (fast, Apple HW)"
    ;;
  quality)
    VIDEO_CODEC=("libx264" "-crf" "23" "-preset" "slow")
    echo "Encoder: libx264 (quality, software)"
    ;;
  *)
    echo "Error: --encoder must be 'fast' or 'quality'." >&2
    exit 1
    ;;
esac

FRAME_RATE=$(awk "BEGIN {printf \"%.6f\", 1/$DURATION}")

if [[ "$TEST_MODE" -eq 1 ]]; then
  FRAME_LIMIT_ARGS=("-frames:v" "$TEST_FRAMES")
  LIMIT_ARG="$TEST_FRAMES"
  echo "Test mode: encoding first $TEST_FRAMES frames only."
else
  FRAME_LIMIT_ARGS=()
  LIMIT_ARG=""
fi

# Use ffmpeg filter chain to blur the top region and overlay it back.
FILTER="[0:v]split=2[base][top];[top]crop=iw:ih*${BLUR_FRACTION}:0:0,boxblur=luma_radius=${BLUR_RADIUS}:luma_power=${BLUR_POWER}[blurred];[base][blurred]overlay=0:0"

# Numbered printf pattern — hand straight to ffmpeg without a concat list.
if [[ "$INPUT_EXPLICIT" -eq 1 && "$INPUT_PATTERN" == *%* ]]; then
  CMD=(ffmpeg -y -framerate "$FRAME_RATE" -i "$INPUT_PATTERN")
  CMD+=("${FRAME_LIMIT_ARGS[@]}" -filter_complex "$FILTER" -c:v "${VIDEO_CODEC[@]}" -pix_fmt yuv420p -r "$FRAME_RATE" "$OUTPUT_FILE")
  echo "Running: ${CMD[*]}"
  exec "${CMD[@]}"
fi

# Glob or batch mode — build a concat list via Python.
LIST_FILE=$(mktemp /tmp/timelapse_glob_list.XXXXXX)
trap 'rm -f "$LIST_FILE"' EXIT

if [[ "$INPUT_EXPLICIT" -eq 1 ]]; then
  # Explicit glob pattern supplied by the user.
  python3 - "glob" "$INPUT_PATTERN" "$LIMIT_ARG" "$DURATION" "$SORT_BY" <<'PY' >"$LIST_FILE"
import glob, os, re, shlex, sys

mode = sys.argv[1]

def natural_key(name):
    parts = re.split(r'([0-9]+)', name)
    return [int(p) if p.isdigit() else p.lower() for p in parts]

if mode == 'glob':
    pattern, limit_str, duration, sort_by = sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5]
    limit = int(limit_str) if limit_str else None
    files = glob.glob(pattern)
    if sort_by == 'date':
        files = sorted(files, key=os.path.getmtime)
    else:
        files = sorted(files, key=lambda fn: natural_key(os.path.basename(fn)))
    if limit is not None:
        files = files[:limit]
else:  # batches
    limit_str, duration = sys.argv[2], sys.argv[3]
    dirs = sys.argv[4:]
    limit = int(limit_str) if limit_str else None
    files = []
    for d in dirs:
        batch = glob.glob(os.path.join(d, '*.JPG')) + glob.glob(os.path.join(d, '*.jpg'))
        batch.sort(key=lambda fn: natural_key(os.path.basename(fn)))
        files.extend(batch)
        if limit is not None and len(files) >= limit:
            files = files[:limit]
            break

for fn in files:
    print("file " + shlex.quote(fn))
    print("duration " + duration)
PY

else
  # Default: read batch directories in numerical order.
  mapfile -t BATCH_DIRS < <(find "$BATCHES_DIR" -maxdepth 1 -mindepth 1 -type d | sort -V)

  if [[ ${#BATCH_DIRS[@]} -eq 0 ]]; then
    echo "Error: no batch directories found in $BATCHES_DIR" >&2
    exit 1
  fi

  echo "Using ${#BATCH_DIRS[@]} batch directories from $BATCHES_DIR:"
  for d in "${BATCH_DIRS[@]}"; do
    count=$(find "$d" -maxdepth 1 -iname '*.jpg' | wc -l | tr -d ' ')
    echo "  $(basename "$d"): $count images"
  done

  python3 - "batches" "$LIMIT_ARG" "$DURATION" "${BATCH_DIRS[@]}" <<'PY' >"$LIST_FILE"
import glob, os, re, shlex, sys

mode = sys.argv[1]

def natural_key(name):
    parts = re.split(r'([0-9]+)', name)
    return [int(p) if p.isdigit() else p.lower() for p in parts]

if mode == 'glob':
    pattern, limit_str, duration, sort_by = sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5]
    limit = int(limit_str) if limit_str else None
    files = glob.glob(pattern)
    if sort_by == 'date':
        files = sorted(files, key=os.path.getmtime)
    else:
        files = sorted(files, key=lambda fn: natural_key(os.path.basename(fn)))
    if limit is not None:
        files = files[:limit]
else:  # batches
    limit_str, duration = sys.argv[2], sys.argv[3]
    dirs = sys.argv[4:]
    limit = int(limit_str) if limit_str else None
    files = []
    for d in dirs:
        batch = glob.glob(os.path.join(d, '*.JPG')) + glob.glob(os.path.join(d, '*.jpg'))
        batch.sort(key=lambda fn: natural_key(os.path.basename(fn)))
        files.extend(batch)
        if limit is not None and len(files) >= limit:
            files = files[:limit]
            break

for fn in files:
    print("file " + shlex.quote(fn))
    print("duration " + duration)
PY

fi

if [[ "$VERBOSE" -eq 1 ]]; then
  echo "Generated concat list: $LIST_FILE"
  echo "---"
  cat "$LIST_FILE"
  echo "---"
fi

CMD=(ffmpeg -y -f concat -safe 0 -i "$LIST_FILE" -vsync vfr -filter_complex "$FILTER" -c:v "${VIDEO_CODEC[@]}" -pix_fmt yuv420p "$OUTPUT_FILE")
echo "Running: ${CMD[*]}"
exec "${CMD[@]}"
