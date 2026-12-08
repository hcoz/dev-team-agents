// guards.mjs: pure guard engine and OpenCode plugin hooks for dev-team-agents.
// Zero external dependencies (Node/Bun stdlib only). Works identically in OpenCode and unit tests.

import { appendFileSync, lstatSync, realpathSync } from "node:fs"
import { execFileSync } from "node:child_process"
import { homedir } from "node:os"
import { basename, dirname, isAbsolute, join, normalize, resolve } from "node:path"

export const ROLES = new Set(["orchestrator", "ba", "architect", "developer", "tester"])

const TEST_FILE_PATTERNS = [
  /^test_/,
  /_test\.[^/]+$/,
  /_tests\.[^/]+$/,
  /\.test\.[^/]+$/,
  /\.spec\.[^/]+$/,
  /_spec\.[^/]+$/,
  /Test\.[^/]+$/,
  /Tests\.[^/]+$/,
  /IT\.(java|kt)$/,
  /^conftest\.py$/,
  /\.snap$/,
]

const TEST_DIRS = new Set([
  "test",
  "tests",
  "__tests__",
  "spec",
  "specs",
  "e2e",
  "testing",
  "__mocks__",
  "testdata",
  "fixtures",
  "__fixtures__",
  "cypress",
  "playwright",
])

const ENV_SAFE_VERBS = new Set(["ls", "test", "[", "[[", "stat", "find", "git"])

const MUTATING_FILE_VERBS = new Set([
  "rm",
  "rmdir",
  "unlink",
  "mv",
  "cp",
  "ln",
  "touch",
  "mkdir",
  "chmod",
  "chown",
  "truncate",
  "install",
  "rsync",
  "patch",
  "tar",
  "unzip",
])

const ALWAYS_DENIED_GIT = new Set([
  "filter-branch",
  "filter-repo",
  "replace",
  "update-ref",
  "reflog",
  "gc",
  "prune",
  "fsck",
])

const FORCED_GIT_SUBS = new Set([
  "add",
  "rm",
  "mv",
  "tag",
  "checkout",
  "switch",
  "branch",
  "worktree",
  "clean",
  "reset",
])

const READ_ONLY_GIT = new Set([
  "status",
  "log",
  "diff",
  "show",
  "ls-files",
  "ls-tree",
  "rev-parse",
  "branch",
  "blame",
  "grep",
  "describe",
  "shortlog",
  "cat-file",
  "rev-list",
  "merge-base",
  "symbolic-ref",
  "name-rev",
  "for-each-ref",
  "check-ignore",
  "config",
  "remote",
  "worktree",
])

const TESTER_ALLOWED_GIT = new Set([
  "status",
  "log",
  "diff",
  "show",
  "ls-files",
  "rev-parse",
  "blame",
  "grep",
  "describe",
  "cat-file",
  "rev-list",
  "merge-base",
  "add",
  "commit",
])

const GIT_GLOBAL_VALUE_FLAGS = new Set([
  "-C",
  "-c",
  "--git-dir",
  "--work-tree",
  "--namespace",
])

export function defaultDevTeamHome(env = process.env) {
  if (env.DEV_TEAM_HOME) return env.DEV_TEAM_HOME
  const xdg = env.XDG_CONFIG_HOME || join(homedir(), ".config")
  return join(xdg, "opencode", "dev-team")
}

// Resolve symlinks on the deepest existing ancestor while keeping non-existent tail segments.
export function physicalPath(inputPath) {
  let current = resolve(inputPath)
  const tail = []
  while (true) {
    try {
      const real = realpathSync(current)
      return tail.length ? join(real, ...tail.reverse()) : real
    } catch {
      const parent = dirname(current)
      if (parent === current) return normalize(inputPath)
      tail.push(basename(current))
      current = parent
    }
  }
}

export function isSymlink(targetPath) {
  try {
    return lstatSync(targetPath).isSymbolicLink()
  } catch {
    return false
  }
}

// Return relative path if target is strictly inside baseDir, otherwise null.
export function pathBelow(target, baseDir) {
  const base = baseDir.endsWith("/") && baseDir !== "/" ? baseDir.slice(0, -1) : baseDir
  if (base === "/") return target.startsWith("/") && target.length > 1 ? target.slice(1) : null
  if (target.startsWith(base + "/")) return target.slice(base.length + 1)
  return null
}

// Linked git worktrees for projectDir (excluding main checkout), deepest path first.
export function linkedWorktrees(projectDir) {
  try {
    const out = execFileSync("git", ["-C", projectDir, "worktree", "list", "--porcelain"], {
      encoding: "utf8",
      stdio: ["ignore", "pipe", "ignore"],
    })
    const paths = []
    let first = true
    for (const line of out.split("\n")) {
      if (!line.startsWith("worktree ")) continue
      if (first) {
        first = false
        continue
      }
      const wt = line.slice("worktree ".length).trim()
      if (wt) paths.push(physicalPath(wt))
    }
    return paths.sort((a, b) => b.length - a.length)
  } catch {
    return []
  }
}

