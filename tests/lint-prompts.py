#!/usr/bin/env python3
"""Prompt, frontmatter, preset, plugin and hygiene linter for dev-team-agents."""

import json
import pathlib
import re
import sys

REPO = pathlib.Path(__file__).resolve().parent.parent
ROLES = ("orchestrator", "ba", "architect", "developer", "tester")

LEGACY_PATTERNS = [
    (re.compile(r"\.claude/"), "legacy .claude/ path"),
    (re.compile(r"\bCLAUDE_CONFIG_DIR\b"), "legacy CLAUDE_CONFIG_DIR"),
    (re.compile(r"\bCLAUDE_CODE_SESSION_ID\b"), "legacy CLAUDE_CODE_SESSION_ID"),
    (re.compile(r"\bCLAUDE_PROJECT_DIR\b"), "legacy CLAUDE_PROJECT_DIR"),
    (re.compile(r"\bclaude\s+--agent\b"), "legacy claude --agent command"),
    (re.compile(r"\bclaude\s+-p\b"), "legacy claude -p command"),
    (re.compile(r"settings\.snippet\.json"), "legacy settings.snippet.json"),
    (re.compile(r"\bguard-(?:bash|write)\.sh\b"), "legacy shell guard hook"),
    (re.compile(r"\ballow-web\.sh\b"), "legacy allow-web.sh hook"),
    (re.compile(r"\bPreToolUse\b"), "legacy PreToolUse hook"),
    (re.compile(r"\bAskUserQuestion\b"), "legacy AskUserQuestion tool"),
    (re.compile(r"onFailure:\s*block"), "legacy onFailure: block"),
    (re.compile(r"\bmaxTurns\b"), "legacy maxTurns frontmatter"),
    (re.compile(r"\bisSidechain\b"), "legacy isSidechain transcript field"),
    (re.compile(r"\bClaude Code\b"), "legacy Claude Code reference"),
]

CORRUPTION_PATTERNS = [
    (re.compile(r"^\(\s*#{1,6}\s", re.MULTILINE), "corrupted heading starting with '('"),
    (re.compile(r"^\s*\(\s*['\"][^'\"]+['\"]\s*,\s*['\"]", re.MULTILINE), "stray pasted tuple literal"),
]

errors = []


def err(path: pathlib.Path, msg: str) -> None:
    rel = path.relative_to(REPO)
    errors.append(f"{rel}: {msg}")


def split_frontmatter(path: pathlib.Path, text: str):
    lines = text.splitlines()
    if not lines or lines[0].strip() != "---":
        err(path, "missing opening YAML frontmatter '---'")
        return None, text
    for idx in range(1, len(lines)):
        if lines[idx].strip() == "---":
            return lines[1:idx], "\n".join(lines[idx + 1 :])
    err(path, "missing closing YAML frontmatter '---'")
    return None, text


