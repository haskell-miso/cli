#!/usr/bin/env python3
"""Draw the terminal demo, site/demo/session.cast, as two animated SVGs.

    render.py SESSION.cast FONT_DIR OUT_DIR

FONT_DIR has JetBrainsMono-Regular.ttf and JetBrainsMono-Bold.ttf.  It writes
OUT_DIR/terminal-light.svg and OUT_DIR/terminal-dark.svg: the session played
back through a terminal emulator (pyte), with the long waits shortened, each
line of the screen shown for the times it was on it (CSS animations, so the
SVG works as an <img>, in a README too), and the fonts' glyphs it uses
embedded.  With prefers-reduced-motion it shows one still frame.  Needs pyte,
fontTools and brotli (render.sh has them).
"""
import base64, html, io, json, re, sys
import pyte
from fontTools import subset
from fontTools.ttLib import TTFont

COLS, ROWS = 80, 20

# the window, in px: a 13px JetBrains Mono, whose glyphs are 0.6em wide
FONT_SIZE = 13
CHAR_W = FONT_SIZE * 0.6
LINE_H = 20
PAD_X, PAD_TOP, PAD_BOTTOM = 22, 16, 18
BAR_H = 38
WIDTH = round(PAD_X * 2 + COLS * CHAR_W)
HEIGHT = BAR_H + PAD_TOP + ROWS * LINE_H + PAD_BOTTOM

# haskell-miso.org's paper and ink (site/static/style.css), for the
# terminal's colours: miso's output uses blue, green, cyan, yellow, red and dim
THEMES = {
    "light": {
        "bg": "#ffffff", "bar": "#f6f3ec", "line": "#e3ddd0", "title": "#6f695f",
        "fg": "#23201a", "dim": "#7a7262", "blue": "#0d6296", "green": "#3d7a17",
        "cyan": "#0b7285", "yellow": "#96690a", "red": "#c0391b", "magenta": "#a1306e",
        "accent": "#d9770a", "cursor": "#d9770a",
    },
    "dark": {
        "bg": "#0f0e0c", "bar": "#171411", "line": "#29251f", "title": "#958d81",
        "fg": "#ece6da", "dim": "#8b847a", "blue": "#8fd3ff", "green": "#b5e07f",
        "cyan": "#7fdcd3", "yellow": "#ffd166", "red": "#ff8a73", "magenta": "#f5a3d0",
        "accent": "#ffb84a", "cursor": "#ffb84a",
    },
}
PYTE_COLORS = {"blue": "blue", "green": "green", "cyan": "cyan", "brown": "yellow", "red": "red",
               "magenta": "magenta", "brightblack": "dim", "ff8700": "accent"}

# the time: what the commands took, with long waits made shorter (the
# build's spinner turns every 0.4s); the last frame is held, then it loops
def squeeze(gap):
    return gap if gap <= 0.12 else 0.12 + (gap - 0.12) * 0.35
HOLD_END = 4.0


def frames(cast_path):
    """(start, end, rows, cursor) for each screen the session showed."""
    lines = open(cast_path).read().splitlines()
    events = [json.loads(l) for l in lines[1:]]
    screen = pyte.Screen(COLS, ROWS)
    stream = pyte.Stream(screen)
    out, t, last = [], 0.0, None
    for (when, _, data) in events:
        if last is not None:
            t += squeeze(when - last)
        last = when
        # pyte has no dim: draw it as bright black
        data = re.sub(r"\x1b\[([0-9;]*)m",
                      lambda m: "\x1b[" + ";".join("90" if p == "2" else p for p in m.group(1).split(";")) + "m",
                      data)
        stream.feed(data)
        snap = (tuple(row_runs(screen, y) for y in range(ROWS)), (screen.cursor.x, screen.cursor.y))
        if out and out[-1][1] == snap:
            continue
        # a screen shown for less than 30ms is not seen: the next one replaces it
        if out and t - out[-1][0] < 0.03:
            out[-1] = (out[-1][0], snap)
        else:
            out.append((t, snap))
    result = []
    for i, (start, snap) in enumerate(out):
        end = out[i + 1][0] if i + 1 < len(out) else t + HOLD_END
        result.append((start, end) + snap)
    return result, t + HOLD_END


