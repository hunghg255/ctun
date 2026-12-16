# How it works

1. **Install** — on first use `ctun` downloads the official `cloudflared`
   binary for your platform from
   [GitHub releases](https://github.com/cloudflare/cloudflared/releases) into a
   cache folder:
   - Linux: `$XDG_CACHE_HOME/ctun` (or `~/.cache/ctun`)
   - macOS: `~/Library/Caches/ctun`
   - Windows: `%LOCALAPPDATA%\ctun`

   The download goes to a temporary file and is renamed atomically, so an
   interrupted download never leaves a broken binary behind.

2. **Start** — `ctun` runs `cloudflared tunnel --no-autoupdate --url <local-url>`
   and parses its output line by line.

3. **Ready** — the public URL is captured as soon as cloudflared prints it, and
   the CLI waits for the first _registered tunnel connection_ before showing
   it, so the URL is reachable when you see it.

4. **Stop** — on `Ctrl+C`, `SIGTERM` or process exit, cloudflared is sent
   `SIGINT` (then `SIGKILL` after 5 s), so it never lingers in the background.

## License

Your installation of cloudflared software constitutes a symbol of your
signature indicating that you accept the terms of the Cloudflare
[License](https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/downloads/license/),
[Terms](https://www.cloudflare.com/terms/) and
[Privacy Policy](https://www.cloudflare.com/privacypolicy/).
