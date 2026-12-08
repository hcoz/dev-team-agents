# dev-team-agents

[![CI](https://github.com/hcoz/dev-team-agents/actions/workflows/ci.yml/badge.svg)](https://github.com/hcoz/dev-team-agents/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/github/license/hcoz/dev-team-agents)](LICENSE)
[![Latest release](https://img.shields.io/github/v/tag/hcoz/dev-team-agents?label=release)](https://github.com/hcoz/dev-team-agents/tags)

A **model-agnostic** multi-agent software team for [OpenCode](https://opencode.ai). It works with **any AI model** OpenCode supports — Google Gemini, DeepSeek, Moonshot Kimi, MiniMax, OpenAI, Anthropic, OpenRouter, or free local models via Ollama.

You give the team a rough request such as *"add authentication"* or *"build a booking app for a small clinic"*. A Business Analyst, an Architect, a Developer and a Tester, coordinated by an Orchestrator, analyze it, design a solution, implement it in isolated git worktrees, and test it. The team stops for your approval at a few defined **gates** and settles everything else among the agents. Nothing is merged without your approval, and nothing is ever pushed.

## Why

Give a single coding agent *"add authentication"*, and it decides the scope, the design and sometimes the stack on its own. It then tests its own work, and spends whatever that takes. dev-team-agents changes four things:

- **Clear roles.** Each role has one job and only the permissions that job needs. The agent that writes the code is not the one that verifies it.
- **Any model, any mix.** Leave models unpinned to use your OpenCode default, pick a preset (`gemini`, `deepseek`, `kimi`, `minimax`, `openai`, `anthropic`, `mixed`, `local`), or pass your own JSON mapping per role.
- **You decide at gates.** You approve the requirements, the design, the stack and the merge. Agents bring you only the questions they cannot settle themselves.
- **Bounded runs.** Token budgets, USD cost tracking and rework caps limit every run. Each run leaves a record in plain Markdown that you can read, edit and commit.

## Modes

The team works in two modes:

| Mode | Starting point | How the stack is set |
|---|---|---|
| **Greenfield** | An empty directory, or one with only a README, LICENSE or notes | The team **proposes** 2–3 stacks and you pick one |
| **Brownfield** | An existing codebase | The team **discovers** the stack, commands and conventions, and you confirm them |

Both modes produce the same file, `.team/project-profile.md`. After the first run the project is **established**, and every later request follows the same path whatever the project's origin.

## Contents

- [How it works](#how-it-works)
- [Principles](#principles)
- [Requirements](#requirements)
- [Install](#install)
- [Choosing models](#choosing-models)
- [Quick start: greenfield](#quick-start-greenfield)
- [Quick start: brownfield](#quick-start-brownfield)
- [Running headless](#running-headless)
- [Flows, sizes and gates](#flows-sizes-and-gates)
- [What the team writes into your project](#what-the-team-writes-into-your-project)
- [Learning](#learning)
- [Cost and budgets](#cost-and-budgets)
- [Safety](#safety)
- [Configuration](#configuration)
- [Resume, abort and rework](#resume-abort-and-rework)
- [Known limitations](#known-limitations)
- [Troubleshooting](#troubleshooting)
- [Update and uninstall](#update-and-uninstall)
- [Repository layout](#repository-layout)
- [Contributing](#contributing)

## How it works

```
You ──► Orchestrator (main session: opencode mini --agent orchestrator, or opencode + Tab)
           │  detects the mode, sizes the request, keeps the run state, asks you at gates
           ├─► architect · discover     → project-profile.md        (brownfield, first run)
           ├─► ba                       → requirements.md           (L runs)
           ├─► architect · propose/plan → stack-decision.md         (greenfield)
           ├─► architect · design       → design.md, tasks.md, roadmap.md
           ├─► developer                → code + commits, in an isolated git worktree
           └─► tester                   → test-report.md, test files
```

| Role | Tier | Writes | Never |
|---|---|---|---|
| **Orchestrator** | Standard | `.team/` run state, learnings; merges after your approval | Writes code, pushes, merges without approval |
| **BA** | Standard | `requirements.md` | Touches source code |
| **Architect** | Strong | profile, stack decision, design, tasks, roadmap | Touches source code |
| **Developer** | Standard | Code and commits in its own git worktree (`.team/worktrees/`) | Pushes, merges, works in your main checkout |
| **Tester** | Standard | `test-report.md`, test files | Edits production code (a defect becomes a finding) |

The agents talk through files in `<project>/.team/`, not through conversation. Every agent ends with one status line: `DONE`, `NEEDS_HUMAN`, `BLOCKED` or `NEEDS_REWORK`. The Orchestrator routes on it. When the Tester finds defects, the Orchestrator resumes the same Developer (`task_id`), at most 3 rounds per task and 8 per run, and then asks you.

## Principles

These principles shape every agent prompt, guard rule and script in this repo.

| Principle | How the team applies it |
|---|---|
| **Model-agnostic core** | Zero vendor lock-in. Prompts, guard plugin, usage export and installer work identically across Gemini, DeepSeek, Kimi, MiniMax, OpenAI, Anthropic, OpenRouter and local Ollama models. |
| **Human in the loop at decision points** | Explicit gates (stack, requirements, design, merge). Agents raise anything only you can decide as `NEEDS_HUMAN`. The team never merges without your approval and never pushes. |
| **Separation of duties** | The Developer writes code but cannot merge. The Tester verifies but cannot edit production code: a defect becomes a finding. The BA and Architect never touch source code. |
| **Least privilege, enforced** | A native OpenCode guard plugin ([plugin/dev-team-guard.ts](plugin/dev-team-guard.ts) + [lib/guards.mjs](lib/guards.mjs)) plus declarative agent `permission` rules enforce per-role write, shell and web boundaries. |
| **Bounded autonomy** | Soft and hard token budgets, rework caps, and `steps` limits per subagent. A run is never upsized without your approval. |
| **Grounded, not guessed** | Agents use only build and test commands recorded in the project profile, proven by running them. Stack versions are checked against official sources, not recalled from memory. |
| **Context isolation, explicit hand-offs** | Each subagent runs in its own session. Hand-offs go through files on disk, and agents reply with short summaries so interrupted runs resume cleanly. |
| **Deterministic where possible** | Mode detection, fingerprints, worktree creation, token/cost counting, budgets and rework caps are done by scripts, not by the model. |
| **Transparent, reviewable learning** | Lessons are plain Markdown files that you can read, edit and commit. Nothing becomes a cross-project rule without your approval. |

## Requirements

- **[OpenCode](https://opencode.ai)** (free, open-source CLI/TUI; supports v2.x and v1.19+).
- At least one configured model provider in OpenCode (an API key for Gemini, DeepSeek, OpenRouter/Kimi/MiniMax, OpenAI, Anthropic, etc., or a free local model via [Ollama](https://ollama.com)).
- `git`, and `jq` or `python3` (used by `run-state.sh` and model preset resolution).
- macOS, Linux, or Windows via [WSL2](https://learn.microsoft.com/en-us/windows/wsl/install) (bash 3.2 or later). Native Windows (PowerShell, CMD, or Git Bash) is not supported yet: install OpenCode and run `scripts/install.sh` inside a WSL2 Linux distribution, keeping projects on the Linux filesystem (e.g. `~/projects/`) rather than `/mnt/c` for faster git and worktree operations.

## Install

```sh
git clone https://github.com/hcoz/dev-team-agents.git
cd dev-team-agents
scripts/install.sh
```

This installs everything at user level into `~/.config/opencode` (or `$OPENCODE_CONFIG_DIR`), so the team is available in every project:

| From this repo | To |
|---|---|
| `agents/*.md` | `~/.config/opencode/agents/` |
| `skills/<name>/` | `~/.config/opencode/skills/<name>` |
| `plugin/dev-team-guard.ts` | `~/.config/opencode/plugins/dev-team-guard.ts` |
| `lib/`, `templates/`, `playbooks/` | `~/.config/opencode/dev-team/` |
| *(created empty)* | `~/.config/opencode/dev-team/memory/orchestrator/` |

- **Symlinks by default** (when unpinned), so a `git pull` in this repo updates the installed team at once. Pass `--copy` to install standalone copies instead.
- **Zero extra settings editing needed.** OpenCode discovers `agents/`, `skills/`, and `plugins/` automatically from `~/.config/opencode/`.
- **Safe to re-run.** Any pre-existing file at a target path is moved to `~/.config/opencode/dev-team-backups/<timestamp>/` first, and `uninstall.sh` restores it.
- **`--dry-run`** prints what would change and changes nothing.

Check the install:

```sh
ls -l ~/.config/opencode/agents/orchestrator.md ~/.config/opencode/plugins/dev-team-guard.ts ~/.config/opencode/dev-team/
```

## Choosing models

By default, `scripts/install.sh` leaves `model:` **unset** in all five agents, so every role runs on whatever default model you configured in OpenCode.

To pin specific models per role (for example, a stronger reasoning model for the Architect and a fast, inexpensive model for the other roles), pass `--models <preset|file>`:

```sh
scripts/install.sh --list-presets
scripts/install.sh --models gemini
scripts/install.sh --models deepseek
scripts/install.sh --models kimi
scripts/install.sh --models minimax
scripts/install.sh --models mixed
scripts/install.sh --models local
```

Built-in presets live in [config/models.presets.json](config/models.presets.json):

| Preset | Architect (`strong`) | Other roles (`standard`) |
|---|---|---|
| `default` | *(unpinned — OpenCode default)* | *(unpinned — OpenCode default)* |
| `gemini` | `google/gemini-2.5-pro` | `google/gemini-2.5-flash` |
| `deepseek` | `deepseek/deepseek-reasoner` | `deepseek/deepseek-chat` |
| `kimi` | `openrouter/moonshotai/kimi-k2.5` | `openrouter/moonshotai/kimi-k2.5` |
| `minimax` | `openrouter/minimax/minimax-m2.5` | `openrouter/minimax/minimax-m2.5` |
| `openai` | `openai/gpt-5` | `openai/gpt-5-mini` |
| `anthropic` | `anthropic/claude-opus-4-5` | `anthropic/claude-sonnet-4-5` |
| `mixed` | `google/gemini-2.5-pro` | Developer: `deepseek/deepseek-chat`, others: `google/gemini-2.5-flash` |
| `local` | `ollama/qwen2.5-coder:32b` | `ollama/qwen2.5-coder:14b` |

You can also pass your own JSON file (see [config/models.example.json](config/models.example.json)):

```sh
scripts/install.sh --models ./my-models.json
```

To verify a model end to end before using it on a real repo, run the opt-in smoke test in a throwaway repo:

```sh
tests/model-smoke.sh --model google/gemini-2.5-flash
```

## Quick start: greenfield

```sh
mkdir clinic-booking && cd clinic-booking
opencode mini --agent orchestrator
# (or start full TUI with `opencode` and press Tab to switch to `orchestrator`)
```

Then type your request, e.g. *"Build a local todo app"* (Greenfield M) or *"Build a booking app for a small clinic with staff accounts and email reminders"* (Greenfield L).

- **Greenfield M** (single app/API/CLI, no auth/payments/multi-user shared data/third-party integrations, ~3-task MVP):
  1. **Intake:** the Orchestrator asks 4 quick questions (users, stack preference, hosting/CI, size + `git init` consent).
  2. **Plan:** the Architect writes requirements, a compact stack decision, planned profile, roadmap, design and tasks in one step.
  3. **Gate Plan (1+0+2):** you approve the scope, stack and tasks together (or ask for an alternative stack).
  4. **Developer ⇄ Tester:** builds the walking skeleton **and** MVP in isolated worktrees under `.team/worktrees/`, then verifies every AC and every profile command.
  5. **Gate 3 — Merge:** you review the diff stat, test verdict, spend, and how to run the app locally. On approval the Orchestrator merges locally (`--no-ff`) and marks the profile `verified`.
- **Greenfield L** (multi-component, auth/accounts, integrations, or larger scope):
  1. **BA** writes a product brief and stack constraints → **Gate 1 — Requirements**.
  2. **Architect** proposes 2–3 stacks with trade-offs and version checks → **Gate 0 — Stack** (plus `git init` consent).
  3. **Architect** writes the design, milestone **roadmap** and **M0** walking-skeleton tasks → **Gate 2 — Design**.
  4. **Developer ⇄ Tester** implements M0 and verifies every profile command → **Gate 3 — Merge**.

**Later milestones:** start a new session and ask for *"milestone M1"*. From now on the project is **established**: no Gate 0, one milestone per run.

## Quick start: brownfield

```sh
cd ~/code/my-existing-app      # a git repo, on its default branch, nothing uncommitted
opencode mini --agent orchestrator
# (or start full TUI with `opencode` and press Tab to switch to `orchestrator`)
```

Then type your request, e.g. *"Add rate limiting to the login endpoint."*

1. **Discovery (first run only).** The Architect reads manifests, CI and task runners and writes `.team/project-profile.md`: stack, exact install, build, lint and test commands, conventions and risky areas. It does not touch source code.
2. **Gate 0 — Project profile.** You confirm or correct it. This happens once per project, and again only when stack files change.
3. The Orchestrator **sizes** the request as S, M or L. You confirm the size at the first gate.
4. Requirements and design, then Developer ⇄ Tester in `.team/worktrees/`, then **Gate 3 — Merge**.

If the directory is not a git repo yet, the Orchestrator offers to run `git init` and commit the existing files so worktrees can be created. You can force a mode in the request: *"treat this as greenfield"*.

## Running headless

You can run the team non-interactively with `opencode run`:

```sh
opencode run --agent orchestrator "Add rate limiting to the login endpoint" </dev/null
# The Orchestrator ends its turn at a gate with a brief and numbered questions.
# Always pass --agent orchestrator when resuming a session:
opencode run -s <session-id> --agent orchestrator "1: approve. 2: size M." </dev/null
```

Notes for headless runs:
- Always pass `--agent orchestrator` on `-s <session-id>` resumes (without it, OpenCode falls back to its default agent and drops the Orchestrator role).
- Redirect stdin (`</dev/null`) so non-interactive invocations never block on an open pipe.
- Do **not** pass `--pure` (which disables file plugins, including `dev-team-guard.ts`) or `--auto`.
- In headless mode the `question` tool is unavailable, so the Orchestrator writes the brief and numbered options in its final message and waits for your next `opencode run -s …` reply.

## Flows, sizes and gates

### Sizes

The Orchestrator proposes a size, and you confirm or override it at the first gate (or at intake for Greenfield M). Size is the biggest cost lever.

| Size | Typical request | What runs | Gates |
|---|---|---|---|
| **S** | Bug fix or small change in 1–3 files; no new API, schema or dependency | The Orchestrator writes a scope note → Developer ⇄ Tester | Scope (1+2), 3 |
| **M** | One feature in a known area, at most 3 tasks | The Architect writes requirements and design in one step → one Developer per task → one Tester pass at the end (per task when a task touches a risky area) | 1+2, 3 |
| **L** | Cross-cutting feature, new component, unclear scope; greenfield that is not greenfield M | BA → Architect → Developer ⇄ Tester per task | 1, 2, 3 |
| **Greenfield M** | A new single app, API or CLI with no accounts, payments, shared data or integrations, and an MVP of about 3 tasks | Intake questions → one Architect call plans requirements, stack, design and tasks → Developer per task → one Tester pass. The first run delivers the skeleton **and** the MVP | Plan (1+0+2), 3 |

An agent that finds the work bigger than its size asks you whether to upsize. The team never upsizes on its own.

### Gates

| Gate | You approve | When |
|---|---|---|
| **0 Stack** | Brownfield: the discovered profile. Greenfield: the stack choice | Once per project, and when the profile is stale |
| **1 Requirements** | Scope, acceptance criteria, constraints | L runs (merged with Gate 2 in S and M runs) |
| **2 Design** | Approach, new dependencies, risks, task list (greenfield: roadmap) | L runs (merged with Gate 1 in S and M runs) |
| **Plan** | Greenfield M: requirements, stack and design in one brief | Greenfield M runs, instead of Gates 0, 1 and 2 |
| **3 Merge** | The tested change: diff stat, test verdict, open minor findings, tokens & cost spent | Every run |

### Brownfield and established flow

```mermaid
flowchart TD
    R([Request]) --> P{Profile verified<br/>and fresh?}
    P -- no --> D[Architect: discover] --> G0{{Gate 0: confirm profile}} --> SZ
    P -- yes --> SZ[Orchestrator: size S / M / L]
    SZ -- S --> SN[Orchestrator: scope note] --> G12{{Gate 1+2}}
    SZ -- M --> AD[Architect: requirements + design] --> G12
    SZ -- L --> BA[BA: requirements] --> G1{{Gate 1}} --> AL[Architect: design] --> G2{{Gate 2}}
    G12 --> DT
    G2 --> DT
    DT[Developer per task in .team/worktrees/; Tester per task in L and risky runs, else once at the end<br/>max 3 rework rounds per task, 8 per run] --> F[Tester: full suite]
    F --> G3{{Gate 3: merge}} --> M[Merge locally, commit knowledge, retro]
```

### Greenfield M flow (first run: skeleton + MVP)

```mermaid
flowchart TD
    R([Request]) --> I[Orchestrator: intake questions<br/>users, stack, hosting and CI, size, git init]
    I --> GI[Orchestrator: git init + initial commit]
    GI --> PL[Architect: requirements, compact stack decision,<br/>planned profile, roadmap, design, tasks]
    PL --> GP{{Gate Plan: scope, stack, tasks}}
    GP -- another stack --> RP[Architect: replan] --> GP
    GP --> DT[Developer per task: scaffold + MVP slices]
    DT --> VP[Tester once: every task's ACs + every profile command, Smoke included]
    VP --> G3{{Gate 3: merge, with how to open the app}}
    G3 --> V[Profile verified · M0 done · retro]
```

### Greenfield L flow (first run, through M0)

```mermaid
flowchart TD
    R([Request]) --> BA[BA: product brief + stack constraints]
    BA --> G1{{Gate 1: requirements}}
    G1 --> SP[Architect: 2–3 stack options + recommendation]
    SP --> G0{{Gate 0: pick the stack, allow git init}}
    G0 --> PP[Architect: planned profile] --> GI[Orchestrator: git init + initial commit]
    GI --> DS[Architect: design, roadmap, M0 tasks]
    DS --> G2{{Gate 2: design}}
    G2 --> DT[Developer ⇄ Tester: walking skeleton]
    DT --> VP[Tester: run every profile command]
    VP --> G3{{Gate 3: merge}}
    G3 --> V[Profile verified · M0 done · retro]
    V -.-> N([Later milestones: established runs])
```

## What the team writes into your project

```
<project>/
└── .team/
    ├── project-profile.md   # stack, exact commands, conventions, fingerprint   (commit)
    ├── stack-decision.md    # greenfield: options, choice, reasons              (commit)
    ├── roadmap.md           # greenfield: milestones and status                 (commit)
    ├── learnings.md         # dated project lessons                             (commit)
    ├── memory/<role>/       # per-role project memory                           (commit)
    ├── .gitignore           # ignores runs/ and worktrees/                      (commit)
    ├── worktrees/<task>/    # isolated Developer worktrees (git-ignored, removed after merge)
    └── runs/<run-id>/       # one folder per request, e.g. 2026-11-16-add-auth  (git-ignored)
        ├── state.md         # mode, size, step, gates, rework counters, usage & cost log
        ├── requirements.md  design.md  tasks.md  test-report.md
        └── logs/            # raw command and test output
```

After Gate 3 the Orchestrator commits the knowledge files as `chore(team): update project knowledge [<run-id>]`. Edit any of these files by hand when the team gets something wrong. They are plain Markdown and the team re-reads them on every run.

## Learning

The team learns at three levels:

1. **Project profile.** Every agent uses the commands recorded in the profile instead of guessing. A fingerprint of manifest, lock and CI files detects when the profile is stale; only changed areas are re-discovered and confirmed at Gate 0.
2. **Project learnings.** Each agent reports candidate lessons in its reply (*"what failed → what fixed it → rule going forward"*). At the end of the run the Orchestrator writes project-specific ones to `.team/learnings.md` (capped at ~150 lines; stable rules are promoted into the profile).
3. **Cross-project learnings.** Lessons for a whole stack go into `~/.config/opencode/dev-team/playbooks/<stack>.md` (which points to [playbooks/](playbooks/) when installed with symlinks). General rules go into `~/.config/opencode/dev-team/memory/orchestrator/rules.md`. **Both need your approval** at the end of the run.

## Cost and budgets

Every subagent call and the Orchestrator's own session are measured via `opencode session export <session-id>` (falling back to `opencode export` on v1) and logged in `state.md`. Figures are **weighted input-token equivalents**:

`non-cached input + 1.25 × cache writes + 0.1 × cache reads + 5 × (output + reasoning)`

Provider-reported USD cost (`cost`) is also accumulated in `state.md`'s **Cost (USD)** row and printed in budget summaries and at Gate 3.

| Size | Default soft budget | Default hard budget |
|---|---|---|
| S | 750k | 1.5M |
| M | 1.8M | 3.6M |
| L | 4M | 8M |

- **Soft budget:** the Orchestrator shows tokens & cost spent and asks whether to continue.
- **Hard budget:** it starts no further agent and asks you to raise the budget, cut scope or abort.
- Override defaults per project in the profile's *Budget overrides* table, or globally with `DEV_TEAM_BUDGET_*` env vars.
- If a provider includes `cache.read` inside `tokens.input`, set `DEV_TEAM_CACHE_INCLUDED_IN_INPUT=1` so cached tokens are not double-counted.

## Safety

Defense in depth with two layers — neither layer relies on prompts alone:

1. **Native OpenCode guard plugin** ([plugin/dev-team-guard.ts](plugin/dev-team-guard.ts) + [lib/guards.mjs](lib/guards.mjs)):
   - **Write scopes per role (`write`, `edit`, and `apply_patch`):** BA and Architect write only their owned files under `.team/`; Tester writes only test files, `test-report.md`, and `logs/`; Developer writes only inside `.team/worktrees/<task>/` (never the main checkout or `.team/`). Multi-file `apply_patch` calls fail closed if any path is unauthorized. Symlinks are rejected.
   - **Shell guard (`bash`):** Quote-aware command segmentation and redirect checking blocks `git push`, history rewrites, publishing/deploys, privilege escalation, secret/env dumps, non-log shell writes by non-coding roles, and main-checkout mutations by Developer/Tester.
   - **Web access (`webfetch`, `websearch`):** Architect-only, `https://`-only, capped per session (`DEV_TEAM_WEB_LIMIT`, default 15).
   - **Scoped to team roles only:** Non-team OpenCode sessions (e.g. OpenCode's default `build` or `plan` agents) are completely untouched by the plugin.
2. **Declarative agent `permission` rules** in [agents/](agents/): restricts tool visibility (`task`, `edit`, `bash`, `webfetch`, `websearch`, `question`) before a tool can even be called.
3. **Human gates:** Nothing merges without Gate 3 approval, and the team never pushes.

The guards are a safety net, not a sandbox. Review the diff at Gate 3 as you would review a colleague's pull request.

## Configuration

Set these as environment variables in your shell profile or OpenCode environment:

| Variable | Default | Effect |
|---|---|---|
| `OPENCODE_CONFIG_DIR` | `~/.config/opencode` | Target OpenCode config directory for `install.sh` / `uninstall.sh` |
| `DEV_TEAM_HOME` | `<config>/dev-team` | Location of installed `lib/`, `templates/`, `playbooks/`, `memory/` |
| `DEV_TEAM_BUDGET_{S,M,L}_{SOFT,HARD}` | see [Cost and budgets](#cost-and-budgets) | Token budgets per size |
| `DEV_TEAM_REWORK_TASK_CAP` | `3` | Rework rounds per task before asking you |
| `DEV_TEAM_REWORK_RUN_CAP` | `8` | Rework rounds per run before asking you |
| `DEV_TEAM_WEB_LIMIT` | `15` | Architect web lookups per session |
| `DEV_TEAM_CACHE_INCLUDED_IN_INPUT` | `0` | Set to `1` if your provider includes `cache.read` inside `tokens.input` |
| `DEV_TEAM_HOOK_LOG` | unset | Path where `dev-team-guard` appends one JSON line per checked tool call (for debugging) |
| `DEV_TEAM_COUNT_SESSION` | `1` | Set to `0` when running `run-state.sh` by hand so your own session is not counted |
| `OPENCODE_ENABLE_EXA` | unset | Set to `1` in OpenCode to enable `websearch` for Architect stack version checks |
| `OPENCODE_DISABLE_CLAUDE_CODE_SKILLS` | unset | Set to `1` if you also have another tool's skills installed to avoid skill-name collisions |

## Resume, abort and rework

- **Resume.** All state is on disk. If a session ends mid-run (closed terminal, rate limit, crash), run `opencode mini --agent orchestrator` (or `opencode` and switch to `orchestrator`) in the same project directory. It lists unfinished runs and offers to resume from `state.md`.
- **Abort.** Choose *Abort* at any gate. The run is marked `aborted`, and its branches and worktrees are kept for inspection.
- **Rework caps.** After 3 rounds on one task, or 8 in one run, the Orchestrator asks you: allow more rounds, cut scope, or abort.
- **Disputed findings.** When the Developer disputes a Tester finding, the Orchestrator decides if the acceptance criteria settle it; otherwise it asks you.

## Known limitations

- **One agent at a time.** The Orchestrator runs subagents sequentially, not in parallel.
- **No native Windows support yet.** The installer, bookkeeping scripts (`run-state.sh`, `stack-scan.sh`), and guard plugin assume a POSIX environment. On Windows, use [WSL2](https://learn.microsoft.com/en-us/windows/wsl/install).
- **Model capability variance.** Smaller or weaker models may occasionally drop formatting or need an extra rework round; the Orchestrator tolerates wrapped status lines and retries once on missing status lines, and `tests/model-smoke.sh` lets you check any model before a full run.
- **`websearch` requires `OPENCODE_ENABLE_EXA=1`.** Without it, the Architect relies on `webfetch` against official release URLs or asks the owner.

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `opencode` ignores the team's roles or guards | Passed `--pure`, or resumed with `-s <id>` without `--agent orchestrator` | Always pass `--agent orchestrator` and never pass `--pure` |
| An agent says `dev-team-guard` blocked a call | The call was outside the role's scope | Usually intended; the agent changes course or reports `BLOCKED`. For a false positive, set `DEV_TEAM_HOOK_LOG=/tmp/dev-team-guard.jsonl`, reproduce, and open an issue |
| The Orchestrator asks to fix the checkout first | Uncommitted changes outside `.team/`, or not on the default branch | Commit or stash your changes and check out the default branch |
| A run stopped half-way | Session ended or a budget was hit | Start `opencode mini --agent orchestrator` (or `opencode` + Tab) again and resume |
| Spend shows `?` or no `orchestrator` row | `opencode` not on `PATH` inside subshells, or `dev-team-guard` not loaded | Ensure `opencode` is on `PATH` and `~/.config/opencode/plugins/dev-team-guard.ts` is installed |
| Token counts look too high on cached prompts | Provider includes `cache.read` in `tokens.input` | Set `DEV_TEAM_CACHE_INCLUDED_IN_INPUT=1` |

## Update and uninstall

```sh
cd dev-team-agents && git pull       # default symlink install updates immediately
scripts/install.sh --models gemini   # re-run if using --copy or --models, or after new files are added
```

```sh
scripts/uninstall.sh                 # add --dry-run to preview
```

Uninstall removes symlinks and moves copies to `~/.config/opencode/dev-team-backups/<timestamp>-uninstall/` instead of deleting them (copied playbooks or pinned agents may hold edits). Original files moved aside during install are restored. User memory (`~/.config/opencode/dev-team/memory/`) and `.team/` folders inside your projects are left untouched.

## Repository layout

| Path | Contents |
|---|---|
| [agents/](agents/) | OpenCode agent definitions: `orchestrator`, `ba`, `architect`, `developer`, `tester` |
| [plugin/](plugin/) | OpenCode plugin entry point: `dev-team-guard.ts` |
| [lib/](lib/) | Pure ESM guard engine: `guards.mjs` (write, `apply_patch`, bash, worktree fence, web cap) |
| [config/](config/) | Model presets (`models.presets.json`) and custom config example (`models.example.json`) |
| [skills/](skills/) | `team-handoff` (contract, retro, `run-state.sh`), `project-discovery` (`stack-scan.sh`), `stack-selection`, `definition-of-done` |
| [playbooks/](playbooks/) | Stack-specific lessons that grow through retros |
| [templates/team/](templates/team/) | Skeletons for the `.team/` files in target projects |
| [scripts/](scripts/) | `install.sh`, `uninstall.sh` |
| [tests/](tests/) | `lint-prompts.py`, `guard.test.mjs`, `stack-scan.sh`, `run-state-tokens.sh`, `run-state-bookkeeping.sh`, `install-roundtrip.sh`, `model-smoke.sh` |

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for guidelines, running the test suite, and adding stack playbooks or model presets.

## License

[MIT](LICENSE)
