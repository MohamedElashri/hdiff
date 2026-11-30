"""Run hdiff through a private X11 desktop with disposable state and files."""

from argparse import ArgumentParser
from contextlib import contextmanager
from pathlib import Path
from sys import stderr
from tempfile import TemporaryDirectory
import codecs
import json
import os
import subprocess
import time


ROOT = Path(__file__).resolve().parents[1]
FIXTURES = ROOT / "src/images/fixtures"


def run(*args):
    return subprocess.check_output(args, text=True, timeout=15).strip()


def wait(predicate, description, seconds=25):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        found = predicate()
        if found:
            return found
        time.sleep(0.10)
    raise AssertionError(f"Timed out waiting for {description}")


def stop(process):
    if process.poll() is None:
        process.terminate()
        try:
            process.wait(3)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()


class Desktop:
    def __init__(self, executable, scratch, probe):
        self.executable = executable
        self.root = scratch
        self.repo = scratch / "repo"
        self.trigger = scratch / "capture"
        self.dump = scratch / "widgets.tsv"
        self.session = scratch / "state/hdiff/workspace-v1.json"
        self.environment = dict(
            os.environ, XDG_STATE_HOME=str(scratch / "state"),
            XDG_CONFIG_HOME=str(scratch / "config"), XDG_DATA_HOME=str(scratch / "data"),
            LD_PRELOAD=str(probe), HDIFF_SMOKE_TRIGGER=str(self.trigger),
            HDIFF_SMOKE_WIDGETS=str(self.dump),
        )

    @contextmanager
    def launch(self, *args):
        process = subprocess.Popen([self.executable, *args], env=self.environment)
        try:
            def window():
                assert process.poll() is None, f"hdiff exited with {process.returncode}"
                result = subprocess.run(
                    ["xdotool", "search", "--onlyvisible", "--all", "--pid", str(process.pid), "--name", "^hdiff$"],
                    capture_output=True, text=True, timeout=3,
                )
                return next(iter(result.stdout.splitlines()), None)

            self.window = wait(window, "the hdiff window")
            run("wmctrl", "-ia", hex(int(self.window)))
            wait(lambda: run("xdotool", "getactivewindow") == self.window, "the active hdiff window")
            yield process
        except AssertionError:
            if process.poll() is None:
                try:
                    print(f"Visible GTK widgets: {self.widgets()}", file=stderr)
                except AssertionError as error:
                    print(error, file=stderr)
            raise
        finally:
            stop(process)

    def widgets(self):
        self.dump.unlink(missing_ok=True)
        self.trigger.touch()
        wait(self.dump.exists, "GTK widget inspection", seconds=15)
        rows = []
        for line in self.dump.read_text().splitlines():
            name, label, x, y = line.split("\t")
            title = codecs.decode(label, "unicode_escape").encode("latin1").decode("utf8")
            rows.append((name, title, int(x), int(y)))
        return rows

    def widget(self, title, *, kind=None, min_x=0):
        return next((row for row in self.widgets()
                     if row[1] == title and row[2] >= min_x and (kind is None or row[0] == kind)), None)

    def click(self, title, **options):
        _, _, x, y = wait(lambda: self.widget(title, **options), title)
        run("xdotool", "mousemove", "--window", self.window, str(x), str(y), "sleep", "0.15", "click", "1")

    def key(self, name):
        run("xdotool", "key", "--clearmodifiers", name)

    def field(self, name, value):
        self.click(name, kind="GtkEntry")
        self.key("ctrl+a")
        run("xdotool", "type", str(value))

    def close(self):
        run("wmctrl", "-ic", hex(int(self.window)))

    def entries(self):
        return json.loads(self.session.read_text())["entries"] if self.session.exists() else []

    def git(self, *args):
        return run("git", "-C", self.repo, *args)

    def init_repo(self):
        self.repo.mkdir()
        self.git("init", "-qb", "main")
        self.git("config", "user.name", "hdiff fixture")
        self.git("config", "user.email", "hdiff@example.invalid")
        self.git("config", "commit.gpgsign", "false")

    def commit(self, subject):
        self.git("add", ".")
        self.git("commit", "-qm", subject)
        return self.git("rev-parse", "HEAD")


