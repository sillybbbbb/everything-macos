import os, sys, json, re, tempfile, subprocess, zipfile, xml.etree.ElementTree as ET, fcntl, shutil
from pathlib import Path
BASE = Path(__file__).resolve().parent
sys.path.insert(0, str(BASE / 'vendor'))
import xlrd
NS = {
    'm': 'http://schemas.openxmlformats.org/spreadsheetml/2006/main',
    'r': 'http://schemas.openxmlformats.org/officeDocument/2006/relationships',
    'w': 'http://schemas.openxmlformats.org/wordprocessingml/2006/main',
    'a': 'http://schemas.openxmlformats.org/drawingml/2006/main',
}
ANTI = None
SOFFICE = None
INDEXER = None

def configure(tools):
    global ANTI, SOFFICE, INDEXER
    ANTI = tools.get('antiword') or shutil.which('antiword')
    SOFFICE = tools.get('soffice') or shutil.which('soffice') or next((p for p in ['/Applications/LibreOffice.app/Contents/MacOS/soffice'] if os.path.isfile(p)), None)
    INDEXER = tools.get('indexer')

def legacy_sheet(path):
    book = xlrd.open_workbook(path, on_demand=True)
    out = []
    try:
        for sheet in book.sheets():
            for row in range(sheet.nrows):
                vals = []
                for cell in sheet.row(row):
                    if cell.ctype in (xlrd.XL_CELL_EMPTY, xlrd.XL_CELL_BLANK):
                        continue
                    if cell.ctype == xlrd.XL_CELL_ERROR:
                        val = xlrd.error_text_from_code.get(cell.value, str(cell.value))
                    elif cell.ctype == xlrd.XL_CELL_BOOLEAN:
                        val = 'TRUE' if cell.value else 'FALSE'
                    elif cell.ctype in (xlrd.XL_CELL_NUMBER, xlrd.XL_CELL_DATE):
                        val = str(int(cell.value)) if cell.value == int(cell.value) else str(cell.value)
                    else:
                        val = str(cell.value)
                    if val:
                        vals.append(val)
                if vals:
                    out.append(' | '.join(vals))
    finally:
        book.release_resources()
    return '\n'.join(out)

def xlsx(path):
    with zipfile.ZipFile(path) as z:

        def xml(n):
            return ET.fromstring(z.read(n))
        names = z.namelist()
        shared = []
        if 'xl/sharedStrings.xml' in names:
            root = xml('xl/sharedStrings.xml')
            shared = [''.join((n.text or '' for n in si.iter('{%s}t' % NS['m']))) for si in root.findall('m:si', NS)]
        book = xml('xl/workbook.xml')
        rel = xml('xl/_rels/workbook.xml.rels')
        mapping = {r.get('Id'): r.get('Target') for r in rel}
        out = []
        for sheet in book.findall('m:sheets/m:sheet', NS):
            target = mapping.get(sheet.get('{%s}id' % NS['r']), '')
            target = target.lstrip('/') if target.startswith('/') else 'xl/' + target
            import posixpath
            target = posixpath.normpath(target)
            if target not in names:
                continue
            out.append('')
            root = xml(target)
            for row in root.iter('{%s}row' % NS['m']):
                vals = []
                for cell in row.findall('m:c', NS):
                    typ = cell.get('t')
                    v = cell.find('m:v', NS)
                    if typ == 'inlineStr':
                        val = ''.join((n.text or '' for n in cell.iter('{%s}t' % NS['m'])))
                    elif v is None or v.text is None:
                        val = ''
                    elif typ == 's':
                        try:
                            val = shared[int(v.text)]
                        except (ValueError, IndexError):
                            val = ''
                    else:
                        val = v.text
                    if val:
                        vals.append(val)
                if vals:
                    out.append(' | '.join(vals))
        return '\n'.join(out)

def docx(path):
    with zipfile.ZipFile(path) as z:
        root = ET.fromstring(z.read('word/document.xml'))
        out = []
        for p in root.iter('{%s}p' % NS['w']):
            s = ''.join((n.text or '' for n in p.iter('{%s}t' % NS['w'])))
            if s:
                out.append(s)
        return '\n'.join(out)

def pptx(path):
    def sort_key(name):
        m = re.search(r'(\d+)\.xml$', name)
        return (int(m.group(1)) if m else 0, name)
    with zipfile.ZipFile(path) as z:
        names = z.namelist()
        slides = sorted([n for n in names if n.startswith('ppt/slides/slide') and n.endswith('.xml')], key=sort_key)
        notes = sorted([n for n in names if n.startswith('ppt/notesSlides/notesSlide') and n.endswith('.xml')], key=sort_key)
        out = []
        for target in slides + notes:
            root = ET.fromstring(z.read(target))
            for p in root.iter('{%s}p' % NS['a']):
                s = ''.join((n.text or '' for n in p.iter('{%s}t' % NS['a'])))
                if s:
                    out.append(s)
        return '\n'.join(out)

