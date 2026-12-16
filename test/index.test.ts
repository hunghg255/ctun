import { chmodSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterAll, describe, expect, it } from "vitest";
import { resolveTunnelURL } from "../src";
import { startCloudflaredTunnel } from "../src/cloudflared/tunnel";

describe("resolveTunnelURL", () => {
  it("uses defaults", () => {
    expect(resolveTunnelURL()).toBe("http://localhost:3000");
  });

  it("builds the URL from protocol, hostname and port", () => {
    expect(resolveTunnelURL({ protocol: "https", hostname: "127.0.0.1", port: 8443 })).toBe(
      "https://127.0.0.1:8443",
    );
  });

  it("prefers url and adds a missing protocol", () => {
    expect(resolveTunnelURL({ url: "https://localhost:5173", port: 1 })).toBe(
      "https://localhost:5173",
    );
    expect(resolveTunnelURL({ url: "localhost:5173" })).toBe("http://localhost:5173");
  });
});

describe.skipIf(process.platform === "win32")("startCloudflaredTunnel", () => {
  const dir = mkdtempSync(join(tmpdir(), "ctun-test-"));
  afterAll(() => rmSync(dir, { recursive: true, force: true }));

  function fakeCloudflared(script: string): string {
    const bin = join(dir, `cloudflared-${Math.random().toString(36).slice(2)}`);
    writeFileSync(bin, `#!/bin/sh\n${script}\n`);
    chmodSync(bin, 0o755);
    return bin;
  }

  it("resolves the public URL and the first connection", async () => {
    const bin = fakeCloudflared(`
echo "INF Requesting new quick Tunnel on trycloudflare.com..." >&2
echo "INF |  https://some-random-words.trycloudflare.com   |" >&2
echo "INF Registered tunnel connection connIndex=0 connection=abc-123 event=0 ip=198.41.200.13 location=sin01 protocol=quic" >&2
trap 'exit 0' INT TERM
while true; do sleep 0.1; done`);

    const tunnel = startCloudflaredTunnel(["--url", "http://localhost:3000"], bin);
    await expect(tunnel.url).resolves.toBe("https://some-random-words.trycloudflare.com");
    await expect(tunnel.connection).resolves.toEqual({
      id: "abc-123",
      ip: "198.41.200.13",
      location: "sin01",
    });
    await tunnel.stop();
    expect(tunnel.child.exitCode !== null || tunnel.child.signalCode !== null).toBe(true);
  });

  it("rejects with the cloudflared error when the process exits early", async () => {
    const bin = fakeCloudflared(`
echo 'failed to request quick Tunnel: Post "https://api.trycloudflare.com/tunnel": no such host' >&2
exit 1`);

    const tunnel = startCloudflaredTunnel([], bin);
    await expect(tunnel.url).rejects.toThrow(/code 1\): failed to request quick Tunnel/);
    await expect(tunnel.connection).rejects.toThrow(/cloudflared exited/);
  });

  it("rejects when the binary cannot be spawned", async () => {
    const tunnel = startCloudflaredTunnel([], join(dir, "missing"));
    await expect(tunnel.url).rejects.toThrow(/ENOENT/);
  });
});
