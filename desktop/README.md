# ctun desktop

ctun as a desktop app for macOS, Windows and Linux: type a port, press
**Start**, share the public URL; several tunnels run at once. Written in Zig with
[myzig](https://github.com/hunghg255/myzig), which draws the window on the
GPU. No webview, no Node.js; a release build is about 1 MB.

<p align="center">
  <img src="../docs/public/desktop-light.png" alt="The ctun window with a public URL, its QR code and the edge it connected to" width="330">
  <img src="../docs/public/desktop-dark.png" alt="The same window in the dark appearance" width="330">
</p>

## Download

macOS (`.dmg`), Windows (installer or portable `.zip`) and Linux (`.deb`,
`.tar.gz`) packages are on the
[releases](https://github.com/hunghg255/ctun/releases) tagged `desktop-v*`.

## Build

Zig 0.17.0. On Linux the app loads GTK 3 at run time; a Mac needs Xcode or
its Command Line Tools.

```sh
zig build run                                   # build and run
zig build run -- 3000                           # and start a tunnel to port 3000
zig build test                                  # unit and view tests, no window
zig build -Doptimize=ReleaseSmall -Dstrip=true  # zig-out/bin/ctun
test/e2e.sh                                     # the app, headless, against a fake cloudflared
myzig build                                     # packages, with the myzig CLI (myzig.zon)
```

To release, set `.version` in `build.zig.zon`, then make a release with the
tag `desktop-v<version>`: the `release-desktop` workflow attaches the
packages for every system.

## Layout

| File                        |                                                                                                   |
| --------------------------- | ------------------------------------------------------------------------------------------------- |
| `src/main.zig`              | the app: window, view, tray, the tunnel's states                                                  |
| `src/session.zig`           | one tunnel on a thread: install cloudflared, run it, read its log, post events to the main thread |
| `src/cloudflared.zig`       | the release asset per platform, the shared cache folder, the download                             |
| `src/logline.zig`           | what a cloudflared log line says: URL, edge connection, error                                     |
| `src/target.zig`            | `3000`, `host:port` or a URL to the local server's URL                                            |
| `src/qr.zig`                | a QR Code encoder (byte mode, level M)                                                            |
| `src/tests.zig`             | the view in a `ui.Tester`, and the state machine                                                  |
| `test/e2e.sh`, `test/fake/` | the real app, headless, against shell scripts that log as cloudflared does                        |

See the [docs](https://hunghg255.github.io/ctun/guide/desktop) for what it
does and its settings.
