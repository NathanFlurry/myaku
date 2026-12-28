#!/usr/bin/env python3
"""Checks tests/DROPPED.md, the list of Tokio tests that are not translated.

Exits 1 if the list and the heads of the test files do not name the same tests, if a count in the list or in a head
is wrong, or if a file has a test that the list calls dropped.
"""
import collections, pathlib, re, sys

tests = pathlib.Path(__file__).resolve().parents[1]
covered = re.compile(r"(sync|polled|loom|macros|time)_\w+|test_clock|task_join_set|task_tracker|semaphore_batch"
                     r"|duplex_stream|length_delimited|io_copy|io_copy_bidirectional|io_mem_stream")
bad = []


def head_of(text):
    """The text of the file's head, and its lines under "Dropped:" as one string for each entry."""
    lines = [line[3:].removeprefix(" ") for line in text.split("\nnamespace ")[0].splitlines()]
    entries, inside = [], False
    for line in lines:
        if line == "Dropped:":
            inside = True
        elif not line:
            inside = False
        elif inside and line.startswith("- "):
            entries.append(line[2:])
        elif inside:
            entries[-1] += " " + line
    return " ".join(lines), entries


def names_of(entry):
    """`a, b::c: why` names a and b::c."""
    names, colon, why = re.sub("::", "\0", entry).partition(":")
    if not colon or not why.strip():
        bad.append(f"an entry without a reason: {entry}")
    return [name.strip().replace("\0", "::") for name in names.split(",")]


def main():
    heads = set()
    for path in sorted(tests.glob("*_tests.blood")):
        if not covered.fullmatch(path.name.removesuffix("_tests.blood")):
            continue
        text = path.read_text()
        head, entries = head_of(text)
        names = [name for entry in entries for name in names_of(entry)]
        heads |= {(path.name, name) for name in names}
        if len(set(names)) != len(names):
            bad.append(f"{path.name}: a test is named twice")
        said = re.search(r"(\d+) dropped", head)
        if (int(said[1]) if said else 0) != len(names):
            bad.append(f"{path.name}: the head says {said[1] if said else 0} dropped and names {len(names)}")
        if m := re.search(r"(\d+) tests: (\d+) translated(?:, (\d+) dropped)?(?:, (\d+) that poll)?", head):
            total, *parts = (int(n or 0) for n in m.groups())
            if total != sum(parts):
                bad.append(f"{path.name}: {total} tests are not {' + '.join(map(str, parts))}")
        for title in re.findall(r'^(?:@skip\(.*\) )?test "([^"]+)"', text, re.M):
            for name in names:
                if title.split(": ", 1)[-1] == name:
                    bad.append(f"{path.name}: {name} is there and is called dropped")

    said, counts, section, listed = {}, collections.Counter(), "", collections.Counter()
    for line in (tests / "DROPPED.md").read_text().splitlines():
        if m := re.fullmatch(r"\| (.+) \| (\d+) \|", line):
            said[m[1]] = int(m[2])
        elif line.startswith("## "):
            section = line[3:]
        elif m := re.fullmatch(r"- `(\w+\.blood)`: (.+)", line):
            for name in m[2].split(", "):
                listed[m[1], name] += 1
                counts[section] += 1
    counts["All"] = sum(counts.values())
    bad.extend(f"DROPPED.md names {file}: {name} {n} times" for (file, name), n in listed.items() if n > 1)
    bad.extend(f"not in DROPPED.md: {file}: {name}" for file, name in sorted(heads - set(listed)))
    bad.extend(f"only in DROPPED.md: {file}: {name}" for file, name in sorted(set(listed) - heads))
    bad.extend(f"DROPPED.md: {reason!r} is {counts[reason]}, not {said.get(reason)}"
               for reason in sorted(set(said) | set(counts)) if counts[reason] != said.get(reason))
    for line in bad:
        print(line)
    print(f"dropped={counts['All']} reasons={len(counts) - 1}" + ("" if bad else " ok"))
    return 1 if bad else 0


sys.exit(main())
