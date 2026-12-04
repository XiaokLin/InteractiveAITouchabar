#!/usr/bin/env python3
"""Connect individual local harnesses to the built macOS app."""

import argparse
import json
import os
from pathlib import Path
import shlex
import shutil
import stat
import tempfile


ROOT = Path(__file__).resolve().parents[1]
DEFAULT_APP = ROOT / "dist" / "InteractiveAITouchabar.app"
EXECUTABLE = Path("Contents/MacOS/InteractiveAITouchabar")
PLUGIN_NAME = "interactive-ai-touchabar"
PLUGIN_MARKER = ".managed-by-interactive-ai-touchabar"
PLUGIN_FILES = ("__init__.py", "plugin.yaml", "app-path")
EVENTS = {
    "codex": {
        "SessionStart": None,
        "UserPromptSubmit": None,
        "PreModelRequest": None,
        "PostModelRequest": None,
        "PermissionRequest": None,
        "PostToolUse": None,
        "Stop": None,
        "Interrupt": None,
        "SessionEnd": None,
    },
    "claude": {
        "SessionStart": None,
        "UserPromptSubmit": None,
        "PermissionRequest": None,
        "Notification": "permission_prompt",
        "PostToolUse": None,
        "PostToolUseFailure": None,
        "PostModelSwitch": None,
        "Stop": None,
        "StopFailure": None,
        "SessionEnd": None,
    },
}


def config_home(variable, directory):
    return Path(os.environ.get(variable) or Path.home() / directory).expanduser()


def command_is_ours(handler, hook_name):
    if not isinstance(handler, dict) or not isinstance(handler.get("command"), str):
        return False
    try:
        command = shlex.split(handler["command"])
    except ValueError:
        return False
    return (
        len(command) == 3
        and command[0].endswith("/InteractiveAITouchabar.app/" + str(EXECUTABLE))
        and command[1:] == ["hook", hook_name]
    )


def write_settings(path, settings, previous):
    target = path.resolve()
    target.parent.mkdir(parents=True, exist_ok=True)
    mode = stat.S_IMODE(target.stat().st_mode) if target.exists() else 0o600
    with tempfile.NamedTemporaryFile(dir=target.parent, mode="w", delete=False) as temp:
        temporary_path = Path(temp.name)
        try:
            os.fchmod(temp.fileno(), mode)
            json.dump(settings, temp, indent=2, ensure_ascii=False)
            temp.write("\n")
            temp.flush()
            current = target.read_bytes() if target.exists() else None
            if current != previous:
                raise ValueError(f"{path} changed during setup. Please run the command again.")
            temporary_path.replace(target)
        finally:
            temporary_path.unlink(missing_ok=True)


def configure_hooks(path, harness, binary, claude_statusline=False):
    previous = path.read_bytes() if path.exists() else None
    if previous is None and binary is None:
        return
    settings = json.loads(previous) if previous is not None else {}
    if not isinstance(settings, dict) or not isinstance(settings.get("hooks", {}), dict):
        raise ValueError(f"Expected a JSON object and a hooks object in {path}.")
    events = dict(settings.get("hooks", {}))
    prior_settings = json.loads(previous) if previous is not None else {}
    if harness == "claude":
        ours = command_is_ours(settings.get("statusLine"), "claude-statusline")
        if binary is None and ours:
            settings.pop("statusLine")
        elif binary is not None and (ours or claude_statusline):
            if ours or "statusLine" not in settings:
                settings["statusLine"] = {
                    "type": "command",
                    "command": shlex.join([str(binary), "hook", "claude-statusline"]),
                }
            else:
                print("Kept your existing Claude status line.")
    for event, matcher in EVENTS[harness].items():
        groups = events.get(event, [])
        if not isinstance(groups, list):
            raise ValueError(f"Expected a list at hooks.{event} in {path}.")
        preserved = []
        for group in groups:
            if not isinstance(group, dict) or not isinstance(group.get("hooks"), list):
                preserved.append(group)
                continue
            handlers = [handler for handler in group["hooks"] if not command_is_ours(handler, harness)]
            if handlers or not group["hooks"]:
                preserved.append(dict(group, hooks=handlers))
        if binary is not None:
            command = shlex.join([str(binary), "hook", harness])
            group = {"hooks": [{"type": "command", "command": command, "timeout": 2}]}
            if matcher is not None:
                group["matcher"] = matcher
            preserved.append(group)
        if preserved:
            events[event] = preserved
        else:
            events.pop(event, None)
    if events:
        settings["hooks"] = events
    else:
        settings.pop("hooks", None)
    if settings != prior_settings:
        write_settings(path, settings, previous)
    print(f"{'Updated' if settings != prior_settings else 'Checked'} {path}")


def configure_hermes(binary):
    plugin = config_home("HERMES_HOME", ".hermes") / "plugins" / PLUGIN_NAME
    marker = plugin / PLUGIN_MARKER
    if plugin.exists() and (plugin.is_symlink() or not marker.is_file()):
        raise ValueError(f"Another installation owns {plugin}.")
    if binary is None:
        if marker.is_file():
            for filename in PLUGIN_FILES:
                (plugin / filename).unlink(missing_ok=True)
            marker.unlink()
            compiled = plugin / "__pycache__"
            if compiled.is_dir() and not compiled.is_symlink():
                for cached in compiled.glob("__init__.cpython-*.pyc"):
                    cached.unlink()
                if not any(compiled.iterdir()):
                    compiled.rmdir()
            if not any(plugin.iterdir()):
                plugin.rmdir()
        return
    plugin.mkdir(parents=True, exist_ok=True)
    marker.touch()
    for filename in ("__init__.py", "plugin.yaml"):
        shutil.copyfile(ROOT / "integrations" / "hermes" / filename, plugin / filename)
    (plugin / "app-path").write_text(str(binary), encoding="utf-8")
    print(f"Installed {plugin}. Enable it with: hermes plugins enable {PLUGIN_NAME}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("operation", choices=("install", "uninstall"))
    parser.add_argument("harness", choices=("codex", "claude", "hermes", "all"))
    parser.add_argument("--app", type=Path, default=DEFAULT_APP, help="path to the built .app bundle")
    parser.add_argument("--claude-statusline", action="store_true", help="report Claude’s live model through an unused status line")
    args = parser.parse_args()
    if args.claude_statusline and (args.operation != "install" or args.harness not in {"claude", "all"}):
        parser.error("--claude-statusline applies to installing claude or all.")
    app = args.app.expanduser().resolve()
    binary = app / EXECUTABLE if args.operation == "install" else None
    if binary is not None and (app.name != DEFAULT_APP.name or not os.access(binary, os.X_OK)):
        parser.error(f"Build {DEFAULT_APP.name} first, or pass its location with --app.")
    harnesses = ("codex", "claude", "hermes") if args.harness == "all" else (args.harness,)
    for harness in harnesses:
        try:
            if harness == "hermes":
                configure_hermes(binary)
            elif harness == "codex":
                configure_hooks(config_home("CODEX_HOME", ".codex") / "hooks.json", harness, binary)
            else:
                configure_hooks(
                    config_home("CLAUDE_CONFIG_DIR", ".claude") / "settings.json",
                    harness, binary, args.claude_statusline,
                )
        except (OSError, ValueError) as error:
            parser.exit(1, f"{harness}: {error}\n")


if __name__ == "__main__":
    main()
