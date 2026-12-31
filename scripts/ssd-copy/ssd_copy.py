#!/usr/bin/env python3
"""Copy an old laptop's Windows drive (in a USB enclosure) onto the new Ubuntu install.

What to copy and where comes from a plan (copy-plan.json; see copy-plan.example.json). The desktop icon
"Copy from old drive" (ssd-copy) finds the old drive, mounts it read-only and runs this with the plan it
finds there, in .../Downloads/claude_work/ssd_copy/copy-plan.json.

Plain rsync does the copying. This script only:
  1. lists the source (read-only) so the dashboard knows the sizes of each folder,
  2. runs rsync, one run per part, and reads rsync's own output for the dashboard
     (current file, bytes, percent, speed, time left, hard links),
  3. afterwards, a separate CHECK (read-only) that only reports, never changes, copies or deletes anything.
     Default: quick, every file is on the new disk with the same size, nothing read (rsync already checksums
     each file in transit). --check: the full check, reads both sides and compares SHA-256 (hours).
Neither step ever writes to the source. rsync is run without any delete or remove option.

  Real copy (Ubuntu):   python3 ssd_copy.py --src-root /mnt/oldc
  Check only, again:    python3 ssd_copy.py --src-root /mnt/oldc --check-only
  Rehearsal (Windows or Linux, writes nothing): python3 ssd_copy.py --rehearse
      = list the source and look at each file's size and date, no rsync, nothing read (--read-all: read + hash too).
  Dashboard: opens in its own window; address http://127.0.0.1:8800/ (--listen 0.0.0.0 for the home Wi-Fi).

rsync flags: -rltH --partial --no-inc-recursive --info=progress2,name1 --outbuf=L
  -r folders, -l symlinks as links, -t keep file times, -H keep hard links (that is why all of claude_work is
  ONE rsync run: library_pdfs shares files with books and medical_literature). Permissions from NTFS are
  meaningless, so --chmod sets normal ones (private ones for ~/.claude and .ssh). Rerunning resumes.
Python 3.8+ standard library only.
"""
import argparse, collections, fnmatch, hashlib, http.server, json, os, re, shlex, shutil, subprocess, sys
import threading, time, queue
from pathlib import Path

HERE = Path(__file__).resolve().parent
CHUNK = 8 << 20
BIG = 64 << 20
IS_WIN = os.name == 'nt'

LOCK = threading.Lock()
LOG = collections.deque(maxlen=600)       # (seq, time, kind, text)
SEQ = [0]
ERRS = []
S = {'mode': '', 'phase': 'starting', 'started': time.time(), 'finished': None, 'src_root': '', 'dst': '',
     'bytes_total': 0, 'bytes_done': 0, 'files_total': 0, 'files_done': 0, 'links': 0, 'errors': 0,
     'skipped': 0, 'verify_total': 0, 'verify_done': 0, 'verify_bad': 0, 'rate': 0.0, 'eta': None,
     'jobs': [], 'streams': {}, 'note': '', 'rsync_line': ''}
RATE = collections.deque(maxlen=30)
MULT = [1]
STOP = threading.Event()


def log(kind, text):
    with LOCK:
        SEQ[0] += 1
        LOG.append((SEQ[0], time.strftime('%H:%M:%S'), kind, text))
        if kind == 'err' and len(ERRS) < 10000: ERRS.append(text)   # the report keeps every problem (LOG only the last 600)
    if kind in ('err', 'phase', 'warn'):
        print(f'[{kind}] {text}', flush=True)


def human(n):
    for u in ('B', 'KB', 'MB', 'GB', 'TB'):
        if abs(n) < 1000 or u == 'TB':
            return f'{n} B' if u == 'B' else f'{n:.1f} {u}'
        n /= 1000


