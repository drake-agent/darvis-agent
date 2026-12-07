# Darvis Documentation

Darvis is a personal macOS agent app in the notch with an optional iPhone companion. You talk to Darvis, point at your screen or canvas with a pen, and steer coding agents (Codex, Claude Code, and ACP workers) side by side.

> [!TIP]
> **Using an AI coding agent?** Read [`llms.txt`](../llms.txt) for a concise index or [`llms-full.txt`](../llms-full.txt) for the full single-file documentation bundle.

## Documentation Map (Diátaxis)

| Quadrant | Goal | Documents |
|---|---|---|
| **Tutorials** | Learn by doing | [Getting Started](tutorials/getting-started.md) — build Darvis, connect an agent, and run your first voice coding session |
| **How-to Guides** | Solve a specific task | [Use the Call Canvas and Screen Context](how-to/use-canvas-and-screen-context.md) · [Connect Coding Agents and a Second Mac](how-to/connect-coding-agents.md) · [Pair the iPhone Companion](how-to/pair-iphone-companion.md) |
| **Reference** | Look up exact facts | [Reference Index](reference/index.md) — shortcuts, permissions, CLIs, build flags, Chrome extension, and runtime files |
| **Explanation** | Understand the design | [Architecture](explanation/architecture.md) — macOS host, voice loop, canvas routing, agent bridge, and trust boundaries |

## Contributor and Policy Guides

The repository also keeps focused internal documents at the root and under `design/` and `docs/evals/`:

| File | Purpose |
|---|---|
| [`AGENTS.md`](../AGENTS.md) | Folder map, build and CI lanes, UI token rules, run-trace debugging, and headless screen map |
| [`CLAUDE.md`](../CLAUDE.md) | Imports `AGENTS.md` for Claude Code and Codex sessions |
| [`DARVIS-SOUL.md`](../DARVIS-SOUL.md) | Voice persona, reply order, `soul.md` and `darvis.md` runtime files, and direct weather rules |
| [`design/COPY.md`](../design/COPY.md) | Korean UI copy standard v3, lexicon, width limits, and `--copy-lint` rules |
| [`docs/evals/2026-11-11-halo-plugin-intent.md`](evals/2026-11-11-halo-plugin-intent.md) | Eval corpus for Halo plugin intent classification (`HaloPluginIntentCorpus.swift`) |
| [`THIRD_PARTY_NOTICES.md`](../THIRD_PARTY_NOTICES.md) | Third-party licenses and notices |
