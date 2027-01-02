# Changelog

## 0.13.5

- Rebuilt and verified the macOS app and the macOS, Linux and Windows command lines on Clack 0.12.0. Building from source now asks for Clack 0.12.0 or newer.

## 0.13.4

- Rebuilt and verified the macOS app and the macOS, Linux and Windows command lines on Clack 0.11.0. Building from source now asks for Clack 0.11.0 or newer.

## 0.13.3

- Rebuilt and verified the macOS app and the macOS, Linux and Windows command lines on Clack 0.10.13 (fixing borrowed-view use-after-free in `splitn`/`rsplitn` and view-returning calls). Building from source now asks for Clack 0.10.13 or newer.

## 0.13.2

- Rebuilt and verified the macOS app and the macOS, Linux and Windows command lines on Clack 0.10.12. Building from source now asks for Clack 0.10.12 or newer.

## 0.13.1

- Rebuilt and verified the macOS app and the macOS, Linux and Windows command lines on Clack 0.10.11. Building from source now asks for Clack 0.10.11 or newer.

## 0.13.0

**Native Clack macOS runtime, red-phosphor app icon, and fixed Screen Recording permission checks.**

- **Clack macOS runtime**: the macOS app and CLI now run directly in Clack with a compiled Objective-C/C Accessibility, SkyLight, and ScreenCaptureKit platform layer (845 KB arm64 / 1.8 MB universal vs 8.63 MB Swift). Parallel Mach-IPC AX row walking, parallel BFS query frontiers, parallel screenshot capture, single-roundtrip Unix socket proxying, and P-core QoS (`NSActivityLatencyCritical`) cut `list_apps` from 232 ms to 5.3 ms (44× faster), `get_app_state` from 1,058 ms to 25.2 ms (42× faster), and `get_app_state` with a 1440px screenshot from 1,069 ms to 39.8 ms (27× faster).
- **Screen Recording permission fix**: `doctor` (including `--status-only`) and bare app launches now always query permissions through the LaunchServices-launched signed `.app` agent instead of falling back to the calling terminal process, automatically refresh stale per-process TCC caches when Screen Recording is newly enabled, return a JSON boolean for `allGranted`, guard ScreenCaptureKit with `CGPreflightScreenCaptureAccess()`, and never prompt to re-enable already-granted permissions.
- **App icon**: replaced the app, `.icns`, and plugin SVG icons with a unified red-phosphor cursor-in-frame design generated from `scripts/render-icon.cl`, with dedicated 16px, 32px, and 64px crisp renders.

## 0.12.0

**No Node.js or npm anywhere.** The command line, client installers, settings, update check and release packaging are now Clack or shell; the Swift (macOS) and Go (Linux, Windows) runtimes are unchanged.

**Breaking**

- The npm package is gone. Linux and Windows releases are archives (`ultraterm-computer-use-<version>-<os>-<arch>.tar.gz` or `.zip`) installed by `install.sh` / `install.ps1`; macOS uses the signed package.
- `js`, `repl` and the JavaScript MCP adapter are removed. Run a JSON array of calls in one session with `call --calls` / `--calls-file` (alias `batch`).
- `install.sh --npm` is removed.
- An npm global install cannot update itself to this version: `npm uninstall -g ultraterm-computer-use`, then run the installer. `install.sh` / `install.ps1` installs update as before; their downloaded Node is removed.

**Changed**

- Linux and Windows installs need no runtime. `update`, `--auto`, `--skip` and `--rollback` work as before; downloads use the system `curl`.
- The rollback copy is removed 7 days after an update.
- The signed macOS app carries the command line (`Contents/Helpers/ultraterm-computer-use-cli`), so `config` and the `install-*` commands now work there.
- Client installers keep the key order of your JSON config files.
- `capabilities --json` is schema 2 (`runtime.cli`, `runtime.native`).
- Live smoke scripts are Python (`scripts/tests/*_smoke.py`).

## 0.11.0