def row_runs(screen, y):
    line = screen.buffer[y]
    runs, cur, style = [], "", None
    for x in range(COLS):
        ch = line[x]
        st = (PYTE_COLORS.get(ch.fg, "fg"), bool(ch.bold))
        if st != style and cur:
            runs.append((style, cur))
            cur = ""
        style = st
        cur += ch.data
    if cur:
        runs.append((style, cur))
    while runs and not runs[-1][1].strip():
        runs.pop()
    if runs:
        runs[-1] = (runs[-1][0], runs[-1][1].rstrip())
    return tuple(runs)


def font_face(path, weight, text):
    opts = subset.Options()
    opts.flavor = "woff2"
    opts.layout_features = []      # no ligatures: ==> stays three characters
    opts.name_IDs = []
    opts.notdef_outline = True
    font = TTFont(path)
    sub = subset.Subsetter(opts)
    sub.populate(text=text)
    sub.subset(font)
    buf = io.BytesIO()
    font.flavor = "woff2"
    font.save(buf)
    data = base64.b64encode(buf.getvalue()).decode()
    return (f'@font-face{{font-family:"JetBrains Mono Demo";font-weight:{weight};'
            f'src:url(data:font/woff2;base64,{data}) format("woff2")}}')


def pct(t, total):
    return f"{100 * t / total:.3f}".rstrip("0").rstrip(".") + "%"


def keyframes(name, spans, total):
    """visible during spans [(a, b)], hidden otherwise; jumps, no fades"""
    ks = ["0%{opacity:0}"] if spans[0][0] > 0 else []
    for a, b in spans:
        ks.append(f"{pct(a, total)}{{opacity:1}}")
        if b < total:
            ks.append(f"{pct(b, total)}{{opacity:0}}")
    return f"@keyframes {name}{{{''.join(ks)}}}"


