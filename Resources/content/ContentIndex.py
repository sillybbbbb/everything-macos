import sys, os, json, sqlite3, time, tempfile, subprocess, fcntl, signal
from pathlib import Path
import content_extract
EXT = {'.doc', '.docx', '.wps', '.xls', '.xlsx', '.et', '.pdf', '.pptx', '.ppt', '.dps', '.txt', '.md', '.markdown'}

def read(path, default):
    try:
        with open(path, encoding='utf8') as f:
            return json.load(f)
    except (OSError, ValueError):
        return default

def save(path, value):
    (fd, tmp) = tempfile.mkstemp(prefix='.content-status-', dir=path.parent)
    try:
        with os.fdopen(fd, 'w', encoding='utf8') as f:
            json.dump(value, f, ensure_ascii=False)
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)

def init(c):
    c.execute("CREATE TABLE IF NOT EXISTS docs(path TEXT PRIMARY KEY,mtime_ns INTEGER,size INTEGER,text TEXT,error TEXT,elapsed REAL,method TEXT DEFAULT '',warning TEXT DEFAULT '')")
    cols = {r[1] for r in c.execute('PRAGMA table_info(docs)')}
    for name in ('method', 'warning', 'source_id'):
        if name not in cols:
            c.execute('ALTER TABLE docs ADD COLUMN ' + name + " TEXT DEFAULT ''")
    c.execute("CREATE TABLE IF NOT EXISTS meta(k TEXT PRIMARY KEY, v TEXT)")
    try:
        c.execute("CREATE VIRTUAL TABLE IF NOT EXISTS docs_fts USING fts5(text, content='docs', content_rowid='rowid', tokenize='trigram')")
        c.execute("""CREATE TRIGGER IF NOT EXISTS docs_ai AFTER INSERT ON docs BEGIN
            INSERT INTO docs_fts(rowid, text) VALUES (new.rowid, new.text);
        END""")
        c.execute("""CREATE TRIGGER IF NOT EXISTS docs_ad AFTER DELETE ON docs BEGIN
            INSERT INTO docs_fts(docs_fts, rowid, text) VALUES ('delete', old.rowid, old.text);
        END""")
        c.execute("""CREATE TRIGGER IF NOT EXISTS docs_au AFTER UPDATE ON docs BEGIN
            INSERT INTO docs_fts(docs_fts, rowid, text) VALUES ('delete', old.rowid, old.text);
            INSERT INTO docs_fts(rowid, text) VALUES (new.rowid, new.text);
        END""")
        row = c.execute("SELECT v FROM meta WHERE k='fts5_ready'").fetchone()
        if not row or row[0] != '1':
            c.execute("INSERT INTO docs_fts(docs_fts) VALUES('rebuild')")
            c.execute("INSERT OR REPLACE INTO meta(k, v) VALUES('fts5_ready', '1')")
    except sqlite3.OperationalError:
        pass
    c.commit()

def worker_extract(path, tools):
    p = subprocess.Popen([sys.executable, __file__, '--extract', path, json.dumps(tools)], stdout=subprocess.PIPE, stderr=subprocess.PIPE, start_new_session=True)
    try:
        (stdout, stderr) = p.communicate(timeout=300)
    except subprocess.TimeoutExpired:
        os.killpg(p.pid, signal.SIGKILL)
        p.communicate()
        raise RuntimeError('提取超时')
    if p.returncode:
        raise RuntimeError(stderr.decode('utf8', 'replace')[-500:] or '提取进程失败')
    result = json.loads(stdout)
    if result.get('error'):
        raise RuntimeError(result['error'])
    return (result['text'], result['method'], result['warning'])

def _escape_like(value):
    return value.replace('\\', '\\\\').replace('%', '\\%').replace('_', '\\_')

