# Clean Storage validation

## Reproduce

- `bash scripts/test-clean-storage.sh`: engine and retained model lifecycle.
- `bash scripts/test-clean-storage-native.sh`: real AppKit window/sheets, native button actions, Cancel/confirm, local metadata consent stand-in, actual fixture Trash/restore, stale-target rejection. Requires a logged-in macOS GUI session. Uses a uniquely named directory in the current user's home; never scans or moves existing user files.
- `bash scripts/benchmark-clean-storage.sh 20000`: creates empty fixture files, runs optimized scanner, reports time/RSS and verifies resource cutoff. Optional count: 1–200000.
- Local Mac build: existing `Coucou: build local Mac` task.

## Resource contract

Discovery reads directory names incrementally with `opendir`/`readdir`; no count-first production traversal or full-directory URL array. Snapshot bookkeeping has a conservative 192 MiB budget (2048 bytes plus eight times path UTF-8 length per retained entry). Process resident memory is checked every 256 discovered items against 768 MiB. These are guardrails, not strict allocator ceilings: RSS includes the rest of Coucou and allocator overhead can vary. A guard stops discovery globally, marks affected ancestors/pending directories incomplete, and returns a partial snapshot. Scan a smaller folder to continue; no automatic background continuation.

Discovery has no fabricated percentage. Aggregation reports its own known-size progress and checks cancellation. Cached navigation remains metadata-only and never rescans automatically.

Allocated bytes use `st_blocks * 512`, hard links counted once within the snapshot. APFS clones/shared blocks may be counted repeatedly; snapshots, permissions, other volumes and purgeable data prevent deriving reclaimable bytes. No freed-space promise is made, including after emptying Trash.

## Measured local fixture run

20,000 empty files in one directory: discovery plus aggregation 0.259 seconds; process RSS 18 MiB before and 47 MiB after; peak RSS for complete fixture generation/two scans/cleanup process 56,246,272 bytes. A 1 MiB bookkeeping budget stopped at 351 entries and marked the root partial. Numbers depend on path length, machine, permissions and filesystem cache; this is not evidence of million-file completeness or a whole-Mac benchmark.

## Coverage boundaries

Native integration exercises production confirmation presentation and Trash implementation, not a full click-driven tour of the shipped SwiftUI notch. Metadata consent uses a local recording stand-in; real configured-provider transport and provider responses are not tested. No provider request, app installation, release or push occurs. Trash identity validation remains a best-effort pre-operation check, not an atomic filesystem transaction; directory descendants may change after scan.
