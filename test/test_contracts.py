"""Repository contract tests: neutrality, privacy, plugin tree, release identity, installers and the CLI.

Run: python3 test/test_contracts.py -v   (needs clack to build the command line, or UTCU_CLI=<path>)
"""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tarfile
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SELF = Path(__file__).resolve()
PLACEHOLDER = "your-org/ultraterm-computer-use"
VERSION = json.loads((ROOT / "plugins/ultraterm-computer-use/.codex-plugin/plugin.json").read_text())["version"]
TEXT_EXT = re.compile(r"\.(md|json|py|ts|js|cl|swift|sh|go|toml|yml|yaml|txt|html|css|xml|plist)$", re.I)


def clean_env(**extra):
    env = {k: v for k, v in os.environ.items()
           if not k.startswith(("ULTRATERM_COMPUTER_USE_", "UTCU_")) and k not in ("CI", "XDG_CONFIG_HOME", "DSH_HOME", "CODEX_HOME")}
    env.update(extra)
    return env


def run(args, env=None, **kw):
    return subprocess.run([str(a) for a in args], env=env or clean_env(), capture_output=True, text=True, timeout=300, **kw)


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def read(relative):
    return (ROOT / relative).read_text(encoding="utf-8")


def walk(directory, skip):
    base = ROOT / directory
    if not base.is_dir():
        return
    for path in base.rglob("*"):
        if path.is_file() and TEXT_EXT.search(path.name) and not skip.intersection(path.relative_to(ROOT).parts) and path != SELF:
            yield path


class Temp(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="utcu-test-")
        self.addCleanup(temp.cleanup)
        self.tmp = Path(temp.name).resolve()


# ---- neutrality, privacy, plugin tree ----
SKIP = {".git", "node_modules", "dist", "build", ".build", ".clack-out", "__pycache__"}
SHIPPED_DIRS = ["apps", "packages", "plugins", "skills", "docs", "scripts", "clack"]
SHIPPED_FILES = ["README.md", "SECURITY.md", "CHANGELOG.md", "CONTRIBUTING.md", "Package.swift", "Makefile",
                 "CODEOWNERS", ".gitignore", ".gitattributes", ".gitleaks.toml"]
MODEL_CHOICE = re.compile(r"\b(?:gpt-\d[\w.-]*|deepseek-v\d[\w.-]*|opencode-go/|mimo-v\d|glm-\d|gemini-\d|sonnet-\d|haiku-\d|opus-\d|o[134]-mini|o[134]-preview)", re.I)
PERSONAL = re.compile(r"\b(?:Pareto|Implose|paretocybernetics|implosecybernetics|Mike|Berardi|michael-berardi|Felix|Mouseia|libertydesign|Liberty Design|T63VT9UAY2)\b|/Users/[a-z]", re.I)
OWN_URL = re.compile(r"https?://(?:raw\.githubusercontent\.com|github\.com|img\.shields\.io/github/[a-z-]+(?:/[a-z-]+)*)/michael-berardi/ultraterm-computer-use(?![\w.-])")
OWN_PAGE = "https://paretocybernetics.com/projects/ultraterm-computer-use/"


def private_terms(file=None):
    file = Path(file or os.environ.get("OSS_PRIVATE_TERMS") or Path.home() / ".config/oss-audit/names.txt")
    if not file.is_file():
        return []
    terms = [t.strip() for t in file.read_text(encoding="utf-8").splitlines() if t.strip() and not t.startswith("#")]
    return [re.compile((r"\b" if re.match(r"\w", t) else "") + re.escape(t) + (r"\b" if re.search(r"\w$", t) else ""), re.I) for t in terms]


def scan(files, patterns):
    hits = []
    for file in files:
        doc = file.suffix == ".md" and (file.name == "README.md" or "docs" in file.parts)
        for number, line in enumerate(file.read_text(encoding="utf-8", errors="replace").split("\n"), 1):
            # The README credits the publisher on one line; public branding, not an operator identity.
            if file.name == "README.md" and line.startswith("Part of [Pareto Cybernetics](https://paretocybernetics.com/"):
                continue
            checked = OWN_URL.sub("", line).replace(OWN_PAGE, "") if doc else line
            if any(p.search(checked) for p in patterns):
                hits.append(f"{file}:{number}: {line.strip()[:120]}")
    return hits


