#!/usr/bin/env python3
"""Record a scripted taskbay session as an animated GIF: python3 demo/record.py [taskbay|plan]

taskbay writes tasks, runs two agents and merges one; plan arranges tasks with :TaskbayPlan.
Neovim runs the plugin's minimal test config in a detached tmux pane, in a throwaway
repository, with the offline scripted agent from tests/fixtures; keys are typed
through tmux and every screen change becomes a frame, drawn on a character grid from its SGR
colours. Needs tmux, Pillow and a monospace font with Nerd Font icons (TASKBAY_FONT, else
fontconfig's "Hack Nerd Font Mono", else "monospace")."""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time

from PIL import Image, ImageDraw, ImageFont

PLUGIN = Path(__file__).resolve().parents[1]
W = 120

FG, BG, SIZE = (235, 219, 178), (28, 28, 28), 14


def font_file(style: str) -> str:
    for name in filter(None, [os.environ.get("TASKBAY_FONT"), "Hack Nerd Font Mono", "monospace"]):
        found = subprocess.run(
            ["fc-match", "-f", "%{file}", f"{name}:style={style}"],
            capture_output=True,
            text=True,
        ).stdout
        if found:
            return found
    raise RuntimeError(f"No font found for style {style!r}")


fonts = {
    False: ImageFont.truetype(font_file("Regular"), SIZE),
    True: ImageFont.truetype(font_file("Bold"), SIZE),
}
cw, ch = round(fonts[False].getlength("M")), SIZE + 4


def palette(n: int) -> tuple[int, int, int]:  # xterm 256 colours
    base = [
        (0, 0, 0), (205, 0, 0), (0, 205, 0), (205, 205, 0),
        (0, 0, 238), (205, 0, 205), (0, 205, 205), (229, 229, 229),
        (127, 127, 127), (255, 0, 0), (0, 255, 0), (255, 255, 0),
        (92, 92, 255), (255, 0, 255), (0, 255, 255), (255, 255, 255),
    ]
    if n < 16:
        return base[n]
    if n < 232:
        n -= 16
        r, g, b = n // 36, n // 6 % 6, n % 6
        return (
            0 if r == 0 else 55 + r * 40,
            0 if g == 0 else 55 + g * 40,
            0 if b == 0 else 55 + b * 40,
        )
    level = 8 + (n - 232) * 10
    return (level, level, level)


def render(text: str, width: int, height: int) -> Image.Image:
    image = Image.new("RGB", (width * cw, height * ch), BG)
    draw = ImageDraw.Draw(image)
    body = text.split("\x1b[2J", 1)[-1]
    body = re.sub(r"\x1b\[\d+;\d+H$", "", body)
    fg: tuple[int, int, int] = FG
    bg: tuple[int, int, int] | None = None
    bold, reverse = False, False
    for row, line in enumerate(body.split("\r\n")[:height]):
        col = 0
        for token in re.split(r"(\x1b\[[0-9;]*m)", line):
            if token.startswith("\x1b["):
                codes = [int(c) if c else 0 for c in token[2:-1].split(";")]
                i = 0
                while i < len(codes):
                    c = codes[i]
                    if c == 0:
                        fg, bg, bold, reverse = FG, None, False, False
                    elif c == 1:
                        bold = True
                    elif c == 22:
                        bold = False
                    elif c == 7:
                        reverse = True
                    elif c == 27:
                        reverse = False
                    elif c == 39:
                        fg = FG
                    elif c == 49:
                        bg = None
                    elif c in (38, 48):
                        if codes[i + 1] == 2:
                            colour = (codes[i + 2], codes[i + 3], codes[i + 4])
                            i += 4
                        else:
                            colour = palette(codes[i + 2])
                            i += 2
                        if c == 38:
                            fg = colour
                        else:
                            bg = colour
                    elif 30 <= c <= 37 or 90 <= c <= 97:
                        fg = palette(c - 30 if c < 90 else c - 82)
                    elif 40 <= c <= 47 or 100 <= c <= 107:
                        bg = palette(c - 40 if c < 100 else c - 92)
                    i += 1
                continue
            front, back = (bg or BG, fg) if reverse else (fg, bg)
            for char in token:
                x, y = col * cw, row * ch
                if back:
                    draw.rectangle([x, y, x + cw - 1, y + ch - 1], fill=back)
                if char != " ":
                    draw.text((x, y + 2), char, font=fonts[bold], fill=front)
                col += 1
    return image