def lint_agents() -> None:
    agents_dir = REPO / "agents"
    found = sorted(p.stem for p in agents_dir.glob("*.md"))
    if sorted(ROLES) != found:
        err(agents_dir, f"expected agent files {sorted(ROLES)}, found {found}")

    for path in sorted(agents_dir.glob("*.md")):
        role = path.stem
        text = path.read_text(encoding="utf-8")
        fm_lines, body = split_frontmatter(path, text)
        if fm_lines is None:
            continue

        fm_text = "\n".join(fm_lines)
        if not re.search(r"^description:\s+\S", fm_text, re.MULTILINE):
            err(path, "frontmatter missing non-empty description")

        expected_mode = "primary" if role == "orchestrator" else "subagent"
        if not re.search(rf"^mode:\s+{expected_mode}\s*$", fm_text, re.MULTILINE):
            err(path, f"frontmatter must set 'mode: {expected_mode}'")

        if role != "orchestrator":
            if not re.search(r"^hidden:\s+true\s*$", fm_text, re.MULTILINE):
                err(path, "subagent frontmatter must set 'hidden: true'")
            if not re.search(r"^steps:\s+[0-9]+\s*$", fm_text, re.MULTILINE):
                err(path, "subagent frontmatter must set numeric 'steps'")

        if re.search(r"^model:\s*", fm_text, re.MULTILINE):
            err(path, "default agent definition must not pin 'model:' (use install.sh --models)")

        if not re.search(r"^permission:\s*$", fm_text, re.MULTILINE):
            err(path, "frontmatter missing 'permission:' block")

        # Never use `ask` in permission rules (silently rejected in headless opencode run).
        for line_no, line in enumerate(fm_lines, start=2):
            if re.search(r":\s*ask\s*$", line):
                err(path, f"line {line_no}: permission must not use 'ask' (fails in headless runs)")

        # Check nested permission blocks: if "*": deny is present, it must be the first rule in that block.
        in_perm = False
        cur_block = None
        seen_allow_in_block = False
        for line_no, line in enumerate(fm_lines, start=2):
            if re.match(r"^permission:\s*$", line):
                in_perm = True
                cur_block = None
                continue
            if in_perm and re.match(r"^\S", line):
                in_perm = False
                cur_block = None
            if not in_perm:
                continue
            m_sub = re.match(r"^  ([a-z_]+):\s*$", line)
            if m_sub:
                cur_block = m_sub.group(1)
                seen_allow_in_block = False
                continue
            if cur_block and re.match(r"^  [a-z_]+:\s+\S", line):
                cur_block = None
                continue
            if cur_block:
                m_rule = re.match(r'^    ("?\*"?|[^:]+):\s*(allow|deny)\s*$', line)
                if m_rule:
                    pat, action = m_rule.group(1).strip('"'), m_rule.group(2)
                    if pat == "*" and action == "deny" and seen_allow_in_block:
                        err(
                            path,
                            f"line {line_no}: permission.{cur_block} has '\"*\": deny' after an allow rule "
                            "(last matching rule wins in OpenCode)",
                        )
                    if action == "allow":
                        seen_allow_in_block = True

        # Check duplicate headings and corruption in body.
        check_markdown_body(path, body)


def lint_skills() -> None:
    skills_dir = REPO / "skills"
    for skill_dir in sorted(p for p in skills_dir.iterdir() if p.is_dir()):
        skill_md = skill_dir / "SKILL.md"
        if not skill_md.is_file():
            err(skill_dir, "missing SKILL.md")
            continue
        text = skill_md.read_text(encoding="utf-8")
        fm_lines, body = split_frontmatter(skill_md, text)
        if fm_lines is not None:
            fm_text = "\n".join(fm_lines)
            if not re.search(rf"^name:\s+{re.escape(skill_dir.name)}\s*$", fm_text, re.MULTILINE):
                err(skill_md, f"frontmatter name must match folder '{skill_dir.name}'")
            if not re.search(r"^description:\s+\S", fm_text, re.MULTILINE):
                err(skill_md, "frontmatter missing non-empty description")
            check_markdown_body(skill_md, body)
        for extra_md in sorted(skill_dir.glob("*.md")):
            if extra_md.name != "SKILL.md":
                check_markdown_body(extra_md, extra_md.read_text(encoding="utf-8"))


def check_markdown_body(path: pathlib.Path, body: str) -> None:
    for pat, label in CORRUPTION_PATTERNS:
        if pat.search(body):
            err(path, label)

    seen_h2 = set()
    in_fence = False
    for line_no, line in enumerate(body.splitlines(), start=1):
        if line.strip().startswith("```"):
            in_fence = not in_fence
            continue
        if in_fence:
            continue
        m = re.match(r"^(##)\s+(.+?)\s*$", line)
        if m:
            heading = m.group(2)
            if heading in seen_h2:
                err(path, f"duplicate H2 heading: '## {heading}'")
            seen_h2.add(heading)


