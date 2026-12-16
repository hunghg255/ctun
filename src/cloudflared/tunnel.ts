/**
 * Forked from https://github.com/JacobLinCool/node-cloudflared
 *
 * Check main license for more information
 */
import { type ChildProcess, spawn } from "node:child_process";
import { createInterface } from "node:readline";
import type { Connection } from "./types";
import {
  cloudflaredBinPath,
  connRegex,
  errorRegex,
  indexRegex,
  ipRegex,
  locationRegex,
  urlRegex,
} from "./constants";

function deferred<T>() {
  let resolve!: (value: T) => void;
  let reject!: (reason: unknown) => void;
  const promise = new Promise<T>((res, rej) => {
    resolve = res;
    reject = rej;
  });
  // Avoid unhandled rejections when the consumer only awaits some of them
  promise.catch(() => {});
  return { promise, resolve, reject };
}

export interface CloudflaredTunnel {
  /** The public URL of the tunnel */
  url: Promise<string>;
  /** Resolves once the first edge connection is registered (the URL is reachable) */
  connection: Promise<Connection>;
  /** Spawned cloudflared process */
  child: ChildProcess;
  /** Stop the cloudflared process and wait for it to exit */
  stop: () => Promise<void>;
}

/**
 * Start a cloudflared quick tunnel.
 *
 * @param args Extra cloudflared CLI arguments (e.g. `["--url", "http://localhost:3000"]`).
 * @param bin Path to the cloudflared binary.
 */
export function startCloudflaredTunnel(
  args: string[],
  bin: string = cloudflaredBinPath,
): CloudflaredTunnel {
  const child = spawn(bin, ["tunnel", "--no-autoupdate", ...args], {
    stdio: ["ignore", "pipe", "pipe"],
    windowsHide: true,
  });

  const url = deferred<string>();
  const connection = deferred<Connection>();

  let lastError = "";
  let exited = false;

  const onLine = (line: string) => {
    if (process.env.DEBUG) {
      process.stderr.write(`[cloudflared] ${line}\n`);
    }

    const errMatch = line.match(errorRegex);
    if (errMatch) {
      lastError = (errMatch[1] ?? errMatch[2]).trim();
      return;
    }

    const urlMatch = line.match(urlRegex);
    if (urlMatch) {
      url.resolve(urlMatch[0]);
      return;
    }

    const connMatch = line.match(connRegex);
    const indexMatch = line.match(indexRegex);
    if (connMatch && indexMatch && /registered tunnel connection/i.test(line)) {
      connection.resolve({
        id: connMatch[1],
        ip: line.match(ipRegex)?.[1] ?? "",
        location: line.match(locationRegex)?.[1] ?? "",
      });
    }
  };

  for (const stream of [child.stdout, child.stderr]) {
    if (stream) {
      createInterface({ input: stream, crlfDelay: Infinity }).on("line", onLine);
    }
  }

  const exitPromise = new Promise<void>((resolve) => {
    const fail = (error: Error) => {
      exited = true;
      url.reject(error);
      connection.reject(error);
      resolve();
    };
    child.once("error", fail);
    child.once("close", (code, signal) => {
      fail(
        new Error(
          `cloudflared exited (${signal ?? `code ${code}`})${lastError ? `: ${lastError}` : ""}`,
        ),
      );
    });
  });

  const stop = async () => {
    if (exited) {
      return;
    }
    child.kill("SIGINT");
    // Force kill if cloudflared does not shut down gracefully in time
    const timer = setTimeout(() => child.kill("SIGKILL"), 5000);
    timer.unref();
    await exitPromise;
    clearTimeout(timer);
  };

  return { url: url.promise, connection: connection.promise, child, stop };
}
