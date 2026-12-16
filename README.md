<p align="center">
<a href="https://www.npmjs.com/package/ctun" target="_blank" rel="noopener noreferrer">
<img src="https://api.iconify.design/devicon:cloudflare-wordmark.svg?color=%23b3ff75" alt="logo" width='100'/></a>
</p>

<p align="center">
  Tunnel your local HTTP(s) server to the world! Powered by Cloudflare Quick Tunnels.
</p>

<p align="center">
  <a href="https://www.npmjs.com/package/ctun" target="_blank" rel="noopener noreferrer"><img src="https://badge.fury.io/js/ctun.svg" alt="NPM Version" /></a>
  <a href="https://www.npmjs.com/package/ctun" target="_blank" rel="noopener noreferrer"><img src="https://img.shields.io/npm/dt/ctun.svg?logo=npm" alt="NPM Downloads" /></a>
  <a href="https://bundlephobia.com/result?p=ctun" target="_blank" rel="noopener noreferrer"><img src="https://img.shields.io/bundlephobia/minzip/ctun" alt="Minizip" /></a>
  <a href="https://github.com/hunghg255/ctun/graphs/contributors" target="_blank" rel="noopener noreferrer"><img src="https://img.shields.io/badge/all_contributors-1-orange.svg" alt="Contributors" /></a>
  <a href="https://github.com/hunghg255/ctun/blob/master/LICENSE" target="_blank" rel="noopener noreferrer"><img src="https://badgen.net/github/license/hunghg255/ctun" alt="License" /></a>
</p>

📖 **Documentation:** https://hunghg255.github.io/ctun/

## Usage (CLI)

```sh
npx ctun@latest 3000                    # port
npx ctun@latest http://localhost:5173   # or full URL
```

The public URL (and a QR code) is shown as soon as the tunnel is reachable:

```
◇  ctun v1.0.0 ───────────────────────────────────────╮
│  Local:    http://localhost:3000                     │
│  Network:  http://192.168.1.20:3000                  │
│  Public:   https://some-random-words.trycloudflare.com│
│  ...QR code...                                       │
│  Press Ctrl+C to exit.                               │
╰──────────────────────────────────────────────────────╯
```

Options: `--url`, `--port`, `--hostname`, `--protocol`, `--verify-tls`, `-y/--yes`
(accept the Cloudflare license, for CI), `--no-qr`, `--timeout <ms>`.
Run `npx ctun --help` for details.

## Usage (API)

```sh
npm install ctun
```

```ts
import { startTunnel } from "ctun";

const tunnel = await startTunnel({ port: 3000 });
if (tunnel) {
  console.log(await tunnel.getURL());
  await tunnel.waitForConnection(); // URL is reachable now
  // ...
  await tunnel.close();
}
```

| Option                   | Default                          | Description                                   |
| ------------------------ | -------------------------------- | --------------------------------------------- |
| `url`                    | `{protocol}://{hostname}:{port}` | Local server URL                              |
| `port`                   | `3000`                           | Used when `url` is not set                    |
| `hostname`               | `localhost`                      | Used when `url` is not set                    |
| `protocol`               | `http`                           | Used when `url` is not set                    |
| `verifyTLS`              | `false`                          | Verify the local server TLS certificate       |
| `acceptCloudflareNotice` | `false`                          | Skip the license prompt when installing       |
| `timeout`                | `60000`                          | Max ms to wait for the URL / first connection |

## Desktop app

A native window for macOS, Windows and Linux, built with Zig and
[myzig](https://github.com/hunghg255/myzig) (about 1 MB, no webview): type a
port, press **Start**, then copy the URL or scan its QR code. It shares
cloudflared with the CLI. See [`desktop/`](./desktop) and the
[docs](https://hunghg255.github.io/ctun/guide/desktop).

```sh
cd desktop && zig build run   # Zig 0.17.0
```

## Development

```sh
pnpm install
pnpm build      # tsdown
pnpm lint       # oxlint + oxfmt --check
pnpm typecheck  # TypeScript 7
pnpm test
pnpm docs:dev   # VitePress docs (deployed to GitHub Pages)
```

## License

Cloudflared integration based on a fork of [JacobLinCool/node-cloudflared](https://github.com/JacobLinCool/node-cloudflared)

Your installation of cloudflared software constitutes a symbol of your signature indicating that you accept the terms of the Cloudflare [License](https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/downloads/license/), [Terms](https://www.cloudflare.com/terms/) and [Privacy Policy](https://www.cloudflare.com/privacypolicy/).
