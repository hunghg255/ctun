import { defineConfig, type UserConfig } from "vitepress";

const repo = "https://github.com/hunghg255/ctun";

const config: UserConfig = defineConfig({
  title: "ctun",
  description:
    "Tunnel your local HTTP(s) server to the world! Powered by Cloudflare Quick Tunnels.",
  // Served from https://<user>.github.io/ctun/
  base: process.env.DOCS_BASE || "/ctun/",
  cleanUrls: true,
  lastUpdated: true,
  head: [
    ["link", { rel: "icon", href: `${process.env.DOCS_BASE || "/ctun/"}logo.svg` }],
    ["meta", { name: "theme-color", content: "#f38020" }],
  ],
  themeConfig: {
    logo: "/logo.svg",
    nav: [
      { text: "Guide", link: "/guide/getting-started" },
      { text: "CLI", link: "/guide/cli" },
      { text: "API", link: "/guide/api" },
      { text: "Desktop", link: "/guide/desktop" },
      { text: "npm", link: "https://www.npmjs.com/package/ctun" },
    ],
    sidebar: [
      {
        text: "Guide",
        items: [
          { text: "Getting started", link: "/guide/getting-started" },
          { text: "CLI", link: "/guide/cli" },
          { text: "API", link: "/guide/api" },
          { text: "Desktop app", link: "/guide/desktop" },
          { text: "How it works", link: "/guide/how-it-works" },
          { text: "Troubleshooting", link: "/guide/troubleshooting" },
        ],
      },
    ],
    socialLinks: [{ icon: "github", link: repo }],
    search: { provider: "local" },
    editLink: {
      pattern: `${repo}/edit/master/docs/:path`,
      text: "Edit this page on GitHub",
    },
    footer: {
      message: "Released under the MIT License.",
      copyright: "Cloudflared integration based on a fork of JacobLinCool/node-cloudflared",
    },
  },
});

export default config;