export function isTestPath(relPath) {
  const norm = relPath.replace(/\\/g, "/")
  const base = norm.split("/").pop() || ""
  if (TEST_FILE_PATTERNS.some((re) => re.test(base))) return true
  const parts = norm.split("/").slice(0, -1)
  return parts.some((seg) => TEST_DIRS.has(seg))
}

// Parse file paths from an apply_patch payload (Add/Update/Delete File and Move to headers).
export function parsePatchPaths(patchText) {
  const paths = []
  for (const line of String(patchText || "").split("\n")) {
    const m =
      line.match(/^\*\*\* (?:Add|Update|Delete) File: (.+)$/) ||
      line.match(/^\*\*\* Move to: (.+)$/)
    if (m) paths.push(m[1].trim())
  }
  return paths
}

// --- File write guard ---------------------------------------------------------------------------

export function checkWrite({
  role,
  filePath,
  cwd,
  projectDir,
  devTeamHome = defaultDevTeamHome(),
  worktrees,
}) {
  if (!ROLES.has(role)) {
    return { ok: false, reason: `guard-write: unknown role '${role}'.` }
  }
  if (!filePath || typeof filePath !== "string") {
    return { ok: false, reason: `guard-write (${role}): blocked. No file path in tool input.` }
  }

  const baseCwd = cwd || projectDir
  const rawTarget = isAbsolute(filePath) ? filePath : resolve(baseCwd, filePath)
  if (isSymlink(rawTarget)) {
    return {
      ok: false,
      reason: `guard-write (${role}): blocked. Refusing to write through a symlink: ${rawTarget}`,
    }
  }

  const target = physicalPath(rawTarget)
  const cwdReal = physicalPath(baseCwd)
  const projectReal = physicalPath(projectDir || baseCwd)
  const homeReal = physicalPath(devTeamHome)

  // Own project-level memory (.team/memory/<role>/**)
  for (const root of [projectReal, cwdReal]) {
    if (pathBelow(target, join(root, ".team", "memory", role)) !== null) {
      return { ok: true }
    }
  }

  // Orchestrator: user-level playbooks and user-level memory
  if (role === "orchestrator") {
    const playbooksDir = physicalPath(join(homeReal, "playbooks"))
    const pbRel = pathBelow(target, playbooksDir)
    if (pbRel !== null && !pbRel.includes("/") && pbRel.endsWith(".md")) {
      return { ok: true }
    }
    if (pathBelow(target, join(homeReal, "memory", "orchestrator")) !== null) {
      return { ok: true }
    }
  }

  // Linked worktrees (developer, tester)
  const wts = Array.isArray(worktrees) ? worktrees.map(physicalPath) : linkedWorktrees(projectReal)
  const matchedWorktree = wts.find((wt) => pathBelow(target, wt) !== null)
  if (matchedWorktree) {
    const rel = pathBelow(target, matchedWorktree)
    if (rel === ".git" || rel.startsWith(".git/") || rel === ".team" || rel.startsWith(".team/")) {
      return {
        ok: false,
        reason: `guard-write (${role}): blocked. ${rel} is team or git state, not code. Path: ${target}`,
      }
    }
    if (role === "developer") return { ok: true }
    if (role === "tester") {
      if (isTestPath(rel)) return { ok: true }
      return {
        ok: false,
        reason: `guard-write (tester): blocked. The Tester may only add or change test files. ${rel} looks like production code: report it as a finding instead.`,
      }
    }
    return {
      ok: false,
      reason: `guard-write (${role}): blocked. The ${role} never edits code. Write only your own .team/ files.`,
    }
  }

  // Project .team/ files
  const teamRel = pathBelow(target, join(projectReal, ".team"))
  if (teamRel === null) {
    if (role === "developer") {
      return {
        ok: false,
        reason: `guard-write (developer): blocked. The Developer writes only inside its isolated git worktree, never the main checkout. Path: ${target}`,
      }
    }
    if (role === "tester") {
      return {
        ok: false,
        reason: `guard-write (tester): blocked. The Tester writes only test-report.md and logs in RUN_DIR, and test files in the Developer's worktree. Path: ${target}`,
      }
    }
    if (role === "orchestrator") {
      return {
        ok: false,
        reason: `guard-write (orchestrator): blocked. The Orchestrator never edits code or project files: it writes only under ${projectReal}/.team/, playbooks and its own memory. Route code changes to the Developer. Path: ${target}`,
      }
    }
    return {
      ok: false,
      reason: `guard-write (${role}): blocked. The ${role} writes only its own files under ${projectReal}/.team/. Path: ${target}`,
    }
  }

  // Extract RUN_FILE if path is under runs/<run-id>/<file>
  let runFile = ""
  const runMatch = teamRel.match(/^runs\/([^/]+)\/(.+)$/)
  if (runMatch && runMatch[1] && runMatch[1] !== ".") {
    runFile = runMatch[2]
  }

  if (role === "orchestrator") {
    // Do not let orchestrator edit inside .team/worktrees/ via file tools
    if (teamRel === "worktrees" || teamRel.startsWith("worktrees/")) {
      return {
        ok: false,
        reason: `guard-write (orchestrator): blocked. The Orchestrator never edits files inside a worktree. Path: ${target}`,
      }
    }
    return { ok: true }
  }
  if (role === "ba" && runFile === "requirements.md") return { ok: true }
  if (role === "architect") {
    if (teamRel === "project-profile.md" || teamRel === "stack-decision.md" || teamRel === "roadmap.md") {
      return { ok: true }
    }
    if (
      runFile === "requirements.md" ||
      runFile === "design.md" ||
      runFile === "tasks.md" ||
      runFile.startsWith("logs/")
    ) {
      return { ok: true }
    }
  }
  if (role === "tester") {
    if (runFile === "test-report.md" || runFile.startsWith("logs/")) return { ok: true }
  }

  return {
    ok: false,
    reason: `guard-write (${role}): blocked. The ${role} does not own .team/${teamRel}. Ask the Orchestrator to route the change.`,
  }
}

