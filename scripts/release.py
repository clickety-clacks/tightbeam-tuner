#!/usr/bin/env python3
"""Run the full Vision suite or release its exact tested main revision.

Uses git and an authenticated gh CLI. Publication is a dry run unless --push.
"""
import argparse
from contextlib import contextmanager
import json
from pathlib import Path
import subprocess
import sys
import tempfile

REPO = "clickety-clacks/tightbeam-tuner"
CONTEXT = "tuner/visionos-full"


def run(*args, cwd=None):
    return subprocess.check_output(args, cwd=cwd, text=True).strip()


def api(path, payload=None, pages=False):
    args = ["gh", "api", f"repos/{REPO}/{path}"]
    if pages:
        args += ["--paginate", "--slurp"]
    if payload is not None:
        args += ["--method", "POST", "--input", "-"]
    return json.loads(subprocess.check_output(
        args, input=json.dumps(payload) if payload is not None else None, text=True))


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


@contextmanager
def checkout(sha):
    with tempfile.TemporaryDirectory(prefix="tuner-release-") as directory:
        path = Path(directory) / "source"
        run("git", "worktree", "add", "--detach", str(path), sha)
        try:
            yield path
        finally:
            run("git", "worktree", "remove", "--force", str(path))


def status(sha, state):
    return api(f"statuses/{sha}", {
        "state": state, "context": CONTEXT,
        "description": f"Full Vision suite: {state}",
    })


def full(args, sha):
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    record = {"sha": sha, "context": CONTEXT, "state": "pending"}
    status(sha, "pending")
    try:
        with checkout(sha) as source, (output / "visionos-full.log").open("w") as log:
            result = subprocess.run(
                ["bash", str(source / "ios/ci_scripts/visionos_checks.sh"),
                 "test", str(output)], cwd=source, stdout=log, stderr=subprocess.STDOUT)
            record["exit_code"] = result.returncode
            record["state"] = {0: "success", 75: "pending"}.get(result.returncode, "failure")
            if result.returncode == 75:
                record["reason"] = "simulator capacity unavailable; retry full later"
    except BaseException:
        record["state"] = "error"
        raise
    finally:
        (output / "visionos-full.json").write_text(json.dumps(record, indent=2) + "\n")
        status(sha, record["state"])
    print(json.dumps(record, indent=2))
    if record.get("exit_code") == 75:
        return 75
    return 0 if record["state"] == "success" else 1


def publish(args, sha):
    previous = run("git", "rev-parse", f"{args.previous}^{{commit}}")
    run("git", "merge-base", "--is-ancestor", previous, sha)
    # The newest status for this context is authoritative; a previous pass cannot
    # hide a failed or pending rerun. This endpoint is scoped to the exact SHA.
    pages = api(f"commits/{sha}/status?per_page=100", pages=True)
    require(all(page["sha"] == sha for page in pages), "status response is for a different SHA")
    statuses = [s for page in pages for s in page["statuses"] if s["context"] == CONTEXT]
    require(statuses and statuses[0]["state"] == "success",
            f"{CONTEXT} has no passing latest result for {sha}")
    checks = [c for page in api(f"commits/{sha}/check-runs?per_page=100", pages=True)
              for c in page["check_runs"] if c["name"] == "release-note-gate"]
    require(checks and checks[0]["head_sha"] == sha and checks[0]["conclusion"] == "success",
            f"release-note-gate has no passing result for {sha}")
    with checkout(sha) as source:
        script = str(source / "ios/ci_scripts/release_notes.py")
        # Match the existing push gate's comparison with the first parent.
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            archive = subprocess.check_output([
                "git", "archive", f"{sha}^1", "ios/TightbeamTuner/ReleaseNotes"])
            subprocess.run(["tar", "-x", "-C", str(base)], input=archive, check=True)
            run(sys.executable, script, "premerge", "--base-note",
                str(base / "ios/TightbeamTuner/ReleaseNotes"), cwd=source)
        run(sys.executable, script, "validate", "--build-number", str(args.build), cwd=source)
        notes = source / f"ios/TightbeamTuner/ReleaseNotes/{args.build}.json"
        require(notes.exists(), "candidate must contain the exact numbered release-note file")
        newest = max((p for p in notes.parent.glob("*.json") if p.stem.isdigit()),
                     key=lambda p: int(p.stem))
        require(json.loads(newest.read_text())["build"] == args.build,
                "release build must match the candidate's fresh release note")
    # Include all newly reachable commits, not just first-parent commits. This
    # excludes earlier rollups' feature merges even when main uses merge commits.
    commits = run("git", "rev-list", "--reverse", f"{previous}..{sha}").splitlines()
    prs = {}
    for commit in commits:
        for page in api(f"commits/{commit}/pulls?per_page=100", pages=True):
            for pr in page:
                if pr.get("merged_at") and pr.get("merge_commit_sha") in commits:
                    prs[pr["number"]] = {
                        "number": pr["number"], "url": pr["html_url"],
                        "merge_sha": pr["merge_commit_sha"], "base": pr["base"]["ref"],
                    }
    ref = f"refs/tags/testflight-{args.build}"
    record = {"sha": sha, "previous": previous, "ref": ref,
              "vision_status": statuses[0]["id"], "release_note_check": checks[0]["id"],
              "commits": commits, "pull_requests": list(prs.values()), "published": False}
    args.record.parent.mkdir(parents=True, exist_ok=True)
    args.record.write_text(json.dumps(record, indent=2) + "\n")
    if args.push:
        # Create the remote ref directly at the tested SHA. No local branch or
        # tag resolution can silently select a newer main commit.
        result = api("git/refs", {"ref": ref, "sha": sha})
        require(result["object"]["sha"] == sha, "published ref has unexpected SHA")
        record["published"] = True
        args.record.write_text(json.dumps(record, indent=2) + "\n")
    print(json.dumps(record, indent=2))
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    suite = commands.add_parser("full", help="run full suite; can be launched with nohup")
    suite.add_argument("sha")
    suite.add_argument("--output", type=Path, required=True)
    release = commands.add_parser("publish", help="check gates and prepare release record")
    release.add_argument("sha")
    release.add_argument("--build", type=int, required=True)
    release.add_argument("--previous", required=True, help="last released SHA or tag")
    release.add_argument("--record", type=Path, required=True)
    release.add_argument("--push", action="store_true", help="publish release tag (starts Cloud after cutover)")
    args = parser.parse_args()
    run("git", "fetch", "origin", "main")
    sha = run("git", "rev-parse", f"{args.sha}^{{commit}}")
    run("git", "merge-base", "--is-ancestor", sha, "origin/main")
    return full(args, sha) if args.action == "full" else publish(args, sha)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        print(f"release gate: {error}", file=sys.stderr)
        sys.exit(1)