def merge_inputs(root):
    base, a, b = (root / name for name in ("base", "ours", "theirs"))
    for path, content in [(base, "base"), (a, "ours"), (b, "theirs")]:
        path.write_bytes(f"same\r\n{content}\r\nend\r\n".encode())
    return base, a, b


def merge(desktop):
    base, a, b = merge_inputs(desktop.root)
    out = desktop.root / "merged"
    with desktop.launch("--merge", base, a, b, "--output", out) as process:
        desktop.click("Keep B")
        desktop.key("ctrl+s")
        wait(lambda: out.exists() and out.read_bytes() == b.read_bytes(), "exact CRLF merge output")
        wait(lambda: any(row[1].startswith("Saved ") for row in desktop.widgets()), "merge save completion")
        desktop.close()
        assert process.wait(12) == 0


def merge_write_failure(desktop):
    base, a, b = merge_inputs(desktop.root)
    out = desktop.root / "merged"
    out.mkdir()
    sentinel = out / "keep.txt"
    sentinel.write_bytes(b"keep intact\n")
    with desktop.launch("--merge", base, a, b, "--output", out) as process:
        desktop.click("Keep A")
        desktop.key("ctrl+s")
        wait(lambda: desktop.widget("Dismiss"), "the merge save error")
        assert sentinel.read_bytes() == b"keep intact\n"
        assert list(out.iterdir()) == [sentinel]
        desktop.close()
        desktop.click("Discard and Close Window")
        assert process.wait(12) == 1


def recovery(desktop):
    desktop.init_repo()
    file = desktop.repo / "a.txt"
    other = desktop.repo / "b.txt"
    previous = b"shared\nold\nlast\n"
    file.write_bytes(previous)
    other.write_bytes(b"other\nold\nlast\n")
    desktop.commit("Baseline")
    file.write_bytes(b"shared\nnew\nlast\n")
    other_update = b"other\nnew\nlast\n"
    other.write_bytes(other_update)

    def staged():
        return any(row.get("view", {}).get("inlineText", {}).get("options", {}).get("staged")
                   for row in desktop.entries())

    with desktop.launch("--git", desktop.repo) as process:
        wait(lambda: desktop.widget("Copy A to B"), "the inline text comparison")
        desktop.key("ctrl+f")
        wait(lambda: desktop.widget("Find in both files") or desktop.widget("Both Files"), "inline Find")
        desktop.key("Escape")
        desktop.click("Copy A to B")
        wait(staged, "the persisted staged choice")
        desktop.close()
        desktop.click("Keep Changes and Close")
        assert process.wait(12) == 0
    with desktop.launch() as process:
        wait(lambda: desktop.widget("Save Changes"), "the restored staged choice")
        desktop.key("ctrl+s")
        wait(lambda: file.read_bytes() == previous and not staged(), "the recovered save")
        assert other.read_bytes() == other_update
        wait(lambda: not desktop.widget("Save Changes"), "save completion")
        desktop.close()
        assert process.wait(12) == 0


def git_parent(desktop):
    desktop.init_repo()
    (desktop.repo / "base.txt").write_text("base\n")
    desktop.commit("Baseline")
    desktop.git("switch", "-qc", "feature")
    (desktop.repo / "feature.txt").write_text("feature\n")
    second = desktop.commit("Feature")
    desktop.git("switch", "-q", "main")
    (desktop.repo / "main.txt").write_text("main\n")
    desktop.commit("Main")
    desktop.git("merge", "--no-ff", "feature", "-qm", "Merge fixture")
    with desktop.launch("--git", desktop.repo) as process:
        desktop.click("Browse Repository")
        desktop.click("Merge fixture")
        desktop.click("Compare with Parent")
        desktop.click(second[:8], min_x=390)
        wait(lambda: desktop.widget("main.txt"), "the file added relative to the second parent")
        assert desktop.widget("feature.txt") is None
        desktop.close()
        assert process.wait(12) == 0


