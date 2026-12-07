# Roadmap: <project name>

<!-- Owner: Architect (design step of the first greenfield run). The Orchestrator updates
     only the Status and Run columns. One milestone per run. -->

| ID | Goal | Covers | Status | Run |
|---|---|---|---|---|
| M0 | Walking skeleton (greenfield M: skeleton + MVP) | R<…> (one thin slice; greenfield M: every `must`) | planned | |
| M1 | <…> | R<…> | planned | |

Status values: `planned` · `in-progress` · `done` · `dropped`

---

## M0: Walking skeleton

<!-- Always the first milestone. Fixed scope: no product features beyond one thin slice. -->

- **Scaffold:** project structure and repo layout as in the profile
- **Tooling:** install, build, lint, format, type check and test commands from the profile all work (Base tier;
  E2E only if the profile lists it)
- **CI:** <pipeline runs lint and tests on every push; or n/a: no remote with CI>
- **Thin slice:** <one end-to-end path through every layer, e.g. "GET /health reads from the database">
- **Exit criteria:** every command in the profile passes locally (and in CI when there is one); the Tester has verified them

## M0: Skeleton + MVP (greenfield M)

<!-- Greenfield M only, instead of the walking skeleton above: keep one of the two M0 sections. -->

- **Scaffold and tooling:** as in the walking skeleton (Base tier; E2E and CI only if the profile lists them)
- **MVP:** every `must` requirement, as vertical slices: R<…>
- **Exit criteria:** every command in the profile passes, every MVP AC passes, and the profile's *Smoke* command
  passes

## M1: <goal>

- **Covers:** R<…>, AC<…>
- **Exit criteria:** <…>
- **Out of scope:** <…>

## Later

<!-- Requirements outside the MVP, not yet scheduled. -->
