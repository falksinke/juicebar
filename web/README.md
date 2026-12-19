# JuiceWeb: the JuiceFS drive in a browser

A Drive-style web portal for the JuiceFS volume that JuiceBar mounts, plus the JSON API the iPhone/iPad app uses. It is one dependency-free Node script that runs on the Mac next to the mount and serves both.

- **Drive**: browse folders, sort by name, date or size, breadcrumbs, drag files onto folders to move them.
- **Upload**: the Upload button, or drag files and whole folders onto the window. A panel in the corner shows each file's progress, what's waiting, and the time left.
- **Search**: ⌘F, fuzzy file-name search over the whole volume.
- **Recents**: the most recently changed files.
- **Shared**: files you've made a link for. Anyone with the link can download that one file; stop sharing any time.
- **Trash**: what's in the JuiceFS trash, with Restore putting each item back where it came from.
- **Backups**: a shortcut to one folder on the drive (`/Backups` unless you set `JUICEWEB_BACKUPS`).
- Preview images, video, audio, PDFs and text files in the browser; rename, new folder, delete, download; storage meter; light and dark; works on phones and iPads too.

## Run it

Needs Node 22.5 or later (`brew install node`).

```sh
node web/server.mjs
```

It reads the mount point and the SQLite metadata URL from JuiceBar's launch agent, so with the default setup there is nothing to configure. Open <http://127.0.0.1:8787> and paste the token from `~/.juicefs/juiceweb-token` (created on first start).

To keep it running, copy `com.falksinke.juiceweb.plist` to `~/Library/LaunchAgents/`, fix the two paths in it, and `launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.falksinke.juiceweb.plist`.

### Reaching it from other devices

The server listens on 127.0.0.1 only. The simplest safe way to reach it from an iPhone or another computer is [Tailscale](https://tailscale.com): `tailscale serve --bg 8787` publishes it with HTTPS at `https://<mac-name>.<tailnet>.ts.net` to your own devices only. To listen on the local network instead, set `JUICEWEB_HOST=0.0.0.0` (traffic is then plain HTTP, token included).

### Settings

| Variable | Default |
|---|---|
| `JUICEWEB_ROOT` | mount point from the JuiceBar launch agent, else `~/JuiceFS` |
| `JUICEWEB_META` | SQLite metadata from the launch agent's `sqlite3://` URL. Used read-only for search, recents and trash locations; without it those walk the mount instead |
| `JUICEWEB_HOST` / `JUICEWEB_PORT` | `127.0.0.1` / `8787` |
| `JUICEWEB_TOKEN` | generated once into `~/.juicefs/juiceweb-token` |
| `JUICEWEB_BACKUPS` | `/Backups` |
| `JUICEWEB_QUOTA` | total bytes for the storage meter when the volume has no quota (JuiceFS reports none) |

## API

Every `/api` call needs `Authorization: Bearer <token>` (the web page uses an HttpOnly cookie instead). Paths are relative to the mount and start with `/`. Errors are `{"error": "message"}` with a 4xx/5xx status. An entry is `{name, path, isDir, size, modified, ext}` with `modified` in ISO 8601.

| Call | Result |
|---|---|
| `GET /api/list?path=/Docs` | `{path, entries}` |
| `GET /api/stat?path=` | entry |
| `GET /api/file?path=` (`&download=1`) | file bytes, supports `Range`; `/api/thumb` is the same for images |
| `PUT /api/file?path=` (`&mkdirs=1`, `&overwrite=0`) | raw body upload, `X-Mtime` (ms) keeps the original date; returns the entry |
| `POST /api/mkdir?path=` | entry |
| `POST /api/move` `{from, to}` | entry (also renames) |
| `DELETE /api/file?path=` | 204; JuiceFS moves it to its trash when trash is on |
| `GET /api/trash` | `{entries}` with `deletedAt` and `originalPath` (null when unknown) |
| `POST /api/trash/restore` `{path}` | the restored entry |
| `GET /api/recents?limit=50` | `{entries}`, newest first |
| `GET /api/search?q=` | `{entries}` |
| `GET /api/usage` | `{usedBytes, totalBytes, files}`; `totalBytes` is null without a quota |
| `POST /api/share` `{path}` / `GET /api/shares` / `DELETE /api/share?id=` | public links at `/s/<id>` |
| `GET /api/info` | mount point, whether it's mounted and whether metadata is available |
