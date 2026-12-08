# Contributing to dev-team-agents

Thanks for your interest. This project is a set of agent prompts, skills, hooks and shell scripts for [Claude Code](https://claude.com/claude-code). Contributions of all sizes are welcome: bug reports, docs fixes, new stack playbooks, and changes to the team itself.

## Ways to help

- **Report a bug or a rough edge.** Open an [issue](https://github.com/hcoz/dev-team-agents/issues/new/choose). A run's `.team/runs/<run>/state.md` and the hook log (see [Troubleshooting](README.md#troubleshooting)) make reports much easier to act on.
- **Add a stack playbook.** [playbooks/](playbooks/) has `python-fastapi.md` and `typescript-vite.md`. Other stacks are welcome; follow the format in [playbooks/README.md](playbooks/README.md).
- **Try it on Linux.** Only macOS is tested so far. Reports of what works and what breaks on Linux are valuable.
- **Improve the docs.** Anything in the README that confused you is a bug.
- **Ask or share in [Discussions](https://github.com/hcoz/dev-team-agents/discussions).** Questions, ideas and "here is what I built with it" posts all fit.

Look for issues labelled [`good first issue`](https://github.com/hcoz/dev-team-agents/labels/good%20first%20issue) or [`help wanted`](https://github.com/hcoz/dev-team-agents/labels/help%20wanted).

## Ground rules

- Use [Conventional Commits](https://www.conventionalcommits.org/) on short-lived branches, and open a pull request against `main`.
- Keep agent prompts and preloaded skills short and stable. They are loaded on every call, and stable text keeps prompt caching effective. Put long reference material in skills that agents load on demand.
- Keep the core stack-agnostic. Knowledge about one stack belongs in [playbooks/](playbooks/), not in agent prompts.
- Scripts must work with bash 3.2 (macOS) and avoid GNU-only tools.
- Do not weaken a guard hook or a role's permissions without saying so in the pull request and explaining why.

## Before you open a pull request

```sh
tests/run-state-tokens.sh
tests/run-state-bookkeeping.sh
scripts/install.sh --dry-run
scripts/uninstall.sh --dry-run
```

- Run the two tests after changing `skills/team-handoff/scripts/run-state.sh`.
- Run the dry runs after changing an installer or anything it installs.
- If you changed behaviour, update the README section that describes it.

CI runs the same checks on Linux and macOS.

## Licence

By contributing you agree that your contribution is licensed under the [MIT License](LICENSE).
