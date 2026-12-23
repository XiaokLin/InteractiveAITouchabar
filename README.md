# InteractiveAITouchabar

A local macOS companion for **Codex and Claude Code**. The menu bar shows the focused agent's logo, precise reported model and sessions. The optional Touch Bar displays animated Claude and Codex mascots alongside context, plan usage and session time. A tray button opens the AI bar if it is hidden.

## Try it

Requires macOS 13 or later, Swift 5.9 or later from Xcode or the Command Line Tools, and Python 3.9+ for the guided setup helper.

```sh
git clone https://github.com/XiaokLin/InteractiveAITouchabar.git
cd InteractiveAITouchabar
./scripts/build-app.sh
open dist/InteractiveAITouchabar.app --args --demo
```

On a detected Touch Bar Mac, the bar is enabled by default for new installs; existing preferences are retained. Click **Show Touch Bar** in the menu bar panel to explicitly request the expanded bar, even without a running agent. The **Touch Bar** toggle disables the integration and restores the normal system bar. The demo cycles through Claude working, Codex working, and a Codex approval overriding the Claude pin. The characters blink when idle, hammer while working, shrug when an approval is pending, and celebrate when a run finishes. Reduced Motion is respected. These are sample sessions, not real usage.

Choose **Exit demo** to use live sessions. Keep the app bundle at a stable path, quit the previous version before rebuilding, and reopen it afterward. If the checkout is in a synced folder that adds unwanted bundle metadata, set `IAT_BUILD_DIR` to a local directory.

## Connect your agents

1. Open the app normally. In the menu bar panel, select **Connections** (shown automatically if no sessions exist).
2. Click **Connect…** for Codex or Claude Code. Review and confirm the user configuration change. Either agent can be configured independently.
3. For Codex, review and trust the hooks using `/hooks` or **Settings → Hooks** in the desktop app. Restart existing agent processes. Use a current Claude Code release; model-switch and interrupt events require newer versions (Interrupt is available from 2.1.335).
4. Click **Verify**, then send a new prompt in that agent. A fresh UserPromptSubmit event from the selected agent confirms setup; missing model or quota information does not fail verification.
5. When verified, the panel distinguishes a connected idle agent from an unconfigured one. Use **Refresh**, **Repair…**, or **Disconnect…** to manage integrations individually.

Claude usage metrics require the optional status line when the agent reports those fields. The setup helper only enables a previously unused status line or repairs its own. Existing custom status lines and unrelated hooks are preserved. On older agent releases without interrupt events, use the local pause-alert button if a cancelled request remains visible.

### Manual setup and troubleshooting

Run these from the checkout, or pass `--app /path/to/InteractiveAITouchabar.app` if you moved the built bundle.

```sh
./scripts/hooks.py install codex
./scripts/hooks.py install claude --claude-statusline
./scripts/hooks.py status all
```

`status` only reads configuration; it does not prove the hooks have run. The in-app verification step checks live events. If an app moved or an expected hook is missing, repair it. Setup honors `CODEX_HOME` and `CLAUDE_CONFIG_DIR` in its launch environment; if you set these only inside your terminal, use the manual commands with the same environment.

The installer can run `install all` and `uninstall all` for both supported agents. A malformed configuration is not overwritten and does not prevent the other integration from being configured. To disconnect either agent, use the corresponding UI action or:

```sh
./scripts/hooks.py uninstall codex
./scripts/hooks.py uninstall claude
```

### Upgrading from a version with Hermes

Hermes is no longer an integration. The app ignores former Hermes hook messages and skips its old saved sessions and pins while retaining valid Codex and Claude session data. Existing third-party Hermes configuration is not modified by this upgrade. If you previously enabled the old plugin, disable it with `hermes plugins disable interactive-ai-touchabar` and restart its gateway. If desired, use the installer from your previous checkout to uninstall that version's managed Hermes plugin; do not remove unrelated files or plugins.

## Daily workflow

