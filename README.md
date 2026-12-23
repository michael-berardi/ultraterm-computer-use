# UltraTerm Computer Use

<img src="plugins/ultraterm-computer-use/assets/ultraterm-computer-use.svg" alt="UltraTerm Computer Use icon" width="120">

UltraTerm Computer Use lets an AI agent use the apps on your computer: see a window, click, type and scroll.

[Website](https://paretocybernetics.com/projects/ultraterm-computer-use/) · [Guide](docs/guide.md) · [Commands](docs/cli.md) · [Releases](https://github.com/michael-berardi/ultraterm-computer-use/releases) · [Changelog](CHANGELOG.md)

Some work only happens in desktop apps, where a coding agent normally cannot follow. This gives it eyes and hands there.

On a Mac, the agent works in the background, so you can keep using your mouse and keyboard. It works on Linux and Windows too, with [some limits](docs/background-operation.md).

## Install

**macOS 14 or newer**, with Python 3.8 or newer and an administrator account. This installs the app after checking its signature and Apple's approval:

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

On a Mac, this opens the two permissions you need to approve, Accessibility and Screen Recording:

```bash
ultraterm-computer-use doctor
```

Then open a document in TextEdit and look at it. The result gives the buttons and fields it finds a number:

```bash
ultraterm-computer-use list_apps
ultraterm-computer-use get_app_state --app TextEdit
```

On Linux and Windows the commands are called `list-apps` and `snapshot`. [All commands](docs/cli.md)

## Use it with your agent

Add [the skill](skills/ultraterm-computer-use/references/installation.md) to your agent. It teaches the agent the commands and takes up very little of its memory. If your agent cannot run commands but supports MCP, a common way to connect tools, [use that](docs/guide.md#optional-mcp-server) instead.

## How it avoids mistakes

- Each look at a window has an ID. When the agent sends it along, an action based on an older look is refused.
- On Linux, a screenshot can include windows that cover the one you asked for.
- When it sets the text of a field, it reads the field back to check it, except for passwords on a Mac.
- Passwords in password fields are never passed to the agent.
- It never takes over your mouse unless you allow it.

It works in your real desktop session. Have your agent ask you before it sends, buys, deletes, approves or uploads anything, and keep it away from password managers. [Security](SECURITY.md)

## Privacy

- No telemetry, analytics or crash reports. It works offline.
- Screenshots and text go to your agent, which may send them to its model provider.
- In a terminal, there is at most one anonymous update check a day.
- Set `ULTRATERM_COMPUTER_USE_NO_UPDATE_CHECK=1` to turn it off.
- [PRIVACY.md](./PRIVACY.md) lists every file and how to delete it.

## License

[MIT](LICENSE). It began as a copy of [open-codex-computer-use](https://github.com/iFurySt/open-codex-computer-use); see [third-party notices](THIRD_PARTY_NOTICES.md). To build it yourself, see the [guide](docs/guide.md#build-from-source) and [Contributing](CONTRIBUTING.md).

Part of [Pareto Cybernetics](https://paretocybernetics.com/projects/ultraterm-computer-use/).
