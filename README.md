<picture>
  <source media="(prefers-color-scheme: dark)" srcset="./assets/hero-dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="./assets/hero-light.svg" />
  <img alt="Grade — Knowing what you actually need on the final." src="./assets/hero-light.svg" width="640" />
</picture>

<p>
  <a href="https://apps.apple.com/es/app/grade/id6829423794"><strong>App Store</strong></a> &nbsp;·&nbsp;
  <a href="https://grade.migueltaibo.com">Website</a> &nbsp;·&nbsp;
  <a href="https://www.migueltaibo.com/grade">Read more</a>
</p>

A native iPhone, Mac and Apple Watch app that models real university course guides as a typed evaluation tree — minimums, caps, formulas, best-N rules and ordinary/extraordinary sittings — and calculates the exact score needed on what's left. Private iCloud sync via CloudKit, with no accounts, ads or tracking. Live on the App Store (`v1.1` iOS / `v1.0` macOS), with class schedules, subscribable calendars and an opt-in remote MCP server in `main` for `v1.2`.

## Why I built it

Generic grade trackers assume simple weighted averages and break on real university evaluation rules: minimum exam thresholds that fail the subject or cap the grade at 4.9, dynamic weights dependent on continuous assessment, non-recoverable coursework and separate exam sittings.

- **Real evaluation rules** — every engine primitive comes from real university course guides; when a guide doesn't fit, the model evolves instead of approximating.
- **One clear answer** — each subject shows your secured grade, best possible grade and what you need on pending items.
- **Native Apple experience** — SwiftUI across iPhone, Mac (sidebar + menu bar) and Apple Watch, synced privately through your own iCloud via `CKSyncEngine`.
- **Opt-in AI & calendar integration** — connect assistants over OAuth 2.1 MCP (`mcp.grade.migueltaibo.com`) or subscribe to colour-coded webcal feeds without forcing anyone onto an account.

## What's inside

| Component | What it does | Stack |
|---|---|---|
| **[`Sources/Engine/`](Sources/Engine/)** | Pure Swift evaluation tree (`Grade`, `Group`, `Formula`, `Alternatives`), minimums, caps, rounding and binary-search solver (`neededFraction`). Zero UI dependencies, value types only. | `Swift Package · Swift Testing` |
| **[`App/`](App/)** | Native iPhone, Mac and Apple Watch targets: Subjects, Subject detail, visual Tree Editor, Class Schedules, Calendar, Academic Record, widgets and CloudKit sync. | `SwiftUI · CKSyncEngine · WatchConnectivity` |
| **[`mcp/`](mcp/)** | Opt-in remote MCP server (11 tools, OAuth 2.1, pairing codes, scoped read/write tokens, dry-run evaluation edits) and subscribable webcal calendars on Cloudflare Workers + D1. | `TypeScript · Cloudflare Workers · D1` |
| **[`web/`](web/)** | Product page at [grade.migueltaibo.com](https://grade.migueltaibo.com) with an interactive "what do you need" demo, plus privacy and support pages. | `HTML · CSS · Cloudflare Workers` |
| **[`Tests/`](Tests/)** | 186+ Swift Testing cases across real course guides, invariant fuzzing and app model persistence/sync, plus Worker MCP tests. | `Swift Testing · Vitest` |

## Architecture

```
┌─────────────────────── App (iOS · macOS · watchOS) ───────────────────────┐
│  Subjects · Subject / Editor · Schedules · Calendar · Record · Widgets    │
│                                    │                                      │
│                          Library (@Observable)                            │
│              local JSON + private CloudKit (CKSyncEngine)                 │
└──────────────────┬───────────────────────────────────┬────────────────────┘
                   │ normalised grades                 │ opt-in sync (v1.2)
┌──────────────────▼──────────────────┐  ┌─────────────▼────────────────────┐
│  Engine (pure Swift Package)        │  │  mcp/ (Cloudflare Worker + D1)   │
│  Node tree · evaluate · status      │  │  OAuth 2.1 MCP · webcal feeds    │
│  neededFraction (binary search)     │  │  mcp.grade.migueltaibo.com       │
└─────────────────────────────────────┘  └──────────────────────────────────┘
```

The engine knows nothing about UI, storage or input formats — the app converts points, percentages, letter grades or test grids to normalised fractions before calling it. On Watch, WatchConnectivity keeps the active course in sync with the iPhone.

## How it works

```
Course guide (guía docente)
        │
        ▼
Typed evaluation tree (Grade · Group · Formula · Alternatives · minimums · caps)
        │
        ├── evaluate(pending = 0)  ──▶  grade secured so far
        ├── evaluate(pending = 1)  ──▶  best possible grade
        └── binary search over uniform pending score  ──▶  exact grade needed
```

### Real-world rules and sittings

The engine handles dependent weights (`Formula`, e.g. `P + C + 0.1 · (8 - C) · F`), hard minimums that fail the subject regardless of average, and cap minimums that clamp the final mark (e.g. `4.5` or `4.9`). Each subject stores both ordinary and extraordinary sittings, carrying over recoverable parts (such as labs) while resetting the exam.

### Remote MCP and subscribable calendars (`v1.2`)

Users who opt in can pair an AI assistant via an 8-character code and OAuth 2.1 (`read` or `read write` scopes) to query grades, upcoming deadlines and class schedules or propose evaluation/grade edits with dry-run previews and idempotent app sync. The same Worker also serves private read-only `.ics` webcal feeds (per filter and colour) directly into Apple Calendar.

## Tech stack

| Layer | Technology |
|---|---|
| **Engine** | Swift Package · value types · zero UI dependencies |
| **Apps** | SwiftUI · Observation · iOS · macOS · watchOS · WidgetKit |
| **Persistence & Sync** | Local JSON · CloudKit (`CKSyncEngine`) · WatchConnectivity |
| **MCP & Calendars** | Cloudflare Workers · D1 (SQLite) · OAuth 2.1 · MCP · iCalendar |
| **Project & Tests** | XcodeGen (`App/project.yml`) · Swift Testing (186+ tests) |

## How to run

Requires Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
git clone https://github.com/mtaibo/grade && cd grade
make test                                              # engine and app model tests
cp App/Config/Local.xcconfig.example App/Config/Local.xcconfig
# set DEVELOPMENT_TEAM in Local.xcconfig
make open                                              # generate and open Grade.xcodeproj
make device                                            # build, install and launch on paired iPhone
make mac                                               # build and launch the Mac app
make testflight                                        # archive and upload iOS + macOS builds
```

Website and MCP Worker locally:

```bash
make web                                               # grade.migueltaibo.com at localhost:8787
make mcp                                               # mcp.grade.migueltaibo.com locally via Wrangler
make mcp-test                                          # run Worker tests
```

---

<sub>Part of <a href="https://www.migueltaibo.com">migueltaibo.com</a> &nbsp;·&nbsp; <a href="https://github.com/mtaibo">GitHub</a> &nbsp;·&nbsp; <a href="https://apps.apple.com/es/app/grade/id6829423794">App Store</a> &nbsp;·&nbsp; <a href="https://grade.migueltaibo.com">grade.migueltaibo.com</a></sub>
