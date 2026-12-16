---
layout: home

hero:
  name: ctun
  text: Share localhost in one command
  tagline: Tunnel your local HTTP(s) server to the world. Powered by Cloudflare Quick Tunnels — no account, no config.
  image:
    src: /logo.svg
    alt: ctun
  actions:
    - theme: brand
      text: Get started
      link: /guide/getting-started
    - theme: alt
      text: CLI reference
      link: /guide/cli

features:
  - icon: ⚡
    title: Zero config
    details: "Run <code>npx ctun 3000</code> and get a public <code>*.trycloudflare.com</code> URL in seconds."
  - icon: 📱
    title: QR code & LAN URL
    details: Scan the QR code to open your app on a phone, or use the printed network URL on the same Wi‑Fi.
  - icon: 📦
    title: Programmatic API
    details: "Use <code>startTunnel()</code> from Node.js (ESM & CJS) to expose dev servers, previews and tests."
  - icon: 🧹
    title: Clean & reliable
    details: cloudflared is downloaded once to a cache folder, and is always stopped when your process exits.
---