class Session:
    """files: path -> text, committed first; captions adds a bar below the screen for say() and the
    keys pressed; idle is the longest a still frame lasts in the GIF, in seconds."""

    def __init__(self, out: Path, files: dict[str, str], name="project", height=34, captions=False, idle=2.0):
        self.out = out
        self.height, self.captions, self.idle = height, captions, idle
        self.caption, self.pressed = "", ""
        self.tmp = Path(tempfile.mkdtemp(prefix="taskbay-demo-"))
        self.repo, self.sock = self.tmp / name, str(self.tmp / "tmux.sock")
        self.release = self.tmp / "release"
        self.frames: list[tuple[float, str]] = []  # when, and the whole screen
        self.stop = threading.Event()
        self._create_repository(files)
        self._start_editor()
        self.start = time.time()
        self.thread = threading.Thread(target=self._capture, daemon=True)
        self.thread.start()

    def _create_repository(self, files: dict[str, str]) -> None:
        self.repo.mkdir()
        self.git("init", "-q", "-b", "main")
        self.git("config", "user.name", "Demo")
        self.git("config", "user.email", "demo@example.invalid")
        for path, text in files.items():
            (self.repo / path).write_text(text)
        self.git("add", ".")
        self.git("commit", "-qm", "Initial")

    def git(self, *argv: str) -> None:
        subprocess.run(["git", *argv], cwd=self.repo, check=True, capture_output=True)

    def _start_editor(self) -> None:
        tmp = self.tmp
        (tmp / "bin").mkdir()
        (tmp / "bin/pi").write_text(f'#!/bin/sh\nexec python3 {PLUGIN}/tests/fixtures/pi_agent.py "$@"\n')
        (tmp / "bin/pi").chmod(0o755)
        (tmp / "init.lua").write_text(
            f"dofile({json.dumps(str(PLUGIN / '.build/tests/init.lua'))})\n"
            "vim.o.termguicolors = true\nvim.cmd.colorscheme('retrobox')\n"
            f"require('taskbay').setup({{ pi = {{ cmd = {json.dumps(str(tmp / 'bin/pi'))} }} }})\n"
        )
        env = {
            "PATH": f"{tmp}/bin:" + os.environ["PATH"],
            "XDG_DATA_HOME": f"{tmp}/data",
            "XDG_STATE_HOME": f"{tmp}/state",
            "XDG_CACHE_HOME": f"{tmp}/cache",
            "PI_E2E_LOG": f"{tmp}/agents.jsonl",
            "PI_E2E_RELEASE": str(self.release),
            "TERM": "tmux-256color",
            "COLORTERM": "truecolor",
            "LANG": "en_US.UTF-8",
        }
        envargs = [arg for k, v in env.items() for arg in ("-e", f"{k}={v}")]
        subprocess.run(
            [
                "tmux", "-S", self.sock, "-f", "/dev/null", "new-session", "-d",
                "-x", str(W), "-y", str(self.height), *envargs, "-c", str(self.repo),
                f"nvim -i NONE -u {tmp}/init.lua README.md",
            ],
            check=True,
        )
        self.tmux("set", "-g", "status", "off")
        self.tmux("set", "-g", "escape-time", "0")
        self.tmux("set", "-g", "default-terminal", "tmux-256color")
        self.tmux("set", "-ga", "terminal-overrides", ",*:Tc")

    def tmux(self, *args: str) -> str:
        return subprocess.run(["tmux", "-S", self.sock, *args], text=True, capture_output=True).stdout

    def _bar(self) -> str:
        keys = f" {self.pressed} " if self.pressed else ""
        text = f"  {self.caption}"
        text += " " * (W - len(text) - len(keys) - 1)
        return (
            f"\r\n\x1b[0m\x1b[48;2;60;56;54m{' ' * W}"
            f"\r\n\x1b[1m\x1b[38;2;250;189;47m{text}"
            f"\x1b[48;2;250;189;47m\x1b[38;2;40;40;40m{keys}\x1b[48;2;60;56;54m "
            f"\r\n{' ' * W}\x1b[0m"
        )

    def _capture(self) -> None:
        last = None
        while not self.stop.is_set():
            screen = self.tmux("capture-pane", "-p", "-e", "-N")
            cur = self.tmux("display", "-p", "#{cursor_x} #{cursor_y}").split()
            if screen.strip() and len(cur) == 2:
                body = "\r\n".join(screen.split("\n")[: self.height])
                body += self._bar() if self.captions else ""
                text = f"\x1b[H\x1b[2J{body}\x1b[{int(cur[1]) + 1};{int(cur[0]) + 1}H"
                if text != last:
                    self.frames.append((time.time() - self.start, text))
                    last = text
            time.sleep(0.08)

    def say(self, text: str, pause: float = 2.5) -> None:
        self.caption, self.pressed = text, ""
        time.sleep(pause)

    def keys(self, *keys: str, pause: float = 0.6) -> None:
        self.pressed = " ".join(keys)
        self.tmux("send-keys", *keys)
        time.sleep(pause)

    def type(self, text: str, cps: float = 22) -> None:
        for char in text:
            self.tmux("send-keys", "-l", char)
            time.sleep(1 / cps)

    def until(self, text: str, timeout: float = 30) -> None:
        """Wait until the screen shows text (startup and floats take a variable time)."""
        deadline = time.time() + timeout
        while text not in self.tmux("capture-pane", "-p"):
            if time.time() > deadline:
                screen = self.tmux("capture-pane", "-p")
                self.tmux("kill-server")
                sys.exit(f"demo: timed out waiting for {text!r}\n{screen}")
            time.sleep(0.1)
        time.sleep(0.3)

    def save(self) -> None:
        self.stop.set()
        self.thread.join()
        self.tmux("kill-server")
        rows = self.height + (3 if self.captions else 0)
        images, durations = [], []
        for index, (start, text) in enumerate(self.frames):
            end = self.frames[index + 1][0] if index + 1 < len(self.frames) else start + 3
            images.append(render(text, W, rows).quantize(colors=128, dither=Image.Dither.NONE))
            durations.append(max(20, round(min(end - start, self.idle) * 1000)))
        images[0].save(
            self.out, save_all=True, append_images=images[1:], duration=durations, loop=0, optimize=True, disposal=1
        )
        shutil.rmtree(self.tmp, ignore_errors=True)
        print(f"{self.out}: {len(images)} frames, {sum(durations) / 1000:.0f}s, {self.out.stat().st_size // 1024} KiB")


