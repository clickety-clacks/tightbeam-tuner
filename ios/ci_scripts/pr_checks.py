#!/usr/bin/env python3
"""Operator-invoked, independent visionOS PR checks using existing gh login."""
import argparse
import fnmatch
import json
from pathlib import Path
import subprocess
import sys

SCRIPTS = Path(__file__).resolve().parent
REPO = 'clickety-clacks/tightbeam-tuner'
CONTEXTS = {'build': 'tuner/visionos-build', 'test': 'tuner/visionos-tests'}


def command(argv, **kwargs):
    return subprocess.check_output(argv, text=True, **kwargs).strip()


def api(path, *args):
    return json.loads(command(['gh', 'api', path, *args]))


def selection(paths):
    rules = json.loads((SCRIPTS / 'visionos_test_map.json').read_text())
    tests, unmapped = set(), []
    for path in paths:
        matches = [rule for rule in rules
                   if any(fnmatch.fnmatchcase(path, pattern) for pattern in rule['paths'])]
        if not matches:
            unmapped.append(path)
        for rule in matches:
            tests.update(rule['tests'])
    # An empty PR has no scoped evidence either; full is the safe default.
    return {'scope': 'full' if unmapped or not paths else 'scoped',
            'identifiers': [] if unmapped or not paths else sorted(tests),
            'unmapped': sorted(unmapped)}


def plan(pr):
    subject = api(f'repos/{REPO}/pulls/{pr}')
    pages = api(f'repos/{REPO}/pulls/{pr}/files?per_page=100', '--paginate', '--slurp')
    paths = sorted({path for page in pages for entry in page
                    for path in (entry['filename'], entry.get('previous_filename')) if path})
    # Do not accidentally use file selection from another head during a push.
    if api(f'repos/{REPO}/pulls/{pr}')['head']['sha'] != subject['head']['sha']:
        raise RuntimeError('PR head changed while reading paths; invoke again')
    return {'repository': REPO, 'pr': pr, 'url': subject['html_url'],
            'sha': subject['head']['sha'], 'base_sha': subject['base']['sha'],
            'paths': paths, **selection(paths)}


def status(evidence, kind, state, description, target):
    api(f"repos/{REPO}/statuses/{evidence['sha']}", '-X', 'POST',
        '-f', f'state={state}', '-f', f'context={CONTEXTS[kind]}',
        '-f', f'description=PR #{evidence["pr"]}: {description}'[:140],
        '-f', f'target_url={target}')


def render(evidence):
    lines = [f'visionOS checks for PR #{evidence["pr"]}', '',
             f'Exact PR head: `{evidence["sha"]}`',
             f'Base observed: `{evidence["base_sha"]}`',
             f'Test scope: **{evidence["scope"]}**', '']
    if evidence['identifiers']:
        lines += ['Selected XCTest classes:', *[f'- `{i}`' for i in evidence['identifiers']], '']
    if evidence['unmapped']:
        lines += ['Full suite because these paths are unmapped:',
                  *[f'- `{p}`' for p in evidence['unmapped']], '']
    for kind, result in evidence.get('results', {}).items():
        lines.append(f'- `{CONTEXTS[kind]}`: **{result["state"]}** — {result["description"]}')
    summary = evidence.get('test_summary')
    if summary:
        lines += ['', 'XCTest summary:', '```json', json.dumps({key: summary[key] for key in
                    ('result', 'totalTestCount', 'passedTests', 'failedTests', 'skippedTests')
                    if key in summary}, indent=2), '```']
    lines += ['', 'Logs, generated-project log, isolated DerivedData and `.xcresult` are retained',
              'in the operator output directory recorded with this run. Capacity refusals',
              'leave the status pending; rerun the same command to retry through the allocator.']
    return '\n'.join(lines)


def save(output, evidence):
    (output / 'evidence.json').write_text(json.dumps(evidence, indent=2) + '\n')
    (output / 'evidence.md').write_text(render(evidence) + '\n')


