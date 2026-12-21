#!/usr/bin/env python3
"""End-to-end CLI contract check with disposable Git/GitHub/Xcode fixtures."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
REAL_GIT = shutil.which('git')


def call(args, **kwargs):
    return subprocess.check_output(args, text=True, stderr=subprocess.DEVNULL, **kwargs).strip()


def executable(path, source):
    path.write_text('#!' + sys.executable + '\n' + source)
    path.chmod(0o755)


with tempfile.TemporaryDirectory(prefix='vision-pr-contract-') as tmp:
    root = Path(tmp).resolve()
    remote = root / 'origin'
    remote.mkdir()
    call([REAL_GIT, 'init', str(remote)])
    call([REAL_GIT, '-C', str(remote), 'config', 'user.name', 'Fixture'])
    call([REAL_GIT, '-C', str(remote), 'config', 'user.email', 'fixture@example.invalid'])
    (remote / 'ios').mkdir()
    (remote / 'ios/project.yml').write_text('fixture\n')
    call([REAL_GIT, '-C', str(remote), 'add', '.'])
    call([REAL_GIT, '-C', str(remote), 'commit', '-m', 'base'])
    base = call([REAL_GIT, '-C', str(remote), 'rev-parse', 'HEAD'])
    paths = {1: ['ios/TightbeamTunerVision/Spatial/EdgeScaling.swift'],
             2: ['ios/TightbeamTunerVision/Playground/SceneScript.swift'],
             3: ['README.md', 'ios/TightbeamTunerVision/Playground/SceneScript.swift'],
             4: ['ios/TightbeamTunerVision/Spatial/EdgeScaling.swift',
                 'ios/TightbeamTunerVision/Playground/SceneScript.swift']}
    subjects = {}
    for pr, changed in paths.items():
        call([REAL_GIT, '-C', str(remote), 'checkout', '--detach', '--force', base])
        call([REAL_GIT, '-C', str(remote), 'clean', '-fd'])
        for path in changed:
            dest = remote / path
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_text(f'PR {pr}\n')
        call([REAL_GIT, '-C', str(remote), 'add', '.'])
        call([REAL_GIT, '-C', str(remote), 'commit', '-m', f'head {pr}'])
        sha = call([REAL_GIT, '-C', str(remote), 'rev-parse', 'HEAD'])
        call([REAL_GIT, '-C', str(remote), 'update-ref', f'refs/pull/{pr}/head', sha])
        subjects[str(pr)] = {'head': {'sha': sha}, 'base': {'sha': base},
                             'html_url': f'https://github.com/example/fixture/pull/{pr}'}
    data = root / 'fixture.json'
    data.write_text(json.dumps({'subjects': subjects, 'paths': paths}))
    record = root / 'commands.jsonl'
    bin_dir = root / 'bin'
    bin_dir.mkdir()
    executable(bin_dir / 'git', '''import os,sys
args=sys.argv[1:]
if args[0]=='clone': args=[os.environ['FIXTURE_REMOTE'] if a.startswith('https://github.com/') else a for a in args]
os.execv(os.environ['REAL_GIT'], [os.environ['REAL_GIT'],*args])
''')
    executable(bin_dir / 'gh', '''import json,os,sys
from pathlib import Path
args=sys.argv[1:]; path=args[1]; fields={}
for i,a in enumerate(args):
 if a=='-f':
  k,v=args[i+1].split('=',1); fields[k]=v
with open(os.environ['FIXTURE_RECORD'],'a') as f: f.write(json.dumps({'tool':'gh','path':path,'fields':fields})+'\\n')
fail=Path(os.environ['FIXTURE_FAIL_STATUS'])
if '/statuses/' in path and fields.get('state')=='success' and fail.exists():
 fail.unlink(); sys.exit(1)
data=json.loads(Path(os.environ['FIXTURE_DATA']).read_text())
if path.endswith('/comments'):
 result={'id':int(path.split('/')[-2])+100}
elif '/issues/comments/' in path: result={}
elif '/statuses/' in path: result={}
elif '/files?' in path:
 pr=path.split('/')[-2]; result=[[{'filename':p} for p in data['paths'][pr]]]
else: result=data['subjects'][path.split('/')[-1]]
print(json.dumps(result))
''')
    executable(bin_dir / 'xcodegen', "print('Generated fixture project')\n")
    executable(bin_dir / 'xcodebuild', '''import json,os,sys
from pathlib import Path
args=sys.argv[1:]
with open(os.environ['FIXTURE_RECORD'],'a') as f: f.write(json.dumps({'tool':'xcodebuild','args':args,'cwd':os.getcwd()})+'\\n')
if '-resultBundlePath' in args: Path(args[args.index('-resultBundlePath')+1]).mkdir()
print('CHECK SUCCEEDED')
''')
    executable(bin_dir / 'xcrun', "print('{\"result\":\"Passed\",\"totalTestCount\":2,\"passedTests\":2,\"failedTests\":0}')\n")
    executable(bin_dir / 'allocator', '''import json,os,sys
from pathlib import Path
args=sys.argv[1:]
busy=Path(os.environ['FIXTURE_BUSY'])
with open(os.environ['FIXTURE_RECORD'],'a') as f: f.write(json.dumps({'tool':'allocator','args':args,'busy':busy.exists()})+'\\n')
if busy.exists(): busy.unlink(); sys.exit(75)
if '--simulator' in args: os.environ['MAC_TEST_SIMULATOR_UDID']='fixture-leased-vision'
i=args.index('--')
os.execvpe(args[i+1],args[i+1:],os.environ)
''')
    busy = root / 'busy-once'
    env = {**os.environ, 'PATH': str(bin_dir) + os.pathsep + os.environ['PATH'],
           'REAL_GIT': REAL_GIT, 'FIXTURE_REMOTE': str(remote), 'FIXTURE_DATA': str(data),
           'FIXTURE_RECORD': str(record), 'FIXTURE_BUSY': str(busy),
           'FIXTURE_FAIL_STATUS': str(root / 'fail-status-once'),
           'MAC_TEST_ALLOCATOR': str(bin_dir / 'allocator')}

    def invoke(pr, expected):
        code = subprocess.run([sys.executable, str(HERE / 'pr_checks.py'), 'run', str(pr),
                               '--output-dir', str(root / f'pr-{pr}')], env=env,
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode
        assert code == expected, (pr, code, expected)
        return json.loads((root / f'pr-{pr}/evidence.json').read_text())

    busy.touch()
    pending = invoke(1, 75)
    assert pending['results']['build']['state'] == 'pending'
    scene = invoke(2, 0)  # A different PR finishes while the first remains pending.
    (root / 'fail-status-once').touch()
    lost_status = invoke(1, 1)
    assert lost_status['results']['build']['state'] == 'success'
    edge = invoke(1, 0)  # Repost saved success, without rebuilding.
    full = invoke(3, 0)
    union = json.loads(call([sys.executable, str(HERE / 'pr_checks.py'), 'plan', '4'], env=env))
    assert set(union['identifiers']) == set(edge['identifiers']) | set(scene['identifiers'])
    assert not set(edge['identifiers']) & set(scene['identifiers'])
    assert full['scope'] == 'full' and full['identifiers'] == []
    assert len({edge['sha'], scene['sha'], full['sha']}) == 3
    rows = [json.loads(line) for line in record.read_text().splitlines()]
    builds = [r for r in rows if r['tool'] == 'xcodebuild']
    assert len(builds) == 6
    tests = [r for r in builds if r['args'][0] == 'test']
    for r, evidence in zip(tests, [scene, edge, full]):
        args = r['args']
        assert [s.removeprefix('-only-testing:') for s in args if s.startswith('-only-testing:')] == evidence['identifiers']
        assert args[args.index('-destination')+1] == 'id=fixture-leased-vision'
        assert args[args.index('-parallel-testing-enabled')+1] == 'NO'
        assert str(root / f'pr-{evidence["pr"]}/candidate/ios') == r['cwd']
    for r in builds:
        if r['args'][0] == 'build':
            assert 'CODE_SIGNING_ALLOWED=NO' in r['args'] and 'Release' in r['args']
        assert '-derivedDataPath' in r['args']
    statuses = [r for r in rows if '/statuses/' in r.get('path','')]
    assert not any(r['fields']['state'] == 'failure' for r in statuses)
    for pr, evidence in [(1, edge), (2, scene), (3, full)]:
        passed = [r for r in statuses if r['path'].endswith(evidence['sha']) and r['fields']['state']=='success']
        assert {r['fields']['context'] for r in passed} == {'tuner/visionos-build', 'tuner/visionos-tests'}
        assert all(f'/pull/{pr}#issuecomment-' in r['fields']['target_url'] for r in passed)
    # A base advancement does not force another head build or require rebasing.
    subjects['1']['base']['sha'] = 'a' * 40
    data.write_text(json.dumps({'subjects': subjects, 'paths': paths}))
    invoke(1, 0)
    assert len([r for r in record.read_text().splitlines() if '"tool": "xcodebuild"' in r]) == 6
    print('PASS: independent PR heads, union, full fallback, capacity pending/retry, exact-SHA statuses, wrapper forwarding, lost-status reconciliation, base advancement, result reuse')
