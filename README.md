<picture>
  <source media="(prefers-color-scheme: dark)" srcset="./assets/hero-dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="./assets/hero-light.svg" />
  <img alt="Grade: Knowing what you actually need on the final." src="./assets/hero-light.svg" width="840" />
</picture>

<p>
  <a href="https://apps.apple.com/es/app/grade/id6829423794"><strong>App Store</strong></a> &nbsp;·&nbsp;
  <a href="https://grade.migueltaibo.com">grade.migueltaibo.com</a> &nbsp;·&nbsp;
  <a href="https://www.migueltaibo.com/grade">migueltaibo.com/grade</a>
</p>

A native iPhone, Mac and Apple Watch app that models real university course guides as a typed evaluation tree (minimums, caps, formulas, best-N rules and ordinary/extraordinary sittings) and calculates the exact score needed on what is left. Live on the App Store (`v1.1` iOS / `v1.0` macOS) with class schedules, subscribable calendars and an opt-in remote MCP server in `main` for `v1.2`.

<p>
  <sub>
    <strong>Contents</strong> &nbsp;·&nbsp;
    <a href="#why-i-built-it">Why I built it</a> &nbsp;·&nbsp;
    <a href="#what-it-does">What it does</a> &nbsp;·&nbsp;
    <a href="#architecture">Architecture</a> &nbsp;·&nbsp;
    <a href="#how-it-was-built">How it was built</a> &nbsp;·&nbsp;
    <a href="#how-to-run">How to run</a>
  </sub>
</p>

## Why I built it

Generic grade trackers assume simple weighted averages and break on real university evaluation rules like hard exam minimums, 4.9 grade caps and dependent formulas.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="./assets/why-dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="./assets/why-light.svg" />
  <img alt="Why Grade was built: real evaluation rules, one clear answer, private Apple native, opt-in AI and calendars." src="./assets/why-light.svg" width="840" />
</picture>

For App Store screens, design notes and the full write-up, see [migueltaibo.com/grade](https://www.migueltaibo.com/grade).

## What it does

Enter a subject's real evaluation tree once. Grade normalizes points, percentages, letters or test grids and computes secured grade, best case and exact target score via binary search.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="./assets/flow-dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="./assets/flow-light.svg" />
  <img alt="How Grade works: course rules to pure Swift tree engine, Apple native apps, and opt-in MCP plus webcal feeds." src="./assets/flow-light.svg" width="840" />
</picture>

<br/>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="./assets/pillars-dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="./assets/pillars-light.svg" />
  <img alt="Grade capabilities: Evaluation Engine, Apple Apps, and Remote MCP plus calendar feeds." src="./assets/pillars-light.svg" width="840" />
</picture>

## Architecture

The pure Swift `Engine` has zero UI or storage dependencies. Local JSON persists on device and syncs privately through `CKSyncEngine`. In `v1.2`, an optional Cloudflare Worker (`mcp/`) adds OAuth 2.1 AI access and read-only `.ics` calendar feeds without requiring an account for normal app use.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="./assets/architecture-dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="./assets/architecture-light.svg" />
  <img alt="Grade repository architecture across Engine, App, mcp, web and Tests." src="./assets/architecture-light.svg" width="840" />
</picture>

<p>
  <sub>
    <strong>Browse</strong> &nbsp;·&nbsp;
    <a href="Sources/Engine/">Sources/Engine</a> &nbsp;·&nbsp;
    <a href="App/">App</a> &nbsp;·&nbsp;
    <a href="mcp/">mcp</a> &nbsp;·&nbsp;
    <a href="web/">web</a> &nbsp;·&nbsp;
    <a href="Tests/">Tests</a>
  </sub>
</p>

## How it was built

Grade started in October 2026 as my first App Store product and grew across 215+ commits from a pure Swift evaluation engine into a three-platform Apple app (`v1.1` live on the App Store). Every rule in the engine came from real UDC course guides, and `v1.2` expanded it with schedules, calendars and a hardened 11-tool MCP server built iteratively with Claude and Antigravity.

## How to run

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="./assets/run-app-dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="./assets/run-app-light.svg" />
  <img alt="01 Apple App: run tests, configure team ID, and launch on Mac or iPhone." src="./assets/run-app-light.svg" width="840" />
</picture>

```bash
git clone https://github.com/mtaibo/grade && cd grade && make test
```

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="./assets/run-web-dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="./assets/run-web-light.svg" />
  <img alt="02 Site and MCP Worker: preview grade.migueltaibo.com or run the MCP Worker locally." src="./assets/run-web-light.svg" width="840" />
</picture>

```bash
make web
```

Download on the **[App Store](https://apps.apple.com/es/app/grade/id6829423794)** or visit **[grade.migueltaibo.com](https://grade.migueltaibo.com)**. Full project overview at **[migueltaibo.com/grade](https://www.migueltaibo.com/grade)**.

---

<sub>Part of <a href="https://www.migueltaibo.com">migueltaibo.com</a> &nbsp;·&nbsp; <a href="https://github.com/mtaibo">GitHub</a> &nbsp;·&nbsp; <a href="https://apps.apple.com/es/app/grade/id6829423794">App Store</a></sub>