def _upsert_one(c, path, sid, tools, extract, state=None, check_network=None):
    old = c.execute('SELECT mtime_ns,size,text,error,method,warning,source_id FROM docs WHERE path=?', (path,)).fetchone()
    start = time.monotonic()
    try:
        before = os.stat(path)
        same_source = old and (old[6] == sid or (not old[6] and sid == 'home'))
        if same_source and (not old[3]) and (old[0] == before.st_mtime_ns) and (old[1] == before.st_size):
            if not old[6]:
                c.execute('UPDATE docs SET source_id=? WHERE path=?', (sid, path))
                c.commit()
            return
        if check_network:
            check_network()
        (body, method, warning) = extract(path, tools)
        empty_allowed = method in ('直接读取 PDF (PDFKit)', '直接读取文本')
        if not body.strip():
            if not empty_allowed:
                raise ValueError('未提取到文字')
            body = ''
            warning = (warning + '；' if warning else '') + '未包含可提取文字'
        after = os.stat(path)
        if (before.st_mtime_ns, before.st_size) != (after.st_mtime_ns, after.st_size):
            raise RuntimeError('文件读取期间发生变化，将在下次刷新重试')
        if check_network:
            check_network()
        c.execute('INSERT OR REPLACE INTO docs(path,mtime_ns,size,text,error,elapsed,method,warning,source_id) VALUES(?,?,?,?,?,?,?,?,?)', (path, after.st_mtime_ns, after.st_size, body, '', time.monotonic() - start, method, warning, sid))
        c.commit()
        if state is not None:
            state['success'] += 1
    except Exception as e:
        if state is not None:
            state['failed'] += 1
            state['errors'].append({'path': path, 'error': str(e)[:500]})
        if old and old[6] == sid and (not old[3]) and old[2]:
            c.execute('UPDATE docs SET mtime_ns=-1, warning=? WHERE path=?', ('正文可能过期：' + str(e)[:300], path))
        else:
            c.execute('INSERT OR REPLACE INTO docs(path,mtime_ns,size,text,error,elapsed,method,warning,source_id) VALUES(?,?,?,?,?,?,?,?,?)', (path, -1, -1, '', str(e)[:500], time.monotonic() - start, '', '', sid))
        c.commit()
    if state is not None:
        state['processed'] += 1

def update_paths(data, upsert_paths, delete_paths, delete_prefixes, extract=worker_extract, helper=None):
    data = Path(data)
    data.mkdir(parents=True, exist_ok=True)
    with open(data / 'content-refresh.lock', 'a') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return
        tools = read(data / 'content-tools.json', {})
        if not isinstance(tools, dict):
            tools = {}
        if helper and 'indexer' not in tools:
            tools['indexer'] = helper
        c = sqlite3.connect(data / 'content.sqlite3', timeout=30)
        c.execute('PRAGMA journal_mode=WAL')
        init(c)
        try:
            for path in delete_paths:
                c.execute("DELETE FROM docs WHERE path=? AND (source_id='home' OR source_id='')", (path,))
            for prefix in delete_prefixes:
                clean = prefix.rstrip('/')
                if not clean:
                    continue
                c.execute(
                    "DELETE FROM docs WHERE (source_id='home' OR source_id='') AND (path=? OR path LIKE ? ESCAPE '\\')",
                    (clean, _escape_like(clean) + '/%'),
                )
            c.commit()
            for path in upsert_paths:
                p = Path(path)
                if p.suffix.lower() not in EXT or p.name.startswith(('~$', '._')):
                    continue
                if os.path.islink(path) or not os.path.isfile(path):
                    continue
                _upsert_one(c, path, 'home', tools, extract)
        finally:
            c.close()

