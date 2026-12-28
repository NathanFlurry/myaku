#!/usr/bin/env python3
"""The part of check.sh that reads: checks the text of the pages, and lays the examples out as a workspace.

  check.py ROOT OUT [NUMBER...]

Exits 1, and names every fault, if a page breaks a rule that check.sh lists.
"""
import os, pathlib, re, shutil, sys

root, out = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
only = sys.argv[3:]
docs, guide = root / "docs", root / "docs/guide"

# Sentences that were true of an earlier version, with what holds now.
STALE = [
    (r"every wait (that is cut )?fails (once|when|if)[^.]{0,30}cancel", "some waits do not end on a cancel; name them"),
    (r"(every|each|all|any)( later| other)? waits?( (of|in|under) an? (cancelled|stopped) \w+| of the task)? (fails?|ends?|is cut|are cut)\b",
     "some waits do not end on a cancel; say 'every wait that a cancel ends', or name them"),
    (r"only the forms with `strict`", "a wait cut inside the block drops the value too, and so do some writes"),
    (r"(taken|received|returned) always arrives", "not if a later wait of the block was cut"),
    (r"signatures only", "every module works"),
    (r"the deadline wins", "a value that was returned counts; only the strict forms drop it"),
    (r"(fires|ready) once[^.]{0,20}cancel", "the arm of a cancelled token is ready on every wait"),
]
# Said without what happens at a wake, this one is half of the rule.
FIRST_WINS = r"(arm )?(that was )?added first wins"
WAKE = r"wake|woke|sleep|slept"
# So is this one, without the wait that was cut inside the block.
DROPS_NOTHING = r"(drops? nothing|never drops?|(is|are) never dropped|value that (was returned|\w+( \w+)? returned) counts)"
CUT = r"\bcut\b"

bad = []


def fault(path, text, at, why):
    bad.append(f"{path.relative_to(root)}:{text.count(chr(10), 0, at) + 1}: {why}")


def stale(path, text):
    """Names the sentences that do not hold. One may break its lines anywhere, also inside a comment."""
    flat = re.sub(r"\n *(//+)?", lambda m: " " * len(m[0]), text)

    def said(pattern):
        return re.finditer(pattern.replace(" ", " +"), flat, re.I)

    def near(pattern, m):
        return re.search(pattern, flat[max(0, m.start() - 300) : m.end() + 300], re.I)

    for pattern, why in STALE:
        for m in said(pattern):
            fault(path, text, m.start(), f"'{' '.join(m[0].split())}' does not hold: {why}")
    for m in said(FIRST_WINS):
        if not near(WAKE, m):
            fault(path, text, m.start(), f"'{m[0]}' without the rule for a wake: the order holds after a sleep too, except for a queue that ended it")
    for m in said(DROPS_NOTHING):
        if not near(CUT, m):
            fault(path, text, m.start(), f"'{m[0]}' without its exception: not if a wait inside the block was cut")


def blocks(text, kind):
    return [(m.start(), m[1]) for m in re.finditer(rf"^```{kind}\n(.*?)^```$", text, re.S | re.M)]


def words(path, text):
    """What no page and no example may say."""
    for m in re.finditer(r"(?<![\w.])/(home|Users|root)/\w+", text):
        fault(path, text, m.start(), f"a path of somebody's machine: {m[0]}")
    if extra := os.environ.get("AUDIT_WORDS"):
        for m in re.finditer(extra, text, re.I):
            fault(path, text, m.start(), f"a word that does not belong here: {m[0]}")


numbered = sorted(guide.glob("[0-9][0-9]-*.md"))
pages = [p for p in numbered if not only or p.name[:2] in only]
if missing := set(only) - {p.name[:2] for p in pages}:
    sys.exit(f"no page of the guide starts with {' or '.join(sorted(missing))}")
if not only:
    pages += [guide / "README.md"] + sorted(docs.glob("*.md"))

linked, expected = {}, {}
for page in pages:
    text = page.read_text()
    stale(page, text)
    words(page, text)

    mine = []
    for m in re.finditer(r"\]\(([^)#\s]+)(?:#[^)]*)?\)", text):
        if re.match(r"\w+:", m[1]):
            continue
        target = (page.parent / m[1]).resolve()
        if not target.exists():
            fault(page, text, m.start(), f"a link that leads nowhere: {m[1]}")
        elif target.suffix == ".blood" and target.parent == guide / "examples" and target not in mine:
            mine.append(target)
    if page in numbered and not mine:
        fault(page, text, 0, "a page without an example")
    sources = [e.read_text() for e in mine]
    for at, code in blocks(text, "blood"):
        if not any(code in s for s in sources):
            fault(page, text, at, "this code is not in an example that the page links")
    for example, source in zip(mine, sources):
        linked[example] = source
        if not re.search(r"^pub fn main\(", source, re.M):
            continue
        shown = re.search(rf"`{re.escape(example.name)}`(?:\]\([^)]*\))? prints.*?^```text\n(.*?)^```$", text, re.S | re.M)
        if shown and expected.setdefault(example, shown[1]) != shown[1]:
            fault(page, text, shown.start(), f"another page shows another output for {example.name}")

for path in sorted((guide / "examples").glob("*")):
    if not only and path not in linked:
        bad.append(f"{path.relative_to(root)}: no page links it")

for old in out.glob("*"):
    if old.is_dir() and old.name != ".blood":
        shutil.rmtree(old)
lines, names = [], {}
for path, source in linked.items():
    words(path, source)
    stale(path, source)
    space = re.search(r"^namespace (\w+)$", source, re.M)
    if not space:
        bad.append(f"{path.relative_to(root)}: has no line 'namespace <one word>'")
        continue
    name = space[1]
    if name in names or name == "myaku":
        bad.append(f"{path.relative_to(root)}: {names.get(name, 'the library')} has the namespace {name} already")
        continue
    names[name] = path.name
    is_program = re.search(r"^pub fn main\(", source, re.M)
    if is_program and path not in expected:
        bad.append(f"{path.relative_to(root)}: no page says what it prints (`{path.name}` prints, then a text block)")
    (out / name).mkdir(parents=True)
    (out / name / "package.blood").write_text(f'Package {{ name: "{name}", deps: [Dep {{ name: "myaku" }}] }}\n')
    (out / name / (f"{name}.blood" if is_program else f"{name}_tests.blood")).write_text(source)
    (out / f"{name}.expected").write_text(expected.get(path, ""))
    lines.append(f"{'program' if is_program else 'tests'} {name} {path.relative_to(root)}\n")
(out / "list").write_text("".join(lines))
(out / "workspace.blood").write_text("Workspace { members: [" + ", ".join(f'"{n}"' for n in ["myaku", *names]) + "] }\n")

print("\n".join(bad) if bad else f"pages={len(pages)} examples={len(lines)}: text ok")
sys.exit(bool(bad))
