# Test report: <run-id>

<!-- Owner: Tester. Updated each round; earlier rounds are kept in the round history. -->

| Field | Value |
|---|---|
| Task(s) | T1 |
| Round | 0 (first test) · 1–3 (rework) |
| Commits tested | `<base>..<head>` |
| Scope | targeted · full suite · end (all tasks + full suite) · verify-profile |
| Verdict | pass · fail · blocked |

## Commands run

<!-- Commands come from project-profile.md, written exactly as there: run-state copies Result and Duration
     into the profile by matching the command text. Full output goes to logs/. -->

| Command | Result | Duration | Log |
|---|---|---|---|
| `<command>` | pass · fail · not run | <e.g. 1.6 s> | `logs/tester-T1-r0.log` |

## Acceptance criteria

| AC | Result | Evidence |
|---|---|---|
| AC1 | pass · fail · not tested | <test name or check> |

## Findings

<!-- One per defect. IDs F1, F2 … are unique within the run and stay the same across rounds. "None" if none. -->

### F1: <title>

- **Severity:** blocker · major · minor
- **Task / AC:** T1 / AC1
- **Where:** `<path>:<line>`
- **Steps to reproduce:** <…>
- **Expected:** <…>
- **Actual:** <…>
- **Log:** `logs/<file>`
- **Status:** open · fixed · disputed · wont-fix

## Tests added or changed

- `<path>` — <what it checks>

## Round history

| Round | Date | Verdict | Open findings |
|---|---|---|---|