# ---------------------------------------------------------------- plan
def load_plan(path, src_root, dst_cw, dst_old, groups, only):
    plan = json.loads(Path(path).read_text(encoding='utf-8'))
    v = dict(plan.get('vars', {})); v['SRC_ROOT'] = src_root
    if dst_cw: v['DST_CW'] = dst_cw
    if dst_old: v['DST_OLD'] = dst_old
    def sub(s):
        for _ in range(5):
            for k, val in v.items(): s = s.replace('${' + k + '}', val)
        return os.path.normpath(os.path.expanduser(s))
    jobs = []
    for j in plan['jobs']:
        if groups and j.get('group', 'must') not in groups: continue
        if only and j['id'] not in only: continue
        jobs.append({'id': j['id'], 'title': j.get('title', j['id']), 'group': j.get('group', 'must'),
                     'src': sub(j['src']), 'dst': sub(j['dst']), 'exclude': j.get('exclude', []),
                     'include': j.get('include', []), 'private': bool(j.get('private')),
                     'parts': j.get('parts', []), 'missing': False, 'files': [], 'status': 'waiting'})
    return jobs, sub(plan.get('log_dir', '${DST_CW}/_ssd_copy_logs'))


def part(jobs, j, title, key):
    p = {'id': f"{j['id']}/{key}" if key else j['id'], 'title': title, 'group': j['group'], 'job': j['id'],
         'bytes_total': 0, 'files_total': 0, 'bytes_done': 0, 'files_done': 0, 'links': 0, 'errors': 0,
         'skipped': 0, 'verify_done': 0, 'verify_bad': 0, 'status': 'waiting', 'missing': False}
    S['jobs'].append(p); return p


# ---------------------------------------------------------------- 1. list the source (read-only)
def scan(jobs):
    seen = {}
    n = 0
    sys.setrecursionlimit(10000)
    for j in jobs:
        if not os.path.isdir(j['src']):
            j['missing'] = True; j['status'] = 'missing'
            log('warn', f"{j['id']}: source not found: {j['src']}"); continue
        named = {k: part(jobs, j, t, k) for k, t in j['parts']}
        rest = part(jobs, j, (j['title'] + ' (other)') if named else j['title'], '' if not named else '_rest')
        j['partmap'] = named; j['rest'] = rest; j['index'] = {}
        def walk(reld):                       # same order as rsync's sorted file list (dirs inline, by name)
            nonlocal n
            if STOP.is_set(): return
            d = os.path.join(j['src'], *reld.split('/')) if reld else j['src']
            try: ents = sorted(os.scandir(d), key=lambda e: e.name.encode('utf-8', 'surrogateescape'))
            except OSError as e:
                log('err', f'list {d}: {e}'); rest['errors'] += 1; return
            for e in ents:
                rel = f'{reld}/{e.name}' if reld else e.name
                if any(fnmatch.fnmatch(rel, p) for p in j['exclude']): continue
                if not reld and j['include'] and not any(fnmatch.fnmatch(e.name, p) for p in j['include']): continue
                try: st = os.stat(e.path, follow_symlinks=False)
                except OSError as ex:
                    log('err', f'stat {e.path}: {ex}'); rest['errors'] += 1; continue
                if e.is_symlink() or getattr(st, 'st_file_attributes', 0) & 0x400: continue
                if e.is_dir(follow_symlinks=False): walk(rel); continue
                if not e.is_file(follow_symlinks=False): continue
                p = named.get(rel.split('/')[0], rest)
                link_of = None
                if st.st_nlink > 1 and st.st_ino:
                    key = (st.st_dev, st.st_ino)
                    if key in seen and seen[key][0] is j: link_of = seen[key][1]
                    else: seen[key] = (j, rel)
                f = {'job': j, 'part': p, 'rel': rel, 'src': e.path, 'dst': os.path.join(j['dst'], *rel.split('/')),
                     'size': st.st_size, 'mtime': st.st_mtime_ns, 'link_of': link_of}
                j['files'].append(f); j['index'][rel] = f
                if not link_of:
                    p['bytes_total'] += st.st_size; p['files_total'] += 1
                    S['bytes_total'] += st.st_size; S['files_total'] += 1
                n += 1
                if n % 5000 == 0: S['note'] = f'listing: {n:,} files, {human(S["bytes_total"])}'
        walk('')
        log('scan', f"{j['id']}: {len(j['files']):,} files, {human(sum(f['size'] for f in j['files'] if not f['link_of']))}")
    S['note'] = ''


