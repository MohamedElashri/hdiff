"""Run hdiff through a private X11 desktop with disposable state and files."""

from argparse import ArgumentParser
from contextlib import contextmanager
from pathlib import Path
from sys import stderr
from tempfile import TemporaryDirectory
import codecs
import errno
import json
import os
import plistlib
import shutil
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
        desktop.click("Jump to Conflict")
        desktop.click("Conflict 1 · Unresolved")
        wait(lambda: not desktop.widget("Conflict 1 · Unresolved"), "the closed conflict picker")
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


def reopen_recent(desktop):
    a, b = (desktop.root / name for name in ("a.txt", "b.txt"))
    a.write_text("same\nbefore\n")
    b.write_text("same\nafter\n")
    with desktop.launch("--no-recovery", a, b) as process:
        wait(lambda: desktop.widget("1 Change"), "the initial comparison")
        desktop.click("Text Options and Export")
        desktop.click("Copy Patch to Clipboard")
        wait(lambda: desktop.widget("Patch copied to clipboard"), "patch export completion")
        desktop.close()
        assert process.wait(12) == 0

    for config in (desktop.root / "config").glob("*.plist"):
        settings = plistlib.loads(config.read_bytes())
        if "linuxComparisonLibrary" in settings:
            library = json.loads(settings["linuxComparisonLibrary"])
            library["recents"].append({"paths": [str(a)], "favorite": True})
            settings["linuxComparisonLibrary"] = json.dumps(library)
            config.write_bytes(plistlib.dumps(settings))
            break
    else:
        raise AssertionError("Comparison library preferences missing")

    # Keep the input read pending until the welcome screen handles another click.
    a.unlink()
    os.mkfifo(a)
    with desktop.launch("--no-recovery", "--welcome") as process:
        desktop.click("Favorites")
        desktop.click("Open")
        wait(lambda: desktop.widget("This recent comparison does not have two paths."), "the malformed recent error")
        desktop.click("Remove")
        desktop.click("Recents")
        desktop.click("Open")
        desktop.click("Favorites")
        wait(lambda: desktop.widget("Mark a recent comparison as a favorite to keep it here."),
             "the Favorites view while a recent comparison opens")

        def write_input():
            try:
                fd = os.open(a, os.O_WRONLY | os.O_NONBLOCK)
            except OSError as error:
                if error.errno != errno.ENXIO:
                    raise
                return False
            with os.fdopen(fd, "w") as source:
                source.write("same\nbefore\n")
            return True

        wait(write_input, "the recent comparison waiting for input")
        wait(lambda: desktop.widget("1 Change"), "the reopened comparison")
        desktop.click("Unified")
        wait(lambda: desktop.widget("Find"), "the text comparison toolbar")
        desktop.click("Find")
        wait(lambda: desktop.widget("Find in both files"), "Find in the reopened comparison")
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