def plain_text(path, max_bytes=2 * 1024 * 1024):
    with open(path, 'rb') as f:
        raw = f.read(max_bytes + 1)
    warning = ''
    if len(raw) > max_bytes:
        raw = raw[:max_bytes]
        warning = '仅索引前 2 MB 文本'
    is_utf16 = raw.startswith((b'\xff\xfe', b'\xfe\xff'))
    if b'\x00' in raw and not is_utf16:
        raise ValueError('非纯文本或包含二进制内容')
    encodings = ('utf-16', 'utf-8-sig', 'utf-8', 'gb18030') if is_utf16 else ('utf-8-sig', 'utf-8', 'gb18030', 'utf-16')
    for enc in encodings:
        try:
            return (raw.decode(enc), '直接读取文本', warning)
        except UnicodeDecodeError:
            continue
    return (raw.decode('utf-8', 'replace'), '直接读取文本', (warning + '；' if warning else '') + '编码未完全识别')

def pdf_text(path):
    if not INDEXER or not os.path.exists(INDEXER):
        raise ValueError('缺少 PDF 提取组件')
    p = subprocess.run([INDEXER, '--extract-pdf', path], capture_output=True, timeout=60)
    if p.returncode != 0:
        err = p.stderr.decode('utf-8', 'replace').strip()
        raise ValueError(err or 'PDF 读取失败')
    return (p.stdout.decode('utf-8', 'replace'), '直接读取 PDF (PDFKit)', '')

def extract_info(path):
    ext = Path(path).suffix.lower()
    if ext in ('.txt', '.md', '.markdown'):
        return plain_text(path)
    if ext == '.pdf':
        return pdf_text(path)
    with open(path, 'rb') as f:
        sig = f.read(8)
    direct_error = ''
    try:
        if ext in ('.docx', '.doc') and sig.startswith(b'PK\x03\x04'):
            return (docx(path), '直接读取 DOCX', '')
        if ext in ('.xlsx', '.xls', '.et') and sig.startswith(b'PK\x03\x04'):
            return (xlsx(path), '直接读取 XLSX', '')
        if ext in ('.pptx', '.ppt', '.dps') and sig.startswith(b'PK\x03\x04'):
            return (pptx(path), '直接读取 PPTX', '')
        if ext in ('.xls', '.et') and (sig == bytes.fromhex('d0cf11e0a1b11ae1') or sig[:2] in (b'\t\x08', b'\t\x04', b'\t\x02', b'\t\x00')):
            return (legacy_sheet(path), '直接读取 OLE/BIFF', '')
        if ext == '.doc' and ANTI and os.path.exists(ANTI):
            p = subprocess.run([ANTI, '-t', '-i', '1', '-m', 'UTF-8', path], capture_output=True)
            if p.returncode == 0 and p.stdout.strip():
                return (p.stdout.decode('utf-8', 'replace'), '直接读取 DOC', '')
            raise ValueError('antiword 无法读取')
        direct_error = '未识别为可直接读取的内部格式'
    except Exception as e:
        direct_error = str(e)
    if not SOFFICE:
        raise ValueError('缺少 LibreOffice：' + direct_error)
    with tempfile.TemporaryDirectory(prefix='content-demo-') as t:
        profile = Path(t) / 'profile'
        profile.mkdir()
        (profile / 'registrymodifications.xcu').write_text('<?xml version="1.0" encoding="UTF-8"?><oor:items xmlns:oor="http://openoffice.org/2001/registry"><item oor:path="/org.openoffice.Office.Common/Security/Scripting"><prop oor:name="MacroSecurityLevel" oor:op="fuse"><value>3</value></prop></item><item oor:path="/org.openoffice.Office.Calc/Content/Update"><prop oor:name="Link" oor:op="fuse"><value>2</value></prop></item><item oor:path="/org.openoffice.Office.Writer/Content/Update"><prop oor:name="Link" oor:op="fuse"><value>2</value></prop><prop oor:name="Field" oor:op="fuse"><value>false</value></prop><prop oor:name="Chart" oor:op="fuse"><value>false</value></prop></item></oor:items>')
        if ext in ('.xls', '.xlsx', '.et'):
            target, out_ext = 'xlsx', '.xlsx'
        elif ext in ('.ppt', '.pptx', '.dps'):
            target, out_ext = 'pptx', '.pptx'
        else:
            target, out_ext = 'txt:Text', '.txt'
        with open(Path(tempfile.gettempdir()) / 'everything-content-conversion.lock', 'a') as conversion_lock:
            fcntl.flock(conversion_lock, fcntl.LOCK_EX)
            try:
                p = subprocess.run([SOFFICE, '-env:UserInstallation=' + profile.as_uri(), '--headless', '--convert-to', target, '--outdir', t, path], capture_output=True)
            finally:
                fcntl.flock(conversion_lock, fcntl.LOCK_UN)
        out = Path(t) / (Path(path).stem + out_ext)
        if p.returncode or not out.exists():
            raise ValueError('转换失败：' + (p.stderr.decode('utf8', 'replace') + ' ' + p.stdout.decode('utf8', 'replace')).strip()[:400])
        if out_ext == '.xlsx':
            body = xlsx(out)
        elif out_ext == '.pptx':
            body = pptx(out)
        else:
            body = out.read_text(encoding='utf-8', errors='replace')
        return (body, '临时转换读取', '直接读取失败：' + direct_error + '；公式可能重算')