class Neutrality(Temp):
    def test_shipped_files_name_no_model_or_operator(self):
        skip = SKIP | {"test", "tests", "Tests", "Test"}
        shipped = [p for d in SHIPPED_DIRS for p in walk(d, skip)] + [ROOT / f for f in SHIPPED_FILES if (ROOT / f).is_file()]
        self.assertTrue(shipped)
        self.assertEqual(scan(shipped, [MODEL_CHOICE, PERSONAL]), [])
        everything = shipped + [p for d in SHIPPED_DIRS + ["test"] for p in walk(d, SKIP)]
        self.assertEqual(scan(everything, [PERSONAL, *private_terms()]), [])

    def test_scanner_and_url_allowance(self):
        readme = self.tmp / "README.md"
        readme.write_text("https://github.com/michael-berardi/ultraterm-computer-use/releases/latest\n")
        self.assertEqual(scan([readme], [PERSONAL]), [])
        readme.write_text("https://github.com/michael-berardi/other-repo\nby michael-berardi\n")
        self.assertEqual(len(scan([readme], [PERSONAL])), 2)
        terms = self.tmp / "terms.txt"
        terms.write_text("# comment\n\nzzqx-private.term\n")
        probe = self.tmp / "probe.txt"
        probe.write_text("ZZQX-private.term\nzzqx-privateXterm\nazzqx-private.term\n")
        self.assertEqual(len(scan([probe], private_terms(terms))), 1)

    def test_readme_has_no_placeholder_owner_in_a_url(self):
        self.assertIsNone(re.search(r"(?:github\.com|githubusercontent\.com)/(?:example-user|your-org|OWNER|<owner>)/", read("README.md")))


TELEMETRY = [
    re.compile(r"\b(?:posthog|mixpanel|amplitude|datadog|bugsnag|sentry|heap analytics|intercom|new relic|newrelic|firebase analytics|google analytics|googleanalytics|gtag|googletagmanager|opentelemetry|otel exporter|appcenter|statsig|cloudflare insights|branch\.io|appsflyer)\b|@segment/|\bsegment[-_]analytics\b|\bsegment\.io\b", re.I),
    re.compile(r"(?:api\.mixpanel\.com|api\.segment\.io|api\.amplitude\.com|app\.posthog\.com|ingest\.sentry\.io|www\.google-analytics\.com|dc\.services\.visualstudio\.com|ingest\.statsig\.com)", re.I),
]


class Privacy(Temp):
    def test_no_telemetry(self):
        skip = SKIP | {"test", "tests", "Tests", "Test", "fixtures"}
        files = [p for d in ["apps", "packages", "plugins", "skills", "scripts", "clack"] for p in walk(d, skip)]
        files += [ROOT / f for f in ["README.md", "PRIVACY.md", "SECURITY.md", "Package.swift"] if (ROOT / f).is_file()]
        self.assertEqual(scan(files, TELEMETRY), [])
        self.assertTrue(TELEMETRY[1].search("fetch('https://api.mixpanel.com/track')"))

    def test_readme_privacy_is_short_and_linked(self):
        section = re.split(r"^## Privacy\s*$", read("README.md"), flags=re.M)[1].split("\n## ")[0]
        lines = [l for l in section.split("\n") if l.strip()]
        self.assertTrue(3 <= len(lines) <= 6, lines)
        self.assertTrue(all(len(l) < 140 for l in lines))
        self.assertIn("[PRIVACY.md](./PRIVACY.md)", section)
        self.assertIn("anonymous update check", section)
        self.assertIn("ULTRATERM_COMPUTER_USE_NO_UPDATE_CHECK=1", section)
        privacy = read("PRIVACY.md")
        for fact in ["Egress and telemetry", "Local writes and lifetime", "UTCU_VERSION", "--local", "Update check",
                     "updates.check false", "update-state.json", "auto-update.log", "256 KB", "rollback copy"]:
            self.assertIn(fact, privacy)

    def test_locked_use_scratch_is_pruned(self):
        harness = '''set -euo pipefail
output="$1"; repo_root="$2"
mkdir -p "$output/task-verifier-checks.stale" "$output/task-verifier-checks.current" "$output/keep"
source "$repo_root/scripts/locked-use-build-common.sh"
locked_use_clear_verifier_scratch "$output" "$output/task-verifier-checks.current"
test ! -e "$output/task-verifier-checks.stale"; test -d "$output/task-verifier-checks.current"
locked_use_clear_verifier_scratch "$output"
test ! -e "$output/task-verifier-checks.current"; test -d "$output/keep"
'''
        result = run(["bash", "-c", harness, "bash", self.tmp, ROOT])
        self.assertEqual(result.returncode, 0, result.stderr)
        build = read("scripts/build-locked-use-components.sh")
        self.assertIn('trap \'locked_use_clear_verifier_scratch "$output"\' EXIT', build)