// --- Shell command guard ------------------------------------------------------------------------

// Split a shell command into simple segments at unquoted && || ; | \n, plus command substitutions
// $(...) and backticks (even inside double quotes, since bash evaluates them there).
function splitSegments(cmd) {
  const s = String(cmd || "")
  const out = []
  let cur = ""
  let quote = ""
  const flush = () => {
    const trimmed = cur.trim()
    if (trimmed) out.push(trimmed)
    cur = ""
  }
  for (let i = 0; i < s.length; i++) {
    const ch = s[i]
    const next = s[i + 1] || ""
    if (!quote) {
      if (ch === "\\" && i + 1 < s.length) {
        cur += ch + s[++i]
      } else if (ch === "'" || ch === '"') {
        quote = ch
        cur += ch
      } else if ((ch === "&" && next === "&") || (ch === "|" && next === "|")) {
        flush()
        i++
      } else if (ch === ";" || ch === "|" || ch === "\n" || ch === "`") {
        flush()
      } else if (ch === "$" && next === "(") {
        flush()
        i++
      } else {
        cur += ch
      }
    } else if (quote === '"') {
      if (ch === "\\" && i + 1 < s.length) {
        cur += ch + s[++i]
      } else if (ch === '"') {
        quote = ""
        cur += ch
      } else if (ch === "`") {
        flush()
      } else if (ch === "$" && next === "(") {
        flush()
        i++
      } else {
        cur += ch
      }
    } else {
      if (ch === "'") quote = ""
      cur += ch
    }
  }
  flush()
  return out
}

// Tokenize one simple shell segment respecting single and double quotes.
function tokenizeSegment(seg) {
  const tokens = []
  let cur = ""
  let quote = ""
  for (let i = 0; i < seg.length; i++) {
    const ch = seg[i]
    if (!quote) {
      if (ch === "'" || ch === '"') {
        quote = ch
      } else if (/\s/.test(ch)) {
        if (cur) {
          tokens.push(cur)
          cur = ""
        }
      } else if (ch === "\\" && i + 1 < seg.length) {
        cur += seg[++i]
      } else {
        cur += ch
      }
    } else if (quote === '"') {
      if (ch === "\\" && i + 1 < seg.length) {
        cur += seg[++i]
      } else if (ch === '"') {
        quote = ""
      } else {
        cur += ch
      }
    } else {
      if (ch === "'") quote = ""
      else cur += ch
    }
  }
  if (cur) tokens.push(cur)
  return tokens
}

// Strip leading env assignments and shell wrapper keywords to find the executable token index.
function firstCommandIndex(tokens) {
  let i = 0
  while (i < tokens.length) {
    const t = tokens[i]
    if (
      /^[A-Za-z_][A-Za-z0-9_]*=/.test(t) ||
      t === "(" ||
      t === "{" ||
      t === "!" ||
      t === "command" ||
      t === "exec" ||
      t === "nohup" ||
      t === "time"
    ) {
      i++
      continue
    }
    if (t === "timeout") {
      i++
      while (i < tokens.length && tokens[i].startsWith("-")) i++
      i++ // duration
      continue
    }
    if (t === "env") {
      i++
      while (i < tokens.length && (tokens[i].startsWith("-") || tokens[i].includes("="))) i++
      continue
    }
    break
  }
  return i
}

function normalizeTmpPath(p) {
  if (p.startsWith("/tmp/")) return "/private" + p
  return p
}

