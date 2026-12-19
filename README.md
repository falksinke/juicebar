# JuiceBar

A small macOS menu bar companion for a [JuiceFS](https://juicefs.com) mount. A milkshake in the menu bar shows whether JuiceFS is uploading, downloading, retrying or unmounted, with the upload percentage next to it.

<img src="screenshots/panel.png" width="280" alt="JuiceBar panel"> <img src="screenshots/panel-dark.png" width="280" alt="JuiceBar panel in dark mode">

## What it does

- **Menu bar status.** Upload progress as a percentage of the bytes waiting to go to object storage, plus badges for downloading, errors and "not mounted".
- **Panel.** Recently written files with their state (Queued, Uploading, Synced), an upload-volume bar and a pause/resume button for the mount.
- **Window.** Overview tiles and a throughput chart, a full list of recent uploads, and settings in a sidebar layout.
- **S3 cost estimates.** Cost tracks daily storage, requests and egress for myspace. It shows month-to-date and projected charges, storage-growth forecasts and a CSV export. Pricing comes from public AWS catalogs and history stays on this Mac.
- **Full mount configuration.** Every useful `juicefs mount` option has a control: cache size, location, eviction and expiry; upload and download parallelism, limits, delays and timeouts; writeback; metadata backup interval and caching; subfolder and read-only mounts; Finder options such as hiding `._` files and a milkshake drive icon that follows the macOS accent colour (JuiceBar keeps a `.VolumeIcon.icns` in the root of the drive and redraws it when the accent changes). Every setting has an (i) button that explains what it does and which flag it sets. Unknown flags are kept, and an Advanced page shows the exact command. Changes are saved to the launch agent and applied by restarting the mount.
- **Start-up and mounting.** Mount, unmount and restart buttons; open JuiceBar at login; mount at login; restart the mount automatically if it stops. With no launch agent yet, enter a metadata URL and mount point and choose Create & Mount.
- **Search every file.** The panel's search box fuzzy-matches the names of all files on the volume (type `dag18beg` to find `dag-018-begrippen.json`), using [nucleo](https://github.com/helix-editor/nucleo), the matcher from the Helix editor. Click a result or press ↩ to open it; ⌘↩ or the arrow reveals it in Finder. ⌘F focuses search, typing with the panel open starts a query, and Esc returns to uploads (after dismissing any active text composition or preview). ↑ and ↓ move through the results. ⌘Y previews the selected result with Quick Look; Tab focuses results, where Space also previews and Shift-Tab returns to the query. Previewing a cold file can download it; previews only load on request. Combine `in:leadership ext:pdf feedback` to search by case-insensitive parent-folder fragments and file types. `in:leader` matches `leadership-academy`; folder filters never match the file basename. Filters run before the 60-result limit, and removable chips show the active filters. Folder/type filters also work without free text; repeated `in:` filters all apply, while repeated `ext:` filters match any listed type. `node_modules`, `.git` and similar folders are left out.
- **Finder upload badges.** Turn on **Show upload badges in Finder** under JuiceBar › Advanced and enable **JuiceBar Finder** under System Settings › General › Login Items & Extensions › Finder. Keep JuiceBar running. Grey-and-white badges in Finder's own style: a check means uploaded, a clock means still only on this Mac, and an arrow shows upload activity. Right-click a file or folder to copy its path or open JuiceBar’s Uploads page.
- **Open the bucket in AWS** from the Volume and Cost pages (the S3 console at this volume's folder).
- **Web portal and phone access.** `node web/server.mjs` serves the drive in a browser with a Drive-style interface (browse, upload, search, recents, share links, trash) and the API for the iPhone/iPad app. See [web/README.md](web/README.md).
- **Inter** as the typeface (bundled, SIL Open Font License).
- **Light, dark or system appearance.**

![Overview](screenshots/overview.png)

## How it works

File search reads names straight from JuiceFS's SQLite metadata (the `jfs_edge` table, opened read-only), so nothing is crawled through the mount. The matching runs in a small Rust library in `search/`, called from Swift through a C header.

JuiceBar reads the Prometheus metrics that `juicefs mount` serves on `127.0.0.1:9567/metrics` every two seconds. It watches the mount point with FSEvents to list recently written files. Mount control goes through `launchctl` and a launch agent that runs `juicefs mount`.

For Finder, JuiceBar matches local staging filenames to slice IDs in the read-only SQLite database. It resolves file and folder names through the metadata and sends the sandboxed extension a snapshot containing only the mount and outstanding paths. It never crawls the mount for badges. When a staged slice cannot yet be matched, Finder leaves unconfirmed items unbadged until metadata catches up.

The upload gauge identifies activity for the whole mount. A file gets an arrow when one of its previously observed blocks leaves staging while other blocks remain and the gauge is active. Single-block files can go directly from pending to synced. Folders inherit the busiest child, and the volume root also reflects the live gauge. The checkmark reflects JuiceFS’s local writeback queue and does not perform an S3 request.

By default it uses this setup:

| Setting | Value |
|---|---|
| Mount point | `~/JuiceFS` |
| Metadata and logs | `~/.juicefs` |
| Launch agent | `~/Library/LaunchAgents/com.falksinke.juicefs.plist`, with `juicefs mount <meta-url> ~/JuiceFS …` as its program arguments |

The mount point, metadata URL and juicefs path can be changed on the Volume page. The launch agent label and `~/.juicefs` folder are constants in `Core.swift`.

## Clone instantly

Select a file or project in Finder and choose **Clone Instantly**. JuiceBar creates the first available sibling named `<name> clone N` and reveals it. Enable the Finder extension in System Settings. Upload badges can be off.

Agents can use the bundled helper or specify an exact destination with JuiceFS 1.4.2:

```sh
JuiceBar.app/Contents/Resources/juicebar-clone "$HOME/JuiceFS/my project"
juicefs clone --preserve "$HOME/JuiceFS/my project" "$HOME/JuiceFS/experiment"
```

The helper prints the resulting path. It defaults to `~/JuiceFS` and `juicefs` on PATH. Set `JUICEBAR_MOUNT` or `JUICEFS_BINARY` for another setup. Clones have separate metadata and share existing object blocks. Later edits are independent. The preserve flag keeps ownership and mode, including executable bits.

Close writers before cloning a repository. A self-contained checkout keeps its history. The helper rejects a top-level linked worktree, a checkout with linked worktrees, an explicit worktree location or an alternate object store. Inspect nested repositories, submodules, and symlinks before running tools in the copy. Absolute links to Mac-local folders still refer to the original project. A Git fsmonitor daemon belongs to its checkout. For an independent first status without starting one, use `git -c core.fsmonitor=false status` in the clone.

## Read status from a script

```sh
/Applications/JuiceBar.app/Contents/MacOS/JuiceBar --status --json
```

The command prints one JSON object and exits. It reads the kernel mount table, samples the configured metrics endpoint twice about 0.5 seconds apart, and checks at most the last 512 KiB of each configured local mount log for a confirmed metadata backup. It also works when the menu bar app is closed and never walks the volume or opens the metadata database.

| JSON field | Meaning |
|---|---|
| `mounted`, `reachable` | Whether the configured path is mounted and whether its JuiceFS metrics answered, independently |
| `uploadBytesPerSecond`, `downloadBytesPerSecond` | Observed PUT and GET byte rates between samples from the same mount process |
| `stagingBytes`, `stagingBlocks` | Current local writeback queue gauges |
| `pendingUploads` | Boolean. True when a queue or upload gauge shows work, false when all required gauges confirm empty |
| `lastMetadataBackup` | Most recent confirmed backup time as an ISO 8601 UTC timestamp |
| `errorsInSession` | Cumulative object-request and staging errors reported by the current mount process |

Unknown measurements are JSON `null`. An unreachable endpoint still produces a valid status object and a successful exit.

## Build

Requires macOS 14 or later, the Xcode command line tools and Rust (`brew install rust`). No Xcode project is needed.

```sh
./build.sh --install   # builds, copies to /Applications and starts it
```

Plain `./build.sh` only builds `JuiceBar.app` in this folder.

The binary also has a few headless modes for development:

- `--render-ui <prefix>` writes PNG previews of the panel and window pages. Add `--polish-only` for the file states, missing-file feedback, safety facts, receipt, ETA, notification action and search filters. Add `--developer-only` for the Developer page, Trash page and health warning banner.
- `--render-icons <file.png>` renders every menu bar icon state.
- `--render-mounting <file.png>` renders the frames of the menu bar's mounting animation.
- `--render-volume-icon <dir.iconset>` writes the Finder drive icon (`VolumeIcon.icns`).
- `--render-app-icon <dir.iconset>` writes the app icon at every size; `iconutil -c icns` turns it into `AppIcon.icns`.
- `--settings-dryrun` prints the parsed mount arguments without writing anything.
- `--search-test [query]` times loading the file index and a few searches, including `in:`/`ext:` filters. `--search-test --fixture` checks deterministic prelimit filtering, keyboard/IME routing and preview targeting without reading the live database or opening preview windows.
- `--s3-cost-test` prints the local inputs, rates and USD estimate without opening the app window or adding a history sample.
- `--badge-status-test` samples the live metadata, staging queue and upload gauge, and prints path counts and examples without opening Finder or publishing a snapshot.
- `--agent-instructions on|off` adds or removes the myspace passage in every installed coding agent's global instructions.
- `--watch-test` prints file events on the mount for 12 seconds.