- **Update notice.** In a terminal, the CLI mentions a newer stable release on stderr after a command, at most once a day per version. The check is one anonymous GET of the public latest-release record, at most daily, in a detached background process, so no command waits for it. There is no check outside a terminal, in CI, under agent hosts, with `--json` or after `mcp`, and none with `ULTRATERM_COMPUTER_USE_NO_UPDATE_CHECK=1` or `config set updates.check false`.
- **`update` command.** Shows current → new and the release notes, asks in a terminal, and updates the way the tool was installed: `install.sh`/`install.ps1` copies run that release's installer, npm copies run `npm install --global` on the downloaded tarball, and the signed macOS app runs that release's signed-package installer. Each downloaded file is checked against the release `SHA256SUMS` before it runs. Also `--check` (exit 0, 10 or 1), `--skip`, `--auto on|off|status` and `--rollback`.
- **Automatic updates, off by default.** With `--auto on`, the background check installs new releases at low priority and logs to one file kept under 256 KB. A failed install keeps the current version, records the cause and brings the notice back. The signed macOS app does not offer it, because its installer needs an administrator password.
- `install.sh` keeps the release it replaced as one rollback copy; the new version removes it after its first successful run, or 7 days later.
- The macOS command shim passes `update` to the CLI instead of opening the app, and `uninstall` also removes the update cache folder.
- Screenshots and recordings written with `--media-dir`, `preview` or `record` now use owner-only directories (0700) and files (0600). Fixture state files use the same permissions.
- The macOS app-agent log is replaced once it passes 1 MiB and Locked Use guardian logs are pruned after 7 days; both remain owner-only.
- The Linux, Windows and npm installers and the release tooling set `DO_NOT_TRACK=1` and keep npm's update notifier, funding and audit messages off.
- New `PRIVACY.md` documents what goes over the network (the update check, installs and updates), what stays on your computer, how long each local file is kept and how to delete it. The README Privacy section is a short summary linking to it.
- A test rejects telemetry, analytics and crash-reporting packages or endpoints in shipped sources. No telemetry was present or added.
- Locked Use verifier scratch folders are pruned at build start and on exit, so repeated builds do not leave diagnostic debris.
- Details: [docs/updates.md](docs/updates.md) and [PRIVACY.md](PRIVACY.md).

## 0.10.3

- Linux and Windows reject out-of-range numeric element indexes instead of converting them to a different integer. Positive integer limits also reject floating-point overflow at the native integer boundary. Valid argument formats are unchanged.
- Reuse numeric validation helpers and remove redundant float-forwarding wrappers.
- Clarify platform-specific installation, Linux runtime prerequisites, and the agent host's role in handling returned data. Move detailed command reference to `docs/cli.md`.

## 0.10.2

Fixes found in review of 0.10.0 and 0.10.1.

- **Locked Use installs from a release build.** The installer is a bare binary with no bundle of its own, so it still compared the staged app against the placeholder identifier and refused every release app. The publisher's bundle identifier is now stamped into the build as one value that the app, the CLI and the installer all link, and the app, the installer and the identity check read that value instead of each process's own Info.plist. A release identifier that ends in `.dev` is no longer cut short, and the signing-identity check pins that identifier again.
- **`--media-dir` never loses a result.** The folder is created and checked before the first call runs; an unusable one is a usage error (exit 2) with nothing executed. If a write fails after the action ran, the result and its new `state_id` are kept with an `image not saved: <reason>` line.
- **Relative paths resolve after parsing.** `--args-file`, `--calls-file` and `--media-dir` are made absolute from the tokens the parser took as their values, so a tool flag whose value looks like one of those options (typed text `--media-dir`) is no longer misread or rewritten.
- **A hung agent no longer hangs the CLI.** Proxied commands wait at most 120 s per call plus the `--sleep` pauses; then they exit 1 with `agent did not answer within N s`.
- **Agent socket.** Created owner-only by `bind` itself (no window before a later `chmod`), and a connection from another user is refused.
- **Tests.** A temporary `.app` with a non-placeholder identifier and the variant key through the real validity check, the installer's client check, the stamped value compiled with the build flags, and tests for each fix above.

## 0.10.1

Fixes 0.10.0, where separate one-shot `call` invocations did not share state in a released build (`click --state-id <id>` after `get_app_state` failed with `stale_state`).

