#!/bin/bash
# Copy a directory tree with rsync and prove the copy with SHA-256 manifests.

set -Eeuo pipefail

# ---- Configuration: edit these values ----
SRC="/source/path"
DST="/destination/path"
AUDIT_DIR="$HOME/transfer-audit"

# ---- Initialization ----
mkdir -p "$AUDIT_DIR"

RUN_ID=$(date '+%Y%m%d_%H%M%S')
LOG="$AUDIT_DIR/transfer-$RUN_ID.log"
SRC_MANIFEST="$AUDIT_DIR/source-$RUN_ID.sha256"
DST_MANIFEST="$AUDIT_DIR/destination-$RUN_ID.sha256"
SRC_CHECK="$AUDIT_DIR/source-check-$RUN_ID.sha256"

# Log everything to the console and the audit log
exec > >(tee -a "$LOG") 2>&1

log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $*"
}

fail() {
    log "ERROR: $*"
    exit 1
}

# Log unforeseen failures the same way as explicit ones
trap 'fail "Unexpected error (exit $?) at line $LINENO: $BASH_COMMAND"' ERR

# ---- Validate paths ----
[[ -d "$SRC" ]] || fail "Source directory does not exist"
SRC=$(realpath -e "$SRC")

mkdir -p "$DST"
DST=$(realpath -e "$DST")

# Refuse to copy a directory into itself, a parent or a child
if [[ "$SRC" == "$DST" ||
      "$SRC" == "$DST/"* ||
      "$DST" == "$SRC/"* ]]; then
    fail "Source and destination must be separate directory trees"
fi

log "TRANSFER STARTED"
log "Source: $SRC"
log "Destination: $DST"

# ---- Manifest generator: files, directories and symlinks ----
generate_manifest() {
    python3 - "$1" <<'PY'
import hashlib
import json
import os
import stat
import sys

root = os.path.abspath(sys.argv[1])
records = []
stack = [("", root)]

while stack:
    relative, directory = stack.pop()

    with os.scandir(directory) as iterator:
        entries = sorted(iterator, key=lambda e: e.name)

    subdirs = []

    for entry in entries:
        path = entry.path
        name = os.path.join(relative, entry.name) if relative else entry.name
        info = os.lstat(path)

        if stat.S_ISDIR(info.st_mode):
            records.append({"path": name, "type": "directory"})
            subdirs.append((name, path))

        elif stat.S_ISLNK(info.st_mode):
            records.append({"path": name, "type": "symlink",
                            "target": os.readlink(path)})

        elif stat.S_ISREG(info.st_mode):
            digest = hashlib.sha256()
            with open(path, "rb") as f:
                while True:
                    chunk = f.read(1024 * 1024)
                    if not chunk:
                        break
                    digest.update(chunk)

            after = os.stat(path, follow_symlinks=False)
            if (info.st_size, info.st_mtime_ns) != (after.st_size, after.st_mtime_ns):
                raise RuntimeError(f"File changed while hashing: {name!r}")

            records.append({"path": name, "type": "file",
                            "sha256": digest.hexdigest()})

        else:
            raise RuntimeError(f"Unsupported special file: {name!r}")

    stack.extend(reversed(subdirs))

for record in sorted(records, key=lambda r: r["path"]):
    print(json.dumps(record, ensure_ascii=True, separators=(",", ":")))
PY
}

log "STEP 1: Generating source manifest"
generate_manifest "$SRC" > "$SRC_MANIFEST"

log "STEP 2: Starting rsync"
# No --progress: its carriage returns fill the audit log with control characters
rsync -rvlt \
    --checksum \
    --no-perms \
    --no-owner \
    --no-group \
    "$SRC/" "$DST/"

log "STEP 3: Checking that the source did not change"
generate_manifest "$SRC" > "$SRC_CHECK"
if ! cmp -s "$SRC_MANIFEST" "$SRC_CHECK"; then
    fail "Source changed during transfer. Verification aborted."
fi

log "STEP 4: Generating destination manifest"
generate_manifest "$DST" > "$DST_MANIFEST"

log "STEP 5: Comparing manifests"
if cmp -s "$SRC_MANIFEST" "$DST_MANIFEST"; then
    log "SHA-256 verification PASSED"
else
    diff -u "$SRC_MANIFEST" "$DST_MANIFEST" || true
    fail "Source and destination contents differ"
fi

log "STEP 6: Final rsync check"
# --out-format prints only items that differ. With -v or --itemize-changes the
# output is never empty, so this check would fail on every run.
VERIFY_OUTPUT=$(rsync -rltnc --out-format='%i %n' "$SRC/" "$DST/")
if [[ -n "$VERIFY_OUTPUT" ]]; then
    echo "$VERIFY_OUTPUT"
    fail "Final synchronization check detected differences"
fi

log "SUCCESS: TRANSFER AND VERIFICATION COMPLETE"
log "Permissions and ownership are not preserved"
log "Audit files: $LOG $SRC_MANIFEST $DST_MANIFEST"
