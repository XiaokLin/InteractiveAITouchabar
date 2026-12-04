# InteractiveAITouchabar

A macOS companion for Codex, Claude Code, and Hermes Agent. The menu bar shows the provider logo for the focused model. On the Touch Bar, Claude and OpenAI models also have animated mascots. Open it to see your sessions, pin one, or jump back to the thread or terminal. An optional Touch Bar button mirrors the focused session.

A run waiting for approval takes priority. A pin determines what appears when no session is waiting. For example, Hermes running GPT-6.2 Astra displays the OpenAI logo, with GPT-6.2 Astra as the model and Hermes as the harness.

## Try it

Requires macOS 13 or later and Swift 5.9 or later from Xcode or the Command Line Tools. The setup script uses Python 3.9 or later.

```sh
git clone https://github.com/XiaokLin/InteractiveAITouchabar.git
cd InteractiveAITouchabar
./scripts/build-app.sh
open dist/InteractiveAITouchabar.app --args --demo
```

Enable **Touch Bar** from the menu bar panel. The demo starts with the original Claude character hammering and then switches to the blue Codex character. **Next example** lets a Codex approval take priority. Real sessions use the reported model to select the character, including when Hermes runs Claude or GPT. The character blinks when idle, hammers while working, shrugs when it needs you, and celebrates when a run finishes.

Tap the mascot to expand the Touch Bar and see the exact model, context used and remaining, elapsed time, and reported plan limits and resets. Hold the mascot or use **Open** to return to the agent. Enable **Expand Touch Bar during activity** in the gear menu to reveal the expanded bar when work or an approval begins. Choose **Exit demo** to show live sessions.

If your checkout is in a synced folder that adds metadata to app bundles, set `IAT_BUILD_DIR` to a local directory and open the app from there. Pass that app path to the installer with `--app`.

## Connect your agents

Exit the demo or open `dist/InteractiveAITouchabar.app` normally. Keep the app at a stable path. To connect all three terminal agents, run:

```sh
./scripts/hooks.py install all --claude-statusline
hermes plugins enable interactive-ai-touchabar
```

Review Codex's hooks with `/hooks`, restart any open agent processes, and send a prompt in each. The existing app will need to be quit and reopened when upgrading the bundle. For Hermes, restart its local gateway if it was already running so it reloads the plugin.

| Harness | Setup | Current behavior |
| --- | --- | --- |
| Codex | `./scripts/hooks.py install codex`, then review and trust the hooks with `/hooks` or **Settings → Hooks** in desktop | Reports model IDs, context and plan limit snapshots from local sessions when available. Local Codex desktop threads can be opened directly when their host is identified. |
| Claude Code | `./scripts/hooks.py install claude`, then start a new session | Follows model changes on Claude Code 2.1.251+. The terminal status line provides context and subscription limits when available. The first completed reply can supply a missing model ID. |
| Hermes Agent | `./scripts/hooks.py install hermes`, then `hermes plugins enable interactive-ai-touchabar` and restart the local gateway if running | Reports the serving model and last request usage through the API hooks, with context capacity when Hermes reports it. Estimates are marked with ≈. |

For earlier model updates in interactive Claude Code, add `--claude-statusline` to the install command. This connects the model field when the status line is unused. Claude Code may hide some built-in footer hints when a custom status line is active. An existing custom status line is preserved.

Setup honors `CODEX_HOME`, `CLAUDE_CONFIG_DIR`, and `HERMES_HOME`. It preserves existing hooks and Claude's status line. Use `--app /path/to/InteractiveAITouchabar.app` if you moved the built bundle.

To remove the integrations, disable the Hermes plugin if you enabled it, then run:

```sh
hermes plugins disable interactive-ai-touchabar
./scripts/hooks.py uninstall all
```

## Metrics and supported apps

**Tokens left** means available space in the current context window. **Plan limits** show time-based subscription allowances as percentages and reset times. **Session time** is elapsed time tracked by the app. A dash or “Unavailable” means the harness did not report that value. Hermes may report request usage without a context capacity or account quota.

Terminal sessions, local Codex desktop threads, and local sessions in the Claude desktop app’s **Code** tab can emit the required hooks. Regular ChatGPT and Claude chat windows lack these integrations.

## Prototype limits

- Terminal actions focus the detected host app. Exact tab navigation varies by terminal and is outside this first build.
- The app shows the model reported by the harness. Provider-side fallbacks that the harness does not report can be invisible. Hermes approval alerts and remote gateways are outside this first build.
- The optional Control Strip button depends on private macOS APIs and needs a physical Touch Bar Mac. The menu bar works independently.
- Only local session metadata is stored, including the project folder name, model, phase, timestamps, session ID, host app, and usage counters when available. The app writes to `~/Library/Application Support/InteractiveAITouchabar` and never sends data over the network. When Claude Code completes a turn without reporting a model, the hook reads a bounded tail of the local transcript and keeps only the model ID. The Codex adapter reads usage records from a bounded tail of its local rollout.

Run `./scripts/test.sh` to verify hook parsing, model changes, session priority, and the on-disk state format. Use `dist/InteractiveAITouchabar.app/Contents/MacOS/InteractiveAITouchabar status` to inspect the current metadata.

The Touch Bar bridge and animated Claude character use Janelle Tan’s MIT-licensed [touchbar-claude](https://github.com/nokzon/touchbar-claude). The Codex character uses the same animation engine with a blue terminal skin. See [NOTICE](NOTICE) for attribution.