def git_index(desktop):
    desktop.init_repo()
    path = desktop.repo / "tracked.txt"
    before, after = b"before\r\n", b"working copy\r\n"
    path.write_bytes(before)
    desktop.commit("Initial fixture")
    path.write_bytes(after)

    def index_bytes():
        return subprocess.check_output(["git", "-C", desktop.repo, "show", ":tracked.txt"], timeout=5)

    commands = desktop.root / "commands"
    commands.mkdir()
    git = commands / "git"
    git.write_text("""#!/bin/sh
if [ "$3" = add ]; then
    if [ -f "$HDIFF_INDEX_GATE/fail" ]; then
        echo 'Fixture refused to stage this file.' >&2
        exit 1
    fi
    touch "$HDIFF_INDEX_GATE/entered"
    remaining=200
    until [ -f "$HDIFF_INDEX_GATE/allow" ]; do
        remaining=$((remaining - 1))
        [ "$remaining" -gt 0 ] || exit 1
        sleep .05
    done
fi
exec "$HDIFF_REAL_GIT" "$@"
""")
    git.chmod(0o700)
    real_git = shutil.which("git")
    assert real_git is not None
    desktop.environment.update(PATH=str(commands) + os.pathsep + os.environ["PATH"],
                               HDIFF_REAL_GIT=real_git, HDIFF_INDEX_GATE=str(desktop.root))
    fail = desktop.root / "fail"
    fail.touch()
    with desktop.launch("--git", desktop.repo, "Git Index", "Working Copy") as process:
        desktop.click("Stage Selected File")
        wait(lambda: desktop.widget("Fixture refused to stage this file."), "the staging failure")
        assert index_bytes() == before and path.read_bytes() == after
        fail.unlink()

        desktop.click("Stage Selected File")
        try:
            wait((desktop.root / "entered").exists, "the staging subprocess")
            desktop.click("Tree")
            wait(lambda: desktop.widget("Expand All"), "tree controls while staging")
            assert index_bytes() == before and path.read_bytes() == after
        finally:
            (desktop.root / "allow").touch()
        wait(lambda: index_bytes() == after, "staged bytes")
        assert path.read_bytes() == after
        wait(lambda: desktop.widget("0 changed files"), "the refreshed working-copy comparison")

        desktop.field("Commit or branch", "HEAD")
        desktop.field("Working Copy", "Git Index")
        desktop.click("Compare")
        desktop.click("tracked.txt", kind="GtkLabel")
        desktop.click("Unstage Selected File")
        wait(lambda: index_bytes() == before, "unstaged bytes")
        assert path.read_bytes() == after
        wait(lambda: desktop.widget("0 changed files"), "the refreshed index comparison")
        desktop.close()
        assert process.wait(12) == 0


def close_file_info(desktop):
    a, b = (desktop.root / name for name in ("a.bin", "b.bin"))
    a.write_bytes(b"\0\1\2\3")
    b.write_bytes(b"\0\1\7\3")
    desktop.environment["SWIFT_BACKTRACE"] = "enable=no"
    with desktop.launch(a, b) as process:
        wait(lambda: desktop.widget("First Difference at Byte 2"), "the binary comparison")
        desktop.click("File Shelf")
        for _ in range(4):
            desktop.click("Files Info")
            wait(lambda: desktop.widget("Permissions"), "loaded file properties")
            desktop.click("Close")
            wait(lambda: not desktop.widget("Close"), "the closed file panel")
            assert process.poll() is None, f"hdiff exited with {process.returncode}"
        b.write_bytes(a.read_bytes())
        wait(lambda: desktop.widget("Identical Bytes"), "the refreshed binary comparison")
        desktop.close()
        assert process.wait(12) == 0


def wrapped_search_info(desktop):
    a, b = (desktop.root / name for name in ("left.txt", "right.txt"))
    shared = "Needle\n" + "unchanged\n" * 2000
    a.write_text("short\n" + shared)
    b.write_text("long enough to wrap " * 35 + "\n" + shared)
    desktop.environment["HDIFF_SMOKE_TEXT_LAYOUT"] = "1"

    def aligned(highlighted):
        rows = [(tag, top) for kind, label, tag, top in desktop.widgets()
                if kind == "GtkTextView" and label == "Second paragraph"]
        return len(rows) == 2 and rows[0] == rows[1] and rows[0][0] == highlighted and rows[0][1] > 40

    with desktop.launch(a, b) as process:
        wait(lambda: aligned(0), "wrapped rows aligned across both panes")
        run("xdotool", "windowsize", desktop.window, "920", "685")
        wait(lambda: "WIDTH=920" in run("xdotool", "getwindowgeometry", "--shell", desktop.window),
             "the resized comparison window")
        wait(lambda: aligned(0), "wrapped rows aligned at the narrower width")
        desktop.key("ctrl+f")
        desktop.field("Find in both files", "needle")
        wait(lambda: desktop.widget("1 matching line"), "the case-insensitive search result")
        wait(lambda: aligned(1), "both search highlights with the same row alignment")

        desktop.key("Escape")
        desktop.click("Files Info")
        wait(lambda: desktop.widget("Line Endings"), "text metadata after dismissing Find")
        wait(lambda: aligned(0), "aligned panes after clearing the highlights")
        desktop.click("Close", kind="GtkLabel")
        wait(lambda: not desktop.widget("Line Endings"), "the closed metadata panel")
        run("xdotool", "windowsize", desktop.window, "1180", "755")
        wait(lambda: "WIDTH=1180" in run("xdotool", "getwindowgeometry", "--shell", desktop.window),
             "the wider comparison window")
        wait(lambda: aligned(0), "wrapped rows aligned after widening the window")
        desktop.close()
        assert process.wait(12) == 0


