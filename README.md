# JuiceBar

A small macOS menu bar companion for a [JuiceFS](https://juicefs.com) mount. A milkshake in the menu bar shows whether JuiceFS is uploading, downloading, retrying or unmounted, with the upload percentage next to it.

<img src="screenshots/panel.png" width="280" alt="JuiceBar panel"> <img src="screenshots/panel-dark.png" width="280" alt="JuiceBar panel in dark mode">

## What it does

- **Menu bar status.** Upload progress as a percentage of the bytes waiting to go to object storage, plus badges for downloading, errors and "not mounted".
- **Panel.** Recently written files with their state (Queued, Uploading, Synced), an upload-volume bar and a pause/resume button for the mount.
- **Window.** Overview tiles and a throughput chart, a full list of recent uploads, and settings in a sidebar layout.
- **Full mount configuration.** Every useful `juicefs mount` option has a control: cache size, location, eviction and expiry; upload and download parallelism, limits, delays and timeouts; writeback; metadata backup interval and caching; subfolder and read-only mounts; Finder options such as hiding `._` files. Unknown flags are kept, and an Advanced page shows the exact command. Changes are saved to the launch agent and applied by restarting the mount.
- **Start-up and mounting.** Mount, unmount and restart buttons; open JuiceBar at login; mount at login; restart the mount automatically if it stops. With no launch agent yet, enter a metadata URL and mount point and choose Create & Mount.
- **Light, dark or system appearance.**

![Overview](screenshots/overview.png)

## How it works

JuiceBar reads the Prometheus metrics that `juicefs mount` serves on `127.0.0.1:9567/metrics` every two seconds. It watches the mount point with FSEvents to list recently written files. Mount control goes through `launchctl` and a launch agent that runs `juicefs mount`.

It assumes this setup, which is hard-coded in `Core.swift`:

| Setting | Value |
|---|---|
| Mount point | `~/JuiceFS` |
| Metadata and logs | `~/.juicefs` |
| Launch agent | `~/Library/LaunchAgents/com.falksinke.juicefs.plist`, with `juicefs mount <meta-url> ~/JuiceFS …` as its program arguments |

The mount point, metadata URL and juicefs path can be changed on the Volume page. The launch agent label and `~/.juicefs` folder are constants in `Core.swift`.

## Build

Requires macOS 14 or later and the Xcode command line tools. No Xcode project is needed.

```sh
./build.sh
open JuiceBar.app
```

The binary also has a few headless modes for development:

- `--render-ui <prefix>` writes PNG previews of the panel and window pages.
- `--render-icons <file.png>` renders every menu bar icon state.
- `--settings-dryrun` prints the parsed mount arguments without writing anything.
- `--watch-test` prints file events on the mount for 12 seconds.
