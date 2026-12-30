# Verified rsync Transfer

A Bash script that copies a directory tree with `rsync` and checks the copy with SHA-256 manifests, so missing or corrupted files are caught instead of assumed good.

## How it works

1. Hash every file in the source.
2. Copy with `rsync`.
3. Hash the source again, to catch changes made during the copy.
4. Hash the destination.
5. Compare the source and destination manifests.
6. Run an `rsync` dry run as a second check.

The log and manifests are saved in `~/transfer-audit/`.

## Usage

Requires Bash, Python 3 and `rsync`.

1. Set `SRC`, `DST` and `AUDIT_DIR` at the top of [`verified-transfer.sh`](verified-transfer.sh).
2. Run it:

```bash
./verified-transfer.sh
```

It exits with 0 only if every check passes.

## Tests

| Test | Result |
|---|---|
| Clean copy with subdirectories, a symlink and an empty directory | Passes |
| File corrupted in the destination after the copy | Detected |
| Extra file already in the destination | Detected |
| Destination inside the source | Refused |
| Missing source directory | Clear error |

## Bugs fixed during development

- **The final check always failed.** `rsync -v` prints a header and statistics even when nothing differs, so testing for empty output never passed. `--out-format='%i %n'` prints only the items that differ.
- **The final check ignored symlinks.** Adding `-l` includes them.
- **The audit log filled with control characters.** `--progress` writes carriage returns meant for a live terminal, so it was removed.
- **Unexpected errors ended the script without a log entry.** An `ERR` trap now logs them.

## Limitations

- Permissions and ownership aren't preserved, by design.
- Nothing is deleted from the destination. Extra files there cause a reported mismatch.
- Symlinks are compared by target text. A link that points back into the source can break if the source is removed later.
- Every file is read several times, so large transfers take a while.
