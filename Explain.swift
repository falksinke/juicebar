import SwiftUI

/// The longer explanation behind each setting's (i) button, keyed by `juicefs mount` flag
/// or, for settings that aren't flags, by a short name.
enum Explain {
    static let waitingToUpload = "Bytes still in the local JuiceFS staging queue. Closing the lid can interrupt their upload. Unknown means the staging gauge is missing or the latest sample is stale."
    static let metadataBackup = "Time since the latest successful metadata backup confirmed by JuiceFS metrics or the mount log. The backup records names and block locations. File contents upload separately. Unknown means there is no confirmed backup or current telemetry."

    static let cost: [String: String] = [
        "month-to-date": "Estimated charges accrued this UTC month. Storage is prorated using the first inventory as a stand-in for earlier days of the month, up to the estimated creation date. Requests come from mount counters, where gaps can reduce the estimate.",
        "projection": "Adds remaining storage at the current level. For unobserved elapsed time and the rest of the month, it assumes the mount keeps making requests at the pace measured over up to 30 days of uptime. With fewer than seven days of coverage, the estimate is provisional.",
        "last-month": "The estimate from the previous UTC calendar month. The monthly table flags partial coverage.",
        "breakdown": "Recorded storage and observed mount activity through the latest sample. Coverage measures how much mount uptime is represented by the request counters over the past 30 days.",
        "storage": "Uncompressed slice bytes, less staged uploads and the portion attributed to trash. If compression is enabled, JuiceBar uses allocated filesystem space as a proxy. Rates are tiered and this row shows the first tier.",
        "trash": "Exclusive trash slice bytes are assigned part of the data storage charge. Shared slices stay in data storage, so they are charged once. This can differ from the logical sizes of the files in the trash.",
        "backup": "Estimated count times 8.5 MB per compressed dump at the S3 Standard rate. This uses the local database creation date as the volume-age proxy and the configured backup interval. The local backup marker sets the estimated schedule. The model assumes every scheduled dump stays in this bucket. JuiceFS can rotate old backups, and failed uploads or changing dump sizes affect actual usage.",
        "write": "Charges per thousand observed PUT, COPY, POST and LIST requests. JuiceFS 1.4.2 reports chunk PUTs. Direct backup traffic, listings and SDK retries may go unmetered.",
        "read": "Charges per thousand observed GET and HEAD requests. Cache hits on this Mac create no S3 request. JuiceFS 1.4.2 reports chunk GETs.",
        "delete": "AWS charges nothing for DELETE requests in S3 Standard. JuiceBar still tracks the reported count.",
        "transfer": "Bytes received by the mount from S3 are modelled as internet egress. The estimate uses the first 100 GB allowance before applying the public rate tiers. Failed or unmetered reads are missing.",
        "inventory": "Estimated stored data includes trash and subtracts the current writeback queue when available. JuiceFS used space is the filesystem counter, which can differ from stored object bytes. Data objects are unique SQLite slice IDs split into JuiceFS blocks, including blobs pending cleanup. Staged blocks and objects outside local metadata can make the S3 count differ. Logical trash size excludes files with live hard links.",
        "history": "One record per UTC day. When JuiceBar misses samples in the same mount session, counter deltas are spread across the interval. Storage is carried forward through missed samples. Counters discarded by a mount restart cannot be recovered.",
        "daily-cost": "Estimated USD allocated to each UTC day, using the recorded rates. The current day is partial. Tracked egress uses the shared monthly allowance in date order.",
        "daily-storage": "The latest estimate of stored data for each UTC day, including trash. Days without a fresh reading carry forward the previous size. Metadata backups are tracked separately.",
        "monthly-table": "End GB uses the last available estimate of data and trash. Requests and outgoing GB sum the captured mount counters. Partial flags missing storage or request coverage during elapsed days.",
        "csv": "Exports one row per UTC day with inventory, request counts, transfer, coverage, price dates, rates and the estimated cost in USD.",
        "growth": "The change in stored bytes between the oldest and newest actual samples in the most recent 30 days. At least seven elapsed days are needed to forecast growth.",
        "future": "Estimated monthly cost at the reported storage growth rate. The model keeps recent request and transfer rates steady and increases estimated backups at the configured interval.",
        "assumptions": "The estimate uses the local metadata, JuiceFS metrics and public AWS list prices for this volume.",
        "prices": "Rates for S3 Standard in Stockholm come from the Amazon S3 and AWS Data Transfer public price lists. JuiceBar caches the selected rates and checks at most weekly. Bundled rates are used until a public refresh succeeds.",
        "allowance": "AWS pools the first 100 GB of monthly internet egress across eligible services and regions. JuiceBar assumes all 100 GB are available to myspace and has no access to account-wide usage.",
        "no-allowance": "This estimate assumes the account has already used its shared transfer allowance elsewhere. The same usage is priced from the first outgoing GB.",
        "exclusions": "The estimate excludes taxes, noncurrent object versions and delete markers, lifecycle transitions, other buckets and unmetered requests. It also excludes account-specific credits, discounts and any charges for storage classes other than S3 Standard.",
    ]

