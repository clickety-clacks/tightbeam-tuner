# Batched TestFlight releases

Use this flow only after the release lead has completed Cloud cutover below.
Until then, the existing main trigger can start Cloud independently of this command.

Feature PRs target `tuner-integration` (Vision Pro) or `tuner-3d-integration` (3D)
and pass their scoped checks independently. Each track prepares its own release candidate.
A batch release PR targets `main` and keeps the existing numbered release-note workflow,
including the observed Cloud build number and author-written note provenance in its PR
description. Test either the **full merged main SHA** or a frozen release PR head
before promotion. Pin the actual commit, never GitHub's temporary PR merge SHA.
More features may merge while this revision is tested.
The existing Cloud archive validation and signed-export tester notes remain in place.

## Release command

Requires Python 3, git, authenticated `gh` with commit-status and ref-write access,
and the existing Mac simulator test environment. Run from a repository clone with
`origin` pointing to this repository. The common
`ios/ci_scripts/visionos_checks.sh test <absolute-output-dir>` wrapper acquires the
shared simulator allocator itself. No XCTest identifiers means the full suite.
Coordinate a real full run with the release lead before starting it. Tests run in
isolated test checkouts, never on a production service host or against live service data.
The suite is unsigned; any separate local signing follows the existing desktop signing
procedure. TestFlight archives continue through managed Xcode Cloud.

```sh
# Pin the merged release or an already fetched frozen release PR head.
candidate=<full-tested-commit-sha>
previous=<last-shipped-main-promotion-sha>
build=<next-cloud-build-number>
output=/absolute/path/to/release-evidence
mkdir -p "$output"
nohup python3 scripts/release.py full "$candidate" --output "$output" \
  > "$output/driver.log" 2>&1 < /dev/null &
```

The process owns a detached checkout and writes `visionos-full.log`, the wrapper's
results, and `visionos-full.json`. It posts `tuner/visionos-full` to the exact SHA:
pending, then success, failure or error. A killed process may leave pending; rerun it.
A wrapper exit of 75 means allocator capacity is unavailable: the command keeps
the status pending, records the reason, and exits 75. Retry `full` later with a
new output directory; a capacity refusal is not a suite failure or a release pass.
A focused run never updates this status. Retain the evidence with the release record.
No scheduler is needed.

```sh
# Dry run: read gates and write release.json, without creating any remote ref.
python3 scripts/release.py publish "$candidate" --build "$build" \
  --previous "$previous" --record "$output/release.json"

# Only after the release lead has completed and verified Cloud cutover:
python3 scripts/release.py publish "$candidate" --build "$build" \
  --previous "$previous" --record "$output/release.json" --push
```

Publication requires the latest full-suite status and the existing
`release-note-gate` check to pass on that exact SHA in merged-main mode. It also
reruns the existing fresh-note and exact-build validation in that checkout. The remote tag
`testflight-<build>` is created directly at the tested SHA, even if main has advanced.
An existing tag is not updated. A publication error can be an uncertain network
result: read `gh api repos/clickety-clacks/tightbeam-tuner/git/ref/tags/testflight-<build>`
before taking any further release action. Do not move or recreate a release tag.

For a frozen release PR, first fetch its head (`git fetch origin refs/pull/<number>/head`)
and pin `candidate=$(git rev-parse FETCH_HEAD)` before running `full` as above.
A failed candidate stays off main and does not consume the shared next numbered note.
Promote the passing head through the normal GitHub release PR merge, preserving the
tested commit in its history. Then use the actual main merge SHA:

```sh
python3 scripts/release.py publish "$candidate" --promotion <main-merge-sha> \
  --build "$build" --previous "$previous" --record "$output/release.json"
# Inspect the dry run, then repeat with --push when authorized.
```

The promotion must be on main, contain the tested commit and have the identical tree.
The full-suite pass is read from the tested head; the release-note check is read from
the promotion. Fresh-note validation compares against that promotion's original main
parent, matching the existing push gate. The tag still points to the **tested head**;
no duplicate suite on the main merge is needed. If another track gets the build number
first, rebase the remaining candidate on actual main, refresh its numbered note, and
test its newly pinned head before promotion. Neither track waits for the other's fixes.

