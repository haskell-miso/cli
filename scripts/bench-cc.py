#!/usr/bin/env python3
"""Compare C compilers for miso: gcc and clang against FTLC (rysana.com/ftlc).

mhs compiles Haskell to C, so a C compiler builds the miso tool itself and
every native program miso builds.  This measures, for each compiler:

  1. building the tool: the cc command of the Makefile (build/miso)
  2. running the tool it built: miso build on a library (a type check),
     and the mhs inside it compiling the tool's own source to C
  3. a user's native project: miso build, then the program it built

FTLC compiles C and C++ only, not assembly, so it cannot build MicroHs's
assembly evaluator (eval_asm.S): it gets the C evaluator (-DWANT_ASM=0).
gcc and clang are measured both ways, to tell the compiler's effect from
the evaluator's.

  scripts/bench-cc.py [--runs N] [--parts 123] [--out FILE]

Run on x86_64 Linux, with cc, make, curl and tar.  It downloads MicroHs and
MicroCabal at the revisions of flake.lock, the release of nix/release.json
(for its package database), and FTLC, all under build/bench.  A compiler
that is not installed is left out.  Environment:

  BENCH_MHSSRC, BENCH_MCABALSRC   checkouts to use instead of downloading
  BENCH_TARBALL                   a release tarball to use instead
  BENCH_FTLC                      an ftlc to use instead ("" for none)
  BENCH_CCS                       the compilers to measure (default "gcc clang ftlc")
  FTLC_VERSION, FTLC_SHA256       the FTLC release to download, and its sha256
"""
import argparse, hashlib, json, os, re, resource, shutil, statistics, subprocess, sys, time

TOP = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
WORK = os.path.join(TOP, "build", "bench")
# The release of github.com/rysana-os/ftlc's checksums.txt at 0.4.26
FTLC_VERSION = os.environ.get("FTLC_VERSION", "0.4.26")
FTLC_SHA256 = os.environ.get("FTLC_SHA256", "35bc9b7788f7ef1c1d06a6cd2fb5c19b9ebf605885cfb7be2b5abb9445e9a61c")


def say(msg):
    print("==> " + msg, flush=True)


def sh(cmd, **kw):
    """Run a command, and fail if it fails."""
    subprocess.run(cmd, check=True, **kw)