- **Cause.** The source compared the running app bundle's identifier with a built-in placeholder. A released app is stamped with the publisher's own identifier at build time, so the installed app was never recognised: the CLI judged "no app available" and ran every command in its own process instead of through the app agent that holds the shared state. The Locked Use signing-identity check had the same comparison.
- **Fix.** The canonical identifier now comes from the running bundle's own Info.plist (an UltraTerm Computer Use bundle, release or `.dev`); the placeholder remains the default for source and test runs.
- **Tests.** Contract tests that every automation invocation (flag syntax, `call`, `--calls`, `query`, `doctor`) takes the proxy decision, that the release identifier follows the bundle, and that two CLI requests through one agent service share a `state_id`. `scripts/tests/macos_cli_path_smoke.py` now also asserts cross-invocation state on the observation fixture when `ULTRATERM_COMPUTER_USE_LIVE_SMOKE=1`.

## 0.10.0

The skill and the CLI are now the documented way to drive Computer Use. The MCP server stays as an optional command (`ultraterm-computer-use mcp`). Changes below are in the macOS runtime; the Linux and Windows `call` is unchanged.

**Changed behaviour**

- `call` prints plain text by default: the tool's text result, with `image: <path>` for screenshots saved by `--media-dir` (a screenshot without `--media-dir` is noted, never printed as base64). `--json` prints the full result envelope exactly as before. Scripts that parse the old default output need `--json`.
- Failed calls print `error[code] (phase): message`, a `hint:` and `candidates:` on stderr. Exit statuses are unchanged (0, 1, 2, 3, 4, 5, 6, 7).
- Usage errors print one line and a pointer to `help <command>` instead of the whole help text.
- The Codex plugin no longer registers an MCP server by default. It ships the skill instead; the JavaScript adapter entry moved to `plugins/ultraterm-computer-use/optional/mcp.json`, with the line to add to opt in in the plugin's `README.md`.

**New**

- Every tool is a CLI command with flags generated from its schema: `ultraterm-computer-use click --app TextEdit --element-index 3 --state-id <id>`, with or without `call`. `--args` and `--args-file` still work, and flags win over `--args`.
- `help <tool>` and `<tool> --help` print the tool's flags, types, enums and descriptions from the same schema the MCP server lists. `tools` lists one short line per tool.
- `--media-dir <dir>` for `call`, as `inspect` already had.
- Separate `call` invocations now share state. Before, each one started with an empty service, so a `state_id` or an element index from one `call` was always refused by the next (`stale_state`). The Computer Use app now keeps one service for its one-shot `call` requests; the state is replaced when the app is captured again and dropped after 10 minutes idle. `query` indexes work across calls too.
- Contract tests for the above, none needing a desktop.

**Measured context cost** ([`docs/context-cost.md`](./docs/context-cost.md)): the MCP `tools/list` and instructions are 15,038 bytes loaded into every session that has the server; the skill's always-loaded description is 326 bytes, and its body (6.3 KB) loads only when it is used.

## 0.9.1

Two macOS fixes, both found while recording a real demo against TextEdit.

- `set_value`, `click` and other element actions were refused on a text view with "element no longer has the identity the snapshot showed". The text view lists a description attribute and then fails every read of it, and the identity check treated that failure as "cannot be checked". A failed read of an optional naming attribute now counts as absent. The role must still be readable, and an answer that says the app or element is gone is still a refusal.
- On a busy machine a single accessibility read could time out and `get_app_state` reported the app as hidden or minimized. Background reads no longer activate the app to recover, so nothing retried. The window lookup is now read again up to three times over about 0.75 seconds before it gives up, and the message says the app may not have answered in time.

## 0.9.0

The commands and checks that were previously kept in a separate edition are now part of the open-source project, with no licence check, update service or telemetry. They are macOS features except where noted.

- `preview` and `record` commands for bounded window capture. They need Screen Recording permission and write only to the path you give.
- `targets`, `tools` and `inspect` commands, and `doctor --status-only`.
- Structured `error` objects on error results, stable exit statuses, and schema checks for `call` that run before any step of a sequence.
- `--media-dir` for `inspect`, which writes screenshots to files.
- A buffered channel for the app-agent socket.
- Stricter `click` argument checks (`mouse_button`, `click_count`, booleans).
- `pid:<pid>` app targets and a stricter password-manager safety check.
- A visit budget for the accessibility tree walk, and fewer redundant cursor observation writes.
- `grave`, `backquote` and `backtick` key names.
- Contract tests for the above.

