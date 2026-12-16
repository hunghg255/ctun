# 🚇 ctun

[![npm version][npm-version-src]][npm-version-href]
[![npm downloads][npm-downloads-src]][npm-downloads-href]
[![bundle][bundle-src]][bundle-href]

[![License][license-src]][license-href]

Tunnel your local HTTP(s) server to the world!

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

## Development

```sh
npm install
npm run build      # tsdown
npm run lint       # oxlint + oxfmt --check
npm run typecheck  # TypeScript 7
npm test
npm run docs:dev   # VitePress docs (deployed to GitHub Pages)
```

## License

Cloudflared integration based on a fork of [JacobLinCool/node-cloudflared](https://github.com/JacobLinCool/node-cloudflared)

Your installation of cloudflared software constitutes a symbol of your signature indicating that you accept the terms of the Cloudflare [License](https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/downloads/license/), [Terms](https://www.cloudflare.com/terms/) and [Privacy Policy](https://www.cloudflare.com/privacypolicy/).

<!-- Badges -->

[npm-version-src]: https://img.shields.io/npm/v/ctun?style=flat&colorA=18181B&colorB=F0DB4F
[npm-version-href]: https://npmjs.com/package/ctun
[npm-downloads-src]: https://img.shields.io/npm/dm/ctun?style=flat&colorA=18181B&colorB=F0DB4F
[npm-downloads-href]: https://npmjs.com/package/ctun
[codecov-src]: https://img.shields.io/codecov/c/gh/unjs/ctun/main?style=flat&colorA=18181B&colorB=F0DB4F
[codecov-href]: https://codecov.io/gh/unjs/ctun
[bundle-src]: https://img.shields.io/bundlephobia/minzip/ctun?style=flat&colorA=18181B&colorB=F0DB4F
[bundle-href]: https://bundlephobia.com/result?p=ctun
[license-src]: https://img.shields.io/github/license/unjs/ctun.svg?style=flat&colorA=18181B&colorB=F0DB4F
[license-href]: https://github.com/unjs/ctun/blob/main/LICENSE