# ---------------------------------------------------------------- 2. rsync, read its output
PROG = re.compile(r'^\s*([\d,.]+)([KMGT]?)\s+(\d+)%\s+(\S+/s)\s+(\d+:\d\d:\d\d)')


def rsync_cmd(args, j):
    cmd = shlex.split(args.rsync) + (['-c'] if args.checksum else []) + ['-rltH', '--partial', '--no-inc-recursive', '--info=progress2,name1',
                                     '--outbuf=L', '--chmod=' + ('D700,F600' if j['private'] else 'D755,F644')]
    for p in j['exclude']: cmd.append(f'--exclude=/{p}')
    if j['include']:
        for p in j['include']: cmd += [f'--include=/{p}', f'--include=/{p}/***']
        cmd.append('--exclude=/*')
    return cmd + [j['src'].rstrip('/\\') + '/', j['dst'].rstrip('/\\') + '/']


def run_rsync(args, j, base):
    os.makedirs(j['dst'], exist_ok=True)
    cmd = rsync_cmd(args, j)
    log('phase', f"{j['id']}: " + ' '.join(shlex.quote(c) for c in cmd))
    for p in [j['rest']] + list(j['partmap'].values()):
        if p['files_total']: p['status'] = 'copying'
    jt = sum(f['size'] for f in j['files'] if not f['link_of'])
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    errs = []
    def read_err():
        for raw in proc.stderr:
            t = raw.decode('utf-8', 'replace').rstrip()
            if t: errs.append(t); log('err', f"rsync: {t}")
    threading.Thread(target=read_err, daemon=True).start()
    cur = [None]; named_bytes = [0]; prog_bytes = [0]
    def finish(f):
        if f['link_of']: return
        with LOCK:
            f['part']['bytes_done'] += f['size']; f['part']['files_done'] += 1; S['files_done'] += 1
            named_bytes[0] += f['size']
    buf = b''
    while True:
        ch = proc.stdout.read1(65536) if hasattr(proc.stdout, 'read1') else proc.stdout.read(4096)
        if not ch: break
        buf += ch
        *pieces, buf = re.split(rb'[\r\n]', buf)
        for raw in pieces:
            t = raw.decode('utf-8', 'replace')
            if not t.strip(): continue
            m = PROG.match(t)
            if m:
                num = float(m.group(1).replace(',', '')) * {'': 1, 'K': 1e3, 'M': 1e6, 'G': 1e9, 'T': 1e12}[m.group(2)]
                prog_bytes[0] = num
                with LOCK:
                    S['rsync_line'] = t.strip()
                    S['bytes_done'] = base + min(jt, max(num, named_bytes[0]))
                continue
            if t.endswith('/') : continue                      # a folder line
            if ' => ' in t:                                     # hard link made by rsync -H
                rel = t.split(' => ')[0]
                f = j['index'].get(rel)
                with LOCK:
                    S['links'] += 1
                    if f: f['part']['links'] += 1
                log('link', f"{j['id']}/{rel}  (hard link)"); continue
            f = j['index'].get(t)
            if cur[0]: finish(cur[0])
            cur[0] = f
            if f:
                S['streams'] = {'rsync': {'file': f"{j['id']}/{t}", 'size': f['size'], 'done': 0, 'job': j['id']}}
                log('copy', f"{j['id']}/{t}  {human(f['size'])}")
            else:
                log('copy', f"{j['id']}/{t}")
    rc = proc.wait()
    if cur[0]: finish(cur[0])
    S['streams'] = {}
    ok = rc == 0
    for p in [j['rest']] + list(j['partmap'].values()):
        with LOCK:
            # files rsync didn't list were already up to date (a rerun): count them as done
            S['files_done'] += max(0, p['files_total'] - p['files_done'])
            p['skipped'] += max(0, p['files_total'] - p['files_done'])
            p['files_done'] = p['files_total']; p['bytes_done'] = p['bytes_total']
            if not ok: p['errors'] += 1
            p['status'] = 'copied' if ok else 'problems'
    with LOCK:
        S['bytes_done'] = base + jt
        if not ok: S['errors'] += 1
    log('phase' if ok else 'err', f"{j['id']}: rsync exit {rc}" + ('' if ok else ' (see the lines marked !! above)'))
    return ok