## 0.8.1

Fixed: on macOS, `doctor` printed nine lines about Locked Use, a feature this build does not bundle, ending with an instruction to enable it. `doctor` now prints the Locked Use report only when the build bundles it or it is installed. `locked-use status` is unchanged.

## 0.8.0

This release brings in the upstream project's work through 2026-11-13 and adds our own changes. The main change is that the runtime now works in the background by default. See `docs/background-operation.md` and `docs/state-id.md`.

**Changed behaviour**

- macOS: a hidden app, a minimized window, or an app with no open window is no longer brought forward. When its window cannot be read where it is, `get_app_state` fails with `The app has no window that can be read in the background` and changes nothing. Set `ULTRATERM_COMPUTER_USE_ALLOW_FOREGROUND=1` to get the old recovery.
- Linux: coordinate clicks, `drag`, `click_method=global`, and keys or `scroll` for a window that is not active are refused unless `ULTRATERM_COMPUTER_USE_ALLOW_GLOBAL_POINTER_FALLBACKS=1` is set. Before, `auto` fell back to mouse synthesis.
- `call --calls` waits 0.2 seconds between successful steps. It was 1 second. `--sleep` still sets it.
- The visual cursor move takes at most 0.18 seconds by default. It was about 1.43 seconds per click.
- Locked Use components are bundled only when the build sets `ULTRATERM_COMPUTER_USE_INCLUDE_LOCKED_USE=1`.

**Background by default**

- macOS never activates an app, raises or unminimizes a window, or unhides an app unless `ULTRATERM_COMPUTER_USE_ALLOW_FOREGROUND=1`. This covers snapshot recovery, the accessibility click fallback, the `Raise` secondary action, and launching an app (it is launched without activation).
- The real pointer is still behind `ULTRATERM_COMPUTER_USE_ALLOW_GLOBAL_POINTER_FALLBACKS=1`.
- The visual cursor is a drawn overlay, never the real pointer. `ULTRATERM_COMPUTER_USE_VISUAL_CURSOR=0` turns it off.

**Stale-state protection**

- Every state and every action result carries a `state_id`, on macOS, Linux and Windows.
- `click`, `perform_secondary_action`, `scroll`, `drag`, `type_text`, `press_key` and `set_value` take an optional `state_id`. On macOS `select_text` takes it too.
- If the app was captured again since, the action is refused with `stale_state` before anything is sent.

**Reliability fixes**

- An uncertain click is not retried another way.
- The mouse button is released if a drag or click fails partway.
- `set_value` reads the value back and reports a mismatch. A disabled control is not pressed.
- The element is checked against its recorded identity before the runtime acts on it.
- Password field values are never returned on any platform.

**Tools and observation**

- macOS adds `query` and `select_text`.
- `get_app_state` takes `include_ax` and `include_screenshot` on all three platforms.
- A sheet can be the root of the snapshot.
- Covered windows and windows on other Spaces can be read, through occlusion keep-alive and hardware window capture.
- Accessibility attributes are read in batches.
- Screenshot format and size are set with the `config` command. JPG and WebP are available.
- JavaScript mode: `js`, `repl` and `capabilities`.

**Speed**

- The visual cursor move is bounded to 0.18 seconds (`ULTRATERM_COMPUTER_USE_VISUAL_CURSOR_MOVE_DURATION` sets it in seconds, 0 to 2).
- The idle cursor animation runs at 20 Hz instead of 60 Hz.
- The sequence gap is 0.2 seconds.

**Linux**

- A click on a field with no click action focuses it through accessibility.
- A plain Return on a focused GTK 3 text field runs its activate action. The activate action of a GTK 3 text field is not treated as a click.
- `type_text` inserts at the caret in the focused editable field only. Whitespace is kept as written.
- A read-only field is refused by `set_value`.
- An unknown key modifier is rejected. Locked modifiers are always released.
- The MCP server no longer loops forever on a malformed line.
- Session discovery does not copy the accessibility bus address from other processes, so a sandbox socket is not picked up.

