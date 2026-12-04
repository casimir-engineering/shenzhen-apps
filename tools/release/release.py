#!/usr/bin/env python3
"""tools/release.sh <pdf|files|3d> <version> [--publish] [--platforms mac|all]
   tools/release.sh all [--pdf VERSION] [--files VERSION] [--3d VERSION] [--publish] [--platforms mac|all]

One command per app, from build to published release, unattended; `all` runs the three apps' releases at once, in one
process that shares the machine's cores and memory between them (jobs.py), each app with the version its commit sets
unless named. docs/RELEASING.md § One command per app says what each stage does, how a rerun resumes, which caches it
keeps and where its output goes.
"""
import argparse
import copy
import os
import sys
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from common import Failure, git, label, say  # noqa: E402

APPS = ("pdf", "files", "3d")

# Friends' test-only switches: SZFRIENDS_TEST_* read when a core is compiled (option_env!: SZFRIENDS_TEST_INTERNET_ONLY,
# SZFRIENDS_TEST_BLUETOOTH_ONLY, SZFRIENDS_TEST_STACK_LOG, SZFRIENDS_TEST_SCTP; SZFRIENDS_TEST_NETSIM, which puts the
# network-conditions tool in Shenzhen 3D's phone build and its Kotlin), FRIENDS_TEST_BUILD_FLAGS for the
# Objective-C helper (friends/friends.mk), and SHENZHEN_FAST_TEST_BUILD, which builds Shenzhen 3D's phone core without
# its release optimisation (apps/3d/scripts/platform-build.mjs); also SZPDF_TEST_DRIVER, ShenzhenPDF's szdrive test
# driver (apps/pdf/portable/tools/szdrive). Every build a release starts inherits this
# environment, so a release refuses to run while one is set rather than ship a test build. tools/release.sh checks the
# same names before Python starts. (The suites' own SZFRIENDS_TEST_* settings are given to each suite by the release
# itself, not taken from here.)
TEST_SWITCH_PREFIXES = ("SZFRIENDS_TEST_",)
TEST_SWITCH_NAMES = ("FRIENDS_TEST_BUILD_FLAGS", "SHENZHEN_FAST_TEST_BUILD", "SZPDF_TEST_DRIVER")


def friends_test_switches_set(environ=None):
    environ = os.environ if environ is None else environ
    flags = environ.get("MAKEFLAGS", "") + " " + environ.get("MFLAGS", "")
    names = sorted(name for name in environ
                   if name.startswith(TEST_SWITCH_PREFIXES) or name in TEST_SWITCH_NAMES)
    if any(word in flags for word in TEST_SWITCH_PREFIXES + TEST_SWITCH_NAMES):
        names.append("MAKEFLAGS")
    return names


def release_class(app):
    if app == "pdf":
        from app_pdf import PdfRelease as cls
    elif app == "files":
        from app_files import FilesRelease as cls
    else:
        from app_3d import ThreeDRelease as cls
    return cls


def main(argv):
    parser = argparse.ArgumentParser(prog="tools/release.sh", description=__doc__.split("\n\n")[1].strip())
    parser.add_argument("app", choices=APPS + ("all",))
    parser.add_argument("version", nargs="?",
                        help="pdf, files: YY.M.D-N; 3d: preview-X.Y.Z, vX.Y.Z or X.Y.Z (a preview); not with all")
    parser.add_argument("--pdf", dest="v_pdf", metavar="VERSION", help="all: ShenzhenPDF's version")
    parser.add_argument("--files", dest="v_files", metavar="VERSION", help="all: Shenzhen Files' version")
    parser.add_argument("--3d", dest="v_3d", metavar="VERSION", help="all: Shenzhen 3D's version")
    parser.add_argument("--publish", action="store_true", help="publish the GitHub release (default: dry run)")
    parser.add_argument("--platforms", choices=("mac", "all"), default="mac",
                        help="3d: also build Windows, Linux, Android, iOS and the web (default: mac)")
    opts = parser.parse_args(argv)
    switches = friends_test_switches_set()
    if switches:
        say(f"FAILED: {', '.join(switches)} set: test-only build switches never go into a release; unset them first")
        return 2
    repo = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    if opts.app != "all":
        if not opts.version:
            parser.error(f"{opts.app} needs a version")
        if opts.app != "3d" and opts.platforms != "mac":
            parser.error("--platforms is for 3d")
        try:
            release = release_class(opts.app)(repo, opts.version, opts)
        except Failure as error:
            say(f"FAILED: {error}")
            return 2
        return release.main()
    if opts.version:
        parser.error("all takes each app's version as --pdf, --files and --3d (default: the one its commit sets)")
    return run_all(repo, opts)


def run_all(repo, opts):
    """The three apps' releases at once. Each keeps its own stages, stamps, logs and lock, as when run alone."""
    commit = git(repo, "rev-parse", "HEAD")
    releases = {}
    for app in APPS:
        app_opts = copy.copy(opts)
        if app != "3d":
            app_opts.platforms = "mac"
        cls = release_class(app)
        version = getattr(opts, f"v_{app}") or committed(cls, repo, commit)
        try:
            releases[app] = cls(repo, version, app_opts)
        except Failure as error:
            say(f"FAILED: {app}: {error}")
            return 2
    start = time.time()
    codes = {}

    def one(app):
        label(f"{app}: ")
        codes[app] = releases[app].main()

    threads = [threading.Thread(target=one, args=(app,), name=f"release:{app}") for app in APPS]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    total = time.time() - start
    lines = ["", f"{'App':<8} {'Version':<16} {'Result':<8} {'Wall s':>7}  Run folder"]
    for app in APPS:
        r = releases[app]
        lines.append(f"{app:<8} {r.tag:<16} {'ok' if codes.get(app) == 0 else 'stopped':<8} {r.wall:7.0f}  {r.run_dir}")
    lines.append(f"{'all':<8} {'':<16} {'':<8} {total:7.0f}")
    print("\n".join(lines), flush=True)
    return 0 if all(code == 0 for code in codes.values()) else 1


def committed(cls, repo, commit):
    """The version a commit sets for an app (Makefile, make-app.sh, package.json)."""
    probe = cls.__new__(cls)
    probe.repo, probe.commit = repo, commit
    if cls.app == "3d":
        probe.tag = "preview-0.0.0"
    return probe.committed_version()


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
