"""Wirehelm Linux flight recorder. User service and one-shot SSH queries."""
import json
import os
from pathlib import Path
import re
import shutil
import signal
import sqlite3
import subprocess
import sys
import time

ROOT = Path.home() / '.local/state/wirehelm/recorder'
UNIT = 'wirehelm-recorder.service'
VERSION = 3
DEFAULT = dict(interval=30, days=7, ram=90, disk=90, temperature=90)
LIMITS = dict(interval=(10, 300), days=(1, 30), ram=(50, 100),
              disk=(50, 100), temperature=(50, 110))
PATTERNS = {
    'Out of memory event': r'out of memory: killed process|oom-kill:|killed .* due to memory pressure',
    'GPU driver error': r'NVRM: Xid|amdgpu.*(timeout|GPU reset)',
    'Storage error': r'BTRFS (error|critical)|I/O error, dev|nvme.*timeout',
    'Hardware error': r'Hardware Error|Machine check events logged',
    'Service failure': r'\.service: Failed with result',
    'Network link down': r'link is down|lost carrier',
}


def run(*args, timeout=4):
    result = subprocess.run(args, capture_output=True, text=True, errors='replace',
                            timeout=timeout, env={**os.environ, 'LC_ALL': 'C'},
                            check=True)
    return result.stdout.strip()


def optional(*args):
    try:
        return run(*args)
    except (OSError, subprocess.SubprocessError):
        return None


def read(path):
    try:
        return Path(path).read_text(errors='replace').strip()
    except OSError:
        return ''