**Windows**

- The MCP server no longer loops forever on a malformed line.
- `type_text` sends the literal text.
- The standard output and standard error of the PowerShell bridge are kept apart.
- `press_key` describes what it does accurately: window messages, no key combinations unless `key_method=global`.
- Covered windows are captured with `PrintWindow`.
- A hung window fails fast before anything is sent. An elevated app is refused.
- UWP and secondary windows are resolved to the right window.
- The bridge starts without a console window flash.
- An element that changed, or cannot be matched to one element, is refused.

**Packaging and docs**

- npm package metadata is stamped with the real repository at release.
- The docs check fails on non-English text, dead paths and workflow mentions.
- The CI script runs every suite: docs and hygiene checks, script syntax checks, Linux Python tests, Go tests for both runtimes, Node tests, and on macOS `swift build` and `swift test`.
- `THIRD_PARTY_NOTICES.md` includes the libwebp notice. WebP encoding links libwebp 1.6.0.
- New pages: `docs/background-operation.md` and `docs/state-id.md`.

**Tested**

- macOS: unit tests and the fixture smoke suites, on macOS 27.
- Linux: unit tests, and the GTK 3 and AT-SPI smoke test in an Ubuntu 24.04 container under Xvfb.
- Windows: Go unit tests only. The Windows runtime was not run on a Windows machine.

## 0.7.3

Fixed: the Windows installer (`install.ps1`) read the user Path with entries such as `%USERPROFILE%\AppData\Local\Microsoft\WindowsApps` already expanded and wrote it back as a plain string, so those entries were permanently hard-coded and the value lost its expandable type. It now reads the raw value from `HKCU\Environment`, treats the bin folder as present when an entry matches it literally or after expansion, and writes the Path back with its existing registry type (expandable when it did not exist). The Windows installer was tested under PowerShell 7 on Linux and not yet on a Windows machine.

## 0.7.2

Fixed: README: real owner in install, badge and clone links; neutrality test allows the repo's own URL.

## 0.7.1

Fixed: an `install.sh`, `install.ps1` or `install-ultraterm-computer-use.sh` fetched from the main branch (an unstamped source copy) downloaded its tarball and checksums from a placeholder GitHub account that anyone could register. These scripts now refuse to run unless they are the stamped copies attached to a GitHub release (`UTCU_RELEASE_BASE` still works for tests); the stamp cannot rewrite the guard. Also fixed: `install.sh` could nest a new release inside an existing release folder with the same name (it now creates a unique folder), and under `curl | sh` the macOS message now prints the correct `sh -s -- --npm` command. The signed release build now finishes with `finalize-release.sh --require-all` once the npm tarball exists, so a partial `SHA256SUMS` cannot be uploaded. The Windows installer was tested under PowerShell 7 on Linux and not yet on a Windows machine.

## 0.7.0

Added one-step release installers: `scripts/install.sh` for Linux (on macOS it points at the signed .pkg and offers the npm route with `--npm`) and `scripts/install.ps1` for Windows. Both verify the release tarball's SHA-256, use Node 18+ from the system or fetch the official Node 22 LTS into the tool's own folder, install under one home folder, write a command shim, and finish with the CLI version check. Release packaging now ships `install.sh` and `install.ps1` as assets covered by `SHA256SUMS`. Added `scripts/test-install.sh` covering local, Linux container, and PowerShell 7 runs.

The release scripts stamp the real GitHub owner/repo into the installers (`scripts/stamp-installers.sh`) and one final step (`scripts/finalize-release.sh`) writes a single combined `SHA256SUMS` and manifest covering the .pkg, .zip, .tgz and installers, in either build order. The Windows installer runs `npm.cmd` (not the policy-blocked `npm.ps1`), uses a `%~dp0`-relative or OEM-encoded `.cmd` shim, never overwrites a command it did not write, keeps the live release when re-run, and both installers always run the absolute `node`. The Windows installer was tested under PowerShell 7 on Linux and not yet on a Windows machine.

## 0.6.1

The published 0.6.0 release had no assets. This release restores signed assets using the existing shipped app identity, preserving macOS permissions and update compatibility. Release identity is supplied through environment configuration rather than embedded in shipped files.
