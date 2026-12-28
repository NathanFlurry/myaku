#!/usr/bin/env python3
"""Checks the parts of the library that the compiler does not.

  tests/scripts/audit.py            every public item has a doc comment; what is still skipped
  tests/scripts/audit.py --items    also lists every public item and every skipped test
  tests/scripts/audit.py --examples DIR
                                    writes every example found in a doc comment into DIR as a workspace,
                                    so that `blood check` can compile them

Exits 1 if a public item has no doc comment, a skipped test does not say what it waits for, or a
file contains one of the words listed in $AUDIT_WORDS (separated by |, any case).
"""
import collections, os, pathlib, re, shutil, sys

root = pathlib.Path(__file__).resolve().parents[2]
library = sorted(p for p in (root / "myaku").glob("*.blood") if not p.name.endswith("_tests.blood") and p.name != "package.blood")
# Attributes may stand on the item's own line: `@inline pub fn`, `@derive(Copy) pub struct`.
item = re.compile(r"^(?:@\w+(?:\([^)]*\))? )*pub (?:linear )?(fn|struct|enum|const|service|layer|bundle|trait|type) ([\w.]+)")


def items():
    """Yields (file, line number, namespace, kind, name, doc lines, source line)."""
    for path in library:
        space, doc = "", []
        for number, line in enumerate(path.read_text().splitlines(), 1):
            if line.startswith("///"):
                doc.append(line[3:].removeprefix(" "))
                continue
            if line.startswith("namespace "):
                space = line.split()[1]
                yield path, number, space, "namespace", space, doc, line
            elif m := item.match(line):
                yield path, number, space, m[1], f"{space}.{m[2]}", doc, line
            elif line.startswith(("@", "//")):
                continue  # an attribute or a plain comment between the doc and its item, as Blood reads it
            doc = []


def examples(doc):
    return re.findall(r"^```blood\n(.*?)^```$", "\n".join(doc) + "\n", re.S | re.M)


def main():
    found, bad = list(items()), []
    if "--examples" in sys.argv:
        out = pathlib.Path(sys.argv[sys.argv.index("--examples") + 1])
        shutil.rmtree(out / "doc_examples", ignore_errors=True)
        shutil.rmtree(out / "myaku", ignore_errors=True)
        (out / "doc_examples").mkdir(parents=True)
        shutil.copytree(root / "myaku", out / "myaku", ignore=shutil.ignore_patterns("*_tests.blood"))
        (out / "workspace.blood").write_text('Workspace { members: ["myaku", "doc_examples"] }\n')
        (out / "doc_examples/package.blood").write_text('Package { name: "doc_examples", deps: [Dep { name: "myaku" }] }\n')
        count = 0
        for path, number, _, _, name, doc, _ in found:
            for code in examples(doc):
                # One namespace per example, so that two of them may use the same function name.
                (out / f"doc_examples/e{count}.blood").write_text(f"// {name}, {path.name}:{number}\nnamespace doc_examples.e{count}\n\n{code}")
                count += 1
        print(f"examples={count}")
        return
    public = [i for i in found if i[3] != "namespace"]
    for path, number, _, kind, name, doc, _ in found:
        if not doc and kind != "namespace":
            bad.append(f"{path.name}:{number}: {name} has no doc comment")
        if "--items" in sys.argv:
            print(f"{path.name}:{number}\t{kind}\t{name}\t{'example' if examples(doc) else ''}\t{doc[0] if doc else 'NO DOC'}")
    # An item counts as shown if it has an example of its own or another one uses it. Methods are
    # matched by their last name, on any type, so this finds gaps and does not prove there are none.
    shown = "\n".join(code for i in found for code in examples(i[5]))
    hidden = [i[4] for i in public if not examples(i[5]) and not re.search(r"\b" + i[4].split(".")[-1] + r"\b", shown)]
    print(f"not in any example={len(hidden)} " + " ".join(hidden))
    print(f"public items={len(public)} with a doc comment={sum(bool(i[5]) for i in public)} doc examples={sum(len(examples(i[5])) for i in found)}")

    skips = collections.Counter()
    for path in sorted(p for d in ("myaku", "tests", "examples") for p in (root / d).rglob("*_tests.blood")):
        for number, line in enumerate(path.read_text().splitlines(), 1):
            if line.startswith("@skip"):
                m = re.match(r'@skip\("needs ([^":]+): [^"]', line)
                if m:
                    skips[m[1].replace(" ", "_")] += 1
                    if "--items" in sys.argv:
                        print(f"{path.relative_to(root)}:{number}\tskipped\t{line}")
                else:
                    bad.append(f"{path.relative_to(root)}:{number}: a skipped test does not say 'needs <what>: <why>'")
    print(f"skipped={sum(skips.values())} " + " ".join(f"{k}={v}" for k, v in sorted(skips.items())))

    if words := os.environ.get("AUDIT_WORDS"):
        pattern = re.compile(words, re.I)
        for folder, folders, names in os.walk(root):
            folders[:] = [f for f in folders if f not in (".blood", ".jj", ".git", "target")]
            for name in names:
                path = pathlib.Path(folder, name)
                for number, line in enumerate(path.read_text(errors="replace").splitlines(), 1):
                    if pattern.search(line):
                        bad.append(f"{path.relative_to(root)}:{number}: {line.strip()[:120]}")
    print("\n".join(bad) if bad else "ok")
    sys.exit(bool(bad))


main()
