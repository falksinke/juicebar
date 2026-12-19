# JuiceDrive for iPhone and iPad

A SwiftUI app for browsing the JuiceFS volume from an iPhone or iPad, in the style of a cloud drive: a sidebar with **Drive**, **Recents**, **Shared** and **Trash**, a file list with type icons and photo thumbnails, a floating upload panel with per-file progress and time left, and a storage meter.

JuiceFS is mounted on the Mac only, so the app talks to the small server in `web/` that runs there (the same server that hosts the web portal). Nothing is stored on JuiceFS by the app itself.

## What it does

- Browse folders, sort by name, date or size, and search the whole volume.
- Open any file in Quick Look (PDF, Office, images, video, audio, text) and save or send it with the share sheet.
- Upload photos and videos from Photos, or files from the Files app, into the current folder. Uploads run one at a time with progress, cancel and retry.
- New folder, rename, move to Trash, restore from Trash, copy a share link.
- iPad gets a two-column layout with date and size columns; iPhone collapses to a stack.
- The access token lives in the Keychain.

## Set up the server on the Mac

```sh
node web/server.mjs                 # prints the access token (also in ~/.juicefs/juiceweb-token)
tailscale serve --bg 8787           # HTTPS from your phone at https://<mac>.<tailnet>.ts.net
```

For home Wi-Fi only, start the server with `JUICEWEB_HOST=0.0.0.0` and enter `<mac-ip>:8787` in the app. Plain `http://` is only allowed to local IPs and `.local` names.

## Build

Requires Xcode 15 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
ios/build.sh               # generates ios/JuiceDrive.xcodeproj
ios/build.sh --simulator   # also compiles it for the iOS Simulator as a check
open ios/JuiceDrive.xcodeproj
```

In Xcode, pick your team under Signing & Capabilities, connect the iPhone or iPad and press Run. With a free Apple ID the app has to be re-installed every 7 days; a paid developer account or TestFlight removes that limit.
