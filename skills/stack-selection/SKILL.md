---
name: stack-selection
description: Propose a tech stack for a new (greenfield) project - 2-3 options justified against the requirements, one recommendation, every version checked against official sources - and write .team/stack-decision.md. After the owner decides at Gate 0, record the decision and derive the planned project-profile.md. Has a compact form for the Architect's plan step in greenfield M runs. Use as the Architect in a greenfield run.
---

# Stack selection

Inputs from the Orchestrator: `PROJECT`, `RUN_DIR`, and a step: `propose` or `decide`. You write only `$PROJECT/.team/stack-decision.md` and, in the `decide` step, `$PROJECT/.team/project-profile.md`. Both start from the templates.

## Step `propose` (before Gate 0)

1. **Read the drivers.** Read `$RUN_DIR/requirements.md`, which must be approved. Pull out what decides the stack: must-have requirements, non-functional requirements (load, latency, offline use, compliance), the *Stack constraints* section (languages the owner knows, hosting and budget, must use or avoid), and the deadline. Write them to *Drivers* with their IDs. If a constraint that would change the choice is missing, return `NEEDS_HUMAN` with a question and options. Do not assume an answer.
2. **Check the evidence.** Read `~/.config/opencode/dev-team/playbooks/*.md` for stacks this owner has used before, and `~/.config/opencode/dev-team/memory/orchestrator/rules.md` if it exists. Record what you find under *Owner history* for each option.
3. **Build 2–3 options.**
   - **Option A is always the simplest stack that meets the requirements:** the fewest moving parts, in a language the owner knows where possible.
   - Option B trades something real against A, such as scalability, a different ecosystem or managed services. Add Option C only if it differs materially from both.
   - Prefer mainstream, actively maintained tools (a release in the last 12 months) and LTS runtimes.
   - Add no components the requirements do not need: no microservices, queues, Kubernetes or separate frontend apps unless a requirement calls for them.
   - **Tooling tiers.** Each option includes only the tiers its requirements need:

     | Tier | Contents | When |
     |---|---|---|
     | Base | Formatter and linter, type check where the language has one, one unit test runner | Always |
     | E2E | One e2e or integration tool, **one** browser or runtime | Only if an AC cannot be proven at unit level: name those ACs |
     | CI | One workflow running lint and tests | Only if the owner said the repo gets a remote with CI, or the run is L |
     | Matrix | Several browsers, runtimes or OSes | Only if a requirement names them |
4. **Check versions.** Never write a version from memory.
   - For the **recommended** option, check every component against an official source: release page, official docs or the package registry. For the other options, the major version is enough.
   - Budget: about **10 web lookups** in total. Official sources come first. Package-manager queries (`npm view <pkg> version`, `pip index versions <pkg>`, `go list -m -versions <mod>`) are cheaper and count as lookups too.
   - Record version, source URL and the date you checked. If a version cannot be verified, write `unverified` and say why.
5. **Compare.** Fill in the *Comparison* table: requirement fit (by ID), owner familiarity, simplicity, hosting and running cost, ecosystem maturity, testability, and time to the walking skeleton. Use short words, not scores.
6. **Recommend** one option. Say why in 2–4 lines, and name the condition that would change your recommendation.
7. **Fill in *Recommended stack in detail*:** language and runtime, framework, database, package manager, test tooling (with its tiers), lint and format, CI (`n/a` if that tier is not needed), deployment target, repo layout.
8. **Reply** using the hand-off format. In the summary, give the options in one line each and the recommendation. Status: `DONE`.

## Compact form (step `plan`, greenfield M)

Greenfield M has no Gate 0: the owner approves the stack at Gate Plan, together with the requirements and the design. Follow step `propose` with these changes:
- **Drivers** come from the `requirements.md` you just wrote in the same call (not yet approved) and the intake answers.
- **Options:** the recommended option in full (*Recommended stack in detail*, every version checked), and at most two alternatives in one line each, major versions only. Keep *Comparison* to the rows that differ.
- **Budget:** about **5 lookups** in total.
- **Decision:** fill it in with the recommended option, marked `pending Gate Plan`. The Orchestrator sets `Status: approved` at the gate. If the owner picks an alternative, you are resumed with `replan`.

## Step `decide` (after Gate 0)

The Orchestrator resumes you with the owner's answer: an option, possibly with changes.

1. **Record the decision.** Fill in the *Decision* section and set `Status: approved`. If the owner changed a component, check its version (step 4) and update *Recommended stack in detail*.
2. **Derive the profile** from `stack-decision.md`:
   - `Origin: decided`. Leave `Status: draft`: the Orchestrator sets it to `planned`.
   - Fill in Stack, Layout (the planned repo layout), Commands and conventions from the chosen stack's standard tooling and any matching playbook. Mark every command as Verified `not run`.
   - Leave the fingerprint block empty: it is written after M0 is merged.
   - The Developer will scaffold to match this profile, and the Tester will verify every command during M0.
3. **Reply** using the hand-off format. Status: `DONE`. The design step (roadmap, design, M0 tasks) follows as a separate call.