# ---------------------------------------------------------------- 3. check (read-only, both sides)
def sha(path, stream):
    h = hashlib.sha256()
    with open(path, 'rb') as r:
        while True:
            if STOP.is_set(): raise RuntimeError('stopped')
            b = r.read(CHUNK)
            if not b: break
            h.update(b)
            if stream is not None:
                stream['done'] += len(b)
                with LOCK: S['verify_done'] += len(b) if stream.get('count') else 0
    return h.hexdigest()


def check_worker(q, args, results, wname):
    while not STOP.is_set():
        try: f = q.get_nowait()
        except queue.Empty: break
        p = f['part']
        if p['status'] in ('waiting', 'copied'): p['status'] = 'checking' if not args.rehearse else 'reading'
        problem = None; a = b = None
        try:
            if f['link_of']:
                prim = f['job']['index'][f['link_of']]
                if not args.rehearse:
                    if not os.path.exists(f['dst']): problem = 'missing on the new disk'
                    elif not os.path.samefile(f['dst'], prim['dst']): problem = 'not a hard link on the new disk'
                with LOCK: S['links'] += 1 if args.rehearse else 0
            else:
                st = S['streams'][wname] = {'file': f"{f['job']['id']}/{f['rel']}", 'size': f['size'] * MULT[0],
                                            'done': 0, 'job': f['job']['id'], 'count': True}
                if not args.full:
                    # quick (Beast, Dec 31): nothing is read. Rehearsal: the source's size + date against the listing;
                    # after a copy: each file is on the new disk with the same size (rsync already checksummed it in transit)
                    with LOCK: S['verify_done'] += f['size']   # (sha() counts this as it reads)
                    if args.rehearse:
                        sst = os.stat(f['src'])
                        if sst.st_size != f['size'] or sst.st_mtime_ns != f['mtime']: problem = 'changed since the listing'
                    elif not os.path.exists(f['dst']): problem = 'missing on the new disk'
                    elif os.stat(f['dst']).st_size != f['size']: problem = 'DIFFERENT size on the new disk'
                else: a = sha(f['src'], st)
                if args.full and not args.rehearse:
                    if not os.path.exists(f['dst']): problem = 'missing on the new disk'
                    else:
                        b = sha(f['dst'], st)
                        if a != b: problem = 'DIFFERENT content'
        except Exception as e:
            problem = f'could not read: {e}'
        S['streams'].pop(wname, None)
        with LOCK:
            if not f['link_of']:
                p['verify_done'] += f['size']; p['files_done'] += 1 if args.rehearse else 0
                S['files_done'] += 1 if args.rehearse else 0
                if args.rehearse or args.check_only: p['bytes_done'] += f['size']; S['bytes_done'] += f['size']
            if problem:
                p['verify_bad'] += 1; S['verify_bad'] += 1
        results.append((f, a, problem))
        if problem: log('err', f"check {f['job']['id']}/{f['rel']}: {problem}")
        else: log('copy' if args.rehearse else 'check', f"{f['job']['id']}/{f['rel']}  {human(f['size'])}" +
                  (('  read OK -> NUL' if args.full else '  size + date OK (not read)') if args.rehearse else
                   ('  same SHA-256' if args.full else '  there, same size')))
        if args.limit_gb and S['verify_done'] >= args.limit_gb * 1e9 * MULT[0]:
            log('warn', f'--limit-gb {args.limit_gb} reached: stopping'); STOP.set()


