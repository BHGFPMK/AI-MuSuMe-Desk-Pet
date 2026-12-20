#!/usr/bin/env python3
"""
Fast, atomic hook state updater for AI Desk Pet.

Usage:
  update_state.py <claude|gpt|gemini> <idle|working|done> [--antigravity | --antigravity-stop]
"""

import fcntl
import json
import os
import sys
import tempfile
import time

VALID_AGENTS = {"claude", "gpt", "gemini"}
VALID_STATES = {"idle", "working", "done"}


def drain_stdin() -> None:
    try:
        if not sys.stdin.isatty():
            sys.stdin.read()
    except Exception:
        pass


def update_state(agent: str, state: str) -> None:
    state_dir = os.path.expanduser("~/.ai-desk-pet")
    os.makedirs(state_dir, exist_ok=True)
    state_path = os.path.join(state_dir, "state.json")
    lock_path = os.path.join(state_dir, "state.lock")

    with open(lock_path, "w") as lock_file:
        fcntl.flock(lock_file.fileno(), fcntl.LOCK_EX)
        try:
            data = {}
            if os.path.exists(state_path):
                try:
                    with open(state_path, "r", encoding="utf-8") as f:
                        loaded = json.load(f)
                    if isinstance(loaded, dict):
                        data = loaded
                except Exception:
                    data = {}

            data[agent] = {
                "state": state,
                "updatedAt": time.time(),
            }

            fd, tmp_path = tempfile.mkstemp(prefix=".state.", suffix=".json", dir=state_dir)
            try:
                with os.fdopen(fd, "w", encoding="utf-8") as tmp:
                    json.dump(data, tmp, ensure_ascii=False)
                os.replace(tmp_path, state_path)
            except Exception:
                try:
                    os.unlink(tmp_path)
                except OSError:
                    pass
                raise
        finally:
            fcntl.flock(lock_file.fileno(), fcntl.LOCK_UN)


def main() -> int:
    drain_stdin()
    args = sys.argv[1:]
    flags = {a for a in args if a.startswith("--")}
    positional = [a for a in args if not a.startswith("--")]

    try:
        if len(positional) >= 2:
            agent = positional[0].lower()
            state = positional[1].lower()
            if agent in VALID_AGENTS and state in VALID_STATES:
                update_state(agent, state)
    except Exception:
        # Always fail open so hooks never block an AI agent
        pass

    if "--antigravity-stop" in flags:
        sys.stdout.write('{"decision":"allow"}\n')
    elif "--antigravity" in flags:
        sys.stdout.write("{}\n")
    sys.stdout.flush()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