def lint_presets() -> None:
    presets_path = REPO / "config" / "models.presets.json"
    example_path = REPO / "config" / "models.example.json"

    try:
        pdata = json.loads(presets_path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        err(presets_path, f"failed to parse JSON: {exc}")
        return

    rt = pdata.get("role_tiers")
    if not isinstance(rt, dict) or set(rt.keys()) != set(ROLES):
        err(presets_path, f"role_tiers must cover exactly {ROLES}")
    presets = pdata.get("presets")
    if not isinstance(presets, dict) or "default" not in presets:
        err(presets_path, "presets must be an object containing 'default'")
    else:
        for name, preset in presets.items():
            if not isinstance(preset, dict):
                err(presets_path, f"preset '{name}' must be an object")
                continue
            if not isinstance(preset.get("description"), str) or not preset["description"].strip():
                err(presets_path, f"preset '{name}' missing description")
            tiers = preset.get("tiers") or {}
            roles = preset.get("roles") or {}
            if not tiers and not roles:
                err(presets_path, f"preset '{name}' must define tiers or roles")
            for src_name, mapping in (("tiers", tiers), ("roles", roles)):
                for k, v in mapping.items():
                    if v is not None and (not isinstance(v, str) or "/" not in v):
                        err(
                            presets_path,
                            f"preset '{name}' {src_name}.{k} must be null or 'provider/model', got {v!r}",
                        )

    try:
        edata = json.loads(example_path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        err(example_path, f"failed to parse JSON: {exc}")
        return
    if not isinstance(edata, dict):
        err(example_path, "must be a JSON object")
    else:
        for k, v in edata.items():
            if v is not None and (not isinstance(v, str) or "/" not in v):
                err(example_path, f"{k} must be null or 'provider/model', got {v!r}")


def lint_plugin() -> None:
    plugin_path = REPO / "plugin" / "dev-team-guard.ts"
    text = plugin_path.read_text(encoding="utf-8")
    exports = re.findall(r"^\s*export\b", text, re.MULTILINE)
    if len(exports) != 1 or "export const DevTeamGuard" not in text:
        err(
            plugin_path,
            f"OpenCode plugins must export exactly one plugin function (DevTeamGuard); found {len(exports)} exports",
        )


def lint_legacy_refs() -> None:
    scan_dirs = [
        REPO / "agents",
        REPO / "skills",
        REPO / "lib",
        REPO / "plugin",
        REPO / "scripts",
        REPO / "templates",
        REPO / "playbooks",
        REPO / "tests",
        REPO / ".github",
    ]
    scan_files = [
        REPO / "README.md",
        REPO / "CONTRIBUTING.md",
        REPO / "SECURITY.md",
        REPO / ".gitignore",
    ]

    targets = list(scan_files)
    for d in scan_dirs:
        if d.is_dir():
            for p in sorted(d.rglob("*")):
                if p.is_file() and p.name != ".DS_Store":
                    targets.append(p)

    self_path = pathlib.Path(__file__).resolve()
    for path in targets:
        if path.resolve() == self_path or not path.is_file():
            continue
        try:
            text = path.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            continue
        for pat, label in LEGACY_PATTERNS:
            m = pat.search(text)
            if m:
                line_no = text.count("\n", 0, m.start()) + 1
                err(path, f"line {line_no}: {label} ({m.group(0)!r})")


def main() -> int:
    lint_agents()
    lint_skills()
    lint_presets()
    lint_plugin()
    lint_legacy_refs()

    for md in sorted((REPO / "templates" / "team").glob("*.md")):
        check_markdown_body(md, md.read_text(encoding="utf-8"))

    if errors:
        print("lint-prompts.py FAILED:", file=sys.stderr)
        for e in errors:
            print(f"  - {e}", file=sys.stderr)
        return 1

    print("lint-prompts.py: all checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
