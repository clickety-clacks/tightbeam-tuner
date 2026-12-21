#!/usr/bin/env python3
"""Disposable git repository + fake GitHub API; never publishes or starts Cloud.

Run: python3 tests/release_gate_e2e.py
"""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

SOURCE = Path(__file__).resolve().parents[1]


def run(*args, cwd=None, env=None):
    return subprocess.check_output(args, cwd=cwd, env=env, text=True).strip()


with tempfile.TemporaryDirectory(prefix="release-gate-e2e-") as directory:
    root = Path(directory)
    repo = root / "repo"
    run("git", "clone", "--quiet", str(SOURCE), str(repo))
    run("git", "config", "user.name", "Release Fixture", cwd=repo)
    run("git", "config", "user.email", "fixture@example.invalid", cwd=repo)
    run("git", "checkout", "-B", "main", cwd=repo)
    shutil.copy(SOURCE / "scripts/release.py", repo / "scripts/release.py")
    baseline = run("git", "rev-parse", "HEAD", cwd=repo)
    note_dir = repo / "ios/TightbeamTuner/ReleaseNotes"
    note = json.loads(max(note_dir.glob("*.json"), key=lambda p: int(p.stem)).read_text())
    wrapper = repo / "ios/ci_scripts/visionos_checks.sh"
    wrapper.write_text('''#!/bin/sh
set -eu
[ "$#" = 2 ]
[ "$1" = test ]
git rev-parse HEAD
exit "${FIXTURE_EXIT:-0}"
''')

    def commit(message):
        run("git", "add", ".", cwd=repo)
        run("git", "commit", "--quiet", "-m", message, cwd=repo)
        return run("git", "rev-parse", "HEAD", cwd=repo)

    def numbered(build):
        note["build"] = build
        note["date"] = "January 1, 2027"
        (note_dir / f"{build}.json").write_text(json.dumps(note))

    # Two successive merge rollups retain feature ancestry. All newly reachable
    # commits, including nested merges, must be in the second release record.
    run("git", "checkout", "-b", "feature-one", cwd=repo)
    numbered(900001)
    first_feature = commit("First feature and wrapper fixture")
    run("git", "checkout", "main", cwd=repo)
    (repo / "main.txt").write_text("first")
    commit("First main change")
    run("git", "merge", "--no-ff", "feature-one", "-m", "First rollup", cwd=repo)
    first = run("git", "rev-parse", "HEAD", cwd=repo)
    run("git", "checkout", "-b", "feature-two", cwd=repo)
    (repo / "feature.txt").write_text("second feature")
    numbered(900002)
    second_feature = commit("Second feature")
    run("git", "checkout", "main", cwd=repo)
    (repo / "main.txt").write_text("second")
    commit("Second main change")
    run("git", "merge", "--no-ff", "feature-two", "-m", "Second rollup", cwd=repo)
    second = run("git", "rev-parse", "HEAD", cwd=repo)
    remote = root / "remote.git"
    run("git", "clone", "--bare", "--quiet", str(repo), str(remote))
    run("git", "remote", "set-url", "origin", str(remote), cwd=repo)

    bin_dir = root / "bin"
    bin_dir.mkdir()
    gh = bin_dir / "gh"
    gh.write_text('''#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
p = Path(os.environ['FIXTURE_API'])
s = json.loads(p.read_text())
path = sys.argv[2].split('tightbeam-tuner/')[1]
if path.startswith('statuses/'):
    sha = path.split('/')[1]
    data = json.load(sys.stdin)
    s['statuses'][sha] = data['state']
    p.write_text(json.dumps(s))
    print('{}')
elif '/status?' in path:
    sha = path.split('/')[1]
    state = s['statuses'].get(sha)
    print(json.dumps([{'sha': s.get('wrong_sha', sha), 'statuses':
        [{'context': 'tuner/visionos-full', 'state': state, 'id': 1}] if state else []}]))
elif '/check-runs?' in path:
    sha = path.split('/')[1]
    print(json.dumps([{'check_runs': [{'name': 'release-note-gate',
        'head_sha': sha, 'conclusion': s.get('notes_by_sha', {}).get(sha, s.get('notes', 'success')), 'id': 2}]}]))
elif '/pulls?' in path:
    print(json.dumps([s['prs'].get(path.split('/')[1], [])]))
elif path == 'git/refs':
    data = json.load(sys.stdin)
    s['refs'].append(data)
    p.write_text(json.dumps(s))
    print(json.dumps({'object': {'sha': data['sha']}}))
else:
    raise SystemExit('unexpected API: ' + path)
''')
    gh.chmod(0o755)
    state_file = root / "api.json"
    state = {"statuses": {}, "refs": [], "prs": {
        first_feature: [{"number": 1, "merged_at": "fixture", "merge_commit_sha": first_feature,
                         "html_url": "https://example.invalid/1", "base": {"ref": "integration"}}],
        second_feature: [{"number": 2, "merged_at": "fixture", "merge_commit_sha": second_feature,
                          "html_url": "https://example.invalid/2", "base": {"ref": "integration"}}],
        second: [{"number": 3, "merged_at": "fixture", "merge_commit_sha": second,
                  "html_url": "https://example.invalid/3", "base": {"ref": "main"}}]}}
    env = {**os.environ, "PATH": str(bin_dir) + os.pathsep + os.environ["PATH"],
           "FIXTURE_API": str(state_file)}

    def invoke(arguments, success, extra_env=None):
        state_file.write_text(json.dumps(state))
        result = subprocess.run(["python3", str(SOURCE / "scripts/release.py"), *arguments],
                                cwd=repo, env={**env, **(extra_env or {})},
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        assert (result.returncode == 0) == success, result.stdout + result.stderr
        state.update(json.loads(state_file.read_text()))
        return result

    record_path = root / "release.json"
    publish = ["publish", second, "--build", "900002", "--previous", first,
               "--record", str(record_path)]
    for outcome in (None, "pending", "failure", "error"):
        state['statuses'] = {second: outcome} if outcome else {}
        invoke(publish + ["--push"], False)
        assert not state['refs']
    state['statuses'] = {first: "success"}
    invoke(publish + ["--push"], False)
    assert not state['refs']
    state['statuses'] = {second: "success"}
    state['wrong_sha'] = first
    invoke(publish + ["--push"], False)
    del state['wrong_sha']
    state['notes'] = 'failure'
    invoke(publish + ["--push"], False)
    state['notes'] = 'success'
    invoke([x if x != '900002' else '999999' for x in publish] + ['--push'], False)
    invoke([x if x != '900002' else '900001' for x in publish] + ['--push'], False)
    assert not state['refs']
    invoke(publish, True)
    assert not state['refs'], 'dry run published a ref'
    record = json.loads(record_path.read_text())
    assert record['sha'] == second and first_feature not in record['commits']
    assert second_feature in record['commits']
    assert {p['number'] for p in record['pull_requests']} == {2, 3}
    # main moves while a release is being approved; publication still selects
    # the tested second SHA, never the new tip.
    (repo / "later.txt").write_text('later main')
    later = commit('Later main revision')
    run('git', 'push', '--quiet', 'origin', 'main', cwd=repo)
    invoke(publish + ['--push'], True)
    assert state['refs'] == [{'ref': 'refs/tags/testflight-900002', 'sha': second}]
    output = root / 'full-pass'
    invoke(['full', second, '--output', str(output)], True)
    assert (output / 'visionos-full.log').read_text().strip() == second
    assert json.loads((output / 'visionos-full.json').read_text())['state'] == 'success'
    invoke(['full', second, '--output', str(root / 'full-fail')], False,
           {'FIXTURE_EXIT': '7'})
    assert state['statuses'][second] == 'failure'
    invoke(publish, False)
    busy = root / 'full-busy'
    result = invoke(['full', second, '--output', str(busy)], False,
                    {'FIXTURE_EXIT': '75'})
    assert result.returncode == 75
    assert state['statuses'][second] == 'pending'
    evidence = json.loads((busy / 'visionos-full.json').read_text())
    assert evidence['exit_code'] == 75 and evidence['state'] == 'pending'
    invoke(publish, False)
    assert state['refs'] == [{'ref': 'refs/tags/testflight-900002', 'sha': second}]

    # Freeze two independent candidates with the same proposed build number.
    # Their head parents already contain their notes: validation must use the
    # eventual promotion's original main parent instead of the tested parent.
    def candidate(branch, filename, build):
        run('git', 'checkout', '-b', branch, later, cwd=repo)
        (repo / filename).write_text(branch)
        numbered(build)
        feature = commit(branch + ' feature and note')
        (repo / (filename + '.ready')).write_text('frozen')
        return feature, commit(branch + ' frozen candidate')

    a_feature, a = candidate('candidate-3d', 'scene.txt', 900003)
    b_feature, b = candidate('candidate-ui', 'ui.txt', 900003)
    refs_before = list(state['refs'])
    main_before = run('git', 'rev-parse', 'main', cwd=repo)
    result = invoke(['full', b, '--output', str(root / 'ui-failed')], False,
                    {'FIXTURE_EXIT': '7'})
    assert state['statuses'][b] == 'failure'
    assert run('git', 'rev-parse', 'main', cwd=repo) == main_before
    assert run('git', 'rev-parse', 'refs/remotes/origin/main', cwd=repo) == main_before
    invoke(['full', a, '--output', str(root / '3d-passed')], True)
    assert state['statuses'][a] == 'success'
    assert (root / '3d-passed/visionos-full.log').read_text().strip() == a
    selective = ['publish', a, '--build', '900003', '--previous', later,
                 '--record', str(record_path)]
    invoke(selective + ['--push'], False)  # not promoted
    invoke(selective + ['--promotion', b, '--push'], False)  # also not main
    assert state['refs'] == refs_before
    run('git', 'checkout', 'main', cwd=repo)
    run('git', 'merge', '--no-ff', a, '-m', 'Promote 3D candidate', cwd=repo)
    a_promotion = run('git', 'rev-parse', 'HEAD', cwd=repo)
    run('git', 'push', '--quiet', 'origin', 'main', cwd=repo)
    result = invoke(selective + ['--promotion', a, '--push'], False)
    assert "promotion must be on main's first-parent history" in result.stderr
    state['prs'][a_feature] = [{'number': 10, 'merged_at': 'fixture',
        'merge_commit_sha': a_feature, 'html_url': 'https://example.invalid/10',
        'base': {'ref': '3d-integration'}}]
    state['prs'][a_promotion] = [{'number': 11, 'merged_at': 'fixture',
        'merge_commit_sha': a_promotion, 'html_url': 'https://example.invalid/11',
        'base': {'ref': 'main'}}]
    # Candidate check success cannot hide a failed main check; main check
    # success works even if the candidate's check failed. No full rerun on main.
    state['notes_by_sha'] = {a: 'success', a_promotion: 'failure'}
    promoted = selective + ['--promotion', a_promotion]
    invoke(promoted + ['--push'], False)
    state['notes_by_sha'] = {a: 'failure', a_promotion: 'success'}
    state['statuses'][a] = 'failure'
    state['statuses'][a_promotion] = 'success'
    invoke(promoted + ['--push'], False)  # full pass must be at the tested SHA
    state['statuses'][a] = 'success'
    invoke(promoted, True)
    assert state['refs'] == refs_before
    invoke(promoted + ['--push'], True)
    a_record = json.loads(record_path.read_text())
    assert a_record['sha'] == a_record['tested_sha'] == a
    assert a_record['main_promotion_sha'] == a_promotion
    assert {p['number'] for p in a_record['pull_requests']} == {10, 11}
    assert a_feature in a_record['commits'] and b_feature not in a_record['commits']
    assert state['refs'][-1] == {'ref': 'refs/tags/testflight-900003', 'sha': a}

    # Same tree alone is insufficient: this unrelated commit was not promoted.
    unpromoted = run('git', 'commit-tree', f'{a}^{{tree}}', '-p', later,
                     '-m', 'Unpromoted identical tree', cwd=repo)
    state['statuses'][unpromoted] = 'success'
    invoke([unpromoted if x == a else x for x in promoted] + ['--push'], False)
    # A later main with a changed tree contains a but is not its promotion.
    (repo / 'changed-main.txt').write_text('different tree')
    changed = commit('Changed source after promotion')
    run('git', 'push', '--quiet', 'origin', 'main', cwd=repo)
    result = invoke(selective + ['--promotion', changed, '--push'], False)
    assert 'different source trees' in result.stderr
    assert len(state['refs']) == len(refs_before) + 1

    # Reconcile the other track onto actual main, refresh its numbered note,
    # and test its newly frozen SHA. Previous promotion bounds the inventory.
    run('git', 'checkout', '-b', 'candidate-ui-refreshed', cwd=repo)
    (repo / 'ui.txt').write_text('candidate-ui')
    numbered(900004)
    refreshed_feature = commit('UI feature and refreshed note')
    (repo / 'ui.txt.ready').write_text('frozen')
    refreshed = commit('UI refreshed frozen candidate')
    invoke(['full', refreshed, '--output', str(root / 'ui-refreshed')], True)
    run('git', 'checkout', 'main', cwd=repo)
    run('git', 'merge', '--no-ff', refreshed, '-m', 'Promote refreshed UI candidate', cwd=repo)
    b_promotion = run('git', 'rev-parse', 'HEAD', cwd=repo)
    run('git', 'push', '--quiet', 'origin', 'main', cwd=repo)
    state['prs'][refreshed_feature] = [{'number': 12, 'merged_at': 'fixture',
        'merge_commit_sha': refreshed_feature, 'html_url': 'https://example.invalid/12',
        'base': {'ref': 'integration'}}]
    state['prs'][b_promotion] = [{'number': 13, 'merged_at': 'fixture',
        'merge_commit_sha': b_promotion, 'html_url': 'https://example.invalid/13',
        'base': {'ref': 'main'}}]
    invoke(['publish', refreshed, '--promotion', b_promotion, '--build', '900004',
            '--previous', a_record['main_promotion_sha'], '--record', str(record_path),
            '--push'], True)
    b_record = json.loads(record_path.read_text())
    assert b_record['tested_sha'] == refreshed and b_record['main_promotion_sha'] == b_promotion
    assert {p['number'] for p in b_record['pull_requests']} == {12, 13}
    assert a_promotion not in b_record['commits'] and a_feature not in b_record['commits']
    assert b_feature not in b_record['commits'] and refreshed_feature in b_record['commits']
    assert state['refs'][-1] == {'ref': 'refs/tags/testflight-900004', 'sha': refreshed}
    assert run('git', 'worktree', 'list', '--porcelain', cwd=repo).count('worktree ') == 1
    print('PASS: missing/pending/failure/error/wrong-SHA rejected; note failures rejected; '
          'dry run writes no ref; exact tested SHA published despite newer main; '
          'successive rollup ancestry and PR mapping; full pass/failure, capacity pending and cleanup; '
          'independent non-main candidates, exact tested tags, main promotion note checks/parent, '
          'tree/ancestry refusals and separate track inventories')
