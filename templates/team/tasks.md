# Tasks: <run-id>

<!-- Owner: Architect. The Orchestrator updates only the Status column.
     Each task delivers one or more ACs end to end and fits in one Developer call. Table order = execution order.
     Test cadence: end (S, M: one Tester call after the last task) or per-task (L; required for risky areas
     or more than 3 tasks). -->

Test cadence: end · per-task — <one-line reason>

| ID | Title | Status | Depends on |
|---|---|---|---|
| T1 | <…> | todo | — |

Status values: `todo` · `in-progress` · `in-test` · `rework` · `done` · `blocked`

---

## T1: <title>

- **Covers:** R1, AC1
- **Files to touch:**
  - `<path>` — <what changes>
- **Entry points:** `<path>:<symbol>` — <where to start reading>
- **Relevant tests:**
  - existing: `<path>`
  - new: `<path>` — <what it checks>
- **Done when:** <observable result, tied to the ACs>
- **Notes:** <constraints, pitfalls; or none>