function isLogOrTempPath(rawPath, projectReal, cwdReal) {
  const p = normalizeTmpPath(rawPath)
  if (p === "/dev/null" || p === "/dev/stdout" || p === "/dev/stderr" || p.startsWith("&")) {
    return true
  }
  if (p.includes("/../") || p.endsWith("/..")) return false
  if (
    /\/\.team\/runs\/[^/]+\/logs(\/|$)/.test(p) ||
    p.includes("$RUN_DIR") ||
    p.includes("${RUN_DIR}")
  ) {
    return true
  }
  const projP = normalizeTmpPath(projectReal)
  const cwdP = normalizeTmpPath(cwdReal)
  if (
    p === projP ||
    p.startsWith(projP + "/") ||
    p === cwdP ||
    p.startsWith(cwdP + "/")
  ) {
    return false
  }
  if (
    p.startsWith("/private/tmp/") ||
    p.startsWith("/var/folders/") ||
    p.startsWith("$TMPDIR") ||
    p.startsWith("${TMPDIR")
  ) {
    return true
  }
  return false
}

// Extract unquoted > / >> redirect targets and `tee` file targets (ignoring operators inside quotes).
function extractRedirectTargets(cmd) {
  const s = String(cmd || "")
  const targets = []
  let quote = ""
  for (let i = 0; i < s.length; i++) {
    const ch = s[i]
    if (!quote) {
      if (ch === "\\" && i + 1 < s.length) {
        i++
        continue
      }
      if (ch === "'" || ch === '"') {
        quote = ch
        continue
      }
      if (ch === ">") {
        // Skip >> second char
        if (s[i + 1] === ">") i++
        // Skip whitespace after > / >>
        let j = i + 1
        while (j < s.length && /\s/.test(s[j])) j++
        // Ignore fd duplication like >&1 / 2>&1
        if (s[j] === "&") {
          i = j
          continue
        }
        // Read target token (may be quoted)
        let tok = ""
        let tq = ""
        while (j < s.length) {
          const c = s[j]
          if (!tq) {
            if (c === "'" || c === '"') {
              tq = c
            } else if (/[\s&|;<>()]/.test(c)) {
              break
            } else if (c === "\\" && j + 1 < s.length) {
              tok += s[++j]
            } else {
              tok += c
            }
          } else if (c === tq) {
            tq = ""
          } else if (tq === '"' && c === "\\" && j + 1 < s.length) {
            tok += s[++j]
          } else {
            tok += c
          }
          j++
        }
        if (tok) targets.push(tok)
        i = j - 1
      }
    } else if (quote === '"') {
      if (ch === "\\" && i + 1 < s.length) i++
      else if (ch === '"') quote = ""
    } else if (ch === "'") {
      quote = ""
    }
  }

  for (const seg of splitSegments(s)) {
    const toks = tokenizeSegment(seg)
    const idx = firstCommandIndex(toks)
    if (idx < toks.length && basename(toks[idx]) === "tee") {
      for (const arg of toks.slice(idx + 1)) {
        if (!arg.startsWith("-")) targets.push(arg)
      }
    }
  }
  return targets
}

function isInsideAnyWorktree(dirPath, wts) {
  const real = physicalPath(dirPath)
  return wts.some((wt) => real === wt || pathBelow(real, wt) !== null)
}

