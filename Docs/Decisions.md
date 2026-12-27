# How the scan works

## A single local scan

One pass gathers regular file sizes, hard-link identities, Git markers and directory totals. The Mac app and CLI use the same Swift module. There are no subprocesses in the scanner. Git and simulator inspectors only read bounded metadata under indexed directories. They cannot start a device or refresh a Git index. This design trades the ability to query live runtime health for predictable read-only behavior.

A generic disk visualizer can show that a simulator folder grew. To understand the cause, this tool also breaks down each device by purpose. The disk layout is an implementation detail of the installed software. Unrecognized layouts remain unclassified. A file ending in `.atx` inside an observed PRB poster store counts as a poster snapshot by convention. Other files in that store and other wallpaper folders have separate totals. Bundles and data are listed as individual containers because a single app can use multiple containers.

## Counting bytes once

The scanner measures ordinary files. It skips symbolic links, marked cloud placeholders, filesystem boundaries and special files. If several scanned files share the same device and inode, only the first contributes bytes. Folder totals include descendants. The root total avoids overlap between a scan root and selected children. Git common storage, nested repositories and individual checkouts have separate accounting boundaries. A registration alone cannot establish that a folder is still that checkout.

Logical size comes from the file length. Allocated size uses the reported number of 512-byte blocks. APFS clones, snapshots, filesystem overhead, compression and purgeable space can all affect the comparison with free space. A shared APFS container can also make different volumes report the same available space. Never add their free-space values together. The scan estimates stored bytes, not bytes that deleting a folder would recover.

## Comparisons

A baseline keeps totals and selected folder paths. These include the largest 200 folders, developer folders, the immediate children of each selected root, observed simulator directories and measured worktrees. Comparisons use equal sets of successfully opened roots in stable order. Folder deltas require a matching path in both observations. Ancestors and descendants can both change. A newly created or removed directory affects the total and its surviving parents. It will not have its own delta without both measurements.

Scans are observations over time. Files can be renamed, removed or changed during a pass. Skipped or failed reads can affect growth numbers. Check coverage before comparing. The CLI returns a nonzero exit status when no requested root could be read.

## Privacy boundary

A private report includes host paths, selected Git branches, simulator names, identifiers, app metadata and a short list of inaccessible paths. Treat it as private. The public summary is a separate, allowlisted type. It exports numeric counts, totals, the optional overall change and predefined simulator categories. It does not serialize input strings, error details, real timestamps or arbitrary keys. Aggregate numbers can still reveal information about a workload.

The default CLI makes no history file. Optional history is a rolling list of up to eight local baselines, shared between the CLI and app. The app can compare two scans in the same session without saving anything. Opting out of future history leaves existing baselines in place.
