# BuildFootprint

**What’s using my Mac’s storage and memory?** Check RAM and disk capacity in a native SwiftUI app. Explore Git worktrees, simulator data and build artifacts in the app or the `footprint` CLI. Both use the same local Swift scanner. No AI, telemetry, account, package dependencies or network service.

Open the app to explore a fictional Mac before selecting anything to scan. In this example, simulator poster snapshots grew by **6.8 GB** in a day. The sample app’s data takes just **20 MB**.

[Watch the 16-second walkthrough](https://mahranbayed.github.io/MahranBayed/watch/?project=buildfootprint) · [See the cleanup review](Docs/Cleanup-review.png)

<p align="center">
  <img src="Docs/Overview.png" width="660" alt="The sample dashboard separates storage and RAM from measured folders. Poster snapshots grew by 6.8 GB and DerivedData grew by 1.2 GB.">
</p>

| From the built-in example | Allocated | Change since yesterday |
| --- | ---: | ---: |
| Simulator poster snapshots | 12.6 GB | +6.8 GB |
| Xcode DerivedData | 16.8 GB | +1.2 GB |
| Daybook project folder | 4.5 GB | −0.3 GB |
| **All measured files** | **47.3 GB** | **+7.7 GB** |

## Build and run

Use macOS 14 or later, Xcode 26 or later and a Swift 6 toolchain. Clone the source and build both products locally.

```sh
git clone https://github.com/MahranBayed/BuildFootprint.git
cd BuildFootprint
swift test
./scripts/package-app.sh
open dist/BuildFootprint.app
dist/footprint --demo
```

The script creates a locally signed Mac app and a separate command-line executable. Drag the app to Applications if desired. To install the CLI for your own account, run the following commands and include `~/.local/bin` in your shell’s PATH.

```sh
mkdir -p "$HOME/.local/bin"
install -m 755 dist/footprint "$HOME/.local/bin/footprint"
```

You can also run the app with `swift run BuildFootprint` or the CLI with `swift run footprint --demo`.

## Explore the Mac app

Select **Check this Mac** to read memory and startup disk counters without walking folders. Use **Refresh readings** to repeat the check. **Show system details** explains the estimates. Pressure shows the last macOS event or “Awaiting event” until a notification arrives. Open Activity Monitor for its current graph.

1. Choose **Home & developer tools**, **All local volumes** or specific folders. Click **Scan**. macOS may ask for access. You can cancel without replacing the last complete result.
2. Check the overview for available space, changes and gaps in coverage. Choose **Folders** to drill down or reveal a measured directory in Finder. Turn on **Check purgeable files** before a scan to inspect file flags. This optional check takes more time.
3. **Git worktrees** groups checkouts by their owning repository. Inspect branches, locked registrations, detached HEADs and missing or out-of-scope checkouts. Shared Git metadata appears once. A worktree can contain uncommitted changes.
4. **Simulators** shows observed devices, app bundles, data and shared containers, poster snapshots, wallpaper, caches, logs and the unclassified remainder. An unmatched directory can still hold app state.
5. **Developer folders** highlights DerivedData, archives, test results, simulator images, dependencies and build outputs. Some rows are nested. Archives may hold important debug symbols.
6. **Rescan** to compare sizes. Enable **Keep scan history on this Mac** for comparisons across sessions. Export a redacted summary when you need to share counts.

### What can I safely release?

**Release scan memory** asks before closing the current report, folder index and unsaved comparison. The app displays its own memory footprint and estimated system RAM usage before and after. The allocator can retain memory for reuse. The app leaves saved history, other processes, swap and system caches alone.

**[Cleanup review](Docs/Cleanup-review.png)** groups build outputs, caches, simulators and worktrees by allocated size. A directory modification date at least 90 days old is a reason to inspect it. Files inside can still be active, and a Git checkout can have uncommitted work. A separate preview for the current user’s default Xcode module cache asks before revealing it in Finder.

Scanning and cleanup review are read-only. The app never erases files, starts or stops a simulator, invokes Git, or alters snapshots. Sample mode keeps saved paths hidden, even if you enable history for your next scan. After making changes elsewhere, refresh the readings for the same volume and rescan matching folders. Available space can change for unrelated reasons.

## CLI examples

```sh
# Only the built-in example, including a versioned JSON report
footprint --demo --json

# One or more folders, including paths containing spaces
footprint --limit 10 "$HOME/Projects" "$HOME/Library/Developer/CoreSimulator"

# Home and shared developer storage, with a local comparison on the next run
footprint --history

# Mac Data volume and visible mounted local volumes
footprint --all-local

# Aggregate JSON without identifiers, machine names, timestamps or paths
footprint --redacted "$HOME/Projects"
```

**Keep text output and full `--json` reports private.** They contain paths, Git branches, device names, app IDs and other local details. Both JSON formats have `schemaVersion` 1. Sizes are integer bytes with `logical` and `allocated` fields. The redacted format uses a fixed set of numeric totals and counts. It never includes raw file content or arbitrary names. The explicit `--history` option saves private path and size baselines under `~/Library/Application Support/BuildFootprint/`, even alongside `--redacted`.

## What the numbers mean

- **Disk** shows user-available bytes and filesystem free blocks separately. Important and opportunistic capacity are alternative budgets for different types of writes. APFS volumes may share capacity. Never sum their free space. The private JSON field `volumes[].free` retains its original meaning of bytes available to a non-root user.
- **Purgeable** counts only measured regular files flagged by macOS when the optional check is enabled. Unknown flags remain separate. The volume-wide purgeable total is unknown. Shared blocks, snapshots and concurrent writes prevent reliable predictions of space recovered.
- **RAM** uses binary units. Estimated available RAM includes speculative pages once. Estimated in-use RAM is installed memory minus that estimate. File-backed pages include caches, and purgeable pages can overlap other categories. Compressor memory resides in RAM. Swap occupies disk.
- Scans include accessible directories in the selected roots. Denied access, cloud placeholders and changing files can leave gaps. Symlinks and nested mount points are skipped. Select additional local volumes directly when needed.
- Hard-linked files count once. APFS clones can share physical blocks. Allocated size cannot tell you how much space a deletion would free.
- The scanner reads simulator metadata without querying live services. Device availability can be **unknown**. Runtime images and observed runtime bundles are separate from per-device data. A registry entry without an observed folder is kept as unmeasured.
- The largest 200 folders and selected developer paths are tracked for comparison. Only paths observed in both scans have individual deltas. The overall change also includes new and removed files.

See [scanner design and privacy](Docs/Decisions.md), [synthetic tests](Tests/FootprintCoreTests) and the [MIT license](LICENSE).
