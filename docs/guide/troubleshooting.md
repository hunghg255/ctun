# Troubleshooting

### `failed to request quick Tunnel … no such host`

cloudflared cannot reach `api.trycloudflare.com`. Check your internet
connection, DNS, proxy or firewall.

### The tunnel URL returns `502 Bad Gateway`

The tunnel is up but your local server is not reachable at the target URL.
Make sure it is running and listening on the host/port you passed to `ctun`.
If your server only listens on IPv4, use `127.0.0.1` instead of `localhost`.

### Vite: `Blocked request. This host is not allowed.`

Allow the tunnel host in your Vite config:

```ts
export default defineConfig({
  server: { allowedHosts: [".trycloudflare.com"] },
});
```

### Quick tunnel fails when `~/.cloudflared/config.yml` exists

Quick tunnels are not supported while a cloudflared configuration file is
present. Rename the file temporarily.

### Re-install cloudflared

Delete the cache folder (see [How it works](./how-it-works)) or set
`CLOUDFLARED_VERSION` to another release.

### See raw logs

```sh
DEBUG=1 npx ctun 3000
```
