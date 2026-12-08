# TypeScript with Vite

Last updated: 2026-12-08

## Discovery hints
- Commands live in `package.json` scripts; Biome config in `biome.json`, Playwright in `playwright.config.ts`, CI in `.github/workflows/`.

## Default commands
| Purpose | Command | Notes |
|---|---|---|
| Install | `npm ci` | Needs `package-lock.json`; a fresh worktree has no `node_modules` |
| Build | `npm run build` | `vite build` |
| Lint | `npm run lint` | `biome lint .` |
| Format check | `npm run format:check` | `biome format .` |
| Type check | `npm run typecheck` | `tsc --noEmit` |
| Unit tests | `npm test` | `vitest run` |
| E2E tests | `npm run test:e2e` | Playwright; can run without a port (see Conventions) |

## Conventions that worked
- Port-less e2e: override the built-in `context` fixture in `base.extend` and call `context.route` to serve `dist/` on a fake `http://` origin. Works in Chromium and WebKit (agent-test, 2026-11-19)
- Limit Vitest `include` to the unit test folder so it does not pick up Playwright specs (agent-test, 2026-11-19)

## Pitfalls
- Biome 2.6 deprecates `linter.rules.recommended` → use `linter.rules.preset: "recommended"` in new configs (agent-test, 2026-11-19)
- Vite, Vitest and Playwright types need `@types/node` under `tsc --noEmit` → list `@types/node` in the stack from the start (agent-test, 2026-11-19)
- Biome formats with tabs by default → run `npm run format` after writing new files (agent-test, 2026-11-19)
- `crypto.randomUUID` needs a secure context; a fake `http://` origin is not one → use numeric ids in the model (agent-test, 2026-11-19)
- `tsc --noEmit` rejects CSS side-effect imports (`import "./style.css"`) → add `vite/client` to tsconfig `types` (test-todo-app, 2026-12-08)

## Used in
- agent-test — 2026-11-19 — todo web app, M0 merged
- test-todo-app — 2026-12-08 — todo web app, M0 merged (greenfield M)
