# Contributing to dev-team-agents

Thanks for your interest. This project is a model-agnostic set of agent prompts, skills, a native guard plugin, and shell scripts for [OpenCode](https://opencode.ai). Contributions of all sizes are welcome: bug reports, docs fixes, model presets, new stack playbooks, and changes to the team itself.

## Ways to help

- **Report a bug or a rough edge.** Open an [issue](https://github.com/hcoz/dev-team-agents/issues/new/choose). A run's `.team/runs/<run>/state.md` and the guard log (see [Troubleshooting](README.md#troubleshooting)) make reports much easier to act on.
- **Test with more models.** Run `tests/model-smoke.sh --model <provider/model>` with your preferred provider (Gemini, DeepSeek, Kimi, MiniMax, OpenAI, OpenRouter, Ollama, etc.) and report any prompt or tool-calling quirks.
- **Add a stack playbook.** [playbooks/](playbooks/) has `python-fastapi.md` and `typescript-vite.md`. Other stacks are welcome; follow the format in [playbooks/README.md](playbooks/README.md).
- **Improve the docs.** Anything in the README that confused you is a bug.
- **Ask or share in [Discussions](https://github.com/hcoz/dev-team-agents/discussions).** Questions, ideas and "here is what I built with it" posts all fit.

Look for issues labelled [`good first issue`](https://github.com/hcoz/dev-team-agents/labels/good%20first%20issue) or [`help wanted`](https://github.com/hcoz/dev-team-agents/labels/help%20wanted).

## Ground rules

- Use [Conventional Commits](https://www.conventionalcommits.org/) on short-lived branches, and open a pull request against `main`.
- Keep the team **AI model-agnostic**: do not hardcode a model in default `agents/*.md` frontmatter, and do not tie prompts or scripts to a single vendor.
- Keep agent prompts and skills concise and stable. Stable prefixes keep prompt caching effective across providers. Put long reference material in skills that agents load on demand.
- Keep the core stack-agnostic. Knowledge about one stack belongs in [playbooks/](playbooks/), not in agent prompts.
- Shell scripts must work with bash 3.2 (macOS) and avoid GNU-only tools.
- Do not weaken a guard rule in [lib/guards.mjs](lib/guards.mjs) or a role's `permission` block without explaining why in the pull request and adding regression tests.

## Before you open a pull request

```sh
python3 tests/lint-prompts.py
node --test tests/guard.test.mjs
tests/stack-scan.sh
tests/run-state-tokens.sh
tests/run-state-bookkeeping.sh
tests/install-roundtrip.sh
```

- Optionally enable the repo's zero-dependency pre-commit hook (runs `bash -n`, `shellcheck` if installed, `lint-prompts.py`, and `guard.test.mjs` in under a second):

  ```sh
  git config core.hooksPath .githooks
  ```

- Run the full suite above before opening a PR (CI runs the same checks plus ShellCheck and a plugin runtime load test on Ubuntu and macOS).
- If you changed behaviour, update the README section that describes it.

## Licence

By contributing you agree that your contribution is licensed under the [MIT License](LICENSE).