def database():
    ROOT.mkdir(mode=0o700, parents=True, exist_ok=True)
    db = sqlite3.connect(ROOT / 'history.db', timeout=3)
    if db.execute('pragma user_version').fetchone()[0] > VERSION:
        raise ValueError('Update the recorder before opening this database.')
    db.execute('pragma journal_mode=WAL')
    db.execute('pragma wal_autocheckpoint=128')
    db.execute('pragma max_page_count=%d' % (245 * 1024**2 // db.execute('pragma page_size').fetchone()[0]))
    if db.execute('pragma user_version').fetchone()[0] == VERSION:
        return db
    db.executescript("""
        create table if not exists samples(t integer primary key, data text);
        create table if not exists events(t integer, label text, unique(t,label));
        create table if not exists settings(id integer primary key, data text);
        create table if not exists metrics(t integer primary key, cpu real, ram real, gpu real);
    """)
    if db.execute('pragma user_version').fetchone()[0] < 2:
        with db:
            db.execute("""insert or ignore into metrics select t,json_extract(data,'$.cpu'),
                       json_extract(data,'$.ram'),json_extract(data,'$.gpu[0]') from samples""")
            db.execute('pragma user_version=2')
    db.executescript("""
        create table if not exists workflows(id integer primary key autoincrement,
            revision integer default 1, data text, last integer);
        create table if not exists runs(id integer primary key autoincrement, data text);
        pragma user_version=3;
    """)
    return db


def config(db):
    row = db.execute('select data from settings where id=1').fetchone()
    return DEFAULT | (json.loads(row[0]) if row else {})


def configure(db, values):
    if set(values) != set(LIMITS) or any(type(values[k]) is not int or not lo <= values[k] <= hi
                                         for k, (lo, hi) in LIMITS.items()):
        raise ValueError('Invalid recorder settings.')
    with db:
        db.execute('insert or replace into settings values(1,?)', (json.dumps(values),))


def processes(previous, now):
    ticks = os.sysconf('SC_CLK_TCK')
    pages = os.sysconf('SC_PAGE_SIZE') / 1048576
    rows, current = [], {}
    for p in Path('/proc').iterdir():
        if not p.name.isdigit():
            continue
        try:
            raw = (p / 'stat').read_text(errors='replace')
            name, fields = raw.rsplit(')', 1)
            fields = fields.split()
            key = (int(p.name), int(fields[19]))
            cpu = int(fields[11]) + int(fields[12])
            current[key] = (cpu, now)
            old = previous.get(key)
            rows.append(dict(pid=key[0], start=key[1], name=name.split('(', 1)[1][:32],
                             mib=round(int(fields[21]) * pages, 1),
                             cpu=round(100 * (cpu-old[0]) / ticks / (now-old[1]), 1)
                             if old and now > old[1] else None))
        except (OSError, IndexError, ValueError):
            continue
    return current, rows


def terminate(pid, start):
    if type(pid) is not int or pid <= 1 or type(start) is not int or not hasattr(os, 'pidfd_open'):
        raise ValueError('Safe process termination unavailable.')
    fd = os.pidfd_open(pid)
    try:
        p = Path('/proc') / str(pid)
        if p.stat().st_uid != os.getuid() or int(read(p/'stat').rsplit(')', 1)[1].split()[19]) != start:
            raise ValueError('Process changed or belongs to another account.')
        signal.pidfd_send_signal(fd, signal.SIGTERM)
    finally:
        os.close(fd)


def graphics():
    if Path('/dev/nvidiactl').exists():
        line = optional('nvidia-smi', '--query-gpu=utilization.gpu,temperature.gpu,memory.used,memory.total',
                        '--format=csv,noheader,nounits')
        if line:
            try:
                return [round(float(value)) for value in line.splitlines()[0].split(',')]
            except ValueError:
                pass
        return None
    for gpu in Path('/sys/class/drm').glob('card*/device'):
        try:
            temp = next(gpu.glob('hwmon/*/temp1_input'), None)
            return [int(read(gpu/'gpu_busy_percent')), int(read(temp))//1000 if temp else None,
                    int(read(gpu/'mem_info_vram_used'))//1048576,
                    int(read(gpu/'mem_info_vram_total'))//1048576]
        except ValueError:
            continue
    return None


def snapshot(old, previous):
    now = time.monotonic()
    cpus = list(map(int, read('/proc/stat').splitlines()[0].split()[1:9]))
    total, idle = sum(cpus), sum(cpus[3:5])
    delta = total - old.get('total', total)
    memory = {a.rstrip(':'): int(b)//1024 for a,b,*_ in
              (line.split() for line in read('/proc/meminfo').splitlines())}
    disk = shutil.disk_usage('/')
    temp = []
    for path in Path('/sys/class/hwmon').glob('*/name'):
        if read(path) in ('coretemp', 'k10temp', 'cpu_thermal', 'zenpower'):
            temp.extend(int(v)//1000 for f in path.parent.glob('temp*_input') if (v:=read(f)).isdigit())
    if not temp:
        temp.extend(int(v)//1000 for f in Path('/sys/class/thermal').glob('thermal_zone*/temp')
                    if 'cpu' in read(f.parent/'type') and (v:=read(f)).isdigit())
    errors = [int(line.split()[1]) for f in Path('/sys/fs/btrfs').glob('*/devinfo/*/error_stats')
              for line in read(f).splitlines()]
    previous, rows = processes(previous, now)
    top = lambda key: sorted(rows, key=lambda r: r[key] or 0, reverse=True)[:3]
    return dict(t=int(time.time()), boot=read('/proc/sys/kernel/random/boot_id'),
                uptime=int(float(read('/proc/uptime').split()[0])), total=total, idle=idle,
                cpu=round(100*(1-(idle-old['idle'])/delta), 1) if delta > 0 else None,
                ram=round(100*(1-memory['MemAvailable']/memory['MemTotal']), 1),
                available=memory['MemAvailable'], memory=memory['MemTotal'],
                swap=memory['SwapTotal']-memory['SwapFree'], swapTotal=memory['SwapTotal'],
                disk=round(100*disk.used/disk.total, 1), free=round(disk.free/1024**3, 1),
                temperature=max(temp, default=None), gpu=graphics(), errors=sum(errors) if errors else None,
                topRam=top('mib'), topCpu=top('cpu') if delta else []), previous


def journal(since, until):
    if until <= since:
        return []
    data = optional('journalctl', '-q', '--no-pager', '-o', 'json', '--output-fields=MESSAGE,_COMM',
                    '--since=@%d' % since, '--until=@%d' % until, '-n', '100',
                    '--grep=(?i)' + '|'.join(PATTERNS.values()), '_TRANSPORT=kernel', '+', '_COMM=systemd',
                    '+', '_COMM=systemd-oomd')
    if data is None:
        return [(until, 'Journal unavailable')]
    events = []
    for line in data.splitlines():
        item = json.loads(line)
        for label, pattern in PATTERNS.items():
            if re.search(pattern, str(item.get('MESSAGE')), re.I):
                events.append((int(item['__REALTIME_TIMESTAMP'])//1000000, label))
                break
    return events


def record(db, sample, old, cfg, events):
    t = sample['t']
    if old and sample['boot'] != old['boot']:
        events.append((t, 'New boot detected'))
    elif old and t-old['t'] > 2*cfg['interval']+10:
        events.append((t, 'Recording gap'))
    if old.get('errors') is not None and (sample['errors'] or 0) > old['errors']:
        events.append((t, 'Btrfs error counter increased'))
    for key, label in [('ram','Memory'), ('disk','Disk'), ('temperature','CPU temperature')]:
        if (sample[key] or 0) >= cfg[key] and (old.get(key) or 0) < cfg[key]:
            events.append((t, label + ' threshold reached'))
    with db:
        db.execute('insert or replace into samples values(?,?)', (t, json.dumps(sample, separators=(',',':'))))
        db.execute('insert or replace into metrics values(?,?,?,?)',
                   (t, sample['cpu'], sample['ram'], sample['gpu'][0] if sample['gpu'] else None))
        db.executemany('insert or ignore into events values(?,?)', events)
        cutoff = t - cfg['days']*86400
        db.execute('delete from samples where t<?', (cutoff,))
        db.execute('delete from metrics where t<?', (cutoff,))
        db.execute('delete from events where t<?', (cutoff,))
        if t//3600 != old.get('t', 0)//3600:
            db.execute('delete from events where t < (select t from events order by t desc limit 1 offset 4999)')
        pages = db.execute('pragma page_count').fetchone()[0] - db.execute('pragma freelist_count').fetchone()[0]
        if pages * db.execute('pragma page_size').fetchone()[0] > 230 * 1024**2:
            db.execute('delete from samples where t in (select t from samples order by t limit 5000)')
            db.execute('delete from metrics where t < (select min(t) from samples)')


def latest(db):
    row = db.execute('select data from samples order by t desc limit 1').fetchone()
    return json.loads(row[0]) if row else {}


# Actions are fixed operations. Only observations that are safe to repeat can retry.
ACTIONS = {
    'summary': 'Record system health',
    'services': 'Check SSH and Ollama in parallel',
    'processes': 'Record top memory users',
    'notify': 'Notify on the Linux desktop',
}
TRIGGERS = {
    'manual': 'Manual only',
    'hourly': 'Hourly',
    'daily': 'Every 24 hours',
    'Memory threshold reached': 'Memory threshold reached',
    'CPU temperature threshold reached': 'CPU temperature threshold reached',
    'Disk threshold reached': 'Disk threshold reached',
    'Out of memory event': 'Out of memory event',
    'GPU driver error': 'GPU driver error',
    'Btrfs error counter increased': 'Btrfs error counter increased',
    'New boot detected': 'New boot detected',
}
CONDITIONS = {'always': 'Always', 'pressure': 'RAM at or above threshold',
              'healthy': 'RAM below threshold'}


def validate_plan(plan):
    name = plan['name'].strip()
    steps = plan['steps']
    if (not name or len(name) > 48 or not name.isprintable()
            or plan['trigger'] not in TRIGGERS or not 1 <= len(steps) <= 8):
        raise ValueError('Choose a name, trigger and 1–8 steps.')
    clean = []
    for step in steps:
        action = step['action']
        condition = step['condition']
        if action not in ACTIONS or condition not in CONDITIONS:
            raise ValueError('Unknown action or condition.')
        clean.append(dict(action=action, condition=condition,
                          retry=action != 'notify' and step.get('retry') is True))
    return dict(name=name, trigger=plan['trigger'], steps=clean)


def workflow_list(db):
    plans = [dict(json.loads(data), id=i, revision=rev) for i, rev, data in
             db.execute('select id,revision,data from workflows order by id')]
    history = [json.loads(row[0]) for row in db.execute(
        'select data from runs order by id desc limit 40')]
    return dict(plans=plans, history=history, actions=ACTIONS,
                triggers=TRIGGERS, conditions=CONDITIONS,
                active=optional('systemctl', '--user', 'is-active', UNIT) == 'active')


def edit_workflow(db, q):
    with db:
        db.execute('begin immediate')
        if q['action'] == 'workflowDelete':
            cursor = db.execute('delete from workflows where id=? and revision=?',
                                (q['id'], q['revision']))
        else:
            data = json.dumps(validate_plan(q))
            now = int(time.time())
            if q.get('id') is None:
                if db.execute('select count(*) from workflows').fetchone()[0] >= 20:
                    raise ValueError('Up to 20 workflows per host.')
                cursor = db.execute('insert into workflows(data,last) values(?,?)', (data, now))
            else:
                cursor = db.execute('update workflows set data=?,revision=revision+1,last=? '
                                    'where id=? and revision=?', (data, now, q['id'], q['revision']))
        if cursor.rowcount != 1:
            raise ValueError('Workflow changed. Refresh and try again.')


def service_state(unit):
    result = subprocess.run(['systemctl', 'is-active', unit], timeout=3,
                            capture_output=True, text=True)
    if result.returncode not in (0, 3, 4):
        raise ValueError('Service status unavailable.')
    return result.stdout.strip() or 'unknown'


def perform_action(action, sample, name, results):
    if action == 'summary':
        return f"RAM {sample['ram']}% · Disk {sample['disk']}% · Swap {sample['swap']} MiB"
    if action == 'processes':
        return ', '.join(f"{p['name']} ({p['mib']} MiB)" for p in sample['topRam']) or 'No readings'
    if action == 'services':
        from concurrent.futures import ThreadPoolExecutor
        with ThreadPoolExecutor(max_workers=2) as pool:
            ssh, ollama = pool.map(service_state, ['sshd.service', 'ollama.service'])
        return f'SSH {ssh} · Ollama {ollama}'
    if action == 'notify':
        body = results[-1]['detail'] if results else 'Workflow reached notification step'
        run('notify-send', '--app-name=Wirehelm', '--', name, body, timeout=3)
        return 'Notification sent'
    raise ValueError('Unsupported action.')


def execute_plan(db, plan, sample, trigger):
    pressure = sample['ram'] >= config(db)['ram']
    results = []
    for step in plan['steps']:
        action = step['action']
        condition = step['condition']
        row = dict(label=ACTIONS[action], attempts=0)
        if condition != 'always' and (condition == 'pressure') != pressure:
            row.update(state='skipped', detail='Condition did not match')
        else:
            for attempt in range(2 if step['retry'] else 1):
                row['attempts'] = attempt + 1
                try:
                    detail = perform_action(action, sample, plan['name'], results)
                    row.update(state='complete', detail=detail)
                    break
                except (OSError, ValueError, subprocess.SubprocessError) as error:
                    row.update(state='failed', detail=type(error).__name__)
        results.append(row)
        if row['state'] == 'failed':
            break
    result = dict(name=plan['name'], time=int(time.time()), trigger=trigger,
                  sampleTime=sample['t'], steps=results)
    with db:
        db.execute('insert into runs(data) values(?)', (json.dumps(result),))
        db.execute('delete from runs where id <= (select max(id)-40 from runs)')
    return result


def due_workflows(db, sample, events):
    now = sample['t']
    for ident, revision, data, last in db.execute(
            'select id,revision,data,last from workflows').fetchall():
        plan = json.loads(data)
        trigger = plan['trigger']
        interval = {'hourly': 3600, 'daily': 86400}.get(trigger)
        if trigger == 'manual':
            continue
        if interval:
            if now-last < interval:
                continue
        elif not any(label == trigger and last < t <= now for t, label in events):
            continue
        with db:
            claimed = db.execute('update workflows set last=? where id=? and revision=? and last=?',
                                 (now, ident, revision, last)).rowcount
        if claimed:
            yield ident, revision, plan, sample


def run_due(ident, revision, plan, sample):
    from contextlib import closing
    with closing(database()) as db:
        if db.execute('select 1 from workflows where id=? and revision=?',
                      (ident, revision)).fetchone():
            execute_plan(db, plan, sample, plan['trigger'])


def collect(db):
    from concurrent.futures import ThreadPoolExecutor
    workers = ThreadPoolExecutor(max_workers=2)
    pending = {}
    old, previous = latest(db), {}
    since = max(old.get('t', 0), int(time.time())-3600)
    while True:
        cfg = config(db)
        sample, previous = snapshot(old if previous else {}, previous)
        t = sample['t']
        events = []
        if t-since >= 25 or not old or t < since:
            events = journal(max(since, t-3600), t)
            since = t
        if old and old['boot'] != sample['boot']:
            shutdown = optional('journalctl', '-q', '-b', old['boot'], '-n', '1',
                                '--grep=Reached target .*Shutdown|Shutting down', '_PID=1')
            events.append((t, 'Previous shutdown recorded' if shutdown else 'Previous shutdown unconfirmed'))
        record(db, sample, old, cfg, events)
        for ident, future in list(pending.items()):
            if future.done():
                if future.exception():
                    print('Workflow execution failed', file=sys.stderr)
                del pending[ident]
        for job in due_workflows(db, sample, events):
            if job[0] not in pending:
                pending[job[0]] = workers.submit(run_due, *job)
        old = sample
        time.sleep(5 if sample['ram'] >= cfg['ram'] or (sample['cpu'] or 0) > 85 else cfg['interval'])


def report(db, hours):
    if hours not in (1, 24, 168, 720):
        raise ValueError('Invalid history range.')
    now = int(time.time())
    start = now-hours*3600
    trend = db.execute("""select max(t), max(cpu), max(ram), max(gpu) from metrics where t>=?
                          group by (t-?)/? order by 1""", (start, start, hours*30)).fetchall()
    sample = latest(db)
    active = optional('systemctl','--user','is-active',UNIT) == 'active'
    if not active or not sample:
        first, prev = snapshot({}, {})
        time.sleep(.25)
        sample, _ = snapshot(first, prev)
    return dict(sample=sample, active=active, config=config(db), now=now, trend=trend,
                events=db.execute('select t,label from events where t>=? order by t desc limit 100',(start,)).fetchall(),
                journalAccess=os.access('/var/log/journal/'+read('/etc/machine-id')+'/system.journal', os.R_OK)
                or os.access('/run/log/journal/'+read('/etc/machine-id')+'/system.journal', os.R_OK),
                disks=[p.name for p in Path('/sys/class/block').iterdir()
                       if re.fullmatch(r'nvme\d+n\d+|sd[a-z]+', p.name) and read(p/'removable')=='0'])


def request(q):
    action = q['action']
    if action == 'processes':
        prev, _ = processes({}, time.monotonic())
        time.sleep(.35)
        _, rows = processes(prev, time.monotonic())
        return dict(rows=[r for r in rows if r['pid'] != os.getpid()])
    if action == 'terminate':
        terminate(q['pid'], q['start'])
        return {}
    if action == 'services':
        data = run('systemctl','list-units','--all','--type=service','--output=json','--no-pager')
        return dict(rows=[dict(name=s['unit'], state=s['active'], detail=s['sub']) for s in json.loads(data)])
    if action == 'logs':
        if not re.fullmatch(r'[A-Za-z0-9_][\w@.:-]*\.service', q['unit']):
            raise ValueError('Unsupported unit name.')
        return dict(log=run('journalctl','-q','--no-pager','-n','30','-u',q['unit'])[-10000:])
    db = database()
    if action in ('workflowSave', 'workflowDelete'):
        edit_workflow(db, q)
        return {}
    if action == 'workflows':
        return workflow_list(db)
    if action == 'workflowRun':
        row = db.execute('select data from workflows where id=? and revision=?',
                         (q['id'], q['revision'])).fetchone()
        if not row:
            raise ValueError('Workflow changed. Refresh and try again.')
        sample, _ = snapshot({}, {})
        return execute_plan(db, json.loads(row[0]), sample, 'manual')
    if action == 'incident':
        t = int(q['time'])
        rows = db.execute('select data from samples where t between ? and ? order by t',
                          (t-120, t+120))
        return dict(samples=[json.loads(row[0]) for row in rows])
    if action == 'export':
        import tempfile
        data = report(db, q['hours'])
        with tempfile.NamedTemporaryFile(mode='w', dir=ROOT, prefix='diagnostics-', suffix='.json', delete=False) as f:
            json.dump(data, f)
        return dict(path=f.name)
    if action == 'configure':
        configure(db, q['config'])
    elif action != 'report':
        raise ValueError('Unknown action.')
    return report(db, q.get('hours', 1))


if __name__ == '__main__':
    os.umask(0o077)
    if sys.argv[1:] == ['collect']:
        collect(database())
    else:
        try:
            result = request(json.load(sys.stdin))
        except (OSError, sqlite3.Error, ValueError, KeyError, subprocess.SubprocessError) as e:
            result = dict(error=str(e))
        print('WH1 ' + json.dumps(dict(result, version=VERSION)))
