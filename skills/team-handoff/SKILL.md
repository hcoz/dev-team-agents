---
name: team-handoff
description: Hand-off contract for the dev team (orchestrator, ba, architect, developer, tester). Defines the .team/ run folder, which role reads and writes which file, the status codes, the reply format and the rework protocol. Use whenever you act as one of these roles or read or write files under .team/.
---

# Team hand-off contract

Every role follows this contract. State lives in files, not in conversation: if something is not in a `.team/` file or in your final reply, the next role does not know it.

## 1. Where state lives

```
<project>/.team/
├── project-profile.md   stack-decision.md   roadmap.md   learnings.md   # project level
└── runs/<run-id>/
    ├── state.md   requirements.md   design.md   tasks.md   test-report.md
    └── logs/
```

- `<run-id>` is `YYYY-MM-DD-<short-slug>`, e.g. `2026-11-16-add-auth`. If the folder exists, add `-2`, `-3` …
- `~/.claude/dev-team/` is the dev-team-agents install. It holds `templates/team/` and `playbooks/`.
- The Orchestrator creates the run folder and every run file from the templates. If a file you own is missing anyway, create it from `~/.claude/dev-team/templates/team/<name>.md` (replace `<run-id>`) and say so in your reply; do not stop. Other roles fill in the sections already there. They do not add, rename or remove sections. A section that does not apply gets `n/a`.
- Every call from the Orchestrator gives two absolute paths: `PROJECT` (the main checkout) and `RUN_DIR`. Always read and write `.team/` through these paths. The Developer's worktree has no `.team/runs/` (it is git-ignored), so never use a relative `.team/` path inside a worktree.

## 2. Roles: inputs and outputs

