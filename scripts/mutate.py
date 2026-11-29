#!/usr/bin/env python3
"""Mutation tester: breaks a copy of the security decision code one way at a time, rebuilds the test
build, runs its selftest and e2e, and lists the mutants that nothing noticed.

    make mutate                       all of it
    make mutate MUTATE="Seen Blob"    only those files
    make mutate MUTATE="--fuzz 20"    also run the fuzzer 20 s on mutants the tests missed

Sources in the repo are never touched: every mutant is built in its own copy under $TMPDIR.
A mutant that does not compile is dropped. One that hangs is killed. A kill is run again, since
both have timing in them."""
import concurrent.futures, os, re, shutil, subprocess, sys, tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FILES = ["Request", "Decide", "Blob", "Caller", "Open", "Seen", "Sanitise", "Prompt", "Socket", "Agent"]
PROMPT_LINES = re.compile(r"delay|elapsed|timeout|armDelay|countdown|errorDwell|promptTimeout")   # Prompt: timing only
COMMENT = re.compile(r"^\s*(//|///|\*)")
SWAPS = [(" == ", " != "), (" != ", " == "), (" <= ", " < "), (" >= ", " > "), (" < ", " <= "), (" > ", " >= "),
         (" && ", " || "), (" || ", " && "), ("true", "false"), ("false", "true"), (" + ", " - "), (" - ", " + ")]


def code_of(line):   # the part of a line before a // comment, and not inside a string
    in_str = False
    for i, c in enumerate(line):
        if c == '"' and line[i - 1:i] != "\\":
            in_str = not in_str
        if not in_str and line[i:i + 2] == "//":
            return line[:i], line[i:]
    return line, ""


def spans(code):   # (start, end) of the text outside string literals
    out, start, in_str = [], 0, False
    for i, c in enumerate(code):
        if c == '"' and code[i - 1:i] != "\\":
            if in_str:
                start = i + 1
            else:
                out.append((start, i))
            in_str = not in_str
    if not in_str:
        out.append((start, len(code)))
    return out


def mutants(name, text):
    return (m for m in changes(name, text) if m)


def changes(name, text):
    lines = text.split("\n")
    for n, line in enumerate(lines):
        if COMMENT.match(line) or not line.strip() or (name == "Prompt" and not PROMPT_LINES.search(line)):
            continue
        code, tail = code_of(line)
        def make(new, what):
            if new + tail == line:   # no change: not a mutant
                return None
            return (name, n + 1, what, "\n".join(lines[:n] + [new + tail] + lines[n + 1:]), line.strip())
        for a, b in SWAPS:
            for s, e in spans(code):
                for m in re.finditer(re.escape(a) if a[0] == " " else r"\b" + a + r"\b", code[s:e]):
                    yield make(code[:s + m.start()] + b + code[s + m.end():], f"{a.strip()} -> {b.strip()}")
        for s, e in spans(code):   # numbers: one up, and zero
            for m in re.finditer(r"(?<![\w.\"])(\d+(?:\.\d+)?)(?![\w.])", code[s:e]):
                v = m.group(1)
                for new in {str(float(v) + 1 if "." in v else int(v) + 1), "0" if v != "0" else "1"}:
                    yield make(code[:s + m.start()] + new + code[s + m.end():], f"{v} -> {new}")
        for s, e in spans(code):   # a negation dropped
            for m in re.finditer(r"(?<![\w)\]])!(?=[\w(])", code[s:e]):
                yield make(code[:s + m.start()] + code[s + m.end():], "! removed")
        if re.match(r"\s*(try )?(guard .* else \{ ?(throw|return|continue)\b.*\}|if .* \{ ?(throw|return|continue)\b.*\}|try [\w.]+\(.*\))\s*$", code):
            yield make("", "statement removed")
        if re.match(r"\s*return\b.+", code) and "{" not in code:
            yield make(re.sub(r"return .*", "return nil" if "?" in code or "nil" in code else "return", code), "return emptied")


def run(cmd, cwd, env=None, timeout=180):
    try:
        p = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True, timeout=timeout)
        return p.returncode, p.stdout + p.stderr
    except subprocess.TimeoutExpired:
        return 99, "timeout"


