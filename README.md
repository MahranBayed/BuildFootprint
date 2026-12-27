# BuildFootprint

**Where did my Mac’s storage go?** Explore Git worktrees, simulator data and build artifacts from a native SwiftUI app or the `footprint` CLI. Both use the same local Swift scanner. No AI, telemetry, account, package dependencies or network service.

Open the app to explore a fictional Mac before selecting anything to scan. In this example, the device grew by **6.8 GB** in a day. The largest change was in the simulator’s poster snapshots. The sample app’s data takes just **20 MB**.

<p align="center">
  <img src="Docs/Overview.png" width="660" alt="The sample Mac overview shows a 6.8 GB increase in poster snapshots, 1.2 GB of new DerivedData and a smaller project folder.">
</p>

| From the built-in example | Allocated | Change since yesterday |
| --- | ---: | ---: |
| Simulator poster snapshots | 12.6 GB | +6.8 GB |
| Xcode DerivedData | 16.8 GB | +1.2 GB |
| Daybook project folder | 4.5 GB | −0.3 GB |
| **All measured files** | **47.3 GB** | **+7.7 GB** |

## Build and run

Use macOS 14 or later, Xcode 16 or later and a Swift 6 toolchain. Clone the source and build both products locally.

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

1. Choose **Home & developer tools**, **All local volumes** or specific folders. Click **Scan**. macOS may ask for access. You can cancel without replacing the last complete result.
2. Check the overview for free space, changes and gaps in coverage. Choose **Folders** to drill down or reveal a measured directory in Finder.
3. **Git worktrees** groups checkouts by their owning repository. Inspect branches, locked registrations, detached HEADs and missing or out-of-scope checkouts. Shared Git metadata appears once. A worktree can contain uncommitted changes.
4. **Simulators** shows observed devices, app bundles, data and shared containers, poster snapshots, wallpaper, caches, logs and the unclassified remainder. An unmatched directory can still hold app state.
5. **Developer folders** highlights DerivedData, archives, test results, simulator images, dependencies and build outputs. Some rows are nested. Archives may hold important debug symbols.
6. **Rescan** to compare sizes. Enable **Keep scan history on this Mac** for comparisons across sessions. Export a redacted summary when you need to share counts.

There are no cleanup controls. The scanner never starts, stops or erases simulators and never invokes Git. It reads directory entries, file attributes and selected Git and simulator metadata.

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

**Keep text output and full `--json` reports private.** They contain paths, Git branches, device names, app IDs and other local details. Both JSON formats have `schemaVersion` 1. Sizes are integer bytes with `logical` and `allocated` fields. The redacted format uses a fixed set of numeric totals and counts. It never includes raw file content or arbitrary names. Only the explicit `--history` option saves CLI baselines, under `~/Library/Application Support/BuildFootprint/`.

## What the numbers mean

- Scans include accessible directories in the selected roots. Denied access, cloud placeholders and changing files can leave gaps. Symlinks and nested mount points are skipped. Select additional local volumes directly when needed.
- Hard-linked files count once. APFS clones can share physical blocks. Allocated size cannot tell you how much space a deletion would free.
- The scanner reads simulator metadata without querying live services. Device availability can be **unknown**. Runtime images and observed runtime bundles are separate from per-device data. A registry entry without an observed folder is kept as unmeasured.
- The largest 200 folders and selected developer paths are tracked for comparison. Only paths observed in both scans have individual deltas. The overall change also includes new and removed files.

See [scanner design and privacy](Docs/Decisions.md), [synthetic tests](Tests/FootprintCoreTests) and the [MIT license](LICENSE).