def run_check(args, jobs):
    files = [f for j in jobs for f in j['files']]
    MULT[0] = 2 if args.full and not args.rehearse else 1   # the full check reads both sides
    S['verify_total'] = sum(f['size'] for f in files if not f['link_of']) * MULT[0]
    q = queue.Queue(); results = []
    big = [f for f in files if f['size'] >= BIG]; small = [f for f in files if f['size'] < BIG]
    qb, qs = queue.Queue(), queue.Queue()
    for f in big: qb.put(f)
    for f in small: qs.put(f)
    ts = [threading.Thread(target=check_worker, args=(qb, args, results, 'big-1'), daemon=True)]
    ts += [threading.Thread(target=check_worker, args=(qs, args, results, f'small-{i+1}'), daemon=True) for i in range(args.workers)]
    for t in ts: t.start()
    try:
        while any(t.is_alive() for t in ts): time.sleep(0.5)
    except KeyboardInterrupt:
        STOP.set(); [t.join() for t in ts]
    for p in S['jobs']:
        if p['status'] in ('checking', 'reading', 'copied'):
            p['status'] = 'problems' if p['verify_bad'] else ('stopped' if STOP.is_set() else 'done')
    return results


# ---------------------------------------------------------------- dashboard server + window
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass

    def send(self, code, body, ctype):
        self.send_response(code); self.send_header('Content-Type', ctype)
        self.send_header('Cache-Control', 'no-store'); self.send_header('Content-Length', str(len(body)))
        self.end_headers(); self.wfile.write(body)

    def do_GET(self):
        if self.path in ('/', '/index.html'):
            return self.send(200, (HERE / 'dashboard.html').read_bytes(), 'text/html; charset=utf-8')
        if self.path.startswith('/state'):
            try: after = int(self.path.split('after=')[1].split('&')[0])
            except (IndexError, ValueError): after = 0
            with LOCK:
                d = {k: v for k, v in S.items() if k not in ('jobs', 'streams')}
                d['streams'] = list(S['streams'].items())
                d['jobs'] = [dict(p) for p in S['jobs']]
                d['log'] = [l for l in LOG if l[0] > after][-300:]
                d['now'] = time.time()
            return self.send(200, json.dumps(d).encode(), 'application/json')
        self.send(404, b'not found', 'text/plain')


def ticker():
    last = 0
    while True:
        now = time.time()
        with LOCK:
            done = S['bytes_done'] + (S['verify_done'] if S['phase'] == 'checking' else 0)
            RATE.append((now, done))
            if len(RATE) > 2 and RATE[-1][0] > RATE[0][0]:
                S['rate'] = max(0.0, (RATE[-1][1] - RATE[0][1]) / (RATE[-1][0] - RATE[0][0]))
            left = (S['bytes_total'] - S['bytes_done']) if S['phase'] in ('copying', 'reading') else (S['verify_total'] - S['verify_done'])
            S['eta'] = left / S['rate'] if S['rate'] > 1e5 and S['phase'] not in ('done', 'stopped') else None
        if now - last > 10 and S['phase'] in ('copying', 'reading', 'checking'):
            last = now
            print(f"{S['phase']}: {human(S['bytes_done'])} / {human(S['bytes_total'])}  check {human(S['verify_done'])}"
                  f"  {human(S['rate'])}/s  problems {S['errors'] + S['verify_bad']}", flush=True)
        time.sleep(1)


