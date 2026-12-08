# Security Policy

## Scope

dev-team-agents runs coding agents with access to your files and shell. Its safety rests on the role permissions in [agents/](agents/), the guard hooks in [hooks/](hooks/), and the installer's handling of `~/.claude`. Reports about any of these are in scope, for example:

- a guard hook (`guard-bash.sh`, `guard-write.sh`, `allow-web.sh`) that can be bypassed;
- a role that can write, run or push beyond what its definition allows;
- the installer or uninstaller overwriting or deleting files it should not;
- anything that makes the team push, merge or send data without the owner's approval.

## Supported versions

Only the latest release and the `main` branch receive fixes.

## Reporting a vulnerability

Please **do not open a public issue** for a vulnerability.

Use GitHub's private reporting: go to the [Security tab](https://github.com/hcoz/dev-team-agents/security/advisories/new) and choose **Report a vulnerability**.

Include what you did, what you expected, what happened, and your Claude Code version and OS. You can expect a first reply within a few days. After a fix is released, the report can be disclosed publicly, with credit if you want it.
