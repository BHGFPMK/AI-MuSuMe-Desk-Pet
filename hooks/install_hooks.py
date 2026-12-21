#!/usr/bin/env python3
"""
Safely installs (or uninstalls) AI Desk Pet lifecycle hooks for:
  1. Claude Code  (~/.claude/settings.json)
  2. Codex        (~/.codex/hooks.json)
  3. Antigravity  (~/.gemini/config/hooks.json)

All edits create a timestamped backup first and preserve existing user settings/hooks.
"""

import json
import os
import re
import shlex
import shutil
import sys
import time

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
UPDATER = shlex.quote(os.path.join(SCRIPT_DIR, "update_state.py"))
# Recognizes our hook commands wherever the project was cloned (the folder name varies)
PET_COMMAND = re.compile(r"hooks/update_state\.py'? (claude|gpt|gemini) (working|done)\b")


def backup_file(path: str) -> None:
    if os.path.exists(path):
        ts = time.strftime("%Y%m%d-%H%M%S")
        shutil.copy2(path, f"{path}.bak.{ts}")


def load_json(path: str) -> dict:
    if not os.path.exists(path):
        return {}
    with open(path, "r", encoding="utf-8") as f:
        return json.load(f)


def save_json(path: str, data: dict) -> None:
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2, ensure_ascii=False)
        f.write("\n")


def is_pet_hook_entry(entry: dict) -> bool:
    hooks = entry.get("hooks") if isinstance(entry, dict) else None
    if not isinstance(hooks, list):
        return False
    return any(isinstance(h, dict) and PET_COMMAND.search(str(h.get("command", ""))) for h in hooks)


def configure_claude(uninstall: bool) -> None:
    path = os.path.expanduser("~/.claude/settings.json")
    backup_file(path)
    data = load_json(path)
    hooks = data.get("hooks")
    if not isinstance(hooks, dict):
        hooks = {}

    desired = {
        "UserPromptSubmit": [
            {
                "hooks": [
                    {
                        "type": "command",
                        "command": f"/usr/bin/python3 {UPDATER} claude working",
                    }
                ]
            }
        ],
        "PreToolUse": [
            {
                "matcher": "*",
                "hooks": [
                    {
                        "type": "command",
                        "command": f"/usr/bin/python3 {UPDATER} claude working",
                    }
                ],
            }
        ],
        "Notification": [
            {
                "hooks": [
                    {
                        "type": "command",
                        "command": f"/usr/bin/python3 {UPDATER} claude done",
                    }
                ]
            }
        ],
        "Stop": [
            {
                "hooks": [
                    {
                        "type": "command",
                        "command": f"/usr/bin/python3 {UPDATER} claude done",
                    }
                ]
            }
        ],
    }

    for event, entries in desired.items():
        existing = hooks.get(event, [])
        if not isinstance(existing, list):
            existing = []
        cleaned = [e for e in existing if not is_pet_hook_entry(e)]
        if not uninstall:
            cleaned.extend(entries)
        if cleaned:
            hooks[event] = cleaned
        else:
            hooks.pop(event, None)

    if hooks:
        data["hooks"] = hooks
    else:
        data.pop("hooks", None)

    save_json(path, data)
    print(f"[Claude Code] {'Removed' if uninstall else 'Installed'} hooks in {path}")


def configure_codex(uninstall: bool) -> None:
    path = os.path.expanduser("~/.codex/hooks.json")
    backup_file(path)
    data = load_json(path)
    hooks = data.get("hooks")
    if not isinstance(hooks, dict):
        hooks = {}

    desired = {
        "UserPromptSubmit": [
            {
                "hooks": [
                    {
                        "type": "command",
                        "command": f"/usr/bin/python3 {UPDATER} gpt working",
                    }
                ]
            }
        ],
        "PreToolUse": [
            {
                "matcher": "*",
                "hooks": [
                    {
                        "type": "command",
                        "command": f"/usr/bin/python3 {UPDATER} gpt working",
                    }
                ],
            }
        ],
        "Stop": [
            {
                "matcher": "*",
                "hooks": [
                    {
                        "type": "command",
                        "command": f"/usr/bin/python3 {UPDATER} gpt done",
                    }
                ],
            }
        ],
    }

    for event, entries in desired.items():
        existing = hooks.get(event, [])
        if not isinstance(existing, list):
            existing = []
        cleaned = [e for e in existing if not is_pet_hook_entry(e)]
        if not uninstall:
            cleaned.extend(entries)
        if cleaned:
            hooks[event] = cleaned
        else:
            hooks.pop(event, None)

    if hooks:
        data["hooks"] = hooks
    else:
        data.pop("hooks", None)

    save_json(path, data)
    print(f"[Codex]       {'Removed' if uninstall else 'Installed'} hooks in {path}")
    if not uninstall:
        print("              Codex runs new hooks only after you trust them: in Codex, click\n"
              "              'Review hooks' (or Settings > Hooks) and choose 'Trust all'.")


def configure_antigravity(uninstall: bool) -> None:
    path = os.path.expanduser("~/.gemini/config/hooks.json")
    backup_file(path)
    data = load_json(path)

    if uninstall:
        data.pop("ai-desk-pet", None)
    else:
        data["ai-desk-pet"] = {
            "enabled": True,
            "PreInvocation": [
                {
                    "type": "command",
                    "command": f"/usr/bin/python3 {UPDATER} gemini working --antigravity",
                    "timeout": 5,
                }
            ],
            "Stop": [
                {
                    "type": "command",
                    "command": f"/usr/bin/python3 {UPDATER} gemini done --antigravity-stop",
                    "timeout": 5,
                }
            ],
        }

    save_json(path, data)
    print(f"[Antigravity] {'Removed' if uninstall else 'Installed'} hooks in {path}")


def main() -> int:
    uninstall = "--uninstall" in sys.argv[1:]
    configure_claude(uninstall)
    configure_codex(uninstall)
    configure_antigravity(uninstall)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
