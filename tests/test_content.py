#!/usr/bin/env python3
import json
import pathlib
import sqlite3
import subprocess
import sys
import tempfile
import unittest
import zipfile

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'Resources/content'))
import content_extract  # noqa: E402
import ContentIndex  # noqa: E402


class ContentExtractionTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory(dir='/private/tmp')
        cls.base = pathlib.Path(cls.temp.name)
        cls.exe = cls.base / 'Indexer'
        (cls.base / 'main.swift').write_text((ROOT / 'Sources/Indexer.swift').read_text())
        subprocess.run(
            [
                'swiftc',
                '-D',
                'TESTING',
                '-module-cache-path',
                str(cls.base / 'cache'),
                str(ROOT / 'Sources/SharedSources.swift'),
                str(cls.base / 'main.swift'),
                '-o',
                str(cls.exe),
                '-framework',
                'PDFKit',
            ],
            check=True,
        )
        cls.pdf_gen = cls.base / 'mkpdf'
        (cls.base / 'mkpdf.swift').write_text(
            r'''
import Cocoa
import PDFKit

let textPath = CommandLine.arguments[1]
let blankPath = CommandLine.arguments[2]

func makePDF(path: String, text: String?) {
    var box = CGRect(x: 0, y: 0, width: 400, height: 200)
    guard let ctx = CGContext(URL(fileURLWithPath: path) as CFURL, mediaBox: &box, nil) else { fatalError() }
    ctx.beginPDFPage(nil)
    if let text = text {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        (text as NSString).draw(at: NSPoint(x: 20, y: 120), withAttributes: [.font: NSFont.systemFont(ofSize: 16)])
        NSGraphicsContext.restoreGraphicsState()
    }
    ctx.endPDFPage()
    ctx.closePDF()
}

makePDF(path: textPath, text: "2026 年度预算方案 PDF正文测试")
makePDF(path: blankPath, text: nil)
'''
        )
        subprocess.run(
            [
                'swiftc',
                '-module-cache-path',
                str(cls.base / 'cache'),
                str(cls.base / 'mkpdf.swift'),
                '-o',
                str(cls.pdf_gen),
                '-framework',
                'Cocoa',
                '-framework',
                'PDFKit',
            ],
            check=True,
        )
        cls.text_pdf = cls.base / 'sample.pdf'
        cls.blank_pdf = cls.base / 'scanned.pdf'
        subprocess.run([str(cls.pdf_gen), str(cls.text_pdf), str(cls.blank_pdf)], check=True)

    @classmethod
    def tearDownClass(cls):
        cls.temp.cleanup()

    def test_extract_pdf_pptx_and_plain_text(self):
        content_extract.configure({'indexer': str(self.exe)})

        body, method, warning = content_extract.extract_info(str(self.text_pdf))
        self.assertEqual(method, '直接读取 PDF (PDFKit)')
        self.assertEqual(warning, '')
        self.assertIn('2026', body)
        self.assertIn('年度预算方案', body)

        pptx_path = self.base / 'slides.pptx'
        with zipfile.ZipFile(pptx_path, 'w') as z:
            z.writestr(
                'ppt/slides/slide1.xml',
                '<p:sld xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" '
                'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">'
                '<p:cSld><p:spTree><p:sp><p:txBody><a:p><a:r><a:t>第一页汇报</a:t></a:r></a:p>'
                '</p:txBody></p:sp></p:spTree></p:cSld></p:sld>',
            )
            z.writestr(
                'ppt/notesSlides/notesSlide1.xml',
                '<p:notes xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" '
                'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">'
                '<p:cSld><p:spTree><p:sp><p:txBody><a:p><a:r><a:t>演讲者备注内容</a:t></a:r></a:p>'
                '</p:txBody></p:sp></p:spTree></p:cSld></p:notes>',
            )
        body, method, warning = content_extract.extract_info(str(pptx_path))
        self.assertEqual(method, '直接读取 PPTX')
        self.assertIn('第一页汇报', body)
        self.assertIn('演讲者备注内容', body)

        txt_gbk = self.base / 'gbk.txt'
        txt_gbk.write_bytes('工作总结正文'.encode('gb18030'))
        body, method, _ = content_extract.extract_info(str(txt_gbk))
        self.assertEqual(method, '直接读取文本')
        self.assertEqual(body, '工作总结正文')

        md_path = self.base / 'notes.md'
        md_path.write_text('# 会议纪要\n确定下周进度', encoding='utf-8')
        body, method, _ = content_extract.extract_info(str(md_path))
        self.assertEqual(method, '直接读取文本')
        self.assertIn('会议纪要', body)

    def test_empty_pdf_does_not_fail_content_refresh(self):
        data_dir = pathlib.Path(tempfile.mkdtemp(dir=self.base))
        docs_dir = self.base / 'docs'
        docs_dir.mkdir(exist_ok=True)
        txt_file = docs_dir / 'readme.txt'
        txt_file.write_text('重要通知全文', encoding='utf-8')

        snapshot = {
            'generation': 'g1',
            'sources': [
                {
                    'id': 'home',
                    'root': str(self.base),
                    'network': False,
                    'paths': [str(self.text_pdf), str(self.blank_pdf), str(txt_file)],
                    'metadata': {},
                }
            ],
        }
        (data_dir / 'index.json').write_text(json.dumps(snapshot), encoding='utf-8')
        (data_dir / 'status.json').write_text(json.dumps({'state': 'ready'}), encoding='utf-8')
        (data_dir / 'errors.json').write_text('[]', encoding='utf-8')

        ContentIndex.refresh(data_dir, lambda: set(), helper=str(self.exe))

        status = json.loads((data_dir / 'content-status.json').read_text(encoding='utf-8'))
        self.assertEqual(status['state'], 'ready')
        self.assertEqual(status['failed'], 0)
        self.assertEqual(status['success'], 3)

        conn = sqlite3.connect(data_dir / 'content.sqlite3')
        try:
            blank_row = conn.execute('SELECT text, error, warning FROM docs WHERE path=?', (str(self.blank_pdf),)).fetchone()
            self.assertIsNotNone(blank_row)
            self.assertEqual(blank_row[0], '')
            self.assertEqual(blank_row[1], '')
            self.assertEqual(blank_row[2], '未包含可提取文字')
            fts_ready = conn.execute("SELECT v FROM meta WHERE k='fts5_ready'").fetchone()
            self.assertEqual(fts_ready, ('1',))
            fts_hits = conn.execute(
                "SELECT d.path FROM docs d JOIN docs_fts f ON d.rowid = f.rowid WHERE f.text MATCH '\"重要通知\"'"
            ).fetchall()
            self.assertEqual([r[0] for r in fts_hits], [str(txt_file)])
        finally:
            conn.close()

    def test_update_paths_incremental(self):
        data_dir = pathlib.Path(tempfile.mkdtemp(dir=self.base))
        docs_dir = self.base / 'inc_docs'
        sub_dir = docs_dir / 'sub'
        sub_dir.mkdir(parents=True, exist_ok=True)
        f1 = docs_dir / 'alpha.txt'
        f2 = sub_dir / 'beta.txt'
        f1.write_text('初始测试正文内容', encoding='utf-8')
        f2.write_text('子目录将被整棵删除', encoding='utf-8')

        ContentIndex.update_paths(data_dir, [str(f1), str(f2)], [], [], helper=str(self.exe))

        conn = sqlite3.connect(data_dir / 'content.sqlite3')
        try:
            conn.execute(
                "INSERT OR REPLACE INTO docs(path,mtime_ns,size,text,error,elapsed,method,warning,source_id) VALUES(?,?,?,?,?,?,?,?,?)",
                ('/Volumes/share/remote_doc.txt', 1, 10, '共享盘保留正文内容', '', 0.1, '直接读取文本', '', 'share1'),
            )
            conn.commit()
            hits = conn.execute(
                "SELECT d.path FROM docs d JOIN docs_fts f ON d.rowid = f.rowid WHERE f.text MATCH '\"测试正文内容\"'"
            ).fetchall()
            self.assertEqual([r[0] for r in hits], [str(f1)])
        finally:
            conn.close()

        f1.write_text('更新后的全新关键字内容', encoding='utf-8')
        ContentIndex.update_paths(data_dir, [str(f1)], [], [str(sub_dir)], helper=str(self.exe))

        conn = sqlite3.connect(data_dir / 'content.sqlite3')
        try:
            old_hits = conn.execute(
                "SELECT d.path FROM docs d JOIN docs_fts f ON d.rowid = f.rowid WHERE f.text MATCH '\"测试正文内容\"'"
            ).fetchall()
            self.assertEqual(old_hits, [])
            new_hits = conn.execute(
                "SELECT d.path FROM docs d JOIN docs_fts f ON d.rowid = f.rowid WHERE f.text MATCH '\"全新关键字\"'"
            ).fetchall()
            self.assertEqual([r[0] for r in new_hits], [str(f1)])
            sub_rows = conn.execute('SELECT path FROM docs WHERE path=?', (str(f2),)).fetchall()
            self.assertEqual(sub_rows, [])
            smb_rows = conn.execute('SELECT path FROM docs WHERE path=?', ('/Volumes/share/remote_doc.txt',)).fetchall()
            self.assertEqual(smb_rows, [('/Volumes/share/remote_doc.txt',)])
        finally:
            conn.close()


if __name__ == '__main__':
    unittest.main()