def open_window(url):
    cands = ([r'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe',
              r'C:\Program Files\Microsoft\Edge\Application\msedge.exe'] if IS_WIN else
             ['chromium', 'chromium-browser', 'google-chrome', 'microsoft-edge', 'brave-browser'])
    for c in cands:
        exe = c if os.path.isabs(c) and os.path.exists(c) else shutil.which(c)
        if exe:
            try:
                subprocess.Popen([exe, f'--app={url}', '--start-maximized', '--new-window'],
                                 stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                log('phase', f'dashboard window opened ({os.path.basename(exe)})'); return
            except OSError: pass
    try:
        ff = shutil.which('firefox')
        if ff: subprocess.Popen([ff, '--new-window', url], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        elif not IS_WIN: subprocess.Popen(['xdg-open', url], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        else: os.startfile(url)
        log('phase', 'dashboard opened in the browser')
    except OSError as e:
        log('warn', f'could not open a window ({e}); open {url} by hand')


def mount_opts(path):
    best, opts = '', ''
    try:
        for line in open('/proc/self/mountinfo'):
            p = line.split(); mp = p[4].replace('\\040', ' ')
            if (path == mp or path.startswith(mp.rstrip('/') + '/')) and len(mp) > len(best):
                best, opts = mp, p[5]
    except OSError: pass
    return best, opts.split(',')


# ---------------------------------------------------------------- main
def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--plan', default=str(HERE / 'copy-plan.json'))
    ap.add_argument('--src-root', help='where the old Windows C: is mounted (Windows rehearsal: C:\\)')
    ap.add_argument('--dst-cw', help='where the super folder goes (default from the plan: ~/claude_work)')
    ap.add_argument('--dst-old', help='where the optional extras go (default from the plan)')
    ap.add_argument('--groups', default='must', help='must (default), optional, or must,optional')
    ap.add_argument('--only', help='comma list of job ids from the plan')
    ap.add_argument('--rehearse', action='store_true', help='no rsync, writes nothing: list the source and look at every file (size + date)')
    ap.add_argument('--read-all', action='store_true', help='with --rehearse: also read and hash every source file (slow)')
    ap.add_argument('--check-only', action='store_true', help='skip rsync, just check the copy again (read-only)')
    ap.add_argument('--check', action='store_true', help='full check after the copy: read both sides and compare SHA-256 '
                    '(hours; the default check only looks that every file is there with the same size)')
    ap.add_argument('--no-check', action='store_true', help='no check at all after rsync')
    ap.add_argument('--rsync', default='rsync', help='rsync command (for tests)')
    ap.add_argument('--checksum', action='store_true', help='rsync -c: compare by content, not size+time (slower; use after a check found problems)')
    ap.add_argument('--workers', type=int, default=4, help='parallel readers for small files in the check')
    ap.add_argument('--limit-gb', type=float, default=0)
    ap.add_argument('--listen', default='127.0.0.1'); ap.add_argument('--port', type=int, default=8800)
    ap.add_argument('--no-window', action='store_true'); ap.add_argument('--yes', action='store_true')
    ap.add_argument('--allow-rw-source', action='store_true')
    ap.add_argument('--report', help='write the final summary as JSON here')
    ap.add_argument('--exit-when-done', action='store_true')
    args = ap.parse_args()
    if not args.src_root:
        if IS_WIN: args.src_root = 'C:\\'
        else: ap.error('--src-root is required on Linux (where the old drive is mounted read-only)')
    args.src_root = os.path.normpath(args.src_root)
    args.full = args.read_all if args.rehearse else args.check
    jobs, logdir = load_plan(args.plan, args.src_root, args.dst_cw, args.dst_old,
                             set(args.groups.split(',')), set(args.only.split(',')) if args.only else None)
    S['mode'] = ('TEST (rehearsal, writes nothing' + (')' if args.read_all else ': size + date only, nothing read)')) if args.rehearse else ('CHECK' if args.check_only else 'COPY')
    S['src_root'] = args.src_root
    S['dst'] = '(nothing: rehearsal)' if args.rehearse else os.path.dirname(logdir)

    if not args.rehearse:
        for j in jobs:
            for d in (j['dst'],):
                if os.path.commonpath([os.path.abspath(j['src']), os.path.abspath(d)]) in (os.path.abspath(j['src']),):
                    sys.exit(f'REFUSING: destination {d} is inside the source {j["src"]}')
        if not IS_WIN:
            mp, opts = mount_opts(os.path.realpath(args.src_root))
            if 'ro' not in opts and not args.allow_rw_source:
                sys.exit('REFUSING: mount the old drive read-only first, e.g.\n'
                         '  sudo mkdir -p /mnt/oldc && sudo mount -t ntfs3 -o ro /dev/sdX3 /mnt/oldc')
        if not args.check_only and not shutil.which(shlex.split(args.rsync)[0]):
            sys.exit('rsync not found: sudo apt install rsync')

    srv = http.server.ThreadingHTTPServer((args.listen, args.port), H)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    threading.Thread(target=ticker, daemon=True).start()
    log('phase', f'dashboard: http://{args.listen}:{args.port}/')
    if not args.no_window: open_window(f'http://127.0.0.1:{args.port}/')

    S['phase'] = 'listing'; log('phase', 'listing the source (read-only)')
    scan(jobs)
    log('phase', f"{S['files_total']:,} files, {human(S['bytes_total'])}")

    if not args.rehearse and not args.check_only:
        need = S['bytes_total']
        p = jobs[0]['dst'] if jobs else os.path.expanduser('~')
        while not os.path.exists(p): p = os.path.dirname(p)
        free = shutil.disk_usage(p).free
        log('phase', f'free on the new disk: {human(free)}; this copy needs {human(need)}')
        if free < need * 1.02: sys.exit('Not enough free space: use --groups must, or --only.')
        if not args.yes:
            print(f'\nAbout to rsync {human(need)} in {len(jobs)} parts. The source is only read. Type yes: ', end='')
            if input().strip().lower() != 'yes': sys.exit('cancelled')
        os.makedirs(logdir, exist_ok=True)
        S['phase'] = 'copying'; base = 0
        for j in jobs:
            if j['missing'] or STOP.is_set(): continue
            try: run_rsync(args, j, base)
            except KeyboardInterrupt:
                log('warn', 'Ctrl+C: rsync stopped; run the same command again to resume'); STOP.set()
            base += sum(f['size'] for f in j['files'] if not f['link_of'])

    results = []
    if not args.no_check and not STOP.is_set():
        S['phase'] = 'reading' if args.rehearse else 'checking'
        log('phase', ('reading every source file to NUL (rehearsal)' if args.read_all else
                      'looking at every source file: size + date, nothing read (rehearsal)') if args.rehearse else
            ('checking: reading both sides and comparing SHA-256 (read-only)' if args.full else
             'checking: every file on the new disk, same size (quick, nothing read)'))
        results = run_check(args, jobs)
        if not args.rehearse:
            stamp = time.strftime('%Y%m%d-%H%M%S')
            with open(os.path.join(logdir, f'check-{stamp}.txt'), 'w', encoding='utf-8') as o:
                bad = [r for r in results if r[2]]
                o.write(f'{len(results)} files checked, {len(bad)} problems\n')
                for f, a, prob in bad: o.write(f"{prob}\t{f['job']['id']}/{f['rel']}\n")
            if args.full:
                with open(os.path.join(logdir, f'SHA256SUMS-{stamp}.txt'), 'w', encoding='utf-8') as o:
                    for f, a, prob in results:
                        if a: o.write(f"{a}  {f['job']['id']}/{f['rel']}\n")

    for p in S['jobs']:
        if p['status'] in ('waiting', 'copied', 'copying'):
            p['status'] = 'stopped' if STOP.is_set() else ('problems' if p['errors'] or p['verify_bad'] else 'done')
    S['phase'] = 'stopped' if STOP.is_set() else 'done'; S['finished'] = time.time()
    summary = {k: S[k] for k in ('mode', 'phase', 'bytes_total', 'bytes_done', 'files_total', 'files_done', 'links',
                                 'errors', 'verify_total', 'verify_done', 'verify_bad')}
    summary['elapsed_s'] = round(S['finished'] - S['started'])
    log('phase', f'FINISHED: {json.dumps(summary)}')
    if args.report:
        with open(args.report, 'w', encoding='utf-8') as o:
            json.dump({**summary, 'parts': [{k: p[k] for k in ('id', 'files_total', 'bytes_total', 'links', 'errors',
                       'verify_bad', 'status')} for p in S['jobs']],
                       'problems': ERRS}, o, indent=1)
    if args.exit_when_done: return 130 if STOP.is_set() else (3 if S['errors'] or S['verify_bad'] else 0)
    print('Done. The dashboard stays up; Ctrl+C to quit.')
    try:
        while True: time.sleep(3600)
    except KeyboardInterrupt: pass
    return 130 if STOP.is_set() else (3 if S['errors'] or S['verify_bad'] else 0)


if __name__ == '__main__':
    try: sys.exit(main())
    except KeyboardInterrupt: sys.exit(130)   # Ctrl+C before the copy started: nothing was written
