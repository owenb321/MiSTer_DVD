#!/usr/bin/env python3
"""cd_lookup.py -- ask MusicBrainz what an audio CD is, once, and keep the answer as the
file the player reads: games/DVD/cdinfo/<disc id>.txt (docs/cdda.md "Names on screen").

MiSTer_DVDcss runs it when the OSD's CD Lookup is On and neither that file, the .cue nor the
disc's CD-Text names the tracks. Standard library only: it runs on the MiSTer.

  usage: cd_lookup.py --id <disc id> --toc "<first> <last> <leadout> <offset>..." --out <file>
         cd_lookup.py ... --response <saved.json>        use a saved answer, no network

  exit: 0 written (or already there)   1 not known to MusicBrainz   2 failed

What is sent: the disc ID and the same table of contents it is made from, and a User-Agent
naming this program, as MusicBrainz asks. Nothing about the player or its owner.
The answer's fuzzy matches (another pressing) are taken only when every track's length
agrees. An existing file is never replaced: it may be the user's own correction.
"""
import argparse
import json
import os
import re
import signal
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

URL = 'https://musicbrainz.org/ws/2/discid/'
AGENT = 'MiSTer_DVD/1.0 ( https://github.com/owenb321/MiSTer_DVD )'
TIMEOUT = 10            # seconds, a socket operation
OVERALL = 75            # seconds, everything
WAITS = (5, 15)         # seconds before asking again when the service is busy (503): it says so
WAIT_MAX = 20           # often (seen on the rig). Its Retry-After counts, up to this.
SLACK_MS = 3000         # a fuzzy match's tracks may differ by this much
MAX_BYTES = 4 << 20


def credit(c):
    return ''.join(p.get('name', '') + p.get('joinphrase', '') for p in c or [])


def one_line(s):
    return re.sub(r'\s+', ' ', s or '').strip()


def lengths(toc):
    """Each track's length in ms, from `first last leadout offsets...` (75 sectors a second)."""
    ends = toc[4:] + [toc[2]]
    return [(e - s) * 1000 / 75 for s, e in zip(toc[3:], ends)]


def pick(doc, disc_id, toc):
    """(release, medium): one that lists this very disc, else one whose tracks are as long;
    of several the earliest dated. None if nothing fits."""
    want, best = lengths(toc), None
    for rel in doc.get('releases') or []:
        for m in rel.get('media') or []:
            tr = m.get('tracks') or []
            if len(tr) < len(want):
                continue
            exact = any(d.get('id') == disc_id for d in m.get('discs') or [])
            if not exact and not (len(tr) == len(want) and all(
                    t.get('length') and abs(t['length'] - w) <= SLACK_MS for t, w in zip(tr, want))):
                continue
            key = (not exact, rel.get('date') or '9999', rel.get('id') or '')
            if best is None or key < best[0]:
                best = (key, rel, m)
    return best and best[1:]


def text(rel, m, toc):
    album, artist = one_line(rel.get('title')), one_line(credit(rel.get('artist-credit')))
    if len(rel.get('media') or []) > 1:
        t = one_line(m.get('title'))
        album += f': {t}' if t else f" (disc {m.get('position', '?')})"
    out = ['# From MusicBrainz. Edit it freely: it is never overwritten. Delete it to ask again.',
           f"# https://musicbrainz.org/release/{rel.get('id', '')}",
           f'album={album}', f'artist={artist}']
    for n, t in zip(range(toc[0], toc[1] + 1), m['tracks']):
        out.append(f"{n}.title={one_line(t.get('title') or (t.get('recording') or {}).get('title'))}")
        a = one_line(credit(t.get('artist-credit') or (t.get('recording') or {}).get('artist-credit')))
        if a and a != artist:
            out.append(f'{n}.artist={a}')
    return '\n'.join(out) + '\n'


def fetch(disc_id, toc):
    """The service's answer, or None when it does not know the disc."""
    q = urllib.parse.urlencode({'toc': ' '.join(map(str, toc)), 'cdstubs': 'no', 'fmt': 'json',
                                'inc': 'recordings artist-credits'})
    req = urllib.request.Request(URL + urllib.parse.quote(disc_id, safe='') + '?' + q,
                                 headers={'User-Agent': AGENT, 'Accept': 'application/json'})
    for wait in WAITS + (None,):
        try:
            with urllib.request.urlopen(req, timeout=TIMEOUT) as r:
                return json.loads(r.read(MAX_BYTES).decode('utf-8'))
        except urllib.error.HTTPError as e:
            if e.code == 404:
                return None
            if e.code != 503 or wait is None:
                raise
            after = (e.headers or {}).get('Retry-After') or ''
            if after.isdigit():
                if int(after) > WAIT_MAX:
                    raise
                wait = max(wait, int(after))
            print(f'busy, asking again in {wait} s', flush=True)
            time.sleep(wait)


def save(path, s):
    """Whole or not at all, and never over a file that is there."""
    os.makedirs(os.path.dirname(path) or '.', exist_ok=True)
    tmp = f'{path}.{os.getpid()}.tmp'
    try:
        with open(tmp, 'w', encoding='utf-8') as f:
            f.write(s)
            f.flush()
            os.fsync(f.fileno())
        if not os.path.exists(path):       # exFAT has no hard links to make this atomic
            os.rename(tmp, path)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument('--id', required=True)
    ap.add_argument('--toc', required=True)
    ap.add_argument('--out', required=True)
    ap.add_argument('--response')
    a = ap.parse_args(argv)
    toc = [int(x) for x in a.toc.split()]
    if not re.fullmatch(r'[A-Za-z0-9._]{27}-', a.id) or len(toc) < 4 or len(toc) != 3 + toc[1] - toc[0] + 1:
        print('bad disc id or table')
        return 2
    if os.path.exists(a.out):
        print('already have it')
        return 0
    signal.alarm(OVERALL)                  # a stalled resolver is not covered by TIMEOUT
    try:
        if a.response:
            with open(a.response, encoding='utf-8') as f:
                doc = json.load(f)
        else:
            doc = fetch(a.id, toc)
        got = pick(doc, a.id, toc) if doc else None
        if not got:
            print('MusicBrainz does not know this disc')
            return 1
        save(a.out, text(*got, toc))
    except (OSError, ValueError, KeyError, TypeError, AttributeError) as e:
        print(f'lookup failed: {type(e).__name__}: {e}')
        return 2
    print(f"{got[0].get('title')} ({got[0].get('date')}), release {got[0].get('id')}")
    return 0


if __name__ == '__main__':
    sys.exit(main())