`release.json` records `tested_sha` and `main_promotion_sha` separately (`sha` remains
the tested/tagged SHA for compatibility). Use the last release's `main_promotion_sha`
as the next `--previous`, so its promotion PR is not counted again.
The record includes the previous release, candidate, status/check IDs, all newly
reachable commits, and associated merged PR numbers, URLs, bases and merge SHAs.
The previous release must be an ancestor of the promotion. The range ends at the
promotion and uses all parents, so feature
merge commits already included in an earlier rollup are excluded. Commits without
an associated PR remain visible in the commit list. Treat the mapping as an inventory,
not proof of fault. Preserve the record and test results in the release evidence store.

## Attribute a failure

Read the failed XCTest identifier in the result bundle or log. In an isolated checkout
at the candidate SHA, run the wrapper with that identifier and a new absolute output
directory, for example:

```sh
bash ios/ci_scripts/visionos_checks.sh test /absolute/path/to/targeted-results \
  'TightbeamTunerVisionTests/ExampleTests/testExample'
```

Use the actual identifier from the failure. Rerun it at the previous shipped SHA
and at the included merge commits in the record, oldest to newest. Use
`git worktree add --detach <scratch-path> <merge-sha>` for each, with its own output
directory. Each wrapper invocation takes its own allocator lease. For a merge,
compare the failing merged result with both relevant parents; a feature branch pass
alone does not prove it passes with the rest of the batch. Record reproduction and
the first observed failure. If results vary, investigate the variation. If changes
interact, retain both in the finding. Do not label a PR responsible without evidence.
Fix or revert in a new revision, then run the full suite on the new exact SHA.

## Cloud cutover (release lead only)

Do not change Cloud conditions, create release tags, start a Cloud build, or modify
an in-flight release while preparing this change. In particular, build 139 stays in
its existing lane. This document is a procedure, not authorization to cut over.

After build 139's source and both platform uploads are verified, use the existing
App Store Connect session: Apps → Tuner → Xcode Cloud → Workflows → the existing
TestFlight archive workflow → Edit Workflow → Start Conditions. First record the
workflow name and all existing conditions, actions, post-actions and next build
number. Do not create a second workflow. Apple officially supports **Tag Changes →
Custom Tags → Tags beginning with** a prefix; use `testflight-`. Remove the automatic
main Branch Changes condition. Confirm there are no other automatic conditions
that bypass release approval. Preserve archive platforms, signing and TestFlight
post-actions. Save only when the release owner authorizes cutover.

Reopen the same workflow and read the saved Start Conditions back: only the intended
release tag prefix starts automatic releases; the old main trigger is absent. Capture
the saved configuration as cutover evidence. If the actual workflow does not offer
the documented tag condition, stop cutover and resolve it with the owner; do not
publish a release tag to discover whether it works. An unknown-tag warning is
documented by Apple and is not a reason to create a tag before the gates pass.

The official [start-condition documentation](https://developer.apple.com/documentation/xcode/configuring-start-conditions)
describes editing in Xcode or App Store Connect and prefix matching. For an existing
authorized API reader, read `GET /v1/ciProducts/{productId}/workflows`, then
`GET /v1/ciWorkflows/{workflowId}` before and after; compare
`branchStartCondition`, `tagStartCondition`, `pullRequestStartCondition` and
`scheduledStartCondition`. The documented
[workflow update API](https://developer.apple.com/documentation/appstoreconnectapi/patch-v1-ciworkflows-_id_)
supports start conditions, but this change does not authorize API writes or require
new credentials. Use the existing authenticated UI for the cutover.

After release publication, verify the Xcode Cloud run's **full source commit SHA**
equals `release.json.sha`, its number matches the numbered note/tag, and its archive
actions succeed. Read App Store Connect builds for that number and require
`processingState == VALID` for **both IOS and VISION_OS**. Record the run identity,
full source SHA and both platform results alongside `release.json`. A success status
or a tag alone is not proof of TestFlight delivery. Mismatched source or a missing
platform is a release failure, not permission to declare it shipped.

Before cutover, rollback is simply leaving the existing workflow unchanged and not
using `--push`. After cutover, stop publishing release tags. The release lead can
restore the captured previous Start Conditions and read them back; restoring the
main trigger means future main pushes start builds again. Restoring configuration
does not retract already started builds or TestFlight uploads. Handle those through
the existing release procedure; never repoint a published release tag.

## Gate fixtures

On an isolated test host: `python3 tests/release_gate_e2e.py`. This uses disposable
git repositories and a fake GitHub API to prove rejection for missing, pending,
failed, error and different-SHA results; release-note rejection; dry-run behavior;
exact-SHA selection after main advances; successive rollup ancestry; and full-suite
status/evidence handling, plus independent pre-promotion candidates and their separate
inventories. It neither contacts Cloud nor publishes a real tag.
