# InteractiveAITouchabar

A macOS companion for Codex, Claude Code, and Hermes Agent. The menu bar shows the focused session’s model mark and state. Open it to see your sessions, pin one, or jump back to the thread or terminal. An optional Touch Bar button mirrors the focused session.

A run waiting for approval takes priority. A pin determines what appears when no session is waiting. For example, Hermes running Sonnet displays **S**, with Sonnet as the model and Hermes as the harness in the session list.

## Try it

Requires macOS 13 or later and Swift 5.9 or later from Xcode or the Command Line Tools. The setup script uses Python 3.9 or later.

```sh
git clone https://github.com/XiaokLin/InteractiveAITouchabar.git
cd InteractiveAITouchabar
./scripts/build-app.sh
open dist/InteractiveAITouchabar.app --args --demo
```

The demo starts with the DeepSeek model pinned. **Next example** changes the menu bar mark to Sonnet, then shows a Codex approval taking priority. The settings menu turns on the optional Touch Bar button. On the Touch Bar, tap to open the focused session or hold to open the session list. Keep the built app at a stable path once you connect a harness.

If your checkout is in a synced folder that adds metadata to app bundles, set `IAT_BUILD_DIR` to a local directory and open the app from there. Pass that app path to the installer with `--app`.

## Connect your agents

Quit the demo and open `dist/InteractiveAITouchabar.app` normally. Install the integrations you use.

| Harness | Setup | Current behavior |
| --- | --- | --- |
| Codex | `./scripts/hooks.py install codex`, then review and trust the hooks with `/hooks` or **Settings → Hooks** in desktop | Reports model IDs from model request events. Local desktop threads can be opened directly when their host is identified. |
| Claude Code | `./scripts/hooks.py install claude`, then start a new session | Follows model changes on Claude Code 2.1.251+. If startup omits the model, the first completed reply supplies it. |
| Hermes Agent | `./scripts/hooks.py install hermes`, then `hermes plugins enable interactive-ai-touchabar` and restart the local gateway if running | Reports the model used for each turn, plus completion and interruption. |

For earlier model updates in interactive Claude Code, add `--claude-statusline` to the install command. This connects the model field when the status line is unused. Claude Code may hide some built-in footer hints when a custom status line is active. An existing custom status line is preserved.

Setup honors `CODEX_HOME`, `CLAUDE_CONFIG_DIR`, and `HERMES_HOME`. It preserves existing hooks and Claude's status line. Use `--app /path/to/InteractiveAITouchabar.app` if you moved the built bundle.

To remove the integrations, disable the Hermes plugin if you enabled it, then run:

```sh
hermes plugins disable interactive-ai-touchabar
./scripts/hooks.py uninstall all
```

## Prototype limits

- Terminal actions focus the detected host app. Exact tab navigation varies by terminal and is outside this first build.
- The app shows the model reported by the harness. Provider-side fallbacks that the harness does not report can be invisible. Hermes approval alerts and remote gateways are outside this first build.
- The optional Control Strip button depends on private macOS APIs and needs a physical Touch Bar Mac. The menu bar works independently.
- Only local session metadata is stored, including the project folder name, model, phase, timestamps, session ID, and host app when available. The app writes to `~/Library/Application Support/InteractiveAITouchabar` and never sends data over the network. When Claude Code completes a turn without reporting a model, the hook reads a bounded tail of the local transcript and keeps only the model ID.

Run `./scripts/test.sh` to verify hook parsing, model changes, session priority, and the on-disk state format. Use `dist/InteractiveAITouchabar.app/Contents/MacOS/InteractiveAITouchabar status` to inspect the current metadata.

Inspired by [touchbar-claude](https://github.com/nokzon/touchbar-claude). The Touch Bar bridge attribution is in [NOTICE](NOTICE).