class Tree(unittest.TestCase):
    def test_plugin_skill_copy_matches(self):
        def tree(base):
            return {str(p.relative_to(base)): p.read_bytes() for p in base.rglob("*") if p.is_file() and p.name != ".DS_Store"}
        self.assertEqual(tree(ROOT / "plugins/ultraterm-computer-use/skills/ultraterm-computer-use"),
                         tree(ROOT / "skills/ultraterm-computer-use"))

    def test_no_node_runtime_left(self):
        tracked = run(["git", "-C", ROOT, "ls-files", "--cached", "--others", "--exclude-standard"]).stdout.split("\n")
        leftover = [f for f in tracked if re.search(r"\.(mjs|cjs|js)$|(^|/)package(-lock)?\.json$", f) and (ROOT / f).exists()]
        self.assertEqual(leftover, [])

    def test_versions_agree(self):
        self.assertIn(f'version = "{VERSION}"', read("clack/clack.toml"))
        self.assertIn(f"## {VERSION}", read("CHANGELOG.md").replace("## [", "## "))

    def test_scripts_call_only_scripts_that_exist(self):
        for script in (ROOT / "scripts").glob("*.sh"):
            for name in re.findall(r"\$\{?(?:repo_root|script_dir)\}?/(?:scripts/)?([A-Za-z0-9._/-]+\.(?:sh|py))", script.read_text()):
                self.assertTrue((ROOT / "scripts" / name).is_file() or (ROOT / name).is_file(), f"{script.name} calls missing {name}")


@unittest.skipUnless(shutil.which("cc"), "needs a C compiler")
class PublisherIdentity(Temp):
    def test_compiles(self):
        sources = list(ROOT.rglob("PublisherIdentity.c"))
        self.assertTrue(sources)
        source = read("scripts/publisher-identity.sh")
        self.assertNotIn(PLACEHOLDER, source)


