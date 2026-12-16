# API

```ts
// ESM
import { startTunnel } from "ctun";

// CommonJS
const { startTunnel } = require("ctun");
```

## `startTunnel(options?)`

Starts a quick tunnel and returns a `Tunnel`, or `undefined` if the user
declined to install cloudflared.

```ts
import { startTunnel } from "ctun";

const tunnel = await startTunnel({ port: 3000, acceptCloudflareNotice: true });

if (tunnel) {
  const url = await tunnel.getURL(); // https://<words>.trycloudflare.com
  await tunnel.waitForConnection(); // URL is now reachable
  console.log("Public URL:", url);

  // later…
  await tunnel.close();
}
```

### Options

| Option                   | Type                | Default                          | Description                                                |
| ------------------------ | ------------------- | -------------------------------- | ---------------------------------------------------------- |
| `url`                    | `string`            | `{protocol}://{hostname}:{port}` | Local server URL                                           |
| `port`                   | `number \| string`  | `3000`                           | Used when `url` is not set                                 |
| `hostname`               | `string`            | `localhost`                      | Used when `url` is not set                                 |
| `protocol`               | `"http" \| "https"` | `http`                           | Used when `url` is not set                                 |
| `verifyTLS`              | `boolean`           | `false`                          | Verify the local server TLS certificate                    |
| `acceptCloudflareNotice` | `boolean`           | `false`                          | Skip the license prompt when cloudflared must be installed |
| `timeout`                | `number`            | `60000`                          | Max ms to wait in `getURL()` / `waitForConnection()`       |

### `Tunnel`

```ts
interface Tunnel {
  /** Resolves with the public URL as soon as cloudflared prints it */
  getURL: () => Promise<string>;
  /** Resolves once the tunnel has an active edge connection */
  waitForConnection: () => Promise<{ id: string; ip: string; location: string }>;
  /** Stop the tunnel and wait for cloudflared to exit */
  close: () => Promise<void>;
  /** Resolves when the cloudflared process exits */
  closed: Promise<void>;
}
```

`getURL()` and `waitForConnection()` reject with the error reported by
cloudflared if it exits before the tunnel is ready.

## `resolveTunnelURL(options?)`

Returns the local URL that `startTunnel` would forward to:

```ts
resolveTunnelURL({ port: 8080 }); // "http://localhost:8080"
resolveTunnelURL({ url: "localhost:5173" }); // "http://localhost:5173"
```

## Example: Vite plugin

```ts
import type { Plugin } from "vite";
import { startTunnel } from "ctun";

export function tunnel(): Plugin {
  return {
    name: "tunnel",
    apply: "serve",
    configureServer(server) {
      server.httpServer?.once("listening", async () => {
        const t = await startTunnel({ port: server.config.server.port });
        if (!t) return;
        server.config.logger.info(`  ➜  Tunnel:  ${await t.getURL()}`);
        server.httpServer?.once("close", () => t.close());
      });
    },
  };
}
```