def hdr_pixels(desktop):
    fixture = FIXTURES / "iso-hdr-base.avif"
    with desktop.launch(fixture, fixture) as process:
        desktop.click("HDR Preview")
        desktop.click("Pixel Comparison")
        desktop.field("X", 27)
        desktop.field("Y", 4)
        desktop.click("Inspect")
        wait(lambda: desktop.widget("R 737  G 737  B 737"), "the unchanged 10-bit source values")
        desktop.click("Tone Map HDR Preview")
        wait(lambda: desktop.widget("Exposure"), "the untone-mapped preview mode")
        desktop.click("Inspect")
        wait(lambda: desktop.widget("#CFCFCFFF"), "the authored SDR pixel")
        desktop.click("Difference")
        wait(lambda: desktop.widget("0 of 512 pixels changed"), "the identical HDR difference mask")
        desktop.close()
        assert process.wait(12) == 0


def about(desktop):
    with desktop.launch("--welcome") as process:
        wait(lambda: desktop.widget("Help"), "the native Help menu")
        request = desktop.trigger.with_suffix(".menu")
        request.write_text("About hdiff", encoding="utf-8")
        request.replace(desktop.trigger)
        wait(lambda: desktop.widget("Check for Updates"), "the native About window")
        assert desktop.widget("Developed by Mohamed Elashri")
        assert desktop.widget("Licence · GPL-3.0-only")
        assert desktop.widget("GitHub Repository")
        about_window = run("xdotool", "getactivewindow")
        assert about_window != desktop.window
        run("wmctrl", "-ic", hex(int(about_window)))
        desktop.click("Settings")
        desktop.click("About")
        wait(lambda: desktop.widget("Check for Updates"), "About in Settings")
        assert desktop.widget("Developed by Mohamed Elashri")
        assert desktop.widget("Licence · GPL-3.0-only")
        assert desktop.widget("GitHub Repository")
        assert run("xdotool", "getactivewindow") == desktop.window
        desktop.close()
        assert process.wait(12) == 0


def home_navigation(desktop):
    with desktop.launch("--text", "before\n", "after\n") as process:
        wait(lambda: desktop.widget("Change 1 of 1"), "the original comparison")
        desktop.click("Home")
        wait(lambda: desktop.widget("Open Example"), "Getting Started")
        assert desktop.widget("Articles") is None
        desktop.click("Favorites")
        wait(lambda: desktop.widget("Mark a recent comparison as a favorite to keep it here."), "Favorites")
        desktop.click("Home")
        wait(lambda: desktop.widget("Open Example"), "Getting Started from Favorites")
        desktop.click("Text A | Text B")
        wait(lambda: desktop.widget("Change 1 of 1"), "the preserved comparison tab")
        desktop.close()
        assert process.wait(12) == 0


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("scratch", type=Path)
    args = parser.parse_args()
    config = os.environ.get("OPENBOX_CONFIG")
    args_for_openbox = ["openbox", "--config-file", config] if config else ["openbox"]
    window_manager = subprocess.Popen(args_for_openbox)
    try:
        wait(lambda: subprocess.run(["wmctrl", "-m"], capture_output=True).returncode == 0,
             "the Openbox window manager")
        for test in (merge, merge_write_failure, recovery, git_parent, hdr_pixels, about, home_navigation):
            with TemporaryDirectory(dir=args.scratch, prefix=test.__name__ + "-") as directory:
                test(Desktop(args.app.resolve(), Path(directory), args.scratch / "probe.so"))
                print(f"PASS {test.__name__}", flush=True)
    finally:
        stop(window_manager)


if __name__ == "__main__":
    main()