def resume_file_watch(desktop):
    a, b = (desktop.root / name for name in ("left.txt", "right.txt"))
    a.write_text("before\n")
    b.write_text("after\n")

    with desktop.launch(a, b) as process:
        wait(lambda: desktop.widget("Change 1 of 1"), "the original difference")
        desktop.click("Settings")
        wait(lambda: desktop.widget("General"), "Settings over the comparison")
        b.write_bytes(a.read_bytes())
        desktop.click("Done")
        wait(lambda: desktop.widget("No Differences"), "the change made while the comparison was hidden")

        b.write_text("another change\n")
        wait(lambda: desktop.widget("Change 1 of 1"), "the next change after restarting the file watcher")
        desktop.close()
        assert process.wait(12) == 0


def change_highlight(desktop):
    a, b = (desktop.root / name for name in ("left.txt", "right.txt"))
    for path, word in ((a, "before"), (b, "after")):
        path.write_text(f"Intro\nFirst {word}\nGap\nShared middle\nAnother gap\nSecond {word}\nEnd\n")
    desktop.environment["HDIFF_SMOKE_CHANGE_COLORS"] = "1"
    config = Path(desktop.environment["XDG_CONFIG_HOME"])
    config.mkdir()
    colors = {"addition": 0x49A859, "deletion": 0xDB796F, "change": 0x8675EA,
              "conflict": 0xD5A344, "intensity": 0.8, "monochrome": False}
    with (config / "HDiffSharedUI.plist").open("wb") as preferences:
        plistlib.dump({"linuxComparisonColors": json.dumps(colors)}, preferences)

    def painted(unified):
        rows = {title.removeprefix("Paragraph: "): (line, color)
                for kind, title, line, color in desktop.widgets()
                if kind == "GtkTextView" and title.startswith("Paragraph: ")}
        names = ("First before", "First after", "Second before", "Second after")
        if not all(name in rows for name in names):
            return None
        if (rows["First before"][0] != rows["First after"][0]) != unified:
            return None
        return [rows[name][1] for name in names]

    with desktop.launch(a, b) as process:
        wait(lambda: desktop.widget("Change 1 of 2"), "the two changes")
        for layout in ("Blocks", "Fluid", "Unified"):
            unified = layout == "Unified"
            if layout != "Blocks":
                desktop.click(layout)
            first = wait(lambda: painted(unified), f"the {layout} text colors")
            assert first[0] != first[2] and first[1] != first[3], first
            desktop.click("Next Change")
            wait(lambda: desktop.widget("Change 2 of 2"), "the next change")
            wait(lambda: painted(unified) == first[2:] + first[:2], "the moved highlight")
            desktop.click("Previous Change")
            wait(lambda: painted(unified) == first, "the restored highlight")
        desktop.key("ctrl+f")
        desktop.field("Find in both files", "second")
        wait(lambda: desktop.widget("1 matching line"), "the search result")
        wait(lambda: painted(True) == first, "the selection after applying search highlights")
        desktop.key("Escape")
        wait(lambda: not desktop.widget("Find in both files"), "the dismissed search bar")
        desktop.click("Modified at line 6")
        wait(lambda: desktop.widget("Change 2 of 2"), "selection from the Changes sidebar")
        desktop.click("Copy A to B")
        wait(lambda: desktop.widget("Staged", kind="GtkLabel"), "the staged label in the Changes sidebar")
        desktop.click("Text Edit Options")
        desktop.click("Reset All Choices")
        wait(lambda: not desktop.widget("Staged", kind="GtkLabel"), "the cleared staged label")
        desktop.click("Modified at line 2")
        wait(lambda: desktop.widget("Change 1 of 2"), "the first change selected from the sidebar")
        desktop.close()
        assert process.wait(12) == 0


