"""Opt-in desktop WM checks. Only temporary io.barbar.wm-test-* windows may be used.

Build tests/wm_fixture.m into two local app bundles, then launch both on an empty
workspace before running. This test uses Barbar's own CLI and restores the active
workspace on exit. It never closes user windows or edits the user's config.
"""
import argparse
import json
import os
import signal
import sys
import statistics
import plistlib
from pathlib import Path
import subprocess
import time

parser = argparse.ArgumentParser()
parser.add_argument('--prepare', action='store_true', help='Build two disposable local app bundles without launching them')
parser.add_argument('--binary')
parser.add_argument('--workspace')
parser.add_argument('--other-workspace')
parser.add_argument('--restore-workspace')
parser.add_argument('--area', type=float, nargs=4, metavar=('X','Y','W','H'))
args = parser.parse_args()
if args.prepare:
    for suffix in ('A','B'):
        app=Path('/tmp')/('Barbar WM Test '+suffix+'.app')
        mac=app/'Contents/MacOS';mac.mkdir(parents=True,exist_ok=True)
        (app/'Contents/Info.plist').write_bytes(plistlib.dumps(dict(CFBundleIdentifier='io.barbar.wm-test-'+suffix.lower(),CFBundleName='WM Test '+suffix,CFBundleExecutable='wm-test',CFBundlePackageType='APPL',NSPrincipalClass='NSApplication')))
        subprocess.run(['clang','-fobjc-arc',str(Path(__file__).with_name('wm_fixture.m')),'-framework','AppKit','-o',str(mac/'wm-test')],check=True)
        print(app)
    sys.exit(0)
if not all((args.binary,args.workspace,args.other_workspace,args.restore_workspace,args.area)):
    parser.error('Provide --prepare, or all of --binary, --workspace, --other-workspace, --restore-workspace and --area')

timings = []
apps = {'io.barbar.wm-test-a', 'io.barbar.wm-test-b'}

def command(text):
    start = time.monotonic()
    result = subprocess.run([args.binary, 'wm', *text.split()], capture_output=True, text=True, timeout=4)
    timings.append((time.monotonic()-start)*1000)
    assert result.returncode == 0, (text, result.stderr)
    return json.loads(result.stdout)

def workspace(state, name=None):
    return next(w for w in state['workspaces'] if w['name'] == (name or args.workspace))

def leaves(tree):
    return [tree['id']] if tree['kind'] == 'window' else [i for c in tree['children'] for i in leaves(c)]

def measured_frame(state, wid):
    window=next(w for ws in state['workspaces'] for w in ws['windows'] if w['id']==wid)
    try:
        with open('/tmp/barbar-wm-test-%d-frames.json' % window['pid']) as file:
            return json.load(file).get(str(wid), {})
    except FileNotFoundError:
        return {}

def settle(check, label):
    deadline = time.monotonic()+6
    while True:
        state = command('query')
        if check(state):
            print('PASS', label, flush=True)
            return state
        assert time.monotonic()<deadline, (label, workspace(state))
        time.sleep(.08)

def expected_tiles(tree, rect):
    if tree['kind']=='window':
        return {tree['id']: rect}
    assert not tree['accordion']
    x,y,w,h=rect
    horizontal=tree['axis']=='horizontal'
    weights=tree['weights']; total=sum(weights); gap=8
    available=(w if horizontal else h)-gap*(len(weights)-1)
    offset=0; result={}
    for child,weight in zip(tree['children'], weights):
        size=available*weight/total
        bounds=(x+offset,y,size,h) if horizontal else (x,y+offset,w,size)
        result.update(expected_tiles(child,bounds));offset+=size+gap
    return result

def tiles_match(state):
    ws=workspace(state); expected=expected_tiles(ws['tree'],args.area)
    actual={w['id']:w['frame'] for w in ws['windows']}
    return all(i in actual and all(abs(actual[i][k]-v)<3 for k,v in zip(('x','y','width','height'),r)) for i,r in expected.items())

def flat(axis):
    command('flatten');command('layout '+('h_tiles' if axis=='horizontal' else 'v_tiles'));command('balance')
    return settle(tiles_match,axis+' tiles')

def select_second(axis):
    backwards, forwards = ('left','right') if axis=='horizontal' else ('up','down')
    for _ in range(5):command('focus '+backwards)
    return command('focus '+forwards)['focused']

