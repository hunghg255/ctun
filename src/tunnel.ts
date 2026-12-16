import { existsSync } from "node:fs";
import { consola } from "consola";
import { spinner } from "unprompts";
import type { Connection } from "./cloudflared/types";

export type { Connection };

export interface TunnelOptions {
  /** Local server URL. Default: `{protocol}://{hostname}:{port}` */
  url?: string;
  /** Local server port (only used when `url` is not provided). Default: `3000` */
  port?: number | string;
  /** Local server hostname (only used when `url` is not provided). Default: `localhost` */
  hostname?: string;
  /** Local server protocol (only used when `url` is not provided). Default: `http` */
  protocol?: "http" | "https";
  /** Verify the local server TLS certificate. Default: `false` */
  verifyTLS?: boolean;
  /**
   * Accept the Cloudflare license without prompting when cloudflared has to be installed.
   * Also enabled by the `CTUN_ACCEPT_CLOUDFLARE_NOTICE=1` environment variable.
   */
  acceptCloudflareNotice?: boolean;
  /** Maximum time (ms) to wait for the tunnel to become ready. Default: `60000` */
  timeout?: number;
}

export interface Tunnel {
  /** Resolves with the public URL as soon as cloudflared prints it */
  getURL: () => Promise<string>;
  /** Resolves once the tunnel has an active edge connection (the URL is reachable) */
  waitForConnection: () => Promise<Connection>;
  /** Stop the tunnel and wait for cloudflared to exit */
  close: () => Promise<void>;
  /** Resolves when the underlying cloudflared process exits */
  closed: Promise<void>;
}

/**
 * Resolve the local URL to tunnel from the given options.
 */
export function resolveTunnelURL(opts: TunnelOptions = {}): string {
  if (opts.url) {
    return /^[a-z][\d+.a-z-]*:\/\//i.test(opts.url) ? opts.url : `http://${opts.url}`;
  }
  const protocol = opts.protocol || "http";
  const hostname = opts.hostname || "localhost";
  const port = opts.port || 3000;
  return `${protocol}://${hostname}:${port}`;
}

async function ensureCloudflared(opts: TunnelOptions): Promise<boolean> {
  const { cloudflaredBinPath, cloudflaredNotice, installCloudflared } =
    await import("./cloudflared");

  if (existsSync(cloudflaredBinPath)) {
    return true;
  }

  consola.log(cloudflaredNotice);
  const accepted =
    opts.acceptCloudflareNotice ||
    process.env.CTUN_ACCEPT_CLOUDFLARE_NOTICE === "1" ||
    Boolean(process.env.UNTUN_ACCEPT_CLOUDFLARE_NOTICE) ||
    (await consola.prompt(
      "Do you agree with the above terms and wish to install the binary from GitHub?",
      { type: "confirm", initial: true, cancel: "null" },
    )) === true;

  if (!accepted) {
    consola.fail("Skipping tunnel setup.");
    return false;
  }

  const s = spinner();
  s.start("Installing cloudflared");
  let lastPercent = -1;
  try {
    await installCloudflared({
      onProgress: ({ received, total }) => {
        if (!total) return;
        const percent = Math.floor((received / total) * 100);
        if (percent !== lastPercent) {
          lastPercent = percent;
          s.message(`Installing cloudflared (${percent}%)`);
        }
      },
    });
  } catch (error) {
    s.stop("Failed to install cloudflared", 1);
    throw error;
  }
  s.stop("Installed cloudflared successfully");
  return true;
}

function withTimeout<T>(promise: Promise<T>, ms: number, message: string): Promise<T> {
  if (!ms || ms <= 0 || !Number.isFinite(ms)) {
    return promise;
  }
  let timer: ReturnType<typeof setTimeout> | undefined;
  const timeout = new Promise<never>((_, reject) => {
    timer = setTimeout(() => reject(new Error(message)), ms);
    timer.unref?.();
  });
  return Promise.race([promise, timeout]).finally(() => clearTimeout(timer));
}

/**
 * Start a Cloudflare quick tunnel to a local server.
 *
 * @returns The tunnel, or `undefined` when the user declined to install cloudflared.
 */
export async function startTunnel(opts: TunnelOptions = {}): Promise<Tunnel | undefined> {
  if (!(await ensureCloudflared(opts))) {
    return undefined;
  }

  const { startCloudflaredTunnel } = await import("./cloudflared");

  const args = ["--url", resolveTunnelURL(opts)];
  if (!opts.verifyTLS) {
    args.push("--no-tls-verify");
  }

  const tunnel = startCloudflaredTunnel(args);
  const timeout = opts.timeout ?? 60_000;

  // Make sure cloudflared never outlives the current process
  const killOnExit = () => {
    tunnel.child.kill();
  };
  process.once("exit", killOnExit);

  const closed = new Promise<void>((resolve) => {
    tunnel.child.once("close", () => {
      process.off("exit", killOnExit);
      resolve();
    });
    tunnel.child.once("error", () => resolve());
  });

  return {
    getURL: () => withTimeout(tunnel.url, timeout, "Timed out waiting for the tunnel URL"),
    waitForConnection: () =>
      withTimeout(tunnel.connection, timeout, "Timed out waiting for the tunnel connection"),
    close: () => tunnel.stop(),
    closed,
  };
}
