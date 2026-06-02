#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<EOF
Usage: $0 --source SOURCE_DIR --output OUTPUT_FILE [options]

Extract GoPro file metadata into a text report.
The output file will contain one row per JPG file with:
  - containing folder
  - filename
  - EXIF capture dates
  - filesystem creation and modification dates

Options:
  --source DIR            Directory containing GOPRO folders or JPG files (required)
  --output FILE           Output text file path (required)
  --recursive             Search recursively under source (default: yes)
  --test                  Process only the first 10 files found
  --dry-run               Show the generated command without executing it
  --help                  Show this message and exit

Example:
  $0 --source /Volumes/Min/Sekv --output /Users/me/gopro_metadata.tsv
EOF
}

SOURCE_DIR=""
OUTPUT_FILE=""
RECURSIVE=1
DRY_RUN=0
TEST_MODE=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --source)
      SOURCE_DIR="$2"
      shift 2
      ;;
    --output)
      OUTPUT_FILE="$2"
      shift 2
      ;;
    --recursive)
      RECURSIVE=1
      shift
      ;;
    --no-recursive)
      RECURSIVE=0
      shift
      ;;
    --test)
      TEST_MODE=1
      shift
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage
      exit 1
      ;;
  esac
done

if [[ -z "$SOURCE_DIR" ]]; then
  echo "Error: --source is required." >&2
  usage
  exit 1
fi

if [[ -z "$OUTPUT_FILE" ]]; then
  echo "Error: --output is required." >&2
  usage
  exit 1
fi

if [[ ! -d "$SOURCE_DIR" ]]; then
  echo "Error: source directory does not exist: $SOURCE_DIR" >&2
  exit 1
fi

if ! command -v exiftool >/dev/null 2>&1; then
  echo "Error: exiftool is required but not installed. Install it with 'brew install exiftool'." >&2
  exit 1
fi

mkdir -p "$(dirname "$OUTPUT_FILE")"

FIND_OPTS=("$SOURCE_DIR")
if [[ "$RECURSIVE" -eq 0 ]]; then
  FIND_OPTS+=( -maxdepth 1 )
fi
FIND_OPTS+=( -type f \( -iname 'G*.JPG' -o -iname 'G*.JPEG' \) -print0 )

if [[ "$DRY_RUN" -eq 1 ]]; then
  echo "Dry run: the following command would be executed:"
  echo "find ${FIND_OPTS[*]} | sort -z | xargs -0 exiftool -csv -Directory -FileName -DateTimeOriginal -CreateDate -ModifyDate -FileCreateDate -FileModifyDate > '$OUTPUT_FILE'"
  exit 0
fi

echo "Searching for JPG files in $SOURCE_DIR..."
# Build the sorted file list
TMP_LIST=$(mktemp)
trap 'rm -f "$TMP_LIST"' EXIT
find "${FIND_OPTS[@]}" | sort -z | xargs -0 -I{} printf '%s\n' "{}" > "$TMP_LIST"
TOTAL=$(wc -l < "$TMP_LIST")

echo "Found $TOTAL JPG files."

if [[ "$TEST_MODE" -eq 1 ]]; then
  echo "Test mode enabled: limiting to the first 10 files."
  head -n 10 "$TMP_LIST" > "${TMP_LIST}.test"
  mv "${TMP_LIST}.test" "$TMP_LIST"
  TOTAL=$(wc -l < "$TMP_LIST")
fi

if [[ "$TOTAL" -eq 0 ]]; then
  echo "No GoPro JPG files found in $SOURCE_DIR" >&2
  exit 1
fi

echo "Extracting metadata from files..."

# Process each file and append rows to the output
FIRST=1
COUNTER=0
while IFS= read -r FILE; do
  ((COUNTER++))
  if [[ $((COUNTER % 100)) -eq 1 ]]; then
    echo "Working on file $COUNTER/$TOTAL: $FILE"
  fi
  if [[ "$FIRST" -eq 1 ]]; then
    exiftool -csv -Directory -FileName -DateTimeOriginal -CreateDate -ModifyDate -FileCreateDate -FileModifyDate "$FILE" > "$OUTPUT_FILE"
    FIRST=0
  else
    exiftool -csv -Directory -FileName -DateTimeOriginal -CreateDate -ModifyDate -FileCreateDate -FileModifyDate "$FILE" | tail -n +2 >> "$OUTPUT_FILE"
  fi
  printf '\rProcessed %d/%d files' "$COUNTER" "$TOTAL"
done < "$TMP_LIST"
printf '\n'

echo "Metadata extraction complete: $OUTPUT_FILE"