export function checkBash({ role, command, cwd, projectDir, worktrees }) {
  if (!ROLES.has(role)) {
    return { ok: false, reason: `guard-bash: unknown role '${role}'.` }
  }
  const cmd = String(command || "")
  if (!cmd.trim()) return { ok: true }

  const deny = (msg) => ({ ok: false, reason: `guard-bash (${role}): blocked. ${msg}` })

  const baseCwd = cwd || projectDir || process.cwd()
  const cwdReal = physicalPath(baseCwd)
  const projectReal = physicalPath(projectDir || baseCwd)
  const wts = Array.isArray(worktrees) ? worktrees.map(physicalPath) : linkedWorktrees(projectReal)

  const B = "(?:^|[^A-Za-z0-9_./-])"
  const E = "(?:[^A-Za-z0-9_-]|$)"
  const A = "\\s+(?:[^|;&]*\\s+)?"
  const has = (pattern) => new RegExp(pattern).test(cmd)

  // --- Whole-command safety checks ---------------------------------------------------------------
  if (has(`(?:curl|wget)${E}[^|]*\\|\\s*(?:sudo\\s+)?(?:ba|z|da|k)?sh${E}`)) {
    return deny("Piping a download into a shell. Download, read and run it as separate, reviewed steps.")
  }
  if (/:\(\)\s*\{/.test(cmd)) return deny("Fork bomb.")
  if (has(`${B}(?:sudo|doas|su)${E}`)) return deny("No privilege escalation: the team never needs root.")
  if (has(`${B}(?:mkfs(?:\\.[a-z0-9]+)?|diskutil|shred|fdisk|wipefs)${E}`)) return deny("Disk-level command.")
  if (has(`${B}dd${E}.*of=/dev/`)) return deny("dd onto a device.")
  if (has(`${B}(?:shutdown|reboot|halt|launchctl|systemctl)${E}`)) return deny("System service or power command.")
  if (has(`${B}chmod${E}[^|;&]*-R[^|;&]*777|${B}chown${E}[^|;&]*-R`)) {
    return deny("Recursive permission or ownership change.")
  }
  if (has(`${B}crontab${E}`)) return deny("Scheduling jobs on this machine.")

  // Recursive rm safety
  if (has(`${B}rm${A}-[A-Za-z]*[rR]`)) {
    if (
      has(
        `${B}rm${A}(?:/|/\\*|~|~/|~/\\*|\\$HOME|"\\$HOME"|\\$HOME/\\*|\\.\\.|\\.\\./?\\*?|\\*|\\.|\\./\\*)(?:\\s|;|&|\\||$)`
      )
    ) {
      return deny("Recursive rm of /, ~, $HOME, .., . or *.")
    }
    for (const seg of splitSegments(cmd)) {
      const toks = tokenizeSegment(seg)
      const idx = firstCommandIndex(toks)
      if (idx >= toks.length || basename(toks[idx]) !== "rm") continue
      const isRecursive = toks.slice(idx + 1).some((t) => /^-[A-Za-z]*[rR]/.test(t) || t === "--recursive")
      if (!isRecursive) continue
      for (const arg of toks.slice(idx + 1)) {
        if (arg.startsWith("-")) continue
        if (
          arg.startsWith("/tmp/") ||
          arg.startsWith("/private/tmp/") ||
          arg.startsWith("/var/folders/") ||
          arg.startsWith(projectReal + "/") ||
          arg.startsWith(cwdReal + "/")
        ) {
          continue
        }
        if (arg.startsWith("/") || arg.startsWith("~") || arg.startsWith("$HOME")) {
          return deny(`Recursive rm outside the project requires the owner's approval: ${arg}`)
        }
      }
    }
  }

  // Secrets: .env files, credential directories, environment dumps
  const envFileRe = /(?:^|[\s/'"=<])\.env(?:\.[A-Za-z0-9_-]+)?(?=[\s'";|&)>]|$)/g
  const envSafeSuffix = /\.env\.(?:example|sample|template|dist|defaults)$/
  for (const seg of splitSegments(cmd)) {
    const matches = seg.match(envFileRe) || []
    const sensitive = matches
      .map((m) => m.replace(/^[\s/'"=<]+/, ""))
      .filter((m) => !envSafeSuffix.test(m))
    if (!sensitive.length) continue
    const toks = tokenizeSegment(seg)
    const idx = firstCommandIndex(toks)
    const verb = idx < toks.length ? basename(toks[idx]) : ""
    if (!ENV_SAFE_VERBS.has(verb)) {
      return deny("Never read or print .env files: note only that they exist (see project-discovery).")
    }
  }

  if (
    /(?:~|\$HOME|\/Users\/[^/]+|\/home\/[^/]+)\/\.(?:ssh|aws|gnupg|kube|docker\/config\.json|netrc|npmrc|pypirc)/.test(
      cmd
    )
  ) {
    return deny("Credential files are off limits.")
  }
  if (/(?:^|[;&|]\s*)(?:printenv|env|export -p|set)\s*(?:$|[;&|])/.test(cmd)) {
    return deny("Dumping the environment can expose secrets. Print only the variable names you need.")
  }

  // Publishing, deploying, and remote infrastructure
  if (has(`${B}(?:npm|pnpm|yarn|bun)\\s+(?:publish|deprecate|unpublish|dist-tag|owner)${E}`)) {
    return deny("Publishing a package.")
  }
  if (
    has(
      `${B}(?:cargo|gem|poetry|twine|uv|flit|hatch|dotnet\\s+nuget|mvn|gradle)\\s+(?:[^|;&]*\\s+)?(?:publish|push|upload|deploy)${E}`
    )
  ) {
    return deny("Publishing or deploying an artifact.")
  }
  if (has(`${B}(?:docker|podman)\\s+(?:push|login)${E}`)) return deny("Pushing to a registry.")
  if (
    has(
      `${B}(?:kubectl|helm|terraform|tofu|pulumi|cdk|serverless|sls|vercel|netlify|fly|flyctl|heroku|firebase|wrangler|eb|sam)${A}(?:apply|delete|destroy|up|deploy|install|upgrade|uninstall|rollback|replace|patch|scale|publish|push|create|rm|--prod)${E}`
    )
  ) {
    return deny("Changing remote infrastructure or deploying.")
  }
  if (
    has(
      `${B}gh${A}(?:pr|release|repo|issue|secret|workflow|api)\\s+(?:create|merge|delete|edit|close|reopen|comment|run|set|upload|-X|--method)${E}`
    )
  ) {
    return deny("Changing GitHub state. Only the owner does that.")
  }
  if (has(`${B}(?:aws|gcloud|az|doctl|oci)${E}`)) {
    return deny("Cloud CLI command requires the owner's approval and is blocked for autonomous roles.")
  }

  // Global or system-wide installs
  if (has(`${B}(?:npm|pnpm|yarn|bun)${E}[^|;&]*(?:\\s-g|\\s--global|\\sglobal\\s)`)) {
    return deny("Global package install.")
  }
  if (
    has(
      `${B}(?:brew|apt|apt-get|yum|dnf|pacman|port|snap|choco|winget)\\s+(?:install|upgrade|remove|uninstall|update)${E}`
    )
  ) {
    return deny("System package manager requires the owner's approval. Use only the project's own tooling.")
  }
  if (
    has(
      `${B}pip3?\\s+install${E}[^|;&]*--user|${B}pip3?\\s+install${E}[^|;&]*--break-system-packages`
    )
  ) {
    return deny("User or system pip install. Use the project's environment.")
  }
  if (has(`${B}(?:docker|podman)\\s+(?:system|volume|image|container|network)\\s+prune${E}`)) {
    return deny("Docker prune affects other projects.")
  }

  // --- Segment-by-segment checks (git rules + shell write fencing) -------------------------------
  let currentDir = cwdReal
  const segments = splitSegments(cmd)

  for (const seg of segments) {
    const toks = tokenizeSegment(seg)
    const idx = firstCommandIndex(toks)
    if (idx >= toks.length) continue

    const verb = basename(toks[idx])

    // Track `cd <dir>` across chained segments
    if (verb === "cd" && toks[idx + 1]) {
      const next = toks[idx + 1]
      currentDir = physicalPath(isAbsolute(next) ? next : resolve(currentDir, next))
      continue
    }

    // --- Git checks ---
    if (verb === "git") {
      let gi = idx + 1
      let gitDirOverride = null
      while (gi < toks.length) {
        const flag = toks[gi]
        if (flag === "-C" && gi + 1 < toks.length) {
          gitDirOverride = physicalPath(
            isAbsolute(toks[gi + 1]) ? toks[gi + 1] : resolve(currentDir, toks[gi + 1])
          )
          gi += 2
          continue
        }
        if (GIT_GLOBAL_VALUE_FLAGS.has(flag)) {
          gi += 2
          continue
        }
        if (flag.startsWith("-")) {
          gi++
          continue
        }
        break
      }
      if (gi < toks.length) {
        const sub = toks[gi]
        const gitArgs = toks.slice(gi + 1)
        const argsStr = ` ${gitArgs.join(" ")} `

        if (sub === "push") return deny("git push is the owner's job. Never push.")
        if (ALWAYS_DENIED_GIT.has(sub)) return deny(`git ${sub} rewrites or prunes history.`)
        if (sub === "remote" && /\s(?:add|remove|rm|set-url|rename)\s/.test(argsStr)) {
          return deny("Changing git remotes.")
        }
        if (sub === "config" && !/\s(?:--get|-l|--list)\s/.test(argsStr)) {
          return deny("Changing git config.")
        }
        if (sub === "clean" && !/\s(?:-n|--dry-run)\s/.test(argsStr)) {
          return deny("git clean deletes untracked files. List them with git clean -n and ask instead.")
        }
        if (sub === "rebase") return deny("git rebase rewrites history.")
        if (
          FORCED_GIT_SUBS.has(sub) &&
          (/\s--force(?:-with-lease)?\s/.test(argsStr) || /\s-f\s/.test(argsStr))
        ) {
          return deny(`Forced git ${sub}.`)
        }

        if (role === "orchestrator") {
          if (sub === "reset" && /\s--(?:hard|merge|keep)\s/.test(argsStr)) {
            return deny("git reset --hard discards work.")
          }
          if (sub === "branch" && (/\s-D\s/.test(argsStr) || argsStr.includes(" --delete --force"))) {
            return deny("Deleting an unmerged branch. Use git branch -d.")
          }
          if ((sub === "checkout" || sub === "restore") && /\s(?:\.|-- \.|:\S*)\s/.test(argsStr)) {
            return deny("Discarding all changes.")
          }
          if (sub === "stash" && /\s(?:drop|clear)\s/.test(argsStr)) {
            return deny("Dropping stashed work.")
          }
          if (sub === "merge" && !/\s--(?:abort|no-ff|ff-only)\s/.test(argsStr)) {
            return deny("git merge requires --no-ff, --ff-only, or --abort. Merges happen only after Gate 3.")
          }
          if (sub === "tag") return deny("Tags are the owner's job.")
        } else if (role === "architect" || role === "ba") {
          if (!READ_ONLY_GIT.has(sub)) {
            return deny(`The ${role} only reads git state (git ${sub} is not read-only).`)
          }
          if (
            sub === "branch" &&
            (/\s-[dDmMcC]\s/.test(argsStr) || /\s--(?:delete|move)\b/.test(argsStr))
          ) {
            return deny(`The ${role} only reads git state.`)
          }
          if (sub === "worktree" && /\s(?:add|remove|prune)\s/.test(argsStr)) {
            return deny(`The ${role} only reads git state.`)
          }
        } else if (role === "developer") {
          const targetGitDir = gitDirOverride || currentDir
          if (sub === "reset" && /\s--(?:hard|merge|keep)\s/.test(argsStr)) {
            return deny("git reset --hard discards work. Revert with new commits or ask.")
          }
          if (sub === "merge" && !argsStr.includes(" --ff-only ")) {
            return deny("The Developer only fast-forwards (git merge --ff-only START_FROM).")
          }
          if (
            sub === "branch" &&
            (/\s-[dDmM]\s/.test(argsStr) || /\s--(?:delete|move)\b/.test(argsStr))
          ) {
            return deny("Do not delete or rename branches.")
          }
          if (
            (sub === "checkout" || sub === "switch") &&
            !/\s(?:--|-p|--patch)\s/.test(argsStr)
          ) {
            return deny("Stay on your branch: do not switch branches or check out other commits.")
          }
          if (sub === "restore" && /\s(?:\.|:\S*)\s/.test(argsStr)) {
            return deny("Discarding all changes. Restore single files only.")
          }
          if (
            (sub === "worktree" && !argsStr.includes(" list ")) ||
            sub === "tag" ||
            (sub === "stash" && !argsStr.includes(" list "))
          ) {
            return deny(`git ${sub} is not part of the Developer's job.`)
          }
          // Fence developer git write commands to a linked worktree (never main checkout)
          if (
            ["add", "rm", "mv", "commit", "restore", "merge", "reset", "checkout"].includes(sub) &&
            !isInsideAnyWorktree(targetGitDir, wts)
          ) {
            return deny(
              `The Developer may run git ${sub} only inside its linked worktree, never the main checkout (${targetGitDir}).`
            )
          }
        } else if (role === "tester") {
          const targetGitDir = gitDirOverride || currentDir
          if (sub === "branch") {
            if (/\s-[dDmMcCf]\s/.test(argsStr) || /\s--(?:delete|move|copy|force)\b/.test(argsStr)) {
              return deny("The Tester does not change branches.")
            }
          } else if (!TESTER_ALLOWED_GIT.has(sub)) {
            return deny(`The Tester only reads git state and commits test files (git ${sub} is not allowed).`)
          }
          if (sub === "commit" && argsStr.includes(" --amend")) {
            return deny("Never amend: add a new test: commit.")
          }
          if ((sub === "add" || sub === "commit") && !isInsideAnyWorktree(targetGitDir, wts)) {
            return deny(
              `The Tester may run git ${sub} only inside the linked worktree, never the main checkout (${targetGitDir}).`
            )
          }
        }
      }
      continue
    }

    // --- Shell file-write fencing ---
    if (role === "ba" || role === "architect" || role === "tester") {
      if (MUTATING_FILE_VERBS.has(verb)) {
        for (const arg of toks.slice(idx + 1)) {
          if (arg.startsWith("-") || /^[0-9&]?>/.test(arg)) continue
          if (!isLogOrTempPath(arg, projectReal, cwdReal)) {
            return deny(
              `${verb} may touch only RUN_DIR/logs/ or a temp dir from the shell (not '${arg}'). Write your own files with write or edit.`
            )
          }
        }
      }
      if ((verb === "sed" || verb === "perl" || verb === "ruby") && toks.slice(idx + 1).some((a) => /^-[A-Za-z]*i/.test(a))) {
        return deny("No in-place edits from the shell. Use edit or write, which are scoped to your files.")
      }
    }

    // Developer bash worktree fencing: never mutate files in the main checkout via shell
    if (role === "developer") {
      const inWorktree = isInsideAnyWorktree(currentDir, wts)
      if (MUTATING_FILE_VERBS.has(verb)) {
        for (const arg of toks.slice(idx + 1)) {
          if (arg.startsWith("-") || /^[0-9&]?>/.test(arg)) continue
          const resolved = physicalPath(isAbsolute(arg) ? arg : resolve(currentDir, arg))
          if (
            !isInsideAnyWorktree(resolved, wts) &&
            !isLogOrTempPath(arg, projectReal, cwdReal)
          ) {
            return deny(
              `The Developer may run ${verb} only inside its linked worktree or RUN_DIR/logs/ (not '${arg}' from ${currentDir}).`
            )
          }
        }
      }
      if (
        !inWorktree &&
        (verb === "sed" || verb === "perl" || verb === "ruby") &&
        toks.slice(idx + 1).some((a) => /^-[A-Za-z]*i/.test(a))
      ) {
        return deny(`The Developer may not run in-place ${verb} edits in the main checkout (${currentDir}).`)
      }
    }
  }

  // Redirect and tee target checks for ba / architect / tester
  if (role === "ba" || role === "architect" || role === "tester") {
    for (const target of extractRedirectTargets(cmd)) {
      if (!isLogOrTempPath(target, projectReal, cwdReal)) {
        return deny(
          `Shell output may go only to RUN_DIR/logs/, a temp dir or /dev/null (not '${target}'). Write files with write or edit.`
        )
      }
    }
  }

  // Redirect and tee target checks for developer (must be inside a worktree, logs, temp, or /dev/null)
  if (role === "developer") {
    for (const target of extractRedirectTargets(cmd)) {
      if (isLogOrTempPath(target, projectReal, cwdReal)) continue
      const resolved = physicalPath(isAbsolute(target) ? target : resolve(currentDir, target))
      if (!isInsideAnyWorktree(resolved, wts)) {
        return deny(
          `Developer shell output may go only to its worktree, RUN_DIR/logs/, a temp dir or /dev/null (not '${target}').`
        )
      }
    }
  }

  return { ok: true }
}

// --- Web lookup cap guard (Architect only) ------------------------------------------------------

export function checkWeb({ role, tool, url, sessionId, counters, limit = 15 }) {
  if (role !== "architect") {
    return { ok: false, reason: `guard-web (${role}): blocked. Only the Architect may access the web.` }
  }
  if (tool === "webfetch" && (!url || !String(url).startsWith("https://"))) {
    return {
      ok: false,
      reason: `guard-web (architect): blocked. Only https:// URLs are allowed (got '${url || ""}').`,
    }
  }
  const key = sessionId || "default"
  const count = counters.get(key) || 0
  if (count >= limit) {
    return {
      ok: false,
      reason: `guard-web (architect): blocked. Web lookup limit reached (${count}/${limit}). Record remaining items as unverified or use local registry info.`,
    }
  }
  counters.set(key, count + 1)
  return { ok: true, count: count + 1, limit }
}

// --- OpenCode plugin hook factory ---------------------------------------------------------------

export function createGuardHooks({ client, directory, env = process.env }) {
  const agentBySession = new Map()
  const webCounters = new Map()
  const devTeamHome = defaultDevTeamHome(env)
  const webLimit = Number.parseInt(env.DEV_TEAM_WEB_LIMIT || "15", 10) || 15
  const hookLog = env.DEV_TEAM_HOOK_LOG || ""

  const trace = (kind, data) => {
    if (!hookLog) return
    try {
      appendFileSync(hookLog, JSON.stringify({ t: Date.now(), kind, data }) + "\n")
    } catch {
      // Never fail a tool call because trace logging failed.
    }
  }

  async function resolveRole(sessionID) {
    if (!sessionID) return undefined
    const cached = agentBySession.get(sessionID)
    if (cached) return cached
    if (!client?.session?.messages) return undefined
    try {
      const res = await client.session.messages({ path: { id: sessionID } })
      const msgs = res?.data ?? res ?? []
      for (let i = msgs.length - 1; i >= 0; i--) {
        const agent = msgs[i]?.info?.agent ?? msgs[i]?.info?.mode
        if (agent) {
          agentBySession.set(sessionID, agent)
          return agent
        }
      }
    } catch (e) {
      trace("sdk-error", String(e))
    }
    return undefined
  }

  return {
    "chat.params": async (input) => {
      if (input?.sessionID && input?.agent) {
        agentBySession.set(input.sessionID, input.agent)
      }
    },

    "shell.env": async (input, output) => {
      if (!output?.env) return
      if (input?.sessionID) {
        output.env.DEV_TEAM_SESSION_ID = input.sessionID
        const role = agentBySession.get(input.sessionID)
        if (role) output.env.DEV_TEAM_ROLE = role
      }
      output.env.DEV_TEAM_HOME = devTeamHome
    },

    "tool.execute.before": async (input, output) => {
      const role = await resolveRole(input?.sessionID)
      if (!role || !ROLES.has(role)) return

      const tool = input?.tool
      const args = output?.args ?? {}
      trace("tool.execute.before", { role, tool, sessionID: input?.sessionID })

      if (tool === "write" || tool === "edit") {
        const res = checkWrite({
          role,
          filePath: args.filePath ?? args.path,
          cwd: directory,
          projectDir: directory,
          devTeamHome,
        })
        if (!res.ok) {
          trace("deny", { role, tool, reason: res.reason })
          throw new Error(res.reason)
        }
        return
      }

      if (tool === "apply_patch") {
        const paths = parsePatchPaths(args.patchText)
        if (!paths.length) {
          const reason = `guard-write (${role}): blocked. apply_patch without file headers.`
          trace("deny", { role, tool, reason })
          throw new Error(reason)
        }
        for (const p of paths) {
          const res = checkWrite({
            role,
            filePath: p,
            cwd: directory,
            projectDir: directory,
            devTeamHome,
          })
          if (!res.ok) {
            trace("deny", { role, tool, path: p, reason: res.reason })
            throw new Error(res.reason)
          }
        }
        return
      }

      if (tool === "bash") {
        const res = checkBash({
          role,
          command: args.command,
          cwd: args.workdir || directory,
          projectDir: directory,
        })
        if (!res.ok) {
          trace("deny", { role, tool, reason: res.reason })
          throw new Error(res.reason)
        }
        return
      }

      if (tool === "webfetch" || tool === "websearch") {
        const res = checkWeb({
          role,
          tool,
          url: args.url,
          sessionId: input?.sessionID,
          counters: webCounters,
          limit: webLimit,
        })
        if (!res.ok) {
          trace("deny", { role, tool, reason: res.reason })
          throw new Error(res.reason)
        }
      }
    },
  }
}