- The menu bar follows the oldest pending approval, then a pinned session, then the most recently working session, then the most recent session. Pin or unpin using the session row.
- The expanded AI bar opens when the integration is enabled; it uses the app region when the placement-aware system API is available. Tap the tray mascot or use **Show Touch Bar** to reopen it. Hold the tray mascot or use **Open** to return to the agent. Where possible, a local Codex desktop thread opens directly; terminal actions focus the detected host application, not necessarily an exact tab.
- Approval alerts show the agent, project and available navigation destination. Opening the agent never approves or rejects a request. Interruption and subsequent lifecycle events clear the wait. Duplicate notices do not move a request to the back of the queue.
- Pause an alert with the bell-slash button in the menu bar. This is local only and does not resolve the agent's request. After 30 minutes without resolution, a waiting alert stops overriding a pin; the waiting session remains visible as paused. A new identifiable request can reactivate the alert.
- **Show during new activity** is optional. It reopens the AI bar on a new working or waiting phase. The menu bar remains usable when the Touch Bar bridge is unavailable.

## If the Touch Bar still shows system controls

1. Quit any earlier Interactive AI Touchbar instance (Settings menu → Quit), rebuild, and reopen the new bundle.
2. In System Settings → Keyboard → Touch Bar Settings, set **Touch Bar shows** to **App Controls** and enable **Show Control Strip**. If expanded, collapse the system Control Strip. Temporarily quit any competing Touch Bar customizer.
3. In the app choose **Try demo**, then **Show Touch Bar**. This deliberately does not depend on hooks or live sessions. You should see the demo mascot and sample data; **Next example** switches agent/state.
4. If nothing changes, run the following read-only diagnostic and share its output. It lists hardware/OS and available API selectors, not your agent data.

```sh
./dist/InteractiveAITouchabar.app/Contents/MacOS/InteractiveAITouchabar touchbar-diagnostics
```

Availability of private API symbols is not proof that the bar physically appeared. The app periodically reasserts tray presence and after screen wake, but does not force a modal open on every refresh. Use the menu to retry; disable the toggle to restore system controls.

## Metrics and supported apps

**Tokens left** refers to reported space in the current context window; approximate counts are marked with ≈. The menu shows the reported plan windows separately, each with its own reset time. The expanded Touch Bar shows the shortest currently reported plan window. **Session time** is elapsed time tracked by the app. Cumulative token counts are agent-reported totals (which can include repeated/cached context), not the context size or remaining quota. A dash or “Unavailable” means a value was not reported; there is no fabricated zero or reset time.

Terminal sessions, local Codex desktop threads and local sessions in the Claude desktop application's **Code** tab can emit the required hooks. Ordinary ChatGPT and Claude chat windows are not supported. Whether a metric is available depends on agent version, plan and the fields actually reported.

## Prototype limits and privacy

- Exact terminal-tab navigation and automatic permission decisions are deliberately out of scope. If a host application has closed, the app provides feedback and leaves the menu bar accessible.
- The optional global Touch Bar uses private macOS APIs and requires a Touch Bar Mac for physical verification. macOS changes may break this bridge; the menu bar works independently.
- Only local session metadata is stored (project folder basename, model, phase, timestamps, session ID, host app, usage counters and the latest event/prompt timestamps). No prompt text or API credentials are stored or transmitted. Claude's fallback inspects a bounded local transcript tail for the model ID; Codex reads a bounded local rollout tail for usage records.
- The app writes to `~/Library/Application Support/InteractiveAITouchabar`; the setup helper edits the two agent user hook configuration files only after confirmation.

Run `./scripts/test.sh` on macOS for hook installer and Swift session tests. Use `dist/InteractiveAITouchabar.app/Contents/MacOS/InteractiveAITouchabar status` to inspect local session metadata. Test startup, demo while no agent is running, toggle off/on, menu retry, sleep/wake, tap, hold, approval handoff and Reduced Motion on a physical Touch Bar Mac before relying on the bridge.

The Touch Bar bridge and animated characters adapt the MIT-licensed [touchbar-claude](https://github.com/nokzon/touchbar-claude) by Janelle Tan. See [NOTICE](NOTICE) for attribution.