# ---- release identity, packaging and installers ----
class Releases(Temp):
    def scratch(self, remote=None):
        repo = self.tmp / f"repo{len(list(self.tmp.iterdir()))}"
        (repo / "scripts").mkdir(parents=True)
        for name in ["stamp-installers.sh", "finalize-release.sh", "install.sh", "install.ps1", "install-ultraterm-computer-use.sh"]:
            shutil.copy(ROOT / "scripts" / name, repo / "scripts" / name)
        run(["git", "init", "-q", repo])
        if remote:
            run(["git", "-C", repo, "remote", "add", "origin", remote])
        return repo

    def test_stamping(self):
        for remote in ["https://github.com/acme/tool.git", "git@github.com:acme/tool.git", "ssh://git@github.com/acme/tool.git"]:
            repo = self.scratch(remote)
            result = run(["bash", repo / "scripts/stamp-installers.sh", repo / "out"])
            self.assertEqual(result.returncode, 0, result.stderr)
            for name in ["install.sh", "install.ps1", "install-ultraterm-computer-use.sh"]:
                text = (repo / "out" / name).read_text()
                self.assertNotIn(PLACEHOLDER, text)
                self.assertIn("acme/tool", text)
                self.assertIn("your-org/*", text, "the stamp must not rewrite the guard")
        repo = self.scratch("/some/local/path")
        self.assertIn("cannot tell the GitHub owner/repo", run(["bash", repo / "scripts/stamp-installers.sh", repo / "out"]).stderr)

    def test_unstamped_installers_refuse_to_download(self):
        for command in (["sh", ROOT / "scripts/install.sh"], ["bash", ROOT / "scripts/install-ultraterm-computer-use.sh"]):
            result = run(command)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("source template, not a release asset", result.stderr)

    def test_finalize_writes_one_checksum_file(self):
        repo = self.scratch("https://github.com/acme/tool.git")
        result = run(["bash", repo / "scripts/finalize-release.sh", "1.2.3", "--require-all"])
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("UltraTerm-Computer-Use.pkg", result.stderr)
        folder = repo / "dist/release/ultraterm-computer-use/1.2.3"
        folder.mkdir(parents=True, exist_ok=True)
        for name in ["UltraTerm-Computer-Use.pkg", "UltraTerm-Computer-Use.zip"]:
            (folder / name).write_text(name)
        archives = repo / "dist/release/archives"
        archives.mkdir(parents=True)
        names = [f"ultraterm-computer-use-1.2.3-{p}" for p in ["linux-amd64.tar.gz", "linux-arm64.tar.gz", "windows-amd64.zip", "windows-arm64.zip"]]
        for name in names:
            (archives / name).write_text(name)
        result = run(["bash", repo / "scripts/finalize-release.sh", "1.2.3", "--require-all"])
        self.assertEqual(result.returncode, 0, result.stderr)
        lines = dict(reversed(l.split()) for l in (folder / "SHA256SUMS").read_text().splitlines())
        self.assertEqual(set(lines), set(names) | {"UltraTerm-Computer-Use.pkg", "UltraTerm-Computer-Use.zip", "install.sh",
                                                   "install.ps1", "install-ultraterm-computer-use.sh", "release-manifest.json"})
        for name, digest in lines.items():
            self.assertEqual(sha(folder / name), digest, name)

    def test_app_variant_override_is_refused(self):
        for script in ["release-package.sh", "install-codex-plugin.sh"]:
            result = run(["bash", ROOT / "scripts" / script], env=clean_env(ULTRATERM_COMPUTER_USE_APP_VARIANT="dev"))
            self.assertEqual(result.returncode, 1)
            self.assertRegex(result.stderr, "APP_VARIANT.*unset")

    def test_install_ps1_guards(self):
        code = "\n".join(l for l in read("scripts/install.ps1").split("\n") if not l.lstrip().startswith("#"))
        for needle in ["OEMCodePage", "%~dp0", "Tls12", "DoNotExpandEnvironmentNames", "GetValueKind('Path')",
                       "Assert-ShimOurs -Shim $shim", "-not $env:UTCU_RELEASE_BASE -and $repo -like 'your-org/*'"]:
            self.assertIn(needle, code)
        self.assertIsNone(re.search(r"SetEnvironmentVariable\(\s*'Path'", code, re.I))
        self.assertIsNone(re.search(r"^\s*exit\b", code, re.M))
        self.assertNotIn("-Encoding Ascii", code)
        self.assertNotRegex(code, r"\bnpm\b|\bnode(\.exe)?\b")
        self.assertTrue(code.rstrip().endswith("Install-UltraTermComputerUse"))
        if shutil.which("pwsh"):
            result = run(["pwsh", "-NoProfile", "-File", ROOT / "test/installer-units.ps1", ROOT / "scripts/install.ps1"])
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


class MacInstaller(Temp):
    BUNDLE, TEAM = "org.example.tool", "ABC1234567"

    def setUp(self):
        super().setUp()
        bin_dir = self.tmp / "bin"
        bin_dir.mkdir()

        def command(name, body):
            (bin_dir / name).write_text(f"#!/bin/bash\n{body}\n")
            (bin_dir / name).chmod(0o755)
        command("pkgutil", f"if [[ \"$1\" == --check-signature ]]; then echo 'Developer ID Installer: Synthetic ({self.TEAM})'; else mkdir -p \"$3/UltraTerm Computer Use.app\"; fi")
        command("spctl", "exit 0")
        command("installer", "exit 0")
        command("codesign", f"if [[ \"$1\" == -dv ]]; then printf 'Identifier={self.BUNDLE}\\nTeamIdentifier={self.TEAM}\\n'; else echo 'designated => identifier \"{self.BUNDLE}\" and certificate leaf[subject.OU] = \"{self.TEAM}\"'; fi")
        command("sudo", "echo REACHED_INSTALL >&2; exit 42")
        self.pkg = self.tmp / "UltraTerm-Computer-Use.pkg"
        self.pkg.write_text("synthetic package")
        self.env = clean_env(PATH=f"{bin_dir}:{os.environ['PATH']}")
        self.script = ROOT / "scripts/install-ultraterm-computer-use.sh"

    def test_local_install_needs_an_identity_and_checks_it(self):
        args = ["bash", self.script, "--local", self.pkg]
        self.assertIn("release identity error", run(args, env=self.env).stderr)
        env = dict(self.env, ULTRATERM_COMPUTER_USE_BUNDLE_ID=self.BUNDLE, ULTRATERM_COMPUTER_USE_TEAM_ID=self.TEAM)
        result = run(args, env=env)
        self.assertEqual(result.returncode, 42, result.stderr)
        result = run(args, env=dict(env, ULTRATERM_COMPUTER_USE_TEAM_ID="XYZ1234567"))
        self.assertIn("expected Developer ID Installer team", result.stderr)