def refresh(data, mounts, extract=worker_extract, helper=None):
    data = Path(data)
    data.mkdir(parents=True, exist_ok=True)
    with open(data / 'content-refresh.lock', 'a') as lock:
        # Queue another refresh instead of silently dropping a newer filename snapshot.
        fcntl.flock(lock, fcntl.LOCK_EX)
        state = {'state': 'running', 'processed': 0, 'success': 0, 'failed': 0, 'errors': [], 'updated': time.time()}
        status = data / 'content-status.json'
        save(status, state)
        try:
            snapshot = read(data / 'index.json', None)
            index_status = read(data / 'status.json', {})
            if not isinstance(snapshot, dict) or index_status.get('state') not in ('ready', 'warning'):
                raise RuntimeError('文件名索引未完成，保留已有正文')
            disabled = set(read(data / 'shared-selection.json', []))
            tools = read(data / 'content-tools.json', {})
            if not isinstance(tools, dict):
                tools = {}
            if helper and 'indexer' not in tools:
                tools['indexer'] = helper
            c = sqlite3.connect(data / 'content.sqlite3', timeout=30)
            c.execute('PRAGMA journal_mode=WAL')
            init(c)
            try:
                errors = read(data / 'errors.json', [])
                error_paths = [x.get('path', '') for x in errors if isinstance(x, dict)]
                for source in snapshot.get('sources', []):
                    sid = source.get('id', '')
                    root = source.get('root', '')
                    network = source.get('network', False)
                    if not sid or not root or sid in disabled or source.get('offline') or source.get('warning'):
                        continue
                    if network and (root, sid) not in mounts():
                        continue
                    paths = [p for p in source.get('paths', []) if isinstance(p, str) and Path(p).suffix.lower() in EXT and (not Path(p).name.startswith(('~$', '._'))) and (not source.get('metadata', {}).get(p, {}).get('directory', False))]
                    valid = set(paths)
                    complete = not any((p == root or p.startswith(root + '/') for p in error_paths))
                    if complete:
                        # Exclude a concurrent filename publish during the generation check and delete.
                        with open(data / 'refresh.lock', 'a') as filename_lock:
                            try:
                                fcntl.flock(filename_lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                            except BlockingIOError:
                                pass
                            else:
                                current = read(data / 'index.json', {})
                                status_now = read(data / 'status.json', {})
                                generation = snapshot.get('generation')
                                same_generation = (current.get('generation') == generation if generation else current == snapshot)
                                if (same_generation and status_now.get('state') in ('ready', 'warning')
                                        and sid not in set(read(data / 'shared-selection.json', []))
                                        and (not network or (root, sid) in mounts())):
                                    existing = c.execute('SELECT path FROM docs WHERE source_id=?', (sid,)).fetchall()
                                    c.executemany('DELETE FROM docs WHERE path=?', [(p,) for (p,) in existing if p not in valid])
                                    c.commit()
                    def verify_network():
                        if network and (root, sid) not in mounts():
                            raise RuntimeError('共享位置连接已变化')
                    for path in paths:
                        _upsert_one(c, path, sid, tools, extract, state=state, check_network=verify_network)
                        state['updated'] = time.time()
                        save(status, state)
                state['state'] = 'warning' if state['failed'] else 'ready'
            finally:
                c.close()
        except Exception as e:
            state['state'] = 'error'
            state['error'] = str(e)
        state['updated'] = time.time()
        save(status, state)

def main():
    if len(sys.argv) > 1 and sys.argv[1] == '--extract':
        try:
            content_extract.configure(json.loads(sys.argv[3]))
            (body, method, warning) = content_extract.extract_info(sys.argv[2])
            result = {'text': body, 'method': method, 'warning': warning}
        except Exception as e:
            result = {'error': str(e)}
        print(json.dumps(result, ensure_ascii=False))
        return
    if len(sys.argv) > 4 and sys.argv[1] == '--update-paths':
        data_dir = sys.argv[2]
        helper = sys.argv[3]
        raw_payload = sys.stdin.read() if sys.argv[4] == '-' else sys.argv[4]
        payload = json.loads(raw_payload)
        update_paths(
            Path(data_dir),
            payload.get('upsert', []),
            payload.get('delete', []),
            payload.get('delete_prefixes', []),
            helper=helper,
        )
        return
    data = Path(sys.argv[1])
    helper = sys.argv[2]

    def mounts():
        try:
            raw = subprocess.check_output([helper, '--content-mounts'], timeout=10)
            return {(x[0], x[1]) for x in json.loads(raw)}
        except Exception:
            return set()
    refresh(data, mounts, helper=helper)
if __name__ == '__main__':
    main()
