# CLI

```sh
ctun [target] [options]
```

`target` is optional and can be a **port**, a **host:port** or a full **URL**:

```sh
ctun 3000                      # http://localhost:3000
ctun localhost:5173            # http://localhost:5173
ctun https://localhost:8443    # https://localhost:8443 (TLS not verified by default)
```

## Options

| Option                  | Default     | Description                                          |
| ----------------------- | ----------- | ---------------------------------------------------- |
| `--url <url>`           |             | Local server URL (overrides port/hostname/protocol)  |
| `--port <port>`         | `3000`      | Local server port                                    |
| `--hostname <hostname>` | `localhost` | Local server hostname                                |
| `--protocol <protocol>` | `http`      | Local server protocol (`http` or `https`)            |
| `--verify-tls`          | `false`     | Verify the local server TLS certificate              |
| `-y, --yes`             | `false`     | Accept the Cloudflare license without prompting (CI) |
| `--no-qr`               |             | Do not print the QR code                             |
| `--timeout <ms>`        | `60000`     | Max time to wait for the tunnel to become ready      |
| `-h, --help`            |             | Show help                                            |
| `-v, --version`         |             | Show version                                         |

## Environment variables

| Variable                          | Description                                                   |
| --------------------------------- | ------------------------------------------------------------- |
| `CTUN_ACCEPT_CLOUDFLARE_NOTICE=1` | Same as `--yes`                                               |
| `CTUN_CACHE_DIR`                  | Where the `cloudflared` binary is stored                      |
| `CLOUDFLARED_VERSION`             | cloudflared release to install (e.g. `2026.12.0` or `latest`) |
| `DEBUG=1`                         | Print raw cloudflared logs                                    |

## Exit behaviour

- `Ctrl+C` / `SIGTERM` stops cloudflared gracefully and exits with code `0`.
- If cloudflared fails to start or dies unexpectedly, `ctun` prints the
  reason reported by cloudflared and exits with code `1`.
