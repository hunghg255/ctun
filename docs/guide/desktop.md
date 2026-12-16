# Desktop app

ctun also comes as a small desktop app for macOS, Windows and Linux. It
does what the CLI does: type a port, press **Start**, and share the public
URL, without a terminal.

<p align="center">
  <img src="/desktop-light.png" alt="The ctun window: the local server field, the public URL with Copy and Open buttons, a QR code and the edge it connected to" width="330">
  <img src="/desktop-dark.png" alt="The same window in the dark appearance" width="330">
</p>

It is written in [Zig](https://ziglang.org) with
[myzig](https://github.com/hunghg255/myzig), which draws the window with
the GPU: no webview, no Node.js. A release build is about 1 MB.

## What it does

- **Local server:** a port (`3000`), a host and port (`localhost:5173`) or
  a URL (`https://127.0.0.1:8443`), with the same rules as the CLI. Press
  Enter or **Start**.
- **cloudflared:** the app uses, in this order:
  1. the cloudflared ctun downloaded before, in the cache folder it shares
     with the CLI, so a binary one of them downloaded serves the other;
  2. a `cloudflared` on the `PATH`, installed with Homebrew, winget or a
     Linux package;
  3. otherwise it asks you to accept Cloudflare's license, terms and privacy
     policy, then downloads cloudflared with a progress bar.
- **No access to GitHub?** **Download page** opens cloudflared's release
  page; download it on any machine, then **Choose cloudflared…** and pick
  the binary (or macOS's `.tgz`). The app checks that it answers
  `--version` as cloudflared, copies it to its cache folder and starts. Both
  show next to the download, and again when a download fails.
- **The public URL** shows up as soon as cloudflared prints it, with
  **Copy**, **Open in browser** and a QR code for phones. The status turns
  to **Online** once the first edge connection is registered, with its
  location.
- **Errors** show cloudflared's last error, such as `429 Too Many Requests`;
  **Show logs** shows everything it printed.
- **Tray:** an icon in the menu bar (macOS), the notification area
  (Windows) or the panel (Linux) copies the URL, opens it, stops the tunnel
  and quits.
- cloudflared never outlives the app: **Stop** asks it to close its
  connections, and quitting stops it.

`ctun 3000` on the command line opens the app and starts the tunnel at
once.

## Build it

You need [Zig 0.17.0](https://ziglang.org/download/). On Linux the app
loads GTK 3 at run time; on a Mac you need Xcode or its Command Line Tools.

```sh
cd desktop
zig build run                         # build and run
zig build test                        # unit and view tests, no window
zig build -Doptimize=ReleaseSmall -Dstrip=true   # zig-out/bin/ctun
test/e2e.sh                           # the app, headless, against a fake cloudflared
```

The `desktop` workflow builds and tests it on all three systems for every
change, and uploads the binaries as artifacts.

## Settings

| Variable                    |                                                                                                |
| --------------------------- | ---------------------------------------------------------------------------------------------- |
| `CTUN_CACHE_DIR`            | where cloudflared is kept, as for the CLI                                                      |
| `CTUN_CLOUDFLARED_BASE_URL` | download cloudflared from a mirror laid out like GitHub's releases (`<base><version>/<asset>`) |
| `HTTPS_PROXY`               | the download goes through this proxy                                                           |

## Not yet

- The LAN URL the CLI prints.
- Signed and notarized installers: the workflow's binaries are unsigned, so
  macOS and Windows warn before the first launch.
