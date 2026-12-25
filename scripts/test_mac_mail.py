#!/usr/bin/env python3
"""Tests of the `letterbox` wrapper as the server runs it. `ssh` is a stand-in. With --mac, the arguments also make the trip to the Mac's own shell."""
import json, os, socket, subprocess, sys, tempfile

here = os.path.dirname(os.path.abspath(__file__)); script = os.path.join(here, 'letterbox')
odd = ["it's", 'a "b" $HOME `id` $(id)', '=cat', '~', '*', 'a\\b', '', 'two\nlines', '-', '!x', '{a,b}', '#c', 'é 日本', '; echo no', "'", "''", '%s', '[a]']
bad = 0
def check(name, ok, more=''):
    global bad
    if not ok: bad += 1; print('FAIL', name, more)

with tempfile.TemporaryDirectory() as d:
    out = os.path.join(d, 'out')
    def tool(name, text):
        with open(os.path.join(d, name), 'w') as f: f.write(text)
        os.chmod(os.path.join(d, name), 0o755)
    # Writes down how it was called and what it could read, then runs the line in a shell where the command only prints its arguments.
    tool('ssh', f'''#!/usr/bin/env python3
import json, os, subprocess, sys
a = sys.argv[1:]; line = a[-1]; got = '' if '-n' in a else sys.stdin.read()
r = subprocess.run(['bash', '-c', line.replace('"$HOME/.local/bin/letterbox"', 'show', 1)], capture_output=True, env=dict(os.environ, HOME='/nowhere'))
json.dump(dict(n='-n' in a, stdin=got, args=json.loads(r.stdout or 'null')), open({out!r}, 'w')); sys.exit(int(os.environ.get('SSH_EXIT', 0)))
''')
    tool('show', '#!/usr/bin/env python3\nimport json, sys\nprint(json.dumps(sys.argv[1:]))\n')
    env = dict(os.environ, HOME=d, PATH=d + ':' + os.environ['PATH'])
    def run(args, **k):
        if os.path.exists(out): os.remove(out)
        more = k.pop('env', {}); r = subprocess.run(['bash', script] + args, capture_output=True, env=dict(env, **more), timeout=20, **k)
        return r, (json.load(open(out)) if os.path.exists(out) else None)

    r, g = run(odd, input=b'x'); check('arguments arrive as they were typed', g['args'] == odd, g['args'])
    check('a lone hyphen is no request for input', g['n'])
    r, g = run(['draft', 'new', '--subject', '-', '--body', 'x'], input=b'secret'); check('nor is one as a subject', g['n'] and g['stdin'] == '')
    for a in (['--body', '-'], ['--body=-']):
        r, g = run(['draft', 'new'] + a, input=b'words'); check('input goes along with ' + ' '.join(a), g['stdin'] == 'words' and not g['n'])
    p = os.path.join(d, 'f'); open(p, 'w').write('first\nsecond\n')
    with open(p) as f:
        os.lseek(f.fileno(), 6, os.SEEK_SET); r, g = run(['draft', 'new', '--body', '-'], stdin=f); check('a file goes on from where it was', g['stdin'] == 'second\n', g['stdin'])
    a, b = socket.socketpair(); a.sendall(b'by socket'); a.close(); r, g = run(['draft', 'new', '--body', '-'], stdin=b); check('a socket works as input', g and g['stdin'] == 'by socket', g); b.close()
    r, g = run(['status'], input=b'', env={'SSH_EXIT': '255'}); check('a Mac that is away is an answer too', json.loads(r.stdout)['error']['code'] == 'mac_away' and r.returncode == 255)
    tool('uname', '#!/bin/sh\necho Darwin\n'); r, g = run(['status'], input=b''); check('on a Mac without the app it never calls itself', json.loads(r.stdout)['error']['code'] == 'app_missing' and g is None and r.returncode == 1)

if '--mac' in sys.argv:
    # The real shell over the real connection. Nothing of Letterbox runs: the line's command is printf.
    q = "'"; line = 'printf "%s\\0"' + ''.join(" '" + x.replace(q, q + '\\' + q + q) + "'" for x in odd)
    got = subprocess.run(['ssh', '-n', '-o', 'BatchMode=yes', 'mac', line], capture_output=True, timeout=30).stdout.decode().split('\0')[:-1]
    check("the Mac's shell reads them the same way", got == odd, got)
print('wrapper: failed' if bad else 'wrapper: passed'); sys.exit(bad > 0)