def folder_clone(desktop):
    left, right = (desktop.root / side / "nested" for side in ("left", "right"))
    for folder in (left, right):
        folder.mkdir(parents=True)
    (left / "changed.bin").write_bytes(b"source\0\xff")
    (left / ".hidden").write_bytes(b"hidden source")
    (right / "changed.bin").write_bytes(b"original destination\0")
    (right / "delete.txt").write_bytes(b"review this deletion")

    def snapshot(folder):
        return {entry.name: entry.read_bytes() for entry in folder.iterdir()}

    def review():
        desktop.click("nested", kind="GtkLabel")
        desktop.click("Clone A to B…")
        desktop.click("Apply 1 Staged Copies")
        wait(lambda: desktop.widget("Apply Copies"), "the clone review")

    with desktop.launch(left.parent, right.parent) as process:
        original = snapshot(right)
        desktop.field("Filter file names", "DELETE.TXT")
        wait(lambda: desktop.widget("nested/delete.txt", kind="GtkLabel")
             and not desktop.widget("nested/changed.bin", kind="GtkLabel"),
             "the case-insensitive folder filter showing the relative path")
        desktop.click("Filter file names", kind="GtkEntry")
        desktop.key("ctrl+a")
        desktop.key("BackSpace")
        desktop.key("Return")
        wait(lambda: desktop.widget("changed.bin", kind="GtkLabel"), "the expanded tree after clearing the filter")
        desktop.click("Stage row copy A to B")
        wait(lambda: desktop.widget("Apply 1 Staged Copies"), "the native row copy action")
        desktop.click("Clear Staged Copies")
        wait(lambda: not desktop.widget("Clear Staged Copies"), "the cleared row copy")
        assert snapshot(right) == original
        desktop.click("delete.txt", kind="GtkLabel")
        desktop.click("File Actions")
        desktop.click("Preview B")
        wait(lambda: desktop.widget("review this deletion", kind="GtkLabel"), "the selectable text preview")
        desktop.click("Close")
        wait(lambda: not desktop.widget("review this deletion"), "the closed file preview")
        desktop.click("Hide File Actions")
        review()
        wait(lambda: desktop.widget("Delete  delete.txt"), "the original destination deletion")
        desktop.click("Cancel")
        wait(lambda: not desktop.widget("Apply Copies"), "the cancelled clone review")
        assert snapshot(right) == original

        desktop.click("Apply 1 Staged Copies")
        (right / "new.txt").write_bytes(b"added during review")
        wait(lambda: desktop.widget("new.txt"), "the refreshed folder outline")
        desktop.click("Apply Copies")
        wait(lambda: desktop.widget("nested: The destination changed. Review the clone again."),
             "the stale clone error")
        assert snapshot(right) == {**original, "new.txt": b"added during review"}

        desktop.click("Clear Staged Copies")
        review()
        wait(lambda: desktop.widget("Delete  delete.txt\nDelete  new.txt"), "both reviewed deletions")
        desktop.click("Apply Copies")
        wait(lambda: not (right / "new.txt").exists(), "the reviewed destination deletion")
        wait(lambda: not desktop.widget("Clear Staged Copies"), "the completed clone")
        desktop.click("File Shelf")
        wait(lambda: desktop.widget("Actions for left"), "the responsive workspace after cloning")
        assert snapshot(right) == snapshot(left)
        desktop.close()
        assert process.wait(12) == 0