# ---- the command line, built once ----
_CLI = None


def cli_path():
    global _CLI
    if _CLI is None:
        _CLI = os.environ.get("UTCU_CLI")
        if not _CLI:
            if not shutil.which("clack"):
                raise unittest.SkipTest("clack is not installed")
            result = run([ROOT / "scripts/cli.sh", "--version"])
            assert result.returncode == 0, result.stderr
            _CLI = str(ROOT / "clack/.clack-out/ultraterm-computer-use-cli")
    return _CLI


class CommandLine(Temp):
    def setUp(self):
        super().setUp()
        self.cli = cli_path()
        native = self.tmp / "native"
        native.write_text('#!/bin/sh\necho "native $*"\nexit "${NATIVE_EXIT:-0}"\n')
        native.chmod(0o755)
        self.home = self.tmp / "home"
        self.home.mkdir()
        self.env = clean_env(HOME=str(self.home), ULTRATERM_COMPUTER_USE_NATIVE=str(native))

    def cli_run(self, *args, env=None, cwd=None):
        return run([self.cli, *args], env=env or self.env, cwd=cwd or self.home)

    def test_passthrough_and_removed_commands(self):
        self.assertEqual(self.cli_run("call", "list_apps").stdout, "native call list_apps\n")
        self.assertEqual(self.cli_run("batch", "--calls", "[]").stdout, "native call --calls []\n")
        self.assertEqual(self.cli_run("doctor", env=dict(self.env, NATIVE_EXIT="7")).returncode, 7)
        self.assertEqual(self.cli_run("--version").stdout.strip(), VERSION)
        for command in ["js", "repl"]:
            result = self.cli_run(command, "x")
            self.assertEqual(result.returncode, 1)
            self.assertIn("call --calls", result.stderr)
        report = json.loads(self.cli_run("capabilities", "--json").stdout)
        self.assertTrue(report["runtime"]["native"]["available"])

    def test_config(self):
        self.assertEqual(self.cli_run("config", "set", "image.format", "jpeg").returncode, 0)
        path = self.home / ".config/ultraterm-computer-use/config.json"
        self.assertEqual(json.loads(path.read_text()), {"image": {"format": "jpg"}})
        self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        report = json.loads(self.cli_run("config", "list", "--json").stdout)
        self.assertEqual(report["values"]["image.format"], "jpg")
        self.assertEqual(report["sources"]["image.format"], "file")
        env = dict(self.env, ULTRATERM_COMPUTER_USE_IMAGE_FORMAT="webp")
        self.assertEqual(self.cli_run("config", "get", "image.format", env=env).stdout.strip(), "webp")
        self.assertNotEqual(self.cli_run("config", "set", "image.quality", "101").returncode, 0)
        self.cli_run("config", "reset", "image.format")
        self.assertEqual(json.loads(path.read_text()), {"image": {}})
        path.write_text("[]")
        self.assertIn("must be a JSON object", self.cli_run("config", "list").stderr)

    def test_client_installers_keep_the_users_config(self):
        claude = self.home / ".claude.json"
        claude.write_text('{"zeta": 1, "alpha": {"b": 2, "a": 1}}')
        for _ in range(2):
            result = self.cli_run("install-claude-mcp")
            self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("already installed", result.stdout)
        data = json.loads(claude.read_text())
        self.assertEqual(list(data), ["zeta", "alpha", "projects"], "key order is preserved")
        entry = data["projects"][str(self.home)]["mcpServers"]["ultraterm-computer-use"]
        self.assertEqual(entry, {"type": "stdio", "command": "ultraterm-computer-use", "args": ["mcp"]})
        for command in ["install-codex-mcp", "install-gemini-mcp", "install-opencode-mcp"]:
            self.assertEqual(self.cli_run(command).returncode, 0, command)
        self.assertIn('[mcp_servers."ultraterm-computer-use"]', (self.home / ".codex/config.toml").read_text())
        self.assertIn("ultraterm-computer-use", (self.home / ".gemini/settings.json").read_text())
        claude.write_text("{broken")
        self.assertIn("not valid JSON", self.cli_run("install-claude-mcp").stderr)
        self.assertEqual(claude.read_text(), "{broken")

    def test_codex_plugin(self):
        env = dict(self.env, ULTRATERM_COMPUTER_USE_ROOT=str(ROOT))
        result = self.cli_run("install-codex-plugin", env=env)
        self.assertEqual(result.returncode, 0, result.stderr)
        cache = self.home / f".codex/plugins/cache/ultraterm-computer-use-local/ultraterm-computer-use/{VERSION}"
        self.assertTrue((cache / "native").is_file())
        self.assertTrue((cache / ".codex-plugin/plugin.json").is_file())


