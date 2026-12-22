#!/bin/bash
set -euo pipefail

# Upload build artifacts to the console backend.
# Usage: upload-artifacts.sh <backend-url> <build-token> <artifact-dir>
#
# Differences from the original:
#  * prints file sizes, HTTP status, timing and response headers/body, so a
#    failure shows WHICH server answered (Server: header) and why;
#  * first tries ONE request with all files (original behaviour);
#  * if that is rejected/timed out, falls back to one request per file with
#    retries, so each request stays short enough for proxies with 60 s limits.

BACKEND_URL="${1:?backend-url required}"
BUILD_TOKEN="${2:?build-token required}"
ARTIFACT_DIR="${3:?artifact-dir required}"

FILES=()
for f in "$ARTIFACT_DIR"/*; do
  [ -f "$f" ] && FILES+=("$f")
done

if [ "${#FILES[@]}" -eq 0 ]; then
  echo "No artifact files found in $ARTIFACT_DIR"
  exit 0
fi

echo "Files to upload:"
for f in "${FILES[@]}"; do
  printf '  %s  %s bytes\n' "$(basename "$f")" "$(wc -c < "$f" | tr -d ' ')"
done

HDR="$(mktemp)"
BODY="$(mktemp)"
trap 'rm -f "$HDR" "$BODY"' EXIT

# post_files <file>...  -> returns 0 on HTTP 2xx, prints diagnostics otherwise
post_files() {
  local args=() f
  for f in "$@"; do args+=(-F "files=@$f"); done
  local code
  code=$(curl -sS --max-time 900 -X POST "${BACKEND_URL}/upload" \
    -H "X-Build-Token: ${BUILD_TOKEN}" \
    "${args[@]}" \
    -D "$HDR" -o "$BODY" \
    -w '%{http_code} time=%{time_total}s sent=%{size_upload}B' ) || {
      echo "curl failed (exit $?) for: $*"; return 1; }
  echo "Response: $code"
  case "$code" in
    2*) return 0 ;;
    *)
      echo "--- response headers ---"; cat "$HDR"
      echo "--- response body (first 500 bytes) ---"; head -c 500 "$BODY"; echo
      return 1 ;;
  esac
}

echo "Uploading all files in one request..."
if post_files "${FILES[@]}"; then
  echo "Upload OK"
  exit 0
fi

if [ "${#FILES[@]}" -le 1 ]; then
  echo "Upload failed" >&2
  exit 1
fi

echo "Single request failed, retrying file by file..."
fail=0
for f in "${FILES[@]}"; do
  ok=0
  for attempt in 1 2 3; do
    echo "Uploading $(basename "$f") (attempt $attempt)"
    if post_files "$f"; then ok=1; break; fi
    sleep $((attempt * 5))
  done
  [ "$ok" -eq 1 ] || fail=1
done
[ "$fail" -eq 0 ] && echo "Upload OK (file by file)" || { echo "Upload failed" >&2; exit 1; }