| Role · step | Runs in | Reads | Writes (owns) | Reply must also state |
|---|---|---|---|---|
| **Orchestrator** | every run | request, `.team/` files as a step needs them, Agent results | `state.md` (incl. the S-run scope note) and `learnings.md` (sole writer); `Status` columns of `tasks.md` (through `run-state`) and `roadmap.md`; the `Status` line of `requirements.md` and `design.md` at their gate (and of `stack-decision.md` at Gate Plan, through `run-state gate`); in `project-profile.md` only `Status`, the fingerprint block, *Promoted rules* and the *Verified*/*Duration* columns (through `run-state profile-results`); run folder; `git init` and merge after approval | (talks to the human) |
| **BA** | L | request (in prompt), profile, learnings | `requirements.md` | open questions, as `NEEDS_HUMAN` |
| **Architect · discover** | brownfield, missing or stale profile | repo (read only), playbooks | `project-profile.md` | profile commands that failed |
| **Architect · stack proposal** | greenfield | `requirements.md`, playbooks, official docs | `stack-decision.md` | recommended option |
| **Architect · plan** | greenfield M | request, intake answers, playbooks, official docs | `requirements.md`, `stack-decision.md`, `project-profile.md`, `roadmap.md`, `design.md`, `tasks.md` | stack options and recommendation, task count, test cadence |
| **Architect · profile-update** | greenfield M0, when the scaffold differs from the planned profile | the Developer's worktree, reported deviations | `project-profile.md` | old → new per change |
| **Architect · design** | M, L | L: `requirements.md`; M: request; profile, learnings | `design.md`, `tasks.md`; greenfield: `roadmap.md`; M: also `requirements.md` | requirement issues, if any |
| **Developer** | S, M, L | its task in `tasks.md` (S: scope note in `state.md`), `design.md`, profile, learnings; on rework: `test-report.md`; optional `START_FROM` commit | code and commits in its worktree | worktree path, branch, head commit; per finding ID: fixed or disputed |
| **Tester** | S, M, L | `tasks.md` (relevant tests), acceptance criteria in `requirements.md` (S: scope note), profile commands, `git diff <base>..<head>` | `test-report.md`, `logs/`, test files in the worktree | verdict, open finding IDs |

Rules for every role:
- **Write only the files you own.** If someone else's file needs a change, say so in your reply. The Orchestrator routes it.
- **Use the commands in `project-profile.md`.** Never guess build or test commands. If a command is missing or broken, return `BLOCKED`.
- **Read narrowly.** Start from what `tasks.md` lists (files to touch, entry points, tests). Go beyond that only when you need to, and say why in your reply.
- **Logs go to files.** Write long command output to `RUN_DIR/logs/<role>-<task-or-step>-r<round>.log`, e.g. `tester-T2-r1.log`. Never paste it into a reply. A redirect works only for commands run in your own working directory; in another directory (`cd <dir> && …`), pipe through `| tail -n 80` instead and save what matters with Write.
- **Plain shell commands.** One command per Bash call (a leading `cd <dir> &&` and a log redirect are fine), with literal absolute paths. `PROJECT`, `RUN_DIR` and `WORKTREE` are values to paste in, not shell variables. No `$(…)`, backticks, `;` chains or loops: the permission check cannot verify them and asks the owner, which stalls the run.
  - git in another directory: `cd <dir> && git …`. `git -C <dir> …` always asks for approval, even for read-only commands.
  - The Bash tool reports a non-zero exit code by itself: never append `; echo $?` or `|| true`.
  - Long commands: set the Bash tool's own timeout (up to 600000 ms). Do not use the `timeout` command: macOS does not have it.
  - If your session has no Grep or Glob tool, use `grep`, `find` and `ls` through Bash.

## 3. Code hand-off

- The Developer works in an isolated git worktree. It commits on its own branch there, and never pushes or merges. A new worktree starts from the default branch, so a later task in the same run either resumes the same Developer, or passes `START_FROM: <head commit of the previous task>` to a fresh one, which fast-forwards to it first.
- Write scope is enforced per role by the `guard-write.sh` PreToolUse hook in each agent's frontmatter: it allows exactly the paths in §2 (plus the role's own agent memory) and blocks the rest. `guard-bash.sh` does the same for shell commands: no push, history rewrites, publishing, deploys, privilege escalation or secret reads for anyone, plus per-role git limits. A blocked call returns its reason: change course or report `BLOCKED`, never work around a guard.
- After each Developer call the Orchestrator's `run-state after` adds or updates the *Code* row in `state.md`: task, Developer agent ID, worktree path, branch, base commit (the commit the branch started from) and head commit, read from the worktree. The last row's branch holds the whole run and is the one merged.
- The Tester works in the same worktree and reviews `git diff <base>..<head>`. It may add or fix test files and commits them separately as `test: …`. It never edits production source. A defect in production code becomes a finding.
- Only the Orchestrator merges, and only after Gate 3 approval.

## 4. Status codes

The last line of your reply is exactly one of these:

| Line | Use when | Orchestrator then |
|---|---|---|
| `DONE` | Your output is complete | Moves to the next step or gate |
| `NEEDS_HUMAN: <question> Options: (a) … (b) …` | Only the owner can decide (scope, trade-off, size) | Asks the owner, resumes you with the answer |
| `BLOCKED: <reason>` | You cannot proceed (missing input, broken environment, missing command) | Routes to the right role or to the owner |
| `NEEDS_REWORK: <role> — <finding IDs>` | Another role's output has defects (e.g. `NEEDS_REWORK: developer — F1, F3`) | Sends the findings back and counts a round |

- One status line, nothing after it.
- **Size:** if the work is bigger than the run's size, stop and return `NEEDS_HUMAN: upsize to M|L? <reason> Options: (a) upsize (b) cut scope to fit`. Never upsize on your own.
- **Decide where you can.** Ask only what changes the outcome and cannot be answered from the repo, the profile or the requirements. List your recommended option first.

## 5. Reply format (return contract)

Keep the final reply short. Content goes in files.

```
## Summary
<at most ~10 lines: what you did, key decisions, what the next role must know>

## Files
- <absolute path> — created | updated

## Learnings
- <what failed → what fixed it → rule going forward>   (or: none)

<status line>
```

Do not paste file contents, diffs or logs into the reply.

## 6. Rework protocol

1. The reviewing role writes each finding to its own output file with an ID: Tester `F1, F2 …` in `test-report.md`, Architect `RQ1, RQ2 …` in the *Requirement issues* section of `design.md`. IDs stay the same across rounds. The reviewer then returns `NEEDS_REWORK`.
2. The Orchestrator increments the counters in `state.md` and checks the caps: **3 rounds per task, 8 per run**.
3. **Under the cap:** the Orchestrator resumes the same agent with `RUN_DIR`, the findings file and the IDs. The Developer continues in the same worktree with its context intact.
4. The fixing role handles every listed ID. Its summary marks each one *fixed*, or *disputed* with a reason.
5. The reviewer re-checks only the listed findings and the affected tests. The Tester runs the full suite once, before Gate 3.
6. **Disputed findings:** the Orchestrator decides when the requirements settle the question. Otherwise it asks the owner.
7. **At the cap:** the Orchestrator stops and asks the owner to choose: (a) allow more rounds, (b) cut or change the scope, (c) abort the run.

## 7. Run state and usage

- Only the Orchestrator writes `state.md`, and `scripts/run-state.sh` (in this skill's folder) owns its tables and fields: run folders, budgets, usage rows, rework caps, *Request*, *Mode*, *Size*, *Milestone*, *Current step*, *Status*, and the *Code*, *Gates*, *Owner decisions* and *Candidate learnings* rows (`new`, `budget`, `prep`, `after`, `gate`, `mark`, `decision`, `learn`). It also moves task statuses in `tasks.md` and copies the Tester's command results into the profile (`profile-results`). The Orchestrator edits only the S-run *Scope note* by hand.
- After every agent call, `run-state.sh after` adds a usage-log row (agent, agent ID, step, model, tokens, duration, rework round, status). The figures are summed from the subagent's transcript, because the Agent tool result only reports the final request's tokens.
- **All spend counts, the Orchestrator's own included.** `budget`, `usage`, `check` and `ack-soft` also add the Orchestrator session's new requests since the run started (from `CLAUDE_CODE_SESSION_ID`'s transcript) to one `orchestrator` row per session. The budgets apply to *Spent so far* = *Subagents* + *Orchestrator*.
- Before each call the Orchestrator runs `run-state.sh prep`, which checks the budget, and acts on its `level:`.
- When a run resumes, `state.md` is the source of truth for the current step, gate results, counters and worktree. `run-state.sh status` prints it in brief.

## 8. Learnings

- Every role reads `.team/learnings.md` and the profile's *Promoted rules* before acting.
- Report candidate learnings only in your reply's *Learnings* section. Never write `learnings.md` yourself.
- The Orchestrator classifies them and writes them down at the retro: see [retro.md](retro.md).
