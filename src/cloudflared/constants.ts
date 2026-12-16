/**
 * Forked from https://github.com/JacobLinCool/node-cloudflared
 *
 * Check main license for more information
 */
import { homedir } from "node:os";
import { join } from "node:path";

/** Version of cloudflared to install (override with `CLOUDFLARED_VERSION`). */
export const CLOUDFLARED_VERSION: string = process.env.CLOUDFLARED_VERSION || "2026.12.0";

export const RELEASE_BASE = "https://github.com/cloudflare/cloudflared/releases/";

function resolveCacheDir(): string {
  if (process.env.CTUN_CACHE_DIR) {
    return process.env.CTUN_CACHE_DIR;
  }
  if (process.platform === "win32") {
    return join(process.env.LOCALAPPDATA || join(homedir(), "AppData", "Local"), "ctun");
  }
  if (process.platform === "darwin") {
    return join(homedir(), "Library", "Caches", "ctun");
  }
  return join(process.env.XDG_CACHE_HOME || join(homedir(), ".cache"), "ctun");
}

/**
 * The path to the cloudflared binary.
 *
 * Stored in a persistent cache directory so it is downloaded only once
 * (override with `CTUN_CACHE_DIR`).
 */
export const cloudflaredBinPath: string = join(
  resolveCacheDir(),
  process.platform === "win32"
    ? `cloudflared.${CLOUDFLARED_VERSION}.exe`
    : `cloudflared.${CLOUDFLARED_VERSION}`,
);

export const cloudflaredNotice = `
🔥 Your installation of cloudflared software constitutes a symbol of your signature
   indicating that you accept the terms of the Cloudflare License, Terms and Privacy Policy.

❯ License:         \`https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/downloads/license/\`
❯ Terms:           \`https://www.cloudflare.com/terms/\`
❯ Privacy Policy:  \`https://www.cloudflare.com/privacypolicy/\`
`;

// Regexes

// Quick tunnel hostnames are random words, e.g. `https://foo-bar-baz.trycloudflare.com`
export const urlRegex: RegExp = /https:\/\/(?!api\.)[\da-z]+(?:-[\da-z]+)+\.trycloudflare\.com/i;
export const connRegex: RegExp = /\bconnection=([\da-z-]+)/i;
export const ipRegex: RegExp = /ip=([\d.:a-f]+)/i;
export const locationRegex: RegExp = /location=([\da-z]+)/i;
export const indexRegex: RegExp = /connIndex=(\d)/i;
export const errorRegex: RegExp = /(?:\bERR\b\s+(.*))|(.*\bfail(?:ed|ure)?\b.*)/i;