def settings_navigation(desktop):
    with desktop.launch("--welcome") as process:
        wait(lambda: desktop.widget("Welcome to hdiff"), "the welcome screen")
        desktop.click("Settings")
        desktop.click("Open Welcome on a Fresh Launch")
        for section, control in (
            ("Text", "Automatic Syntax Coloring Limit"),
            ("Images", "Align Position on Open"),
            ("Folders", "Larger Folder Rows"),
            ("Colors", "Highlight Intensity"),
            ("Integration", "Copy Command Path"),
        ):
            desktop.click(section)
            wait(lambda: desktop.widget(control), f"the {section} settings")
        desktop.click("Done")
        wait(lambda: desktop.widget("Welcome to hdiff"), "the closed settings")
        desktop.close()
        assert process.wait(12) == 0

    with desktop.launch("--no-recovery") as process:
        wait(lambda: desktop.widget("Welcome to hdiff"), "the saved startup preference")
        desktop.close()
        assert process.wait(12) == 0


def about(desktop):
    def check_action_is_visible(window, *, max_height=None):
        control = desktop.widget("Check for Updates")
        if control is None:
            return False
        geometry = dict(line.split("=", 1) for line in run("xdotool", "getwindowgeometry", "--shell", window).splitlines())
        height = int(geometry["HEIGHT"])
        _, _, x, y = control
        return (max_height is None or height <= max_height) and 0 < x < int(geometry["WIDTH"]) and 0 < y < height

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
        assert desktop.widget("File") is None and desktop.widget("Help") is None
        assert desktop.widget("Restart hdiff") is None
        run("xdotool", "windowsize", about_window, "350", "245")
        wait(lambda: check_action_is_visible(about_window, max_height=245), "the update button in a short About window")
        run("wmctrl", "-ic", hex(int(about_window)))
        desktop.click("Settings")
        desktop.click("About")
        wait(lambda: desktop.widget("Check for Updates"), "About in Settings")
        assert desktop.widget("Developed by Mohamed Elashri")
        assert desktop.widget("Licence · GPL-3.0-only")
        assert desktop.widget("GitHub Repository")
        assert run("xdotool", "getactivewindow") == desktop.window
        wait(lambda: desktop.widget("File") is None, "the hidden workspace menu on the About tab")
        assert check_action_is_visible(desktop.window)
        desktop.click("Done")
        wait(lambda: desktop.widget("File"), "the restored workspace menu")
        desktop.close()
        assert process.wait(12) == 0


def home_navigation(desktop):
    with desktop.launch("--text", "before\n", "after\n") as process:
        wait(lambda: desktop.widget("Change 1 of 1"), "the original comparison")
        desktop.click("Find")
        wait(lambda: desktop.widget("Find in both files", kind="GtkEntry"), "the comparison search field")
        desktop.click("Home")
        wait(lambda: desktop.widget("Open Example"), "Getting Started")
        assert desktop.widget("Articles") is None
        assert desktop.widget("What’s New") is None
        desktop.click("Favorites")
        wait(lambda: desktop.widget("Mark a recent comparison as a favorite to keep it here."), "Favorites")
        desktop.click("Home")
        wait(lambda: desktop.widget("Open Example"), "Getting Started from Favorites")
        desktop.click("Text A | Text B")
        wait(lambda: desktop.widget("Change 1 of 1"), "the preserved comparison tab")
        assert desktop.widget("Find in both files", kind="GtkEntry")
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
        cases = (merge, merge_write_failure, recovery, git_parent, reopen_recent, hdr_pixels, git_index,
                 close_file_info, wrapped_search_info, resume_file_watch, change_highlight, folder_clone,
                 settings_navigation, about, home_navigation)
        for test in cases:
            with TemporaryDirectory(dir=args.scratch, prefix=test.__name__ + "-") as directory:
                test(Desktop(args.app.resolve(), Path(directory), args.scratch / "probe.so"))
                print(f"PASS {test.__name__}", flush=True)
    finally:
        stop(window_manager)


if __name__ == "__main__":
    main()