def taskbay(out: Path) -> None:
    """From writing tasks to merging one."""
    demo = Session(
        out,
        {
            "README.md": "# Project\n\nA tiny greeting library.\n",
            "app.py": "def greet(name):\n    return f'Hello, {name}!'\n",
        },
    )

    demo.until("A tiny greeting library")
    time.sleep(1)
    # 1. Write a task: Space a n opens a blank Markdown task.
    demo.keys("Space", "a", "n", pause=0)
    demo.until("New task")
    demo.type("Add a farewell function")
    demo.keys("Escape", "j", "o", pause=0.2)
    demo.type("Add farewell(name) next to greet().")
    demo.keys("Enter", "Escape", "G", "A", pause=0.3)
    demo.type("write farewell()")
    demo.keys("Enter", pause=0.2)
    demo.type("- [ ] add a test")
    demo.keys("Escape", pause=0.4)
    demo.type(":write")
    demo.keys("Enter", pause=1.5)
    demo.keys("Space", "a", "n", pause=0)
    demo.until("New task")
    demo.type("Add greeting tests")
    demo.keys("Escape", "j", "o", pause=0.2)
    demo.type("Cover greet() with pytest.")
    demo.keys("Enter", "Escape", "G", "A", pause=0.2)
    demo.type("test greet()")
    demo.keys("Escape", pause=0.4)
    demo.type(":write")
    demo.keys("Enter", pause=1.5)
    # 2. The panel is the hub.
    demo.keys("Space", "a", "w", pause=0)
    demo.until("Tasks")
    time.sleep(2)
    demo.keys("?", pause=3.5)
    demo.keys("Escape", pause=1)
    # 3. Start both agents; each gets its own worktree, branch and tab.
    demo.keys("p", pause=3)
    demo.keys("C-\\", "C-n", pause=0.3)
    demo.keys("Space", "a", "w", pause=1.5)
    demo.keys("j", pause=0.8)
    demo.keys("p", pause=3)
    demo.keys("C-\\", "C-n", pause=0.3)
    demo.keys("Space", "a", "w", pause=3)
    demo.keys("Escape", pause=0.5)
    # 4. The agents finish; the panel shows who waits for review.
    demo.release.write_text("")
    time.sleep(2.5)
    demo.keys("C-\\", "C-n", pause=0.3)
    demo.keys("Space", "a", "w", pause=3)
    # 5. Review task 1's diff, then finish (commit + merge).
    demo.keys("d", pause=4.5)
    demo.keys("Escape", "Escape", pause=1.5)
    demo.keys("Space", "a", "w", pause=1.5)
    demo.keys("m", pause=3)
    demo.keys("Down", pause=0.8)
    demo.keys("Enter", pause=3)
    demo.keys("Space", "a", "w", pause=3.5)
    demo.save()


