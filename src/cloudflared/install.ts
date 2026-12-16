/**
 * Forked from https://github.com/JacobLinCool/node-cloudflared
 *
 * Check main license for more information
 */
import { execFileSync } from "node:child_process";
import { createWriteStream } from "node:fs";
import { chmod, mkdir, rename, rm } from "node:fs/promises";
import { dirname, join } from "node:path";
import { Readable } from "node:stream";
import { pipeline } from "node:stream/promises";
import type { ReadableStream } from "node:stream/web";
import { CLOUDFLARED_VERSION, RELEASE_BASE, cloudflaredBinPath } from "./constants";

type ArchMap = Partial<Record<NodeJS.Architecture, string>>;

const ASSETS: Partial<Record<NodeJS.Platform, ArchMap>> = {
  linux: {
    arm64: "cloudflared-linux-arm64",
    arm: "cloudflared-linux-arm",
    x64: "cloudflared-linux-amd64",
    ia32: "cloudflared-linux-386",
  },
  darwin: {
    arm64: "cloudflared-darwin-arm64.tgz",
    x64: "cloudflared-darwin-amd64.tgz",
  },
  win32: {
    // Windows on ARM runs the x64 build through emulation
    arm64: "cloudflared-windows-amd64.exe",
    x64: "cloudflared-windows-amd64.exe",
    ia32: "cloudflared-windows-386.exe",
  },
};

export interface InstallProgress {
  /** Bytes downloaded so far */
  received: number;
  /** Total bytes, `0` when unknown */
  total: number;
}

export interface InstallOptions {
  /** Where to place the binary */
  to?: string;
  /** cloudflared release version, or `latest` */
  version?: string;
  /** Called while downloading */
  onProgress?: (progress: InstallProgress) => void;
}

function resolveAsset(): string {
  const asset = ASSETS[process.platform]?.[process.arch];
  if (!asset) {
    throw new Error(`Unsupported platform: ${process.platform}-${process.arch}`);
  }
  return asset;
}

function resolveDownloadURL(version: string, asset: string): string {
  return version === "latest"
    ? `${RELEASE_BASE}latest/download/${asset}`
    : `${RELEASE_BASE}download/${version}/${asset}`;
}

async function download(
  url: string,
  to: string,
  onProgress?: InstallOptions["onProgress"],
): Promise<void> {
  const res = await fetch(url, { redirect: "follow" });
  if (!res.ok || !res.body) {
    throw new Error(`Failed to download ${url}: ${res.status} ${res.statusText}`);
  }

  const total = Number(res.headers.get("content-length")) || 0;
  let received = 0;
  const body = Readable.fromWeb(res.body as ReadableStream);
  if (onProgress) {
    body.on("data", (chunk: Buffer) => {
      received += chunk.length;
      onProgress({ received, total });
    });
  }

  await pipeline(body, createWriteStream(to));
}

/**
 * Install cloudflared.
 *
 * The binary is downloaded to a temporary file first and atomically renamed
 * into place, so an interrupted download never leaves a broken binary behind.
 *
 * @returns The path to the installed binary.
 */
export async function installCloudflared(options: InstallOptions = {}): Promise<string> {
  const { to = cloudflaredBinPath, version = CLOUDFLARED_VERSION, onProgress } = options;
  const asset = resolveAsset();
  const dir = dirname(to);
  const tmp = `${to}.${process.pid}.download`;

  await mkdir(dir, { recursive: true });

  try {
    await download(resolveDownloadURL(version, asset), tmp, onProgress);

    if (asset.endsWith(".tgz")) {
      const extractDir = `${tmp}.d`;
      await mkdir(extractDir, { recursive: true });
      try {
        execFileSync("tar", ["-xzf", tmp, "-C", extractDir]);
        await rename(join(extractDir, "cloudflared"), to);
      } finally {
        await rm(extractDir, { recursive: true, force: true });
        await rm(tmp, { force: true });
      }
    } else {
      await rename(tmp, to);
    }

    if (process.platform !== "win32") {
      await chmod(to, 0o755);
    }
  } catch (error) {
    await rm(tmp, { force: true });
    throw error;
  }

  return to;
}
