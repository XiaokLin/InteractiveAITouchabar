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

On a detected Touch Bar Mac, the bar is enabled by default for new installs; existing enable/disable preferences are retained. v0.7.0 selects Full width once on upgrade; any presentation choice you make afterward is saved. Click **Show** in the menu bar panel to explicitly request the expanded bar, even without a running agent. The **Touch Bar** toggle disables the integration and restores the normal system bar. The demo cycles through editing, terminal work, an approval, thinking, reading, browser activity, resume, completion and errors. The two GPT mascots walk along their lane while idle; task-specific props appear during activity. Reduced Motion is respected. These are sample sessions, not real usage.

Choose **Exit demo** to use live sessions. Keep the app bundle at a stable path, quit the previous version before rebuilding, and reopen it afterward. If the checkout is in a synced folder that adds unwanted bundle metadata, set `IAT_BUILD_DIR` to a local directory.

## Codex mascots

Choose **right-click menu → Codex mascot → Pixel GPT or Naiwa (奶蛙)**. Both are included, no install command or network request required. Pixel GPT is an original hand-drawn 24×24 sprite with white hair and lavender horns, made for the Touch Bar. [Naiwa](https://github.com/sandytruant/codex-pet-naiwa) is bundled as a compact atlas with its MIT license in Assets/Pets. Claude keeps the existing orange mascot. Prior preferences for Longniang or GPT-chan migrate to Pixel GPT; old locally downloaded assets are left untouched.

Activity animations are independently drawn, inspired by [MyClawd](https://github.com/CodeChrisB/MyClawd): a scrolling browser for recognized browser/web tools, a typing terminal for shell commands, document and reading props, a play symbol for a reported session resume (five seconds), a red error screen for reported failures, and a pause symbol for interruptions. Waiting, completion and taps have their own reactions. A killed process that emits no failure hook cannot be reliably distinguished from an idle/disconnected session. Reduced Motion freezes animation. No MyClawd assets or code are bundled.

## Stable installation (optional)

Quit the running app, then run `./scripts/install-app.sh` to build into `~/Applications/InteractiveAITouchabar.app` and launch it. No sudo or automatic hook edits. If you move from the `dist/` build, use **Connections → Repair…** for both agents so hooks point at the new bundle. In the gear menu, **Launch at login** uses macOS Login Items; enable it only if desired. macOS may require approval in System Settings. To uninstall, disable launch at login, disconnect each agent and quit the app before deleting the installed bundle.

## Connect your agents

1. Open the app normally. In the menu bar panel, select **Connections** (shown automatically if no sessions exist).
2. Click **Connect…** for Codex or Claude Code. Review and confirm the user configuration change. Either agent can be configured independently.
3. For Codex, review and trust the hooks using `/hooks` or **Settings → Hooks** in the desktop app. Restart existing agent processes. Use a current Claude Code release; model-switch and interrupt events require newer versions (Interrupt is available from 2.1.335).
4. Upgrading from v0.4.x? **Repair…** adds the new PreToolUse event, necessary for tool-specific animations. Review/trust the updated Codex hooks and restart each agent.
5. Click **Verify**, then send a new prompt in that agent. A fresh UserPromptSubmit event from the selected agent confirms setup; missing model or quota information does not fail verification.
6. When verified, the panel distinguishes a connected idle agent from an unconfigured one. Use **Refresh**, **Repair…**, or **Disconnect…** to manage integrations individually.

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

- **Left-click** the menu bar icon to open the dashboard. **Right-click**, two-finger click, or Control-click it for the standard macOS menu with Show/Hide Touch Bar, presentation options, demo, launch at login and Quit.

- The single **Activity + Usage** bar shows the focused agent: logo, moving mascot, actual model and phase, last reported reasoning effort, context remaining, two quota windows and elapsed session time. Green is healthy, amber is at or below 30%, red is at or below your low-quota threshold; stale or expired data is gray and never assumed replenished. There are no Open, Minimal or mode buttons.
- **Logo:** tap to open or close the dashboard. **Context, limits, session time:** tap the corresponding native button to open the main dashboard. **Mascot:** tap to react and return to the session. Every region is an independent native AppKit button; no invisible gesture overlays or mandatory hold/double-tap gestures.
- Full-width mode requests the available modal Touch Bar space and uses wider, compressible button widths; the other presentation routes use narrower widths. The pet lane receives about 40% of the preferred full-width control budget, with compact context and quota indicators. The app attempts to suppress the system-generated close box using a runtime-checked private API, but macOS may still display it. Use **Hide Touch Bar** in the right-click menu to restore system controls.
- **Model:** tap the model name to expand a native Touch Bar model list, then choose an effort. Tap **Effort** to choose effort for the current model directly. Back returns to the main bar. Codex reads its local `models_cache.json` on entry, including each model's advertised effort levels. If unavailable, the current model and guide choices are shown; use the native picker for authoritative availability. Claude uses moving Fable/Opus/Sonnet/Haiku aliases and the observed current model, with guide effort choices; new families or changed capability schemas may need an update.
- **Applying a selection:** a running agent does not expose a shared, supported external switch command. Codex copies `/model` so you can paste it into your active agent and choose the displayed model/effort in its native picker; Claude copies `/model <alias>` and offers a separate **Copy /effort <level>** button (or just `/effort <level>` from the effort tile). Claude commands can also update future defaults; use its native picker when you want a session-only selection. No desktop window opens automatically; no keys are injected and no settings are rewritten. The main bar reflects only model/effort reported by hooks or the latest Codex turn record; unknown effort is shown as —. Demo selections never write to the clipboard.

- Other sessions are still available in the menu bar dashboard. The focused session's provider limits appear there; the other provider's last report is retained locally.
- The focused session follows the oldest pending request, then a pin, then the most recently working session, then the most recent unacknowledged session. Seen completed sessions move behind active/pending sessions; explicit pins still work.
- Approval and question alerts never approve or reject the request. Resolve it in the agent. Local pause only suppresses alerts; stale waits stop overriding a pin after 30 min. Tool start events and unrelated identifiable completions cannot clear a pending request.
- **Show during new activity** is optional. The menu bar remains usable when the Touch Bar bridge is unavailable.

## If the Touch Bar still shows system controls

1. Quit any earlier Interactive AI Touchbar instance (Settings menu → Quit or Activity Monitor → Quit), rebuild, and reopen the new bundle. The app opens its menu panel only when requested; click the status icon to access it.
2. In System Settings → Keyboard → Touch Bar Settings, set **Touch Bar shows** to **App Controls** and enable **Show Control Strip**. If expanded, collapse the system Control Strip. Temporarily quit any competing Touch Bar customizer.
3. Click **Test** in the panel footer. The default is **Full width (hides Control Strip)**; if that does not appear, try **Tray (placement API)** or **Direct (no tray)**, which uses the modal API without a tray identifier. Look for the native button **AI Touch Bar test — tap me** and tap it. Confirmation in the panel means the button sent an actual physical test action.
4. If the display remains unchanged, right-click the icon and try the other **Touch Bar Presentation** methods, including the previous presentation route (marked in the menu if saved). The native tray button is intentionally simple; the expanded AI display retains its animations. A request alone does not verify physical rendering.
5. If none of the global methods work, right-click the icon and choose **Check Physical Touch Bar…**. Keep the resulting window focused (a Dock icon may temporarily appear). This uses only the public foreground AppKit responder API; the app temporarily disables its own global bridge. Tap **Native Touch Bar — tap me** on the hardware if it appears. If this works but global mode does not, the private background presentation path is the issue. Close the window to resume normal operation.
6. Some Tahoe installations have Control Strip issues; after quitting the app, a one-time `killall ControlStrip` (no sudo) can restart the per-user Control Strip process. It may briefly disappear. Reopen the app and try again. Do not automatically kill system services on launch.
7. If no method works, run the following read-only diagnostic and share its output. It lists hardware/OS and available API selectors, not your agent data.

```sh
./dist/InteractiveAITouchabar.app/Contents/MacOS/InteractiveAITouchabar touchbar-diagnostics
```

Availability of private API symbols is not proof that the bar physically appeared. Native tile presses emit a non-sensitive Console log entry containing only the tile name, to distinguish a responder failure from a panel-opening issue. The app periodically reasserts tray presence and after screen wake, but does not force a modal open on every refresh. Use the menu to retry a different method; disable the toggle to restore system controls. The direct method does not require the tray registration to succeed. The system close control is not suppressed.

## Metrics and supported apps

**Tokens left** refers to reported space in the current context window; approximate counts are marked with ≈. **Session time** is elapsed time tracked by the app. Cumulative token counts remain available in the local status output, not the default display.

The last observed quota for each provider is cached independently of sessions and retained when those sessions expire. The app does a bounded local scan of recent Codex rollout records every five minutes or on **Refresh**, taking the timestamp from the actual report rather than the scan time. Claude uses the optional status line only; when no Claude status-line event arrives, its last report is retained and visibly marked stale. Reports older than 15 minutes or whose reset has passed are marked stale. No credentials or network calls are used. This is the last locally observed provider report, not a verified identity across multiple sign-ins or profiles. It is not a promise of live quota while Claude is closed.

Terminal sessions, local Codex desktop threads and local sessions in the Claude desktop application's **Code** tab can emit the required hooks. Ordinary ChatGPT and Claude chat windows are not supported. Whether a metric is available depends on agent version, plan and the fields actually reported.

## Prototype limits and privacy

- Exact terminal-tab navigation and automatic permission decisions are deliberately out of scope. If a host application has closed, the app provides feedback and leaves the menu bar accessible.
- The optional global Touch Bar uses private macOS APIs and requires a Touch Bar Mac for physical verification. macOS changes may break this bridge; the menu bar works independently.
- Only local session metadata is stored (project folder basename, model, phase, coarse activity category, timestamps, session ID, host app, usage counters, provider quota observations and the latest event/prompt timestamps). No prompt text or API credentials are stored or transmitted. Claude's fallback inspects a bounded local transcript tail for the model ID; Codex reads a bounded local rollout tail for usage records.
- The app writes to `~/Library/Application Support/InteractiveAITouchabar`; the setup helper edits the two agent user hook configuration files only after confirmation.

Run `./scripts/test.sh` on macOS for hook installer and Swift session tests. Use `dist/InteractiveAITouchabar.app/Contents/MacOS/InteractiveAITouchabar status` to inspect local session metadata. Test startup, demo while no agent is running, tap the logo, mascot, model, context, both limits and session time, toggle off/on, menu retry, sleep/wake, approval handoff and Reduced Motion on a physical Touch Bar Mac before relying on the bridge.

The Touch Bar bridge and animated characters adapt the MIT-licensed [touchbar-claude](https://github.com/nokzon/touchbar-claude) by Janelle Tan. See [NOTICE](NOTICE) for attribution.
