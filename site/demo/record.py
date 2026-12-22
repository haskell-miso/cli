#!/usr/bin/env python3
"""Record the terminal session of the website's and the README's demo.

    record.py OUT.cast

Runs real miso commands in a pseudo-terminal (COLS x ROWS) in the current
directory, which the prompt shows as ~, and writes what the terminal showed
as an asciicast v2 file (https://docs.asciinema.org/manual/asciicast/v2/).
The typing is made up: each command is typed at an even pace before it runs.
The output, and its timing, is the commands' own.  render.py draws the file.
record.sh sets up the directory and the PATH (miso, cc, emcc).
"""
import codecs, json, os, re, select, signal, struct, subprocess, sys, time
import fcntl, termios

COLS, ROWS = 80, 20

# a prompt: the directory, dim, and an amber $ (256-colour 208, which
# render.py draws in the site's accent)
def prompt(cwd):
    where = "~" if cwd == "." else "~/" + cwd
    return f"\x1b[2m{where}\x1b[0m \x1b[38;5;208m$\x1b[0m "

# The demo.  ("type", CMD) types a command at the prompt; ("run", CMD,
# STEPS) runs it, where each step waits for a pattern in what the command
# printed since the step before, holds for some seconds, then does
# something: edits a file, presses Ctrl-C, or ends the recording.
SCENES = [
    ("type", "miso new hello"),
    ("run", "miso new hello", []),
    ("pause", 1.0),
    ("type", "cd hello"),
    ("cd", "hello"),
    ("type", "miso build"),
    ("run", "miso build", []),
    ("pause", 1.2),
    ("type", "miso dev"),
    ("run", "miso dev", [
        (r"for changes", 1.4, ("edit", "app/Main.hs", "this += 1", "this += 10")),
        (r"reloading the page", 1.8, ("interrupt",)),
    ]),
    ("pause", 0.8),
    ("type", "miso watch"),
    ("run", "miso watch", [
        (r"Ctrl-C to stop", 1.6, ("edit", "app/Main.hs", "text (ms n)", "text n")),
        (r"Ctrl-C to stop", 3.2, ("edit", "app/Main.hs", "text n", "text (ms n)")),
        (r"Ctrl-C to stop", 2.6, ("end",)),
    ]),
]

TYPE_GAPS = [0.07, 0.05, 0.09, 0.06, 0.05, 0.08, 0.06]  # an even, human pace


class Recorder:
    def __init__(self):
        self.t = 0.0          # the recording's clock
        self.events = []      # (time, text)
        self.cwd = "."

    def emit(self, text):
        self.events.append((round(self.t, 3), text))

    def show_prompt(self):
        self.emit(prompt(self.cwd))

    def type(self, cmd):
        self.t += 0.6
        for i, ch in enumerate(cmd):
            self.t += TYPE_GAPS[i % len(TYPE_GAPS)]
            self.emit(ch)
        self.t += 0.45
        self.emit("\r\n")

    def run(self, cmd, steps):
        master, slave = os.openpty()
        fcntl.ioctl(master, termios.TIOCSWINSZ, struct.pack("HHHH", ROWS, COLS, 0, 0))
        proc = subprocess.Popen(["sh", "-c", cmd], cwd=self.cwd, stdin=slave, stdout=slave,
                                stderr=slave, start_new_session=True)
        os.close(slave)
        start_real, start_t = time.monotonic(), self.t
        decoder = codecs.getincrementaldecoder("utf-8")("replace")
        seen = ""             # what it printed since the last step
        steps = list(steps)
        hold_until = None     # the step whose pattern showed: act at this time
        ended = False
        while True:
            now = time.monotonic()
            if steps and hold_until is not None and now >= hold_until:
                _, _, action = steps.pop(0)
                hold_until, seen = None, ""
                if action[0] == "edit":
                    _, path, old, new = action
                    with open(os.path.join(self.cwd, path)) as f:
                        src = f.read()
                    assert old in src, f"{old!r} is not in {path}"
                    with open(os.path.join(self.cwd, path), "w") as f:
                        f.write(src.replace(old, new, 1))
                elif action[0] == "interrupt":
                    self.t = start_t + (time.monotonic() - start_real)
                    self.emit("^C")
                    os.killpg(proc.pid, signal.SIGINT)
                elif action[0] == "end":
                    ended = True
                    break
            ready, _, _ = select.select([master], [], [], 0.02)
            if ready:
                try:
                    data = os.read(master, 65536)
                except OSError:
                    data = b""
                if not data:
                    break
                text = decoder.decode(data)
                self.t = start_t + (time.monotonic() - start_real)
                self.emit(text)
                seen += text
                if steps and hold_until is None and re.search(steps[0][0], seen):
                    hold_until = time.monotonic() + steps[0][1]
            elif proc.poll() is not None:
                break
        if ended:
            # the recording ends here, with the command still running
            self.t = start_t + (time.monotonic() - start_real)
            os.killpg(proc.pid, signal.SIGKILL)
        proc.wait()
        os.close(master)
        return not ended

    def record(self):
        self.show_prompt()
        for scene in SCENES:
            kind = scene[0]
            if kind == "type":
                self.type(scene[1])
            elif kind == "pause":
                self.t += scene[1]
            elif kind == "cd":
                self.cwd = scene[1]
                self.show_prompt()
            elif kind == "run":
                if self.run(scene[1], scene[2]):
                    self.show_prompt()


def main():
    out = sys.argv[1]
    r = Recorder()
    r.record()
    with open(out, "w") as f:
        f.write(json.dumps({"version": 2, "width": COLS, "height": ROWS,
                            "env": {"TERM": "xterm-256color"}}) + "\n")
        for t, text in r.events:
            f.write(json.dumps([t, "o", text]) + "\n")
    print(f"{out}: {len(r.events)} events, {r.t:.1f}s")


if __name__ == "__main__":
    main()