def run(pr, output):
    output = output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    current = plan(pr)
    saved = output / 'evidence.json'
    if saved.exists():
        evidence = json.loads(saved.read_text())
        # Output directories belong to one selection on one exact PR head.
        if any(evidence[key] != current[key] for key in current if key != 'base_sha'):
            raise RuntimeError('PR revision or selection changed; use a new output directory')
    else:
        evidence = current
        evidence['results'] = {}
        evidence['comment_id'] = api(f'repos/{REPO}/issues/{pr}/comments', '-X', 'POST',
                                     '-f', f'body={render(evidence)}')['id']
        save(output, evidence)
    target = f'{evidence["url"]}#issuecomment-{evidence["comment_id"]}'
    # Reconcile durable results with GitHub before reuse: a previous status or
    # comment write may have failed after the check result was saved locally.
    api(f'repos/{REPO}/issues/comments/{evidence["comment_id"]}', '-X', 'PATCH',
        '-f', f'body={render(evidence)}')
    for kind in CONTEXTS:
        result = evidence['results'].get(kind)
        if result and result['state'] == 'success':
            status(evidence, kind, 'success', result['description'], target)
        else:
            status(evidence, kind, 'pending', 'Waiting for allocator / check', target)
    checkout = output / 'candidate'
    if not checkout.exists():
        subprocess.run(['git', 'clone', '--no-checkout', f'https://github.com/{REPO}.git',
                        str(checkout)], check=True)
    subprocess.run(['git', '-C', str(checkout), 'fetch', 'origin', f'refs/pull/{pr}/head'], check=True)
    fetched = command(['git', '-C', str(checkout), 'rev-parse', 'FETCH_HEAD'])
    if fetched != evidence['sha']:
        raise RuntimeError('PR head changed before checkout; use a new output directory')
    subprocess.run(['git', '-C', str(checkout), 'checkout', '--detach', '--force', evidence['sha']], check=True)
    capacity = False
    for kind in CONTEXTS:
        previous = evidence['results'].get(kind)
        if previous and previous['state'] == 'success':
            continue
        attempt = 1
        while (output / f'{kind}-{attempt}').exists():
            attempt += 1
        directory = output / f'{kind}-{attempt}'
        directory.mkdir()
        argv = [str(SCRIPTS / 'visionos_checks.sh'), kind, str(directory)]
        if kind == 'test':
            argv += evidence['identifiers']
        with (directory / 'allocator.log').open('w') as log:
            code = subprocess.run(argv, cwd=checkout, stdout=log, stderr=subprocess.STDOUT).returncode
        state = 'success' if code == 0 else 'pending' if code == 75 else 'failure'
        description = ('Passed' if code == 0 else 'Capacity busy; retry through allocator' if code == 75
                       else f'Check exited {code}; see retained evidence')
        evidence['results'][kind] = {'state': state, 'exit_code': code,
                                     'description': description, 'directory': str(directory),
                                     'command': argv}
        bundle = directory / 'vision.xcresult'
        if bundle.exists():
            summary = subprocess.run(['xcrun', 'xcresulttool', 'get', 'test-results', 'summary',
                                      '--path', str(bundle)], capture_output=True, text=True)
            if summary.returncode == 0:
                evidence['test_summary'] = json.loads(summary.stdout)
        save(output, evidence)
        api(f'repos/{REPO}/issues/comments/{evidence["comment_id"]}', '-X', 'PATCH',
            '-f', f'body={render(evidence)}')
        status(evidence, kind, state, description, target)
        if code == 75:
            capacity = True
            break
    print(target)
    if capacity:
        return 75
    return 0 if all(result['state'] == 'success' for result in evidence['results'].values()) else 1


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=['plan', 'run'])
    parser.add_argument('pr', type=int)
    parser.add_argument('--output-dir', type=Path, help='retained isolated checkout and check evidence')
    args = parser.parse_args()
    if args.action == 'plan':
        print(json.dumps(plan(args.pr), indent=2))
        return 0
    if not args.output_dir or not args.output_dir.is_absolute():
        parser.error('run requires an absolute --output-dir')
    return run(args.pr, args.output_dir)


if __name__ == '__main__':
    try:
        sys.exit(main())
    except (RuntimeError, subprocess.CalledProcessError, OSError) as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)