initial=command('query')
assert not workspace(initial,args.other_workspace)['windows'], 'Secondary workspace must be empty'
assert len(workspace(initial)['windows'])==4, 'Launch two two-window fixture apps first'
assert all(w['app_id'] in apps for w in workspace(initial)['windows']), 'Refusing to rearrange user windows'
user_locations={w['id']:w['workspace'] for ws in initial['workspaces'] for w in ws['windows'] if w['app_id'] not in apps}
try:
    command('workspace '+args.workspace)
    for direction,axis in [('left','horizontal'),('right','horizontal'),('up','vertical'),('down','vertical')]:
        flat(axis);selected=select_second(axis);command('join '+direction)
        state=settle(tiles_match,'join '+direction)
        assert len(workspace(state)['tree']['children'])==3
        assert state['focused']==selected
        command('detach '+direction)
        state=settle(tiles_match,'detach '+direction)
        assert len(workspace(state)['tree']['children'])==4
    flat('vertical');select_second('vertical');command('detach right')
    state=settle(tiles_match,'detach from root group')
    assert len(workspace(state)['tree']['children'])==2
    flat('horizontal');selected=select_second('horizontal');command('join right');command('layout h_tiles')
    state=settle(tiles_match,'nested horizontal group');before=next(w['frame']['width'] for w in workspace(state)['windows'] if w['id']==selected)
    command('resize width +50');state=settle(tiles_match,'nested resize +50')
    after=next(w['frame']['width'] for w in workspace(state)['windows'] if w['id']==selected);assert abs(after-before-50)<3
    for layout,axis in [('h_accordion','horizontal'),('v_accordion','vertical')]:
        flat(axis);command('layout '+layout)
        backwards,forwards=('left','right') if axis=='horizontal' else ('up','down')
        for _ in range(5):command('focus '+backwards)
        visited=[]
        for _ in range(4):
            state=command('query');wid=state['focused'];visited.append(wid)
            settle(lambda s: all(w['frame']['width']>=args.area[2]-61 and w['frame']['height']>=args.area[3]-61 for w in workspace(s)['windows']),layout+' geometry')
            command('focus '+forwards)
        assert len(set(visited))==4
    flat('horizontal');selected=select_second('horizontal');command('layout floating')
    state=settle(tiles_match,'remaining tiles around floating window')
    original=next(w['frame'] for w in workspace(state)['windows'] if w['id']==selected)
    command('fullscreen')
    settle(lambda s: all(abs(measured_frame(s,selected).get(k,float('inf'))-v)<3 for k,v in zip(('x','y','width','height'),args.area)), 'floating zoom')
    command('fullscreen')
    settle(lambda s: all(abs(measured_frame(s,selected).get(k,float('inf'))-v)<3 for k,v in original.items()), 'floating zoom restore')
    command('layout tiling');flat('horizontal')
    moved=command('query')['focused'];command('move-to-workspace '+args.other_workspace)
    state=command('workspace '+args.other_workspace);assert state['focused']==moved
    command('move-to-workspace '+args.workspace);command('workspace '+args.workspace);flat('horizontal')
    # Alternate operations without settling to exercise superseded native plans.
    for i in range(120):
        command(['layout v_tiles','layout h_accordion','layout h_tiles','focus left','focus right','resize smart +10','balance'][i%7])
    flat('horizontal')
    state=command('query');assert len(leaves(workspace(state)['tree']))==4
    for ws in state['workspaces']:
        for w in ws['windows']:
            if w['id'] in user_locations:assert w['workspace']==user_locations[w['id']]
    # Suspend only our disposable fixture to simulate an unresponsive application.
    pid=next(w['pid'] for w in workspace(state)['windows'] if w['app_id']=='io.barbar.wm-test-a')
    executable=subprocess.check_output(['ps','-p',str(pid),'-o','comm='],text=True).strip()
    assert 'Barbar WM Test A.app/Contents/MacOS/wm-test' in executable
    os.kill(pid,signal.SIGSTOP)
    try:
        command('layout v_tiles')
        def responsive_app_matches(s):
            ws=workspace(s);expected=expected_tiles(ws['tree'],args.area)
            return all(all(abs(w['frame'][k]-v)<3 for k,v in zip(('x','y','width','height'),expected[w['id']])) for w in ws['windows'] if w['app_id']=='io.barbar.wm-test-b')
        settle(responsive_app_matches,'responsive app still tiles while another app is suspended')
    finally:
        os.kill(pid,signal.SIGCONT)
    settle(tiles_match,'suspended app recovers')
    workers=[]
    try:
        # Bounded CPU load; this does not simulate a stalled WindowServer.
        for _ in range(min(4,os.cpu_count() or 1)):
            workers.append(subprocess.Popen([sys.executable,'-c','import time; end=time.monotonic()+8\nwhile time.monotonic()<end: sum(i*i for i in range(10000))']))
        for i in range(40):command('layout '+('v_tiles' if i%2 else 'h_tiles'))
        settle(tiles_match,'layout convergence under four-worker CPU load')
    finally:
        for worker in workers:
            if worker.poll() is None:worker.terminate()
        for worker in workers:worker.wait(timeout=3)
    flat('horizontal')
    print('PASS rapid commands, cross-app focus, workspace move/follow, user workspace assignments unchanged')
    print('CLI round-trip milliseconds (includes process startup): median %.1f, p95 %.1f, max %.1f' % (statistics.median(timings), sorted(timings)[int(len(timings)*.95)], max(timings)))
finally:
    command('workspace '+args.restore_workspace)