def render(frame_list, total, theme_name, fonts, poster_index):
    th = THEMES[theme_name]
    # each distinct line at each row: the times it is on screen
    rows, cursors = {}, {}
    for i, (a, b, screen_rows, cur) in enumerate(frame_list):
        for y, runs in enumerate(screen_rows):
            if runs:
                rows.setdefault((y, runs), []).append((a, b, i == poster_index))
        cursors.setdefault(cur, []).append((a, b, i == poster_index))

    def merge(spans):
        out = []
        for a, b, _ in sorted(spans):
            if out and abs(out[-1][1] - a) < 1e-9:
                out[-1] = (out[-1][0], b)
            else:
                out.append((a, b))
        return out

    css, body = [], []
    for n, ((y, runs), spans) in enumerate(sorted(rows.items(), key=lambda kv: kv[1][0][0])):
        name = f"r{n}"
        css.append(keyframes(name, merge(spans), total))
        poster = any(p for _, _, p in spans)
        x0 = PAD_X
        y0 = BAR_H + PAD_TOP + y * LINE_H + 14
        tspans = "".join(
            f'<tspan class="{c}{" b" if bold else ""}">{html.escape(t)}</tspan>'
            for (c, bold), t in runs)
        body.append(f'<text id="{name}" class="f{" p" if poster else ""}" x="{x0}" y="{y0}">{tspans}</text>')
    for n, ((cx, cy), spans) in enumerate(cursors.items()):
        name = f"c{n}"
        css.append(keyframes(name, merge(spans), total))
        poster = any(p for _, _, p in spans)
        body.append(f'<rect id="{name}" class="f k{" p" if poster else ""}" x="{PAD_X + cx * CHAR_W:.1f}" '
                    f'y="{BAR_H + PAD_TOP + cy * LINE_H + 2}" width="{CHAR_W:.1f}" height="{LINE_H - 3}" rx="1"/>')
    anim = "".join(f"#{n}{{animation-name:{n}}}" for n in
                   [f"r{i}" for i in range(len(rows))] + [f"c{i}" for i in range(len(cursors))])
    colors = "".join(f".{k}{{fill:{th[k]}}}" for k in
                     ["fg", "dim", "blue", "green", "cyan", "yellow", "red", "magenta", "accent"])
    style = (
        "".join(fonts)
        + f'text{{font-family:"JetBrains Mono Demo",ui-monospace,SFMono-Regular,Menlo,monospace;'
          f'font-size:{FONT_SIZE}px;white-space:pre;fill:{th["fg"]}}}'
        + ".b{font-weight:700}" + colors
        + f".k{{fill:{th['cursor']};opacity:.85}}"
        + f".f{{opacity:0;animation-duration:{total:.2f}s;animation-timing-function:steps(1,end);"
          "animation-iteration-count:infinite}"
        + anim + "".join(css)
        + "@media (prefers-reduced-motion:reduce){.f{animation:none!important;opacity:0}.p{opacity:1}}"
    )
    dots = "".join(f'<circle cx="{20 + i * 18}" cy="{BAR_H / 2}" r="5.5" fill="{c}"/>'
                   for i, c in enumerate(["#ff5f57", "#febc2e", "#28c840"]))
    desc = ("A terminal: miso new hello makes a project; miso build compiles it to WebAssembly; "
            "miso dev serves it and rebuilds and reloads the page after an edit; miso watch type checks "
            "on every save, shows a type error with its line, and All good once it is fixed.")
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="{WIDTH}" height="{HEIGHT}" viewBox="0 0 {WIDTH} {HEIGHT}" role="img" aria-labelledby="title desc">
<title id="title">miso in a terminal: new, build, dev and watch</title>
<desc id="desc">{desc}</desc>
<style>{style}</style>
<rect x=".5" y=".5" width="{WIDTH - 1}" height="{HEIGHT - 1}" rx="12" fill="{th['bg']}" stroke="{th['line']}"/>
<path d="M.5 {BAR_H}V12.5a12 12 0 0 1 12-12h{WIDTH - 25}a12 12 0 0 1 12 12V{BAR_H}z" fill="{th['bar']}"/>
<path d="M.5 {BAR_H}H{WIDTH - .5}" stroke="{th['line']}"/>
{dots}
<text x="{WIDTH / 2}" y="{BAR_H / 2 + 4.5}" text-anchor="middle" style="font-family:Inter,system-ui,-apple-system,'Segoe UI',sans-serif;font-size:12.5px;fill:{th['title']}">~/hello</text>
{chr(10).join(body)}
</svg>
"""


def main():
    cast, font_dir, out_dir = sys.argv[1:4]
    frame_list, total = frames(cast)
    # the still frame (reduced motion): the last one before miso watch
    # clears the screen, which has new, build and dev on it
    poster_index = max(i for i, f in enumerate(frame_list)
                       if any("miso watch" in "".join(t for _, t in runs) for runs in f[2]))
    text = "".join("".join(t for _, t in runs) for f in frame_list for runs in f[2]) + " ~/hello"
    fonts = [font_face(f"{font_dir}/JetBrainsMono-Regular.ttf", 400, text),
             font_face(f"{font_dir}/JetBrainsMono-Bold.ttf", 700, text)]
    for theme in THEMES:
        svg = render(frame_list, total, theme, fonts, poster_index)
        path = f"{out_dir}/terminal-{theme}.svg"
        open(path, "w").write(svg)
        print(f"{path}: {len(svg) // 1024} KB, {len(frame_list)} frames, {total:.1f}s loop")


if __name__ == "__main__":
    main()
