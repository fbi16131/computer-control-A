# Third-Party Open-Source Notices

This project (`antigravity-deepseek-cua`) is an independent, unofficial Antigravity plugin wrapper and live-preview companion built on top of the following open-source projects. All upstream copyrights, trademarks, and licenses remain the property of their respective authors.

---

## 1. DeepSeek Harness (Core Computer Use Engine)

- **Repository**: https://github.com/deepseek-ai/deepseek-harness
- **Upstream Packages Used (installed via npm during setup, not vendored into this repo)**:
  - `packages/computer-use/cua-mcp` (`@deepseek-ai/dsh-cua-mcp`, v0.4.0-rc.2) — Official stdio MCP server profile (`dsh --profile cua-mcp`)
  - `packages/computer-use/cua-windows` (`@deepseek-ai/dsh-cua-windows`, v0.4.0-rc.2) — Native Windows UI Automation & background window control driver (including signed `win-x64` helper)
  - `packages/computer-use/cua` (`@deepseek-ai/dsh-cua`, v0.4.0-rc.2) — Shared Computer Use object API & consent framework
  - `apps/cli` (`@deepseek-ai/dsh`, v0.4.0-rc.2) — Cordis profile launcher required to boot `cua-mcp`
- **License**: MIT License

```text
MIT License

Copyright (c) 2026 DeepSeek

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

---

## 2. Lucide Icons (`assets/logo.svg`)

`assets/logo.svg` is reused from `@deepseek-ai/dsh-cua-mcp/icon.svg`, which was adapted from Lucide's `mouse-pointer-click` icon (`https://lucide.dev/icons/mouse-pointer-click`).

- **License**: ISC License

```text
ISC License

Copyright (c) 2026 Lucide Icons and Contributors
https://github.com/lucide-icons/lucide/blob/main/LICENSE

Permission to use, copy, modify, and/or distribute this software for any
purpose with or without fee is hereby granted, provided that the above
copyright notice and this permission notice appear in all copies.

THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
```

---

## 3. Model Context Protocol SDK & MCP Apps (`preview/`)

- **Packages**: `@modelcontextprotocol/server`, `@modelcontextprotocol/client`, `@modelcontextprotocol/ext-apps`
- **Repository**: https://github.com/modelcontextprotocol/typescript-sdk & https://github.com/modelcontextprotocol/ext-apps
- **License**: MIT License

## 4. esbuild (`preview/build.mjs`)

- **Repository**: https://github.com/evanw/esbuild
- **License**: MIT License
