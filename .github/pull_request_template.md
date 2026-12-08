## What and why

<!-- What does this change, and why? Link the issue if there is one. -->

## Checks

- [ ] `tests/run-state-tokens.sh` and `tests/run-state-bookkeeping.sh` pass (if `run-state.sh` changed)
- [ ] `scripts/install.sh --dry-run` and `scripts/uninstall.sh --dry-run` work (if an installer or installed file changed)
- [ ] README updated if behaviour changed
- [ ] No guard hook or role permission was weakened (or the PR says so and explains why)