def plan(out: Path) -> None:
    """Six tasks in no order become a plan; finishing the first one makes the next one ready."""
    demo = Session(
        out,
        {
            "README.md": "# Lighthouse\n\nReads a weather sensor and shows its day.\n",
            "lighthouse.py": "def main():\n    print('light on')\n",
            ".gitignore": ".tasks/\n",
        },
        name="lighthouse",
        height=22,
        captions=True,
        idle=4.0,
    )
    (demo.repo / ".tasks").mkdir()
    for number, title in enumerate(
        [
            "Publish the release notes",
            "Command line interface",
            "Store readings in SQLite",
            "Fix the crash on empty input",
            "Parse the sensor feed",
            "Draw a daily chart",
        ],
        1,
    ):
        name = f"{number:03d}-{title.lower().replace(' ', '-')}.md"
        (demo.repo / ".tasks" / name).write_text(f"# {title}\n\n## Actions\n\n- [ ] {title.lower()}\n")

    demo.until("Reads a weather sensor")

    demo.say("Six tasks, written down as they came to mind. Which one goes first?", 1.5)
    demo.keys("Space", "a", "w", pause=0)
    demo.until("Draw a daily chart")
    time.sleep(3)

    demo.say("P opens the plan: one wei line per task, and wei's single keys to arrange them", 0.8)
    demo.keys("P", pause=0)
    demo.until("O order")
    time.sleep(3)

    demo.say("Select lines by their key, then V and a letter: priority", 1.5)
    demo.keys("3", pause=0.5)
    demo.keys("4", pause=0.9)
    demo.keys("V", "A", pause=1.4)
    demo.keys("3", "4", pause=0.4)
    demo.keys("1", "2", pause=0.8)
    demo.keys("V", "B", pause=1.2)
    demo.keys("1", "2", pause=0.4)
    demo.keys("0", "5", pause=0.8)
    demo.keys("V", "C", pause=1.2)
    demo.keys("0", "5", pause=0.5)
    demo.until("priority C")

    demo.say("V and a digit: an estimate for the line under the cursor", 1)
    demo.keys("Home", pause=0.4)
    for estimate in "153123":
        demo.keys("V", estimate, pause=0.5)
        demo.keys("Down", pause=0.25)
    demo.until("(C) (3) Draw")
    time.sleep(1)

    demo.say("S p sorts by priority", 1.2)
    demo.keys("S", pause=1.2)
    demo.keys("p", pause=0)
    demo.until("sorted by priority")
    time.sleep(2)

    demo.say("I selects all lines, E opens them in an ordinary Vim buffer", 1.2)
    demo.keys("I", pause=0.8)
    demo.keys("E", pause=0)
    demo.until("Edit Tasks")
    time.sleep(1.2)
    demo.say("+v1.0 is a milestone: add it to every line at once", 0.6)
    demo.type(":%norm A +v1.0")
    time.sleep(0.6)
    demo.keys("Enter", pause=1.6)
    demo.say("#5 means: this one waits for task 5", 0.6)
    for line, needs in [("3G", "#3"), ("4G", "#5"), ("5G", "#2 #6"), ("6G", "#3")]:
        demo.type(line)
        demo.type(f"A {needs}", cps=12)
        demo.keys("Escape", pause=0.5)
    time.sleep(1.2)
    demo.say(":write puts milestones and prerequisites in the tasks, and shows what is blocked", 0.4)
    demo.type(":write")
    demo.keys("Enter", pause=0)
    demo.until("blocked by #2, #6")
    time.sleep(3.2)

    demo.say("G on the release notes selects what they wait for", 1)
    demo.keys("Home", pause=0.3)
    for _ in range(4):
        demo.keys("Down", pause=0.25)
    demo.keys("G", pause=0)
    demo.until("selected 2 lines")
    time.sleep(2.2)
    demo.keys("2", "5", pause=0.6)

    demo.say("The database comes before the command line: Shift+Up moves a line", 1)
    demo.keys("Home", pause=0.2)
    for _ in range(3):
        demo.keys("Down", pause=0.25)
    demo.keys("S-Up", pause=1.6)
    demo.say("O and a line key moves further: the chart, before the release notes", 1)
    demo.keys("End", pause=0.5)
    demo.keys("O", pause=1.3)
    demo.keys("4", pause=1.6)
    demo.say("U undoes and R redoes; the tasks follow", 0.8)
    demo.keys("U", pause=1.1)
    demo.keys("R", pause=1.6)

    demo.say("Can the parser wait for the release notes? They already wait for it, so no", 1)
    demo.keys("Home", pause=0.3)
    demo.keys("Down", pause=0.4)
    demo.keys("E", pause=0)
    demo.until("Edit Tasks")
    demo.type("A #1", cps=8)
    demo.keys("Escape", pause=0.4)
    demo.type(":write")
    demo.keys("Enter", pause=0)
    demo.until("would block each other")
    time.sleep(3)

    demo.say("A adds a task: priority, estimate, milestone and prerequisite in one line", 0.8)
    demo.keys("A", pause=0.8)
    demo.type("(C) (2) Package for Windows +v1.0 #2")
    time.sleep(0.6)
    demo.keys("Enter", pause=0)
    demo.until("Package for Windows +v1.0 #2 _7")
    time.sleep(2.8)

    demo.say("Q closes the plan. The panel knows it: only what is ready can start", 0.8)
    demo.keys("Q", pause=0.5)
    demo.keys("Space", "a", "w", pause=0)
    demo.until("Package for Windows")
    time.sleep(2.5)
    demo.keys("j", pause=0.3)
    demo.keys("j", pause=0.8)
    demo.keys("Enter", pause=0)
    demo.until("is blocked by #5")
    demo.caption = "SQLite storage is blocked by the parser, so Enter only says so"
    time.sleep(3)

    demo.say("The parser waits for nothing: an agent starts on it in its own worktree", 0.8)
    demo.keys("j", pause=0.3)
    demo.keys("j", pause=0.7)
    demo.keys("p", pause=0)
    demo.until("  working")
    time.sleep(1.5)
    demo.keys("Space", "a", "p", pause=0)
    demo.until("scripted pi")
    time.sleep(2)
    demo.release.write_text("")
    demo.until("task implemented")
    time.sleep(1.2)

    demo.say("The agent is done: m commits its work and merges it", 0.6)
    demo.keys("C-\\", "C-n", pause=0.3)
    demo.keys("Space", "a", "w", pause=0)
    demo.until("Package for Windows")
    time.sleep(1)
    demo.keys("m", pause=0)
    demo.until("commit and merge")
    time.sleep(1.6)
    demo.keys("Down", pause=0.6)
    demo.keys("Enter", pause=0)
    demo.until("finished")
    time.sleep(1.2)

    demo.say("Back in the plan the parser is gone, and SQLite storage is ready", 0.4)
    demo.type(":TaskbayPlan")
    demo.keys("Enter", pause=0)
    demo.until("Store readings in SQLite +v1.0 _3    ready")
    time.sleep(4)
    demo.say("Taskbay runs the tasks, wei plans them  ·  github.com/aklt/wei", 4)
    demo.save()


if __name__ == "__main__":
    story = sys.argv[1] if len(sys.argv) > 1 else "taskbay"
    if story not in ("taskbay", "plan"):
        sys.exit(__doc__)
    {"taskbay": taskbay, "plan": plan}[story](PLUGIN / "demo" / f"{story}.gif")
