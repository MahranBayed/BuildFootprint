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

## System check and memory pressure

The sample uses fictional readings and no pressure listener. A user-initiated system check samples memory and volume counters without traversing folders. Scanning also requests a fresh reading. System check times are separate from folder scan times. The app does no periodic polling.

- The [Dispatch memory pressure source](https://developer.apple.com/documentation/dispatch/dispatch_source_memorypressure_flags_t) reports changes. Until the first notification, the status is unknown. A RAM percentage cannot substitute for the [Activity Monitor pressure graph](https://support.apple.com/guide/activity-monitor/view-memory-usage-actmntr1004/mac).
- RAM uses the host page size and [Mach VM counters](https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/mach/vm_statistics.h). The free queue includes speculative pages. Subtract those once for strictly unused bytes. The whole free queue is a conservative estimate of immediately available memory. In-use RAM includes some reclaimable cache. These estimates can differ from Activity Monitor.
- File-backed and purgeable pages may overlap other categories. Compressor pages measure the compressor’s physical footprint. Swap comes from the used byte count in the swap usage structure. Missing counters stay unavailable.
- Release scan memory drops the app’s in-memory report, navigation index and unsaved comparison after confirmation. A second sample follows after a short UI settling interval. The readings include the app’s own task footprint. They cannot establish causality or guarantee savings. There is no global purge, forced memory pressure, swap manipulation, cache eviction or process termination.

## Capacity and disk review

The disk check reports filesystem free blocks and blocks available to the current user separately. [Foundation’s important and opportunistic capacities](https://developer.apple.com/documentation/foundation/checking-volume-storage-capacity) are budgets for different write policies. The positive gap above user-available bytes is only additional headroom for important writes. No supported total for purgeable bytes is inferred from that difference. [APFS volumes can share a container](https://support.apple.com/guide/disk-utility/add-delete-or-erase-apfs-volumes-dskua9e6a110/mac). Available-space changes compare the same path and device only.

An optional metadata check requests extended flags relative to each open directory after excluding aliases, placeholders and duplicate hard links. It verifies the returned attribute set and file identifier. Unsupported or inconsistent replies increment the unknown count. The marked bytes are the allocation of observed files with the purgeable flag. The possibly shared subset can overlap other allocations. These counts stay in memory and are excluded from both JSON formats.

Review entries rank individual observations. Developer outputs can include test evidence, and even a missing registration can have an intact checkout elsewhere. A directory modified at least 90 days ago receives a review hint. That timestamp says nothing about the last use of files inside it. The exact default Xcode module cache gets an explicit Finder preview. No row grants permission to remove anything. Finder checks the observed directory identity again and rejects links, changed paths, unmeasured registrations and unavailable folders. Filesystem changes after the check remain possible.

## Responsiveness and private history

Folder ranking, development classification, Git candidates and simulator hints share one pass over the directory index. Analysis, comparisons, optional history and folder sorting run away from the UI thread. Progress keeps the newest event and throttles folder and file counts. Cancelling keeps the previous visible result. History writes check cancellation before atomic replacement. An already committed baseline remains on disk.

History uses owner-private directories, bounded reads, no-follow descriptor-relative opens, a single-link regular file and atomic replacement. It rejects more than eight records, invalid negative sizes or more than 16 MiB of history. The cancellable lock wait is bounded to roughly half a second. An insecure or corrupted history is left intact.