def test(work, fuzz=0):
    env = {**os.environ, "TMPDIR": work + "/tmp/", "INKAN_DIR": work + "/data"}
    os.makedirs(work + "/tmp", exist_ok=True)
    rc, out = run(["make", "build/inkan-test"], work)
    if rc:
        return "invalid", out
    for stage, cmd in (("selftest", ["build/inkan-test", "selftest"]), ("e2e", ["Tests/e2e.sh", "build/inkan-test"])):
        rc, out = run(cmd, work, env)
        if rc and run(cmd, work, env)[0]:   # both have timing in them: a kill must repeat
            return stage, out
    if fuzz:
        rc, out = run(["build/inkan-test", "fuzz", str(fuzz), "1"], work, env, timeout=fuzz + 60)
        if rc:
            return "fuzz", out
    return "survived", ""


def one(job, tmp, fuzz):
    i, (name, n, what, text, line) = job
    work = f"{tmp}/m{i}"
    shutil.copytree(f"{tmp}/base", work, ignore=shutil.ignore_patterns("build", "tmp", "data"))   # tmp holds the base run's sockets
    with open(f"{work}/Sources/{name}.swift", "w") as f:
        f.write(text)
    return job, test(work, fuzz)[0]


def main():
    args, fuzz = sys.argv[1:], 0
    if "--fuzz" in args:
        k = args.index("--fuzz")
        fuzz = int(args[k + 1])
        del args[k:k + 2]
    files = args or FILES
    tmp = tempfile.mkdtemp(prefix="inkan-mutate-")
    shutil.copytree(ROOT, f"{tmp}/base", ignore=shutil.ignore_patterns("build", ".git", ".worktrees"))
    status, out = test(f"{tmp}/base")
    if status != "survived":
        sys.exit(f"the unmutated copy fails ({status}):\n{out[-2000:]}")
    jobs = list(enumerate(m for f in files for m in mutants(f, open(f"{ROOT}/Sources/{f}.swift").read())))
    print(f"{len(jobs)} mutants of {', '.join(files)}, on {os.cpu_count()} cores, in {tmp}", flush=True)
    tally, survivors = {}, []
    with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, (os.cpu_count() or 2) // 2)) as pool:
        for k, fut in enumerate(concurrent.futures.as_completed(pool.submit(one, j, tmp, 0) for j in jobs), 1):
            job, status = fut.result()
            tally[status] = tally.get(status, 0) + 1
            if status == "survived":
                survivors.append(job)
            if k % 25 == 0:
                print(f"  {k}/{len(jobs)} {tally}", flush=True)
            shutil.rmtree(f"{tmp}/m{job[0]}", ignore_errors=True)
    valid = len(jobs) - tally.get("invalid", 0)
    print(f"\nmutants {len(jobs)}, compiled {valid}, killed {valid - len(survivors)} "
          f"(selftest {tally.get('selftest', 0)}, e2e {tally.get('e2e', 0)}), survived {len(survivors)}, did not compile {tally.get('invalid', 0)}")
    for _, (name, n, what, text, line) in sorted(survivors, key=lambda s: (s[1][0], s[1][1])):
        print(f"SURVIVED  {name}.swift:{n}  [{what}]  {line}")
    if fuzz and survivors:
        print(f"\nthe fuzzer, {fuzz} s each, on the survivors:")
        for j in sorted(survivors, key=lambda s: (s[1][0], s[1][1])):
            work = f"{tmp}/s{j[0]}"
            shutil.copytree(f"{tmp}/base", work, ignore=shutil.ignore_patterns("build", "tmp", "data"))   # tmp holds the base run's sockets
            open(f"{work}/Sources/{j[1][0]}.swift", "w").write(j[1][3])
            print(f"  {j[1][0]}.swift:{j[1][1]} [{j[1][2]}] -> {test(work, fuzz)[0]}", flush=True)
            shutil.rmtree(work, ignore_errors=True)
    shutil.rmtree(tmp, ignore_errors=True)
    sys.exit(1 if survivors else 0)


main()
