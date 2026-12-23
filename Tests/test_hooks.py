import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "scripts/hooks.py"


class HookSetupTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.app = self.root / "Install folder" / "InteractiveAITouchabar.app"
        self.binary = self.app / "Contents/MacOS/InteractiveAITouchabar"
        self.binary.parent.mkdir(parents=True)
        self.binary.write_text("#!/bin/sh\nexit 0\n")
        self.binary.chmod(0o700)
        self.env = dict(os.environ, CODEX_HOME=str(self.root / "codex"),
                        CLAUDE_CONFIG_DIR=str(self.root / "claude"))
        self.codex = self.root / "codex/hooks.json"
        self.claude = self.root / "claude/settings.json"

    def cli(self, *args, success=True):
        result = subprocess.run([sys.executable, str(SCRIPT), *args, "--app", str(self.app)],
                                env=self.env, capture_output=True, text=True)
        if success:
            self.assertEqual(result.returncode, 0, result.stderr)
        else:
            self.assertNotEqual(result.returncode, 0)
        return result

    def write(self, path, data):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(data))

    def status(self):
        return json.loads(self.cli("status", "all").stdout)

    def test_install_repeat_disconnect_preserves_existing_configuration(self):
        original = {"hooks": {"SessionStart": [{"hooks": [{"type": "command", "command": "echo custom"}]}]},
                    "custom": True}
        claude_original = {"statusLine": {"type": "command", "command": "echo mine"}, "hooks": {},
                           "custom": 42}
        self.write(self.codex, original)
        self.write(self.claude, claude_original)
        self.cli("install", "all", "--claude-statusline")
        first = (self.codex.read_bytes(), self.claude.read_bytes())
        self.cli("install", "all", "--claude-statusline")
        self.assertEqual(first, (self.codex.read_bytes(), self.claude.read_bytes()))
        status = self.status()
        self.assertEqual(status["codex"]["state"], "configured")
        self.assertEqual(status["claude"]["state"], "configured")
        self.assertEqual(status["claude"]["statusline"], "custom")
        self.cli("uninstall", "all")
        self.assertEqual(json.loads(self.codex.read_bytes()), original)
        claude_original.pop("hooks")  # empty hook container is normalized
        self.assertEqual(json.loads(self.claude.read_bytes()), claude_original)

    def test_repair_missing_event_and_owned_status_line(self):
        self.cli("install", "claude", "--claude-statusline")
        data = json.loads(self.claude.read_text())
        data["hooks"].pop("Interrupt")
        self.write(self.claude, data)
        self.assertEqual(self.status()["claude"]["state"], "repair")
        self.cli("install", "claude")
        status = self.status()["claude"]
        self.assertEqual((status["state"], status["statusline"]), ("configured", "managed"))
        self.cli("uninstall", "claude")
        self.assertNotIn("statusLine", json.loads(self.claude.read_text()))

    def test_upgrade_installs_pre_tool_events_without_removing_custom_hooks(self):
        for name, path in (("codex", self.codex), ("claude", self.claude)):
            self.cli("install", name)
            data = json.loads(path.read_text())
            data["hooks"]["PreToolUse"] = [{"hooks": [{"type": "command", "command": "echo existing"}]}]
            self.write(path, data)
            self.assertEqual(self.status()[name]["state"], "repair")
            self.cli("install", name)
            repaired = json.loads(path.read_text())["hooks"]["PreToolUse"]
            commands = [handler["command"] for entry in repaired for handler in entry["hooks"]]
            self.assertIn("echo existing", commands)
            self.assertTrue(any(self.binary.name + " hook " + name in command or " hook " + name in command for command in commands))
            self.assertEqual(self.status()[name]["state"], "configured")

    def test_one_broken_config_does_not_block_other_agent(self):
        self.codex.parent.mkdir(parents=True)
        self.codex.write_text("not json")
        self.cli("install", "all", success=False)
        self.assertEqual(self.codex.read_text(), "not json")
        status = self.status()
        self.assertEqual(status["codex"]["state"], "error")
        self.assertEqual(status["claude"]["state"], "configured")

    def test_moved_app_needs_repair(self):
        self.cli("install", "codex")
        self.app = self.root / "New location" / self.app.name
        self.app.parent.mkdir()
        self.assertEqual(self.status()["codex"]["state"], "repair")

    def test_status_never_writes_settings(self):
        self.assertEqual(self.status()["claude"]["state"], "disconnected")
        self.assertFalse(self.claude.parent.exists())
        self.assertFalse(self.codex.parent.exists())


if __name__ == "__main__":
    unittest.main()