def timed(cmd, cwd=None, env=None):
    """Run a command: (ok, wall seconds, CPU seconds of it and its children, output)."""
    before = resource.getrusage(resource.RUSAGE_CHILDREN)
    start = time.perf_counter()
    p = subprocess.run(cmd, cwd=cwd, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
    wall = time.perf_counter() - start
    after = resource.getrusage(resource.RUSAGE_CHILDREN)
    cpu = (after.ru_utime - before.ru_utime) + (after.ru_stime - before.ru_stime)
    return p.returncode == 0, wall, cpu, p.stdout


def measure(runs, cmd, cwd=None, env=None, before=None):
    """The median of several runs: (ok, wall, cpu, output of the last run)."""
    walls, cpus, out = [], [], ""
    for _ in range(runs):
        if before:
            before()
        ok, wall, cpu, out = timed(cmd, cwd=cwd, env=env)
        if not ok:
            return False, None, None, out
        walls.append(wall)
        cpus.append(cpu)
    return True, statistics.median(walls), statistics.median(cpus), out


def fetch(url, dest):
    sh(["curl", "-fsSL", "--retry", "3", "-o", dest, url])


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def untar(tarball, dest, strip=1):
    os.makedirs(dest, exist_ok=True)
    sh(["tar", "-xzf", tarball, "-C", dest, "--strip-components=%d" % strip])


def lock_rev(name):
    """The revision flake.lock has for an input."""
    lock = json.load(open(os.path.join(TOP, "flake.lock")))
    node = lock["nodes"][lock["nodes"]["root"]["inputs"][name]]
    return node["locked"]["rev"]


def sources():
    """MicroHs (at the revision miso pins) and MicroCabal, as flake.nix builds with."""
    mhssrc, mcabalsrc = os.environ.get("BENCH_MHSSRC"), os.environ.get("BENCH_MCABALSRC")
    if not mcabalsrc:
        mcabalsrc = os.path.join(WORK, "src", "microcabal")
        if not os.path.isdir(mcabalsrc):
            say("fetching MicroCabal")
            fetch("https://github.com/augustss/MicroCabal/archive/%s.tar.gz" % lock_rev("microcabal"), os.path.join(WORK, "microcabal.tar.gz"))
            untar(os.path.join(WORK, "microcabal.tar.gz"), mcabalsrc)
    if not mhssrc:
        mhssrc = os.path.join(WORK, "src", "microhs")
        if not os.path.isdir(mhssrc):
            say("fetching MicroHs")
            pins = os.path.join(WORK, "source.nix")
            fetch("https://raw.githubusercontent.com/dmjio/miso/%s/nix/source.nix" % lock_rev("miso"), pins)
            m = re.search(r'microhs = fetchFromGitHub \{.*?rev = "([0-9a-f]{40})"', open(pins).read(), re.S)
            if not m:
                sys.exit("no microhs pin in miso's nix/source.nix")
            fetch("https://github.com/augustss/MicroHs/archive/%s.tar.gz" % m.group(1), os.path.join(WORK, "microhs.tar.gz"))
            untar(os.path.join(WORK, "microhs.tar.gz"), mhssrc)
    return os.path.abspath(mhssrc), os.path.abspath(mcabalsrc)


def release():
    """The release of nix/release.json, unpacked: its package database is what the tool runs with."""
    tarball = os.environ.get("BENCH_TARBALL")
    if not tarball:
        asset = json.load(open(os.path.join(TOP, "nix", "release.json")))["assets"]["x86_64-linux"]
        tarball = os.path.join(WORK, "release.tar.gz")
        if not os.path.isfile(tarball):
            say("fetching " + asset["url"])
            fetch(asset["url"], tarball)
        if sha256(tarball) != asset["sha256"]:
            sys.exit("the release tarball does not have the sha256 of nix/release.json")
    tool = os.path.join(WORK, "tool")
    shutil.rmtree(tool, ignore_errors=True)
    untar(tarball, tool)
    return tool


def ftlc():
    """The ftlc to measure, or None: $BENCH_FTLC, else the pinned release, checked against its sha256."""
    if "BENCH_FTLC" in os.environ:
        return os.environ["BENCH_FTLC"] or None
    exe = os.path.join(WORK, "ftlc", "bin", "ftlc")
    if not os.path.isfile(exe):
        say("fetching FTLC " + FTLC_VERSION)
        os.makedirs(os.path.dirname(exe), exist_ok=True)
        try:
            fetch("https://rysana.com/ftlc/releases/%s/ftlc-x64-linux" % FTLC_VERSION, exe)
        except subprocess.CalledProcessError:
            say("could not download FTLC: leaving it out")
            return None
    if sha256(exe) != FTLC_SHA256:
        say("FTLC does not have the expected sha256 (%s): leaving it out" % sha256(exe))
        return None
    os.chmod(exe, 0o755)
    return exe


# FTLC 0.4.26's C library has no mkstemps (a glibc and BSD function, not
# POSIX), which MicroHs's runtime names temporary files with.  FTLC builds
# a copy of the runtime that starts with this one.
MKSTEMPS = r"""/* mkstemps, for a C library without it (scripts/bench-cc.py) */
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
static int mkstemps(char *tmpl, int suffixlen)
{
  static const char cs[] = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";
  size_t len = strlen(tmpl);
  if (suffixlen < 0 || len < 6 + (size_t)suffixlen) { errno = EINVAL; return -1; }
  char *x = tmpl + len - suffixlen - 6;
  unsigned long long seed = (unsigned long long)time(0) * 1000003ULL ^ (unsigned long long)getpid();
  for (int attempt = 0; attempt < 100; attempt++) {
    unsigned long long r = seed = seed * 6364136223846793005ULL + 1442695040888963407ULL;
    r >>= 16;
    for (int i = 0; i < 6; i++) { x[i] = cs[r % 62]; r /= 62; }
    int fd = open(tmpl, O_RDWR | O_CREAT | O_EXCL, 0600);
    if (fd >= 0) return fd;
    if (errno != EEXIST) return -1;
  }
  errno = EEXIST;
  return -1;
}
"""


def with_mkstemps(rts, name):
    """A copy of a MicroHs runtime directory whose unix/extra.c defines mkstemps."""
    copy = os.path.join(WORK, name)
    shutil.rmtree(copy, ignore_errors=True)
    shutil.copytree(rts, copy, ignore=shutil.ignore_patterns("*.o"))
    extra = os.path.join(copy, "unix", "extra.c")
    text = open(extra).read()
    open(extra, "w").write(MKSTEMPS + text)
    return copy


def version(cc):
    for flag in ("--version", "version"):
        p = subprocess.run([cc, flag], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
        if p.returncode == 0 and p.stdout.strip():
            return p.stdout.strip().splitlines()[0]
    return "(version unknown)"


def excerpt(out, n=6):
    """The first lines of a failed command's output that look like errors."""
    lines = [l for l in out.splitlines() if l.strip()]
    errors = [l for l in lines if "error" in l.lower()] or lines
    return " / ".join(l.strip()[:200] for l in errors[:n])


def fmt(x):
    return "failed" if x is None else ("%.2f s" % x)


def ratio(x, base):
    return "" if x is None or not base else " (%.2fx)" % (x / base)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--runs", type=int, default=3)
    ap.add_argument("--out", default=os.path.join(WORK, "results.md"))
    ap.add_argument("--parts", default="123", help="which of the three measurements to make (default 123)")
    args = ap.parse_args()
    os.makedirs(WORK, exist_ok=True)
    os.chdir(TOP)

    mhssrc, mcabalsrc = sources()
    rts = os.path.join(mhssrc, "src", "runtime")
    say("building mhs from MicroHs's generated C")
    sh(["make", "-C", mhssrc, "bin/mhs"])
    say("compiling the miso tool to C (build/miso.c)")
    sh(["make", "build/miso.c", "MHS=" + os.path.join(mhssrc, "bin", "mhs"), "MHSSRC=" + mhssrc, "MCABALSRC=" + mcabalsrc])
    tool = release()
    ftlc_exe = ftlc()

    # name, compiler, flags, with the assembly evaluator
    variants = []
    wanted = os.environ.get("BENCH_CCS", "gcc clang ftlc").split()
    system = [cc for cc in ("gcc", "clang") if cc in wanted and shutil.which(cc)]
    if "ftlc" not in wanted:
        ftlc_exe = None
    for cc in system:
        variants += [(cc + " -O2", cc, ["-O2"], True), (cc + " -O3", cc, ["-O3"], True),
                     (cc + " -O3, C evaluator", cc, ["-O3"], False)]
    if ftlc_exe:
        variants += [("ftlc (-O3 is its default), C evaluator", ftlc_exe, [], False)]
    compilers = ["%s: %s" % (cc, version(shutil.which(cc))) for cc in system]
    compilers.append("ftlc: " + (version(ftlc_exe) + " (release %s)" % FTLC_VERSION if ftlc_exe else "not available, left out"))

    md, notes = [], []
    ftlc_needs_mkstemps = False

    # 1. Building the tool: the cc command of the Makefile's build/miso rule
    say("1. building the tool")
    bins = os.path.join(WORK, "bin")
    shutil.rmtree(bins, ignore_errors=True)
    os.makedirs(bins)
    built = {}
    rows = []
    for name, cc, flags, asm in (variants if "1" in args.parts or "2" in args.parts else []):
        exe = os.path.join(bins, re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-"))
        def command(rts):
            cmd = [cc] + flags + ["-w", "-I" + rts, "-I" + os.path.join(rts, "unix"), "-Icbits",
                                  os.path.join(rts, "main.c"), os.path.join(rts, "eval.c")]
            cmd += [os.path.join(rts, "eval_asm.S")] if asm else ["-DWANT_ASM=0"]
            return cmd + ["build/miso.c", "cbits/serve.c", "-lm", "-pthread", "-o", exe]
        ok, wall, cpu, out = measure(args.runs, command(rts))
        if not ok and cc == ftlc_exe:
            # as it is FTLC stops at mkstemps: say so, and measure with one added
            notes.append("As they are, the sources do not build with `%s`: %s" % (name, excerpt(out)))
            ftlc_needs_mkstemps = True
            ok, wall, cpu, out = measure(args.runs, command(with_mkstemps(rts, "rts-ftlc")))
        say("%s: %s" % (name, fmt(wall)))
        if ok:
            built[name] = exe
            rows.append((name, wall, cpu, os.path.getsize(exe)))
        else:
            rows.append((name, None, None, None))
            notes.append("Building the tool with `%s` failed: %s" % (name, excerpt(out)))
    base = next((w for n, w, _, _ in rows if n == "gcc -O2"), None)
    md += ["### 1. Building the tool", "",
           "The C compiler command of the Makefile (`build/miso`): MicroHs's runtime, `build/miso.c` and `cbits/serve.c`. "
           "Wall time is what you wait; CPU time is the work, summed over cores.", "",
           "| compiler | wall | CPU | `miso` size |", "|---|---|---|---|"]
    for name, wall, cpu, size in rows:
        md.append("| %s | %s%s | %s | %s |" % (name, fmt(wall), ratio(wall, base), fmt(cpu),
                                              "" if size is None else "%.2f MB" % (size / 1e6)))

    # 2. Running the tool each compiler built, with the release's package database
    say("2. running the tool")
    if "2" not in args.parts:
        built = {}
    home = os.path.join(WORK, "home")
    env = dict(os.environ, MISO_HOME=home, PATH=os.path.join(tool, "bin") + os.pathsep + os.environ["PATH"])
    shapes = os.path.join(WORK, "shapes")
    shutil.rmtree(shapes, ignore_errors=True)
    shutil.copytree(os.path.join(TOP, "examples", "shapes"), shapes)
    miso = os.path.join(tool, "bin", "miso")
    released = os.path.join(WORK, "miso.release")
    shutil.copy2(miso, released)

    def clean_shapes():
        for d in (".miso", ".mhscache", "dist", ".miso-build.log"):
            p = os.path.join(shapes, d)
            shutil.rmtree(p, ignore_errors=True) if os.path.isdir(p) else (os.path.exists(p) and os.remove(p))

    selfc = os.path.join(WORK, "self.c")
    selfcmd = [miso, "mhs", "-i" + os.path.join(mhssrc, "src"), "-i" + os.path.join(mhssrc, "mhs"),
               "-ibuild/mcabal", "-ibuild/gen", "-isrc", "-o" + selfc, "Miso.CLI.Main"]
    rows, reference = [], None
    for name, exe in ([("the v-release binary", released)] if "2" in args.parts else []) + list(built.items()):
        shutil.copy2(exe, miso)
        ok1, check, _, out1 = measure(max(args.runs, 5), [miso, "build"], cwd=shapes, env=env, before=clean_shapes)
        if os.path.exists(selfc):
            os.remove(selfc)
        ok2, selft, _, out2 = measure(args.runs, selfcmd, env=env)
        same = ""
        if ok2:
            got = sha256(selfc)
            reference = reference or got
            same = "same" if got == reference else "DIFFERENT"
        say("%s: miso build %s, mhs on its own source %s %s" % (name, fmt(check), fmt(selft), same))
        rows.append((name, check, selft, same))
        if not ok1:
            notes.append("`miso build` with the tool built by `%s` failed: %s" % (name, excerpt(out1)))
        if not ok2:
            notes.append("`miso mhs` on the tool's source, built by `%s`, failed: %s" % (name, excerpt(out2)))
    shutil.copy2(released, miso)
    rel = json.load(open(os.path.join(TOP, "nix", "release.json")))["version"]
    b1 = next((c for n, c, _, _ in rows if n == "gcc -O2"), None)
    b2 = next((s for n, _, s, _ in rows if n == "gcc -O2"), None)
    md += ["", "### 2. Running the tool", "",
           "Each `miso` of the table above, in place of the one of the %s release (static, built by nix), with that release's packages. "
           "`miso build` is on `examples/shapes`, a library, which miso type checks. "
           "\"mhs on its own source\" is `miso mhs` compiling the tool (MicroHs, MicroCabal and `src/`) to C; "
           "the last column says whether that C is the same as the first row's." % rel, "",
           "| `miso` built by | `miso build` (type check) | mhs on its own source | its output |", "|---|---|---|---|"]
    for name, check, selft, same in rows:
        md.append("| %s | %s%s | %s%s | %s |" % (name.replace("v-release", rel + " release"), fmt(check), ratio(check, b1), fmt(selft), ratio(selft, b2), same))

    # 3. A user's native project: mhs runs "cc" (mhs.conf), so a cc on the PATH picks the compiler
    say("3. a native project")
    proj = os.path.join(WORK, "nfib")
    shutil.rmtree(proj, ignore_errors=True)
    os.makedirs(os.path.join(proj, "app"))
    open(os.path.join(proj, "miso.yml"), "w").write("name: nfib\nversion: 0.1.0\nmain: Main\nsource-dirs: [app]\ntarget: native\n")
    open(os.path.join(proj, "app", "Main.hs"), "w").write(
        "module Main(main) where\n"
        "import Data.List (foldl')\n\n"
        "nfib :: Int -> Int\n"
        "nfib n = if n < 2 then 1 else nfib (n - 1) + nfib (n - 2) + 1\n\n"
        "main :: IO ()\n"
        "main = do\n"
        "  print (nfib 32)\n"
        "  print (foldl' (+) 0 [ (x * x) `mod` 7 | x <- [1 .. 3000000 :: Int] ])\n")
    shims = os.path.join(WORK, "shims")
    shutil.rmtree(shims, ignore_errors=True)

    def shim(key, cc, c_evaluator, runtime=None):
        # mhs's command names eval_asm.S, and eval.o (the runtime as the
        # release's compiler built it, with the assembly evaluator).  For the C
        # evaluator: no .S file, eval.c instead of eval.o, and -DWANT_ASM=0.
        d = os.path.join(shims, key)
        os.makedirs(d)
        body = "#!/bin/bash\n"
        if c_evaluator:
            # runtime: (the tool's runtime directory, a copy of it to compile instead)
            swap = '  a="${a//"FROM"/"TO"}"\n'.replace("FROM", runtime[0]).replace("TO", runtime[1]) if runtime else ""
            body += ('args=()\nfor a in "$@"; do\n  case "$a" in\n    *.S) continue ;;\n    */eval.o) a="${a%.o}.c" ;;\n  esac\n'
                     + swap + '  args+=("$a")\ndone\nexec "CC" -DWANT_ASM=0 "${args[@]}"\n').replace("CC", cc)
        else:
            body += 'exec "%s" "$@"\n' % cc
        open(os.path.join(d, "cc"), "w").write(body)
        os.chmod(os.path.join(d, "cc"), 0o755)
        return d

    ccs = []
    for cc in system:
        ccs += [(cc, shim(cc, shutil.which(cc), False)), (cc + ", C evaluator", shim(cc + "-c", shutil.which(cc), True))]
    if ftlc_exe:
        # mhs names the runtime as bin/../mhs-VERSION/...; match from mhs-VERSION on
        trts = subprocess.run(["find", tool, "-type", "d", "-path", "*/data/src/runtime"], stdout=subprocess.PIPE, text=True).stdout.split()
        runtime = None
        if ftlc_needs_mkstemps and trts:
            runtime = (os.path.relpath(trts[0], tool), os.path.relpath(with_mkstemps(trts[0], "rts-ftlc-tool"), tool))
        ccs.append(("ftlc, C evaluator", shim("ftlc", ftlc_exe, True, runtime)))

    def clean_proj():
        for d in (".miso", ".mhscache", "dist", ".miso-build.log"):
            p = os.path.join(proj, d)
            shutil.rmtree(p, ignore_errors=True) if os.path.isdir(p) else (os.path.exists(p) and os.remove(p))

    rows, expected = [], None
    for name, d in (ccs if "3" in args.parts else []):
        penv = dict(env, PATH=d + os.pathsep + env["PATH"])
        ok, build, _, out = measure(args.runs, [miso, "build"], cwd=proj, env=penv, before=clean_proj)
        run, size, result = None, None, ""
        exe = os.path.join(proj, "dist", "nfib")
        if ok and os.path.isfile(exe):
            size = os.path.getsize(exe)
            ok2, run, _, out2 = measure(args.runs, [exe], cwd=proj)
            if ok2:
                expected = expected or out2
                result = "same" if out2 == expected else "DIFFERENT"
            else:
                notes.append("The program built with `%s` failed: %s" % (name, excerpt(out2)))
        else:
            notes.append("`miso build` of a native project with `%s` as cc failed: %s" % (name, excerpt(out)))
        say("%s: miso build %s, the program %s %s" % (name, fmt(build), fmt(run), result))
        rows.append((name, build, run, size, result))
    b1 = next((b for n, b, _, _, _ in rows if n == "gcc"), None)
    b2 = next((r for n, _, r, _, _ in rows if n == "gcc"), None)
    md += ["", "### 3. A native project", "",
           "`miso build` of a new project with `target: native` (the %s release's `miso`), then the program it made: "
           "`nfib 32` and a fold over three million numbers. mhs runs `cc` with `-O3` (`mhs.conf`), so the compiler is a `cc` first on the `PATH`. "
           "The release ships the runtime compiled (`eval.o`), which a build with gcc or clang links; the C evaluator rows and FTLC compile `eval.c` in every build." % rel, "",
           "| cc | `miso build` | the program | its size | its output |", "|---|---|---|---|---|"]
    for name, build, run, size, result in rows:
        md.append("| %s | %s%s | %s%s | %s | %s |" % (name, fmt(build), ratio(build, b1), fmt(run), ratio(run, b2),
                                                    "" if size is None else "%.2f MB" % (size / 1e6), result))

    cpu = subprocess.run("grep -m1 'model name' /proc/cpuinfo | cut -d: -f2", shell=True, stdout=subprocess.PIPE, text=True).stdout.strip()
    head = ["## C compilers for miso: gcc, clang and FTLC", "",
            "Medians of %d runs (5 for the type check) on %s, %d cores. Ratios are against gcc (-O2 in the first two tables), so under 1x is faster. "
            "FTLC does not compile assembly, so it cannot build MicroHs's assembly evaluator (`eval_asm.S`) and gets the C one (`-DWANT_ASM=0`); "
            "the \"C evaluator\" rows give gcc and clang the same." % (args.runs, cpu or "an unknown CPU", os.cpu_count()), ""]
    if ftlc_needs_mkstemps:
        head[-2] += (" FTLC's C library also has no `mkstemps`, which the runtime calls, so as they are the sources do not build with it: "
                     "its rows are with a 20-line `mkstemps` added to a copy of the runtime (`unix/extra.c`).")
    head += ["- " + c for c in compilers] + [""]
    tail = ([""] + ["### Failures", ""] + ["- " + n for n in notes]) if notes else []
    text = "\n".join(head + md + tail) + "\n"
    open(args.out, "w").write(text)
    print(text)


if __name__ == "__main__":
    main()