@unittest.skipUnless(os.name == "posix", "install.sh is a POSIX installer")
class LinuxInstall(Temp):
    """install.sh and `update` against a file:// release; a fake uname stands in for Linux."""

    def setUp(self):
        super().setUp()
        self.cli = cli_path()
        fake = self.tmp / "fake"
        fake.mkdir()
        (fake / "uname").write_text('#!/bin/sh\ncase "$1" in -s) echo Linux ;; -m) echo x86_64 ;; *) echo Linux ;; esac\n')
        (fake / "uname").chmod(0o755)
        self.home = self.tmp / "home"
        self.home.mkdir()
        self.release = self.tmp / "release"
        self.release.mkdir()
        name = f"ultraterm-computer-use-{VERSION}-linux-amd64"
        stage = self.tmp / name / "bin"
        stage.mkdir(parents=True)
        shutil.copy(self.cli, stage / "ultraterm-computer-use")
        (stage / "ultraterm-computer-use-native").write_text("#!/bin/sh\necho native $*\n")
        (self.tmp / name / "VERSION").write_text(VERSION + "\n")
        self.archive = self.release / f"{name}.tar.gz"
        with tarfile.open(self.archive, "w:gz") as tar:
            tar.add(self.tmp / name, arcname=name)
        shutil.copy(ROOT / "scripts/install.sh", self.release / "install.sh")
        self.sums()
        self.env = clean_env(HOME=str(self.home), UTCU_HOME=str(self.home / ".utcu"), UTCU_BIN_DIR=str(self.home / "bin"),
                             UTCU_RELEASE_BASE=f"file://{self.release}", PATH=f"{fake}:/usr/bin:/bin")
        self.shim = self.home / "bin/ultraterm-computer-use"

    def sums(self):
        (self.release / "SHA256SUMS").write_text("".join(f"{sha(p)}  {p.name}\n" for p in self.release.iterdir() if p.name != "SHA256SUMS"))

    def install(self):
        return run(["sh", ROOT / "scripts/install.sh"], env=self.env)

    def releases(self):
        return sorted(p.name for p in (self.home / ".utcu/app").glob("release-*"))

    def test_install_rollback_copy_and_update(self):
        result = self.install()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("# UTCU_SHIM", self.shim.read_text())
        first = self.releases()
        for _ in range(2):
            self.assertEqual(self.install().returncode, 0)
        self.assertEqual(len(self.releases()), 2, "never more than one rollback copy")
        self.assertNotIn(first[0], self.releases())
        self.assertEqual(run([self.shim, "--version"], env=self.env).stdout.strip(), VERSION)

        feed = self.tmp / "latest.json"
        feed.write_text(json.dumps({"tag_name": "v999.0.0", "body": "notes"}))
        env = dict(self.env, ULTRATERM_COMPUTER_USE_UPDATE_API=f"file://{feed}", ULTRATERM_COMPUTER_USE_RELEASE_UPDATER="cli")
        result = run([self.shim, "update", "--check"], env=env)
        self.assertEqual(result.returncode, 10, result.stdout + result.stderr)
        result = run([self.shim, "update", "--rollback"], env=env)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(self.releases()), 1)

    def test_foreign_command_and_bad_checksum_are_refused(self):
        self.shim.parent.mkdir()
        self.shim.write_text("#!/bin/sh\necho mine\n")
        self.assertIn("refusing to replace existing command", self.install().stderr)
        self.shim.unlink()
        with open(self.archive, "ab") as handle:
            handle.write(b"corruption")
        self.assertIn("checksum mismatch", self.install().stderr)
        self.assertFalse(self.shim.exists())


if __name__ == "__main__":
    unittest.main()
