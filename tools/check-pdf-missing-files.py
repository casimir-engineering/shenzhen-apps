#!/usr/bin/env python3
"""check-pdf-missing-files.py: every file ShenzhenPDF's builds name is committed.

    tools/check-pdf-missing-files.py [--rev REV]

Reads the commit (HEAD by default) straight from git, so a file that exists only on someone's disk counts as missing,
and takes under a second, so it fails before anything is built. Under apps/pdf/portable:

  - every quoted #include / #import in a committed C, C++ or Objective-C file names a committed file: next to the file
    that includes it, or anywhere in the repository under that relative path (the -I folders the makefiles pass);
  - every source or header path the Makefile and its *.mk files spell out (mac/Foo.mm, core/bar.h) is committed.

The Objective-C helper's test peers and tools (FROZEN below) compile against that helper as it was when service/ was
deleted (friends/core-rs/tools/objc-frozen.sh), so what they name may be committed there instead: in the parent of the
commit that deleted service/helper/main.m.

Exit 0 when nothing is missing, 1 with each missing file and where it is named otherwise. tools/release/app_pdf.py runs
it in preflight and .github/workflows/pdf.yml before the build; tools/release/test_release.py tests it.
"""
import argparse
import re
import subprocess
import sys

PORTABLE = "apps/pdf/portable/"
SOURCE = re.compile(r"\.(c|cc|cpp|h|hh|hpp|m|mm)$")
INCLUDE = re.compile(r'^\s*#\s*(?:include|import)\s+"([^"]+)"')
INCLUDE_ERE = r'^[[:space:]]*#[[:space:]]*(include|import)[[:space:]]+"'
DELETED_HELPER = PORTABLE + "friends/service/helper/main.m"
FROZEN = tuple(PORTABLE + p for p in (
    "friends/core-rs/tools/objc-",
    "friends/tests/e2e/",
    "friends/tests/nat-emulator/SZFNATPeer.m",
    "friends/service/online/nat/fuzz/",
    "server/friends/test/vectors/make-chain-vectors.m",
))
MAKE_PATH = re.compile(r"(?<![\w$(./-])((?:mac|core|friends|linux|release|gfx)/[\w+./-]+\.(?:c|cc|cpp|h|hh|hpp|m|mm))\b")


def git(root, *args):
    result = subprocess.run(["git", "-C", root, *args], capture_output=True, text=True)
    if result.returncode not in (0, 1):  # git grep answers 1 when nothing matches
        raise SystemExit(result.stderr.strip())
    return result.stdout


def normalize(path):
    out = []
    for part in path.split("/"):
        if part in ("", "."):
            continue
        if part == ".." and out and out[-1] != "..":
            out.pop()
        else:
            out.append(part)
    return "/".join(out)


def tree(root, rev):
    files = set(git(root, "ls-tree", "-r", "--name-only", rev).splitlines())
    return files, {"/".join(path.split("/")[i:]) for path in files for i in range(path.count("/") + 1)}


def missing(root, rev):
    trees = {"here": tree(root, rev)}
    files = trees["here"][0]
    deleted = git(root, "log", "-1", "--format=%H", "--diff-filter=D", rev, "--", DELETED_HELPER).strip()

    def lookup(path):
        if deleted and path.startswith(FROZEN):
            if "frozen" not in trees:
                trees["frozen"] = tree(root, deleted + "^")
            return [trees["here"], trees["frozen"]]
        return [trees["here"]]

    def committed(folder, name, path):
        relative = normalize(name)
        while relative.startswith("../"):
            relative = relative[3:]
        return any(normalize(f"{folder}/{name}") in have or relative in suffixes for have, suffixes in lookup(path))

    problems = []
    for hit in git(root, "grep", "-I", "-n", "-E", INCLUDE_ERE, rev, "--", PORTABLE).splitlines():
        path, number, text = hit[len(rev) + 1:].split(":", 2)
        match = INCLUDE.match(text)
        if SOURCE.search(path) and match and not committed(path.rsplit("/", 1)[0], match.group(1), path):
            problems.append(f"{path}:{number}: includes \"{match.group(1)}\", which is not committed")
    makefiles = sorted(p for p in files if p == PORTABLE + "Makefile" or (p.startswith(PORTABLE) and p.endswith(".mk")))
    for path in makefiles:
        for number, line in enumerate(git(root, "show", f"{rev}:{path}").splitlines(), 1):
            if line.lstrip().startswith("#"):
                continue
            for name in MAKE_PATH.findall(line):
                if not any(PORTABLE + name in have for have, _ in lookup(path)):
                    problems.append(f"{path}:{number}: names {name}, which is not committed")
    return problems


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--rev", default="HEAD")
    rev = parser.parse_args().rev
    root = git(".", "rev-parse", "--show-toplevel").strip()
    problems = missing(root, rev)
    if problems:
        print(f"Files ShenzhenPDF's builds need are not committed in {rev}:", file=sys.stderr)
        for problem in problems:
            print("  " + problem, file=sys.stderr)
        print("Commit them, or remove what names them.", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
