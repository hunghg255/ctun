# Getting started

`ctun` exposes a server running on your machine to the internet through a
[Cloudflare Quick Tunnel](https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/do-more-with-tunnels/trycloudflare/).
You get a random `https://<words>.trycloudflare.com` URL that forwards to your local server.

## Requirements

- Node.js 20 or newer
- macOS, Linux or Windows

## Quick start

Start your dev server, then in another terminal:

```sh
npx ctun@latest 3000
```

The first run asks you to accept the Cloudflare license and downloads the
`cloudflared` binary (once). Then you will see:

```
◇  Tunnel is ready
│
◇  ctun v1.0.0 ───────────────────────────────────────╮
│                                                      │
│  Local:    http://localhost:3000                     │
│  Network:  http://192.168.1.20:3000                  │
│  Public:   https://some-random-words.trycloudflare.com│
│                                                      │
│  █▀▀▀▀▀▀▀██▀██▀██▀███▀██▀▀▀▀▀▀▀█                     │
│  ...                                                 │
│  Press Ctrl+C to exit.                               │
╰──────────────────────────────────────────────────────╯
```

The public URL is printed only once Cloudflare has registered a connection, so
it works as soon as you see it.

## Install as a dependency

::: code-group

```sh [npm]
npm install -D ctun
```

```sh [pnpm]
pnpm add -D ctun
```

```sh [yarn]
yarn add -D ctun
```

:::

Then add a script:

```json
{
  "scripts": {
    "tunnel": "ctun 5173"
  }
}
```

Next: see all [CLI options](./cli) or use the [API](./api).
