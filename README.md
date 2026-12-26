# UltraTerm Computer Use

Let AI agents click, type and scroll in Mac apps while you keep using your mouse and keyboard.

**By default it never moves your pointer, takes keyboard focus or brings a window forward. With its skill, sessions that never touch the desktop load 98% less context than with MCP.**

[Website](https://paretocybernetics.com/projects/ultraterm-computer-use/) · [Benchmarks](docs/context-cost.md) · [Guide](docs/guide.md) · [Releases](https://github.com/michael-berardi/ultraterm-computer-use/releases) · [Changelog](CHANGELOG.md)

<img src="plugins/ultraterm-computer-use/assets/ultraterm-computer-use.svg" alt="UltraTerm Computer Use icon" width="120">

## Why Computer Use

Some work only happens in desktop apps, where a coding agent normally cannot follow. This lets it see a window, click, type and scroll there.

The same tool, loaded two ways:

| What the agent loads | Skill and CLI | MCP server | Saving |
| --- | ---: | ---: | ---: |
| Session without desktop work | 326 bytes | 15,038 bytes | 98% |
| Task using three tools | 10,540 bytes | 15,038 bytes | 30% |

Measured on version 0.10.2 with the 11 macOS tools. [Method and breakdown](docs/context-cost.md).

Native Clack macOS runtime vs the prior Swift app (stock defaults, Activity Monitor, median CLI wall time):

| Operation | Swift app (0.11) | Clack native (0.13) | Speedup |
| --- | ---: | ---: | ---: |
| `list_apps` | 232.1 ms | 5.3 ms | 44× |
| `get_app_state` (no screenshot) | 1,058.0 ms | 25.2 ms | 42× |
| `get_app_state` (1440px PNG) | 1,069.0 ms | 39.8 ms | 27× |
| `query` (`--role button --limit 5`) | 55.5 ms | 10.3 ms | 5.4× |
| `doctor --status-only` | 44.8 ms | 4.6 ms | 9.8× |

## Install

**macOS 14 or newer**, with Python 3.8 or newer and an administrator account. The installer checks the signature and Apple's notarization:

```bash
curl -fsSLo /tmp/install-utcu.sh \
  https://github.com/michael-berardi/ultraterm-computer-use/releases/latest/download/install-ultraterm-computer-use.sh
bash /tmp/install-utcu.sh
```

**Linux:**

```bash
curl -fsSL https://github.com/michael-berardi/ultraterm-computer-use/releases/latest/download/install.sh | sh
```

**Windows, in PowerShell:**

```powershell
irm https://github.com/michael-berardi/ultraterm-computer-use/releases/latest/download/install.ps1 | iex
```

[Requirements and other ways to install](docs/guide.md#install)

## First use

On a Mac, approve Accessibility and Screen Recording once, then open a document in TextEdit:

```bash
ultraterm-computer-use doctor
ultraterm-computer-use list_apps
ultraterm-computer-use get_app_state --app TextEdit
```

The last command returns the window's buttons and fields, each with a number the agent can act on. Linux and Windows use `list-apps` and `snapshot`. [All commands](docs/cli.md)

## What you can do

- Teach your agent the commands with [the skill](skills/ultraterm-computer-use/references/installation.md).
- Connect agents that cannot run a shell through the [MCP server](docs/guide.md#optional-mcp-server).
- Refuse actions based on an outdated view by sending the window's state ID.
- Read a text field back after setting it, except password fields on a Mac.
- Keep passwords in password fields away from the agent.

## Limits

- Background work on a Mac has bounds: a minimized window cannot be read, and posted drags cannot move windows. See [background operation](docs/background-operation.md).
- Linux and Windows have tighter limits, and a Linux screenshot can include covering windows.
- It works in your real desktop session. Have your agent ask before it sends, buys, deletes or uploads, and keep it away from password managers. [Security](SECURITY.md)

## Privacy

- No telemetry, analytics or crash reports. Desktop control works offline.
- Screenshots and text go to your agent, which may send them to its model provider.
- In a terminal, at most one anonymous update check a day. `ULTRATERM_COMPUTER_USE_NO_UPDATE_CHECK=1` turns it off.
- [PRIVACY.md](./PRIVACY.md) lists every file and how to delete it.

## License

[MIT](LICENSE). It began as a copy of [open-codex-computer-use](https://github.com/iFurySt/open-codex-computer-use); see [third-party notices](THIRD_PARTY_NOTICES.md).

Part of [Pareto Cybernetics](https://paretocybernetics.com/projects/ultraterm-computer-use/).
