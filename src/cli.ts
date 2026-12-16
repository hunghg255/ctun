import { networkInterfaces } from "node:os";
import { consola } from "consola";
import { renderUnicodeCompact } from "hqr";
import { cyan, dim, green, red, underline } from "kolorist";
import { cac, note, spinner } from "unprompts";
import { version } from "../package.json";
import { resolveTunnelURL, startTunnel } from "./tunnel";
import type { TunnelOptions } from "./tunnel";

const LOCAL_HOSTS = new Set(["localhost", "127.0.0.1", "0.0.0.0", "[::1]", "[::]"]);

/** Return a LAN URL for the local server, when it is bound to this machine. */
function getNetworkURL(localURL: string): string | undefined {
  const url = new URL(localURL);
  if (!LOCAL_HOSTS.has(url.hostname)) return undefined;

  for (const addresses of Object.values(networkInterfaces())) {
    for (const address of addresses ?? []) {
      if (address.family === "IPv4" && !address.internal) {
        url.hostname = address.address;
        return url.toString().replace(/\/$/, "");
      }
    }
  }
  return undefined;
}

function renderQR(text: string): string {
  return renderUnicodeCompact(text, { ecc: "L", border: 1 });
}

const cli = cac("ctun");

cli
  .command("[target]", "Tunnel a local server (port, host:port or URL)")
  .option("--url <url>", "The local server URL")
  .option("--port <port>", "The local server port (default: 3000)")
  .option("--hostname <hostname>", "The local server hostname (default: localhost)")
  .option("--protocol <protocol>", "The local server protocol (default: http)")
  .option("--verify-tls", "Verify the local server TLS certificate")
  .option("-y, --yes", "Accept the Cloudflare license without prompting")
  .option("--no-qr", "Do not print the QR code")
  .option("--timeout <ms>", "Max time to wait for the tunnel (default: 60000)")
  .example("ctun 3000")
  .example("ctun http://localhost:5173")
  .example("ctun --port 8080 --hostname 127.0.0.1")
  .action(async (target: string | undefined, args) => {
    const opts: TunnelOptions = {
      url: args.url,
      port: args.port,
      hostname: args.hostname,
      protocol: args.protocol,
      verifyTLS: Boolean(args.verifyTls),
      acceptCloudflareNotice: Boolean(args.yes),
      timeout: args.timeout ? Number(args.timeout) : undefined,
    };

    if (target !== undefined && !opts.url) {
      if (/^\d+$/.test(String(target))) {
        opts.port = String(target);
      } else {
        opts.url = String(target);
      }
    }

    const localURL = resolveTunnelURL(opts);
    if (!URL.canParse(localURL)) {
      consola.error(`Invalid URL: ${localURL}`);
      process.exit(1);
    }
    opts.url = localURL;

    const tunnel = await startTunnel(opts);
    if (!tunnel) {
      process.exit(1);
    }

    let closing = false;
    const shutdown = async (code = 0) => {
      if (closing) return;
      closing = true;
      await tunnel.close();
      process.exit(code);
    };
    process.once("SIGINT", () => shutdown(0));
    process.once("SIGTERM", () => shutdown(0));

    const s = spinner();
    s.start(`Starting cloudflared tunnel to ${localURL}`);

    let tunnelURL: string;
    try {
      tunnelURL = await tunnel.getURL();
      s.message(`Waiting for ${tunnelURL} to become reachable`);
      await tunnel.waitForConnection();
    } catch (error) {
      s.stop("Failed to start tunnel", 1);
      consola.error(error instanceof Error ? error.message : error);
      await shutdown(1);
      return;
    }
    s.stop(green("Tunnel is ready"));

    const networkURL = getNetworkURL(localURL);
    const lines = [
      `${dim("Local:   ")} ${cyan(underline(localURL))}`,
      networkURL ? `${dim("Network: ")} ${cyan(underline(networkURL))}` : "",
      `${dim("Public:  ")} ${green(underline(tunnelURL))}`,
      args.qr === false ? "" : `\n${renderQR(tunnelURL)}`,
      red("Press Ctrl+C to exit."),
    ].filter(Boolean);

    note(lines.join("\n"), green(`ctun v${version}`));

    // Exit if cloudflared dies unexpectedly
    await tunnel.closed;
    if (!closing) {
      consola.error("cloudflared exited unexpectedly.");
      process.exit(1);
    }
  });

cli.help();
cli.version(version);
cli.parse();
