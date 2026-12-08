// dev-team-guard.ts: OpenCode plugin enforcing per-role file, shell, and web boundaries
// for dev-team-agents and injecting DEV_TEAM_SESSION_ID / DEV_TEAM_ROLE into shell commands.
import { existsSync } from "node:fs"
import { homedir } from "node:os"
import { join } from "node:path"
import { pathToFileURL } from "node:url"

export const DevTeamGuard = async (ctx) => {
  const localLib = new URL("../lib/guards.mjs", import.meta.url)
  const cfgLib = new URL("../dev-team/lib/guards.mjs", import.meta.url)
  const xdg = process.env.XDG_CONFIG_HOME || join(homedir(), ".config")
  const cfgDir = process.env.OPENCODE_CONFIG_DIR || join(xdg, "opencode")
  const home = process.env.DEV_TEAM_HOME || join(cfgDir, "dev-team")
  const modUrl = existsSync(localLib)
    ? localLib.href
    : existsSync(cfgLib)
      ? cfgLib.href
      : pathToFileURL(join(home, "lib", "guards.mjs")).href
  const { createGuardHooks } = await import(modUrl)
  return createGuardHooks(ctx)
}
