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

## Download

From the [releases](https://github.com/hunghg255/ctun/releases) tagged
`desktop-v*`:

| System                              | Package                                                                                                                              |
| ----------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------ |
| macOS 12+ (Apple silicon and Intel) | `ctun-<version>-universal.dmg`                                                                                                       |
| Windows 10+                         | `ctun-setup-<version>-x86_64.exe` (installer) or `ctun-portable-<version>-x86_64.zip`; `aarch64` for ARM                             |
| Linux (GTK 3)                       | `ctun_<version>_amd64.deb` (`ctun-desktop` on the command line) or `ctun-<version>-linux-x86_64.tar.gz`; `arm64` / `aarch64` for ARM |

The builds are not signed yet. On macOS, right-click the app and choose
**Open** the first time; on Windows, choose **More info**, then **Run
anyway**.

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

## Releasing

1. Set `.version` in `desktop/build.zig.zon`, and merge it.
2. Make a release on GitHub with a new tag `desktop-v<version>` on
   `master`, or push that tag.

The `release-desktop` workflow builds the myzig CLI at the commit the app
depends on, runs `myzig build` for macOS (universal), Linux and Windows
(x86_64 and aarch64), and attaches the packages to the release. It fails
when the tag and `build.zig.zon` disagree. To redo a release's packages,
run the workflow by hand (**Actions → release-desktop → Run workflow**) with
the tag. These tags do not start with
`v`, so they never publish the npm package.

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
