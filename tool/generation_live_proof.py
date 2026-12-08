"""Bounded frozen-source proof. Run from Ares; never mutates production source.

All counters are test-fixture inputs, not native inference. Raw stdout/stderr are
kept separately under build/generation-live-proof. Parent owns packaging gates.
"""
import hashlib
import json
import os
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'build/generation-live-proof'
FORK = ROOT.parent / 'hermes-ares-generation-speed'
ENV = {k: v for k, v in os.environ.items() if k != 'PYTHONPATH'}
SLOT = ['python3', '/Users/sam.russell/.hermes/cache/scratch/ares-flutter-slots.py', '--']
MANIFEST = json.loads((ROOT / 'docs/ng-generation-speed-test-manifest.json').read_text())


def hashes(root, paths):
    return {str(p.relative_to(root)): hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(paths)}


def inputs():
    client = [*ROOT.glob('lib/**/*.dart'), *ROOT.glob('test/**/*.dart'), *ROOT.glob('test/fixtures/generation*json'),
              ROOT / 'test/goldens/context-spacing.png',
              ROOT / 'android/local-runtime-android/src/main/python/ares_local_runtime/local_llama_server.py',
              ROOT / 'python_tests/test_live_generation_speed.py']
    producer = subprocess.check_output(['git', 'diff', '--name-only', '6dcc8d3f59ad07edb12229a07d7d5a6bfc842e45'], cwd=FORK, text=True).splitlines()
    producer += ['agent/generation_live.py', 'tests/agent/test_generation_live.py',
                 'scripts/capture_live_generation_fixture.py', 'scripts/probe_generation_live_wire.py']
    return {'client': hashes(ROOT, set(client)),
            'producer': hashes(FORK, {FORK / p for p in producer if not p.startswith('website/')})}


def run(name, command, cwd=ROOT):
    with (OUT / (name + '.stdout')).open('w') as stdout, (OUT / (name + '.stderr')).open('w') as stderr:
        proc = subprocess.run(command, cwd=cwd, env=ENV, stdout=stdout, stderr=stderr)
    result = {'exit': proc.returncode, 'command': command, 'cwd': str(cwd),
              'stdout': str(OUT / (name + '.stdout')), 'stderr': str(OUT / (name + '.stderr'))}
    print(name, 'actual exit', proc.returncode, flush=True)
    return result


def flutter(name, tests):
    result = run(name, SLOT + ['flutter', 'test', '--no-pub', '-j1', '--reporter', 'json', *tests])
    events = []
    for line in (OUT / (name + '.stdout')).read_text().splitlines():
        try:
            events.append(json.loads(line))
        except ValueError:
            continue
    starts = {e['test']['id']: e['test'] for e in events if e.get('type') == 'testStart'}
    done = {e['testID']: e for e in events if e.get('type') == 'testDone'}
    suites = {e['suite']['id']: e['suite']['path'] for e in events if e.get('type') == 'suite'}
    failures = sorted((str(Path(suites[t['suiteID']]).relative_to(ROOT)), t['name'])
                      for i, t in starts.items() if done.get(i, {}).get('result') == 'error')
    result.update(files=len(tests), visible_success=sum(e.get('result') == 'success' and not e.get('hidden') and not e.get('skipped') for e in done.values()),
                  hidden_success=sum(e.get('result') == 'success' and bool(e.get('hidden')) for e in done.values()),
                  errors=len(failures), skipped=sum(bool(e.get('skipped')) for e in done.values()),
                  unfinished=sorted(set(starts)-set(done)), terminal=[e for e in events if e.get('type') == 'done'], failures=failures)
    return result


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    before = inputs()
    (OUT / 'source-hashes.json').write_text(json.dumps(before, indent=2)+'\n')
    feature = [p for p in MANIFEST['tests'] if '/generation_' in p]
    rest = [p for p in MANIFEST['tests'] if p not in feature and p not in MANIFEST['keyboard_matrix']]
    results = {}
    for name, tests in [('keyboard', MANIFEST['keyboard_matrix']), ('feature', feature)] + [
            ('relevant'+str(i//40+1), rest[i:i+40]) for i in range(0, len(rest), 40)]:
        results[name] = flutter(name, tests)
        (OUT / 'results.json').write_text(json.dumps(results, indent=2)+'\n')
    results['analyze'] = run('analyze', SLOT + ['flutter', 'analyze', '--no-pub', '--fatal-infos'])
    results['phone_http'] = run('phone-http', ['python3', '-m', 'unittest', 'python_tests/test_live_generation_speed.py'])
    py = str(FORK / '.proof-venv/bin/python')
    selection = ['tests/agent/test_generation_live.py', 'tests/agent/test_generation_speed.py',
        'tests/contracts/conversation/test_usage.py', 'tests/contracts/conversation/test_usage_contract.py',
        'tests/tui_gateway/contracts/', 'tests/gateway/test_canonical_wire_contract.py',
        'tests/agent/test_turn_api_call_interrupt.py', 'tests/persistence_sqlite/core/test_schema_parity.py',
        'tests/persistence_sqlite/core/test_schema_init.py', 'tests/agent/test_plugin_stream_hooks.py',
        'tests/gateway/test_local_viewer_usage.py', 'tests/tui_gateway/test_tui_gateway_ws.py']
    results['python'] = run('python', ['env', 'HERMES_PYTHON='+py, 'scripts/run_tests.sh', *selection, '-j', '2'], FORK)
    results['hashes_unchanged'] = inputs() == before
    (OUT / 'results.json').write_text(json.dumps(results, indent=2)+'\n')
    print(json.dumps({k: {f: v[f] for f in ['exit','files','visible_success','hidden_success','errors','skipped','unfinished','terminal'] if f in v}
                      if isinstance(v, dict) else v for k,v in results.items()}, indent=2))
    return int(not results['hashes_unchanged'] or any(results[k]['exit'] != 0
               for k in ('keyboard', 'feature', 'analyze', 'phone_http', 'python')))


if __name__ == '__main__':
    raise SystemExit(main())