    static let text: [String: String] = [
        "upload-eta": "An estimate from five consecutive, steady PUT-rate samples and the remaining staging bytes. Hidden while incoming writes, retries, missing metrics, a mount restart or changing speeds make the estimate unreliable. New writes can extend the upload; this is not a finish-time guarantee.",
        "queue-notification": "Choose Notify when clear to request one macOS notification for the current queue. JuiceBar must keep running. It waits for three fresh consecutive samples with zero staged bytes, staged blocks, active uploads and local writers. Missing metrics reset that confirmation; a mount restart cancels the request. This describes the observed mount queue, not a separate S3 verification. Notification permission is requested only when you choose this action.",
        "last-batch": "Bytes reported by the mount’s PUT counter during the observed upload batch. Duration runs from its first observed work through the last active sample and excludes the three empty samples used to confirm completion. It is not a sum of file sizes or proof of a separate S3 read. Missing samples and mount restarts discard incomplete accounting. The completion age and 30-second display window are measured from the last active sample, before the empty confirmation polls. Another batch clears the receipt.",
        "git-maintenance": "Finds standalone repositories in the read-only SQLite index. Git registers them in your global config, adjusts repository-local maintenance settings, and starts its shared macOS schedule once. Prefetch and repacking can use network, disk and S3 traffic. Start can replace custom Git scheduling jobs. Rescan includes new repos. Disabling removes registrations JuiceBar added, including deleted repos. Git keeps its shared scheduler and local tuning.",
        "juice-ignore": "Folders that tools can download or rebuild stay where they are in your projects, but their contents live on this Mac (Application Support/JuiceBar/Ignored, left out of Time Machine). On JuiceFS each one is just a link, so nothing in it is uploaded to S3 or downloaded from it. JuiceBar recognises node_modules next to package.json, any folder with pyvenv.cfg, target next to Cargo.toml, .next, __pycache__, test and linter caches, .build, DerivedData, Pods, .gradle and .terraform. pnpm projects are left alone because pnpm cannot install into a linked node_modules. cargo and uv keep using the link. npm replaces it with a real folder on every install; JuiceBar moves that folder back once it has been quiet for 15 seconds, so with an upload delay most of it never reaches S3. Other Macs, the phone and the web see these folders as links to nowhere. A .juiceignore file adds folders or keeps them (start a line with !).",
        "local-folders": "Choose a project and stop its tools before moving a folder or creating a local link. Future writes through that link stay in Application Support on this Mac. JuiceBar retains the original contents and a recovery journal. node_modules is excluded because npm ci can remove its symlink. Python virtual environments contain absolute paths. Create those environments locally and select the interpreter there. Links copied from another project are never adopted.",
        "local-folder-kind": "Select folders for manual actions in this project. Move Local keeps a recovery copy on the drive. Bring Back retains the local copy. dist starts off because it may contain deliverables.",
        "offline-projects": "Adds the selected folder to your list and runs juicefs warmup. JuiceBar checks cache and disk headroom before downloading and reports coverage afterwards. JuiceFS can evict or expire these blocks. Refresh before disconnecting. Removing a pin leaves cached blocks available.",
        "offline-daily": "Attempts each pinned project once a day while JuiceBar and the mount are running. Refresh retries immediately. Oversized projects wait for confirmation. Daily refresh does not wake your Mac.",
        // Cache
        "cache-size": "How much of this Mac's disk JuiceFS may use to keep blocks it has read or written. Files in the cache open at disk speed; everything else comes from S3 first. When the cache is full, older blocks are removed to make room. Flag: --cache-size (default 100 GB).",
        "free-space-ratio": "JuiceFS stops adding to the cache when the disk holding it has less than this share free, and starts removing cached blocks to get back above it. This keeps the cache from filling your Mac's disk. Flag: --free-space-ratio (default 10%).",
        "cache-dir": "The folder where cached blocks are stored. Move it to a faster or larger disk if you have one. Changing it starts with an empty cache; the old folder is not cleaned up automatically. With writeback on, pending uploads live here too, so the folder must stay available. Flag: --cache-dir.",
        "buffer-size": "Memory JuiceFS uses for reading ahead and for collecting writes before they become blocks. More memory helps with big files and many files at once, at the cost of RAM. Flag: --buffer-size (default 300 MiB).",
        "prefetch": "When a file is read in order, JuiceFS fetches this many of the following blocks in parallel before they're asked for. Higher values speed up big sequential reads such as videos and archives; 0 turns read-ahead off. Flag: --prefetch (default 1).",
        "cache-eviction": "Which blocks leave the cache when it's full. 2-random picks two random blocks and removes the one used longest ago: cheap and nearly as good as least recently used. Least recently used is exact but costs a little more. Never evict stops caching new blocks once full. Flag: --cache-eviction (default 2-random).",
        "cache-expire": "Removes cached blocks that haven't been used for this long, even when the cache isn't full. Useful to give disk space back over time. Flag: --cache-expire (default never).",
        "cache-partial-only": "Only caches small reads and reads from the middle of files. Whole-file sequential reads come from S3 each time. Saves cache space when you mostly stream large files once. Flag: --cache-partial-only.",
        "cache-large-write": "Normally only small written blocks stay in the cache after upload. With this on, big writes stay too, so a file you just copied in opens instantly. Uses more cache space. Flag: --cache-large-write.",
        "verify-cache-checksum": "How cached blocks are checked against corruption on disk. None skips checks. Full checks whole blocks when read. Shrink checks only the part that's read. Extend checks the part read and rounds up to whole checksum units, a good balance. A failed check makes JuiceFS fetch the block from S3 again. Flag: --verify-cache-checksum (default extend).",

        // Network
        "writeback": "Writes are saved to the local cache first and the write finishes immediately; uploading to S3 happens in the background. Much faster for many small files. The catch: until uploads finish, the only copy is on this Mac, so don't delete the cache folder or wipe the disk. JuiceBar's percentage shows how much is still waiting. Flag: --writeback.",
        "max-uploads": "How many blocks are uploaded to S3 at the same time. More parallel uploads use your bandwidth better on fast connections; fewer are gentler on slow or shared ones. Flag: --max-uploads (default 20).",
        "max-downloads": "How many blocks are downloaded from S3 at the same time. Flag: --max-downloads (default 200).",
        "upload-limit": "Caps upload bandwidth to S3, in megabits per second, so uploads don't saturate your connection. Unlimited uses whatever is available. Flag: --upload-limit.",
        "download-limit": "Caps download bandwidth from S3, in megabits per second. Unlimited uses whatever is available. Flag: --download-limit.",
        "upload-delay": "With writeback on, waits this long after a write before uploading. Temporary files that are deleted or rewritten within the delay never reach S3, saving requests and bandwidth. Data stays only on this Mac for longer. Flag: --upload-delay (default none).",
        "upload-hours": "With writeback and a delay, delayed blocks upload only during these hours, for example 1-6 for nights. Format is start-end in 24-hour time. Empty means any time. Flag: --upload-hours.",
        "put-timeout": "How long one upload to S3 may take before it's abandoned and retried. Raise it on slow connections if you see timeout errors. Flag: --put-timeout (default 60 s).",
        "get-timeout": "How long one download from S3 may take before it's abandoned and retried. Flag: --get-timeout (default 60 s).",
        "io-retries": "How many times a failed request to S3 is retried before the read or write returns an error to the app that asked. Flag: --io-retries (default 10).",

        // Metadata
        "backup-meta": "Copies the whole metadata database (all names, folders and block locations) to the bucket as a compressed dump under meta/. If the database on this Mac is lost, the volume can be restored from it with juicefs load. The drive may feel slower while a backup runs. Flag: --backup-meta (default every hour).",
        "backup-skip-trash": "Leaves files in the JuiceFS trash out of the metadata backups, which makes them smaller. Trashed files can then not be recovered from a backup. Flag: --backup-skip-trash.",
        "attr-cache": "How long file details (size, dates, permissions) are remembered in memory before the database is asked again. Longer is faster; only matters when several machines mount the same volume. Flag: --attr-cache (default 1 s).",
        "entry-cache": "How long a looked-up file name is remembered in memory. Longer is faster; only matters when several machines mount the same volume. Flag: --entry-cache (default 1 s).",
        "dir-entry-cache": "How long a looked-up folder name is remembered in memory. Longer makes browsing deep folders faster. Flag: --dir-entry-cache (default 1 s).",
        "open-cache": "Keeps details and block lists of recently opened files in memory, so reopening skips the database. Best for files that are opened often and rarely change. Off by default. Flag: --open-cache.",
        "atime-mode": "Whether reading a file updates its last-opened date. Never update is fastest and the JuiceFS default. Relative updates it at most once a day, which some apps rely on. Always writes on every read and is slowest. Flag: --atime-mode.",
        "no-bgjob": "Stops this Mac from running JuiceFS's background chores: emptying the trash, cleaning up leftover blocks and metadata backups. Only useful when another machine handles those. Flag: --no-bgjob.",

        // Volume
        "subdir": "Mounts only one folder of the volume, for example /photos. Everything outside it is invisible on this Mac. Empty mounts the whole volume. Flag: --subdir.",
        "read-only": "Mounts the volume so nothing can be written, renamed or deleted. Useful for a second machine that should only read. Flag: --read-only.",
        "meta-url": "The address of the metadata database, which stores every file and folder name and where each file's blocks are in S3. Here it's a SQLite file on this Mac. It must point at the same database the volume was created with.",
        "mount-point": "The folder where the volume appears on this Mac. It must exist and be empty before mounting.",
        "binary": "The juicefs program the launch agent runs. Homebrew installs it at /opt/homebrew/bin/juicefs on Apple silicon.",

        // Advanced
        "finder-badges": "Enable JuiceBar Finder in System Settings › General › Login Items & Extensions › Finder. Keep JuiceBar running. A check means synced, a clock means pending, and an arrow shows upload activity. Folders show the busiest item inside them. This switch takes effect immediately.",
        "enable-xattr": "Turns on extended attributes, which macOS uses for Finder tags, colour labels, quarantine flags and some app metadata. Without it, those are dropped when files are copied in. Flag: --enable-xattr.",
        "hide-internal": "JuiceFS shows a few virtual files in the root, such as .accesslog, .stats and .config, for debugging. This hides them from Finder. Flag: --hide-internal.",
        "check-storage": "Before mounting, writes and reads a test object in the bucket to make sure S3 is reachable and the keys work. Mounting fails early with a clear error instead of later on the first upload. Flag: --check-storage.",
        "no-usage-report": "JuiceFS sends an anonymous usage report (version and general usage figures, no file names or contents) to its developers. This turns that off. Flag: --no-usage-report.",
        "metrics": "Where JuiceFS serves its live statistics in Prometheus format. JuiceBar reads uploads, downloads, cache use and errors from here every two seconds, so changing it breaks JuiceBar's status unless both agree. Flag: --metrics.",
        "noappledouble": "On file systems without full extended-attribute support, macOS stores resource forks and Finder info in hidden ._ files next to each file. This option stops macOS from creating them. FUSE option: noappledouble.",
        "local": "Marks the volume as a local disk. Finder then shows it under Locations, and Spotlight may index it, which reads every file and can download a lot from S3. FUSE option: local.",
        "agent-instructions": "Adds a short passage to the global instructions of your coding agents: what myspace is, why many tiny files are slow here, where to put temporary files (~/JuiceFS/.scratch/<project>), never to put secrets there, and not to download things a task doesn't need. JuiceBar keeps the text in one file and adds it to each tool between juicebar:begin and juicebar:end markers, so switching a tool off removes exactly that part. Each file is backed up once as <file>.bak-juicebar before the first change.",
        "s3-console": "Opens https://s3.console.aws.amazon.com at your bucket and this volume's folder (myspace/). There you can see the objects JuiceFS stores, the metadata backups in meta/, and the bucket's settings such as versioning and lifecycle rules. The objects are JuiceFS blocks, not your files: names and folders live in the metadata, so browse your files through ~/JuiceFS. JuiceBar only reads the bucket name; you sign in to AWS in the browser.",
        "speed-window": "JuiceFS uploads in bursts: with writeback and especially with an upload delay, blocks wait and then go up many at once. Measured every 2 seconds, the speed then jumps between high and 0. Averaging shows the real throughput. Auto (the default) averages over 10 seconds, or, when the mount has an upload delay, over the delay plus 10 seconds (30 seconds to 3 minutes), so every window holds at least one burst. Off shows the raw 2-second value. The throughput chart always shows the raw values.",
        "dev-preset": "Turns on fast git, sets the upload delay to 30 seconds so temporary and build files that disappear quickly never reach S3, raises the three name caches to 30 seconds (safe because only this Mac uses the volume, and it cuts the lookups git and editors make), and keeps deleted files for 1 day. The mount settings take effect after Apply & Restart Mount.",
        "trash-days": "Deleted files go to a hidden .trash folder in the volume and are removed for good after this many days. Dev work deletes many temporary files, so a short window keeps storage down. Off deletes immediately. This is a volume setting (juicefs config --trash-days) and applies at once, without restarting the mount.",
        "git-fsmonitor": "On a FUSE drive every file check is a round trip into JuiceFS, so git status on a repo with a few thousand files can take many seconds. This adds an includeIf to your global git config that, only for repos on this drive, turns on git's built-in file monitor (core.fsmonitor, allowed on non-local drives with fsmonitor.allowRemote) and the untracked-files cache. git then asks macOS what changed instead of checking every file: measured 16.5 s down to 1.2 s. Repos elsewhere are not affected. Each repo gets a small git fsmonitor--daemon process. The settings live in ~/.gitconfig-juicefs.",
        "volicon": "JuiceBar keeps a .VolumeIcon.icns in the root of the drive and marks the drive as having a custom icon, like any disk. The icon is drawn in your macOS accent colour and is redrawn when you change it. It replaces macFUSE's volicon option, which could only show a fixed icon and needed a remount.",
        "volname": "The name Finder shows for the mounted drive. Empty uses the JuiceFS volume name. FUSE option: volname.",
        "extra": "Any other juicefs mount flags, passed as typed. Use this for options JuiceBar has no control for. See juicefs mount --help for the full list.",

        // App
        "login-item": "Starts JuiceBar when you log in, so the menu bar icon is always there. The mount itself is controlled separately below.",
        "run-at-load": "Lets launchd start the mount when you log in, whether or not JuiceBar is running. Saved as RunAtLoad in the launch agent.",
        "keep-alive": "If juicefs exits unexpectedly, launchd starts it again. Pausing from JuiceBar still unmounts properly. Saved as KeepAlive in the launch agent.",
        "theme": "Light or dark for JuiceBar's windows and panel. System follows your Mac's appearance.",
        "logs": "Holds the metadata database, the mount log (juicefs.log) and the cache. Open it to read the log when something goes wrong.",
        "agent": "The launch agent is the file launchd reads to run juicefs mount. JuiceBar writes your settings into it when you apply them.",
    ]
}

/// The (i) button next to a setting's title. Shows the explanation in a popover.
struct InfoButton: View {
    let text: String
    var title = "this setting"
    final class Box: ObservableObject { @Published var shown = false; @Published var hover = false }
    @StateObject private var b = Box()
    var body: some View {
        Button { b.shown.toggle() } label: {
            Image(systemName: "info.circle").font(.app(size: 11))
                .foregroundStyle(b.hover || b.shown ? .secondary : .tertiary)
        }
        .buttonStyle(.plain)
        .onHover { b.hover = $0 }
        .accessibilityLabel("About \(title)")
        .help("About \(title)")
        .popover(isPresented: $b.shown, arrowEdge: .bottom) {
            Text(text).font(.app(size: 12))
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 280, alignment: .leading)
                .padding(14)
        }
    }
}
