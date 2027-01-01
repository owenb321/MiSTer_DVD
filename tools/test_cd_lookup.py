#!/usr/bin/env python3
"""test_cd_lookup.py -- tools/cd_lookup.py on made-up answers in MusicBrainz's format; never
the live service. Prints RESULT: PASS / FAIL."""
import io
import json
import os
import sys
import tempfile
import urllib.error
from contextlib import redirect_stdout

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import cd_lookup as L

ID = '49HHV7Eb8UKF3aQiNmu1GR8vKTY-'
TOC = '1 3 45150 150 15150 30150'          # three tracks of 200 s
bad = []


def ck(name, got, want):
    ok = got == want
    print(f"  {'ok  ' if ok else 'FAIL'} {name}" + ('' if ok else f': got {got!r}, want {want!r}'))
    if not ok:
        bad.append(name)


def rel(mbid, date, disc=ID, title='Album', n=3, ms=200000, media=1, **kw):
    m = {'position': 1, 'discs': [{'id': disc}], 'tracks': [
        {'title': f'Song {i + 1}', 'length': ms, 'artist-credit': [{'name': 'Band', 'joinphrase': ''}]} for i in range(n)]}
    m.update(kw)
    return {'id': mbid, 'date': date, 'title': title, 'artist-credit': [{'name': 'Band'}],
            'media': [m] + [{'position': 2, 'tracks': []}] * (media - 1)}


def run(doc, out, net=None):
    with tempfile.NamedTemporaryFile('w', suffix='.json', delete=False) as f:
        json.dump(doc, f)
    args = ['--id', ID, '--toc', TOC, '--out', out] + ([] if net else ['--response', f.name])
    old = L.urllib.request.urlopen
    if net:
        L.urllib.request.urlopen = net
    try:
        with redirect_stdout(io.StringIO()):
            rc = L.main(args)
    finally:
        L.urllib.request.urlopen = old
        L.signal.alarm(0)
        os.unlink(f.name)
    return rc, open(out, encoding='utf-8').read() if os.path.exists(out) else None


with tempfile.TemporaryDirectory() as d:
    p = lambda n: os.path.join(d, 'cdinfo', n)
    rc, s = run({'releases': [rel('b', '2001-05'), rel('a', '1999', title='First'), rel('c', '')]}, p('1'))
    ck('the earliest release', (rc, 'album=First\n' in s), (0, True))
    ck('an undated one is last', '/release/a' in s, True)
    ck('tracks', '1.title=Song 1\n2.title=Song 2\n3.title=Song 3\n' in s, True)
    ck("the album's artist is not repeated", '1.artist' in s, False)
    r = rel('a', '1999')
    r['media'][0]['tracks'][1]['artist-credit'] = [{'name': 'X', 'joinphrase': ' feat. '}, {'name': 'Ÿ'}]
    r['media'][0]['tracks'][0]['title'] = 'two\nlines = one'
    rc, s = run({'releases': [r]}, p('2'))
    ck('a joined credit, in UTF-8', '2.artist=X feat. Ÿ\n' in s, True)
    ck('a line break cannot start a new key', '1.title=two lines = one\n' in s, True)
    ck('another pressing, same lengths', run({'releases': [rel('a', '1', disc='x', ms=201500)]}, p('3'))[0], 0)
    ck('another disc of three tracks', run({'releases': [rel('a', '1', disc='x', ms=230000)]}, p('4')), (1, None))
    ck('this disc beats an older pressing', '/release/z' in run({'releases': [rel('a', '1990', disc='x'), rel('z', '2020')]}, p('5'))[1], True)
    ck('a set says which disc', 'album=Album (disc 1)' in run({'releases': [rel('a', '1', media=2)]}, p('6'))[1], True)
    ck('nothing found', run({'releases': []}, p('7')), (1, None))
    ck('not the expected shape', run({'releases': 5}, p('8')), (2, None))
    ck('leaves no temporary file', [f for f in os.listdir(os.path.join(d, 'cdinfo')) if 'tmp' in f], [])
    with open(p('9'), 'w') as f:
        f.write('mine')
    ck("the user's file is kept", run({'releases': [rel('a', '1')]}, p('9')), (0, 'mine'))

    seen = []

    def err(code):
        def f(req, timeout):
            seen.append((req, timeout))
            raise urllib.error.HTTPError(req.full_url, code, 'x', {}, None)
        return f

    def down(req, timeout):
        raise urllib.error.URLError('no network')
    ck('404 is not known', run({}, p('a'), err(404))[0], 1)
    slept = []
    L.time.sleep = slept.append
    def busy(times, after=None, doc=None):
        left = [times]
        def f(req, timeout):
            if left[0]:
                left[0] -= 1
                raise urllib.error.HTTPError(req.full_url, 503, 'x', {'Retry-After': after} if after else {}, None)
            return io.BytesIO(json.dumps(doc).encode())
        return f
    good = {'releases': [rel('r', '1999')]}
    ck('503 each time is a failure', run({}, p('a'), err(503))[0], 2)
    ck('...after two more goes', slept, [5, 15])
    slept.clear()
    ck('busy once, then answered', run({}, p('busy'), busy(1, doc=good))[0], 0)
    ck('...5 s later', slept, [5])
    slept.clear()
    run({}, p('b2'), busy(1, '12', good))
    ck('as long as it asks for', slept, [12])
    slept.clear()
    ck('not if that is long', (run({}, p('b3'), busy(1, '600', good))[0], slept), (2, []))
    ck('no other error is asked about again', (run({}, p('b4'), err(500))[0], slept), (2, []))
    ck('no network is a failure', run({}, p('a'), down)[0], 2)
    req, t = seen[0]
    ck('https, with a timeout', (req.full_url.startswith('https://musicbrainz.org/ws/2/discid/' + ID + '?'), t), (True, 10))
    ck('the table is sent', 'toc=1+3+45150+150+15150+30150' in req.full_url, True)
    ck('headers: the program, nothing else', sorted(req.header_items()),
       [('Accept', 'application/json'), ('User-agent', L.AGENT)])
print('RESULT: ' + ('FAIL' if bad else 'PASS'))
sys.exit(1 if bad else 0)
