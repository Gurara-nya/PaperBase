"""Prints the fictional sample papers and writes the sample library beside them.

    python tools/sample_library/build.py

Needs reportlab, pymupdf and pillow. Fails if a quoted sentence cannot be found on
exactly one page of the finished PDF.
"""

import io
import json
import random
import re
import sys
from pathlib import Path

import pymupdf
from PIL import Image
from reportlab.graphics.shapes import Drawing, Line, Rect, String
from reportlab.lib import colors
from reportlab.lib.enums import TA_CENTER, TA_JUSTIFY
from reportlab.lib.styles import ParagraphStyle
from reportlab.lib.units import mm
from reportlab.platypus import (BaseDocTemplate, Frame, FrameBreak, KeepTogether,
                                NextPageTemplate, PageTemplate, Paragraph,
                                SimpleDocTemplate, Spacer, Table, TableStyle)

sys.path.insert(0, str(Path(__file__).parent))
from knowledge import (CALLS, CLAIMS, COLLECTIONS, CONCEPTS, DAILY_CALLS, FINDINGS,
                       HIGHLIGHTS, KEYS, LINKS, STUBS)
from papers_a import PAPERS as PAPERS_A
from papers_b import MANUSCRIPT, PAPERS as PAPERS_B

OUT = Path(__file__).resolve().parents[2] / 'client' / 'assets' / 'sample'
MARK = re.compile(r'\[\[(\w+)\|(.+?)\]\]', re.S)
PAPERS = PAPERS_A + PAPERS_B

W, H = 176 * mm, 250 * mm
MARGIN, GUTTER = 16 * mm, 6 * mm

body = ParagraphStyle('body', fontName='Times-Roman', fontSize=10.4, leading=14, alignment=TA_JUSTIFY, spaceAfter=6)
airy = ParagraphStyle('airy', parent=body, fontSize=11.6, leading=18.4, spaceAfter=9)
draft = ParagraphStyle('draft', parent=body, fontSize=12, leading=21, spaceAfter=10)
head = ParagraphStyle('head', fontName='Times-Bold', fontSize=11.5, leading=15, spaceBefore=8, spaceAfter=4)
title = ParagraphStyle('title', fontName='Times-Bold', fontSize=18, leading=22, alignment=TA_CENTER)
byline = ParagraphStyle('byline', fontName='Times-Roman', fontSize=10.5, leading=14, alignment=TA_CENTER, spaceBefore=7)
notice = ParagraphStyle('notice', fontName='Times-Italic', fontSize=8.5, leading=11, alignment=TA_CENTER, textColor=colors.HexColor('#777777'), spaceBefore=3)
abstract = ParagraphStyle('abstract', parent=body, fontSize=9.6, leading=12.6, leftIndent=20, rightIndent=20, spaceBefore=8)
caption = ParagraphStyle('caption', fontName='Times-Italic', fontSize=9, leading=11.5, spaceAfter=4, spaceBefore=4)
cell = ParagraphStyle('cell', fontName='Times-Roman', fontSize=9, leading=11)
reference = ParagraphStyle('reference', fontName='Times-Roman', fontSize=8.6, leading=10.8, leftIndent=14, firstLineIndent=-14, spaceAfter=2)


def strip(text):
    return MARK.sub(r'\2', text)


def footer(canvas, doc):
    canvas.saveState()
    canvas.setFont('Times-Italic', 8)
    canvas.setFillColor(colors.HexColor('#777777'))
    canvas.drawCentredString(W / 2, 11 * mm, f'Fictional sample bundled with PaperBase. Not a real publication.  {doc.page}')
    canvas.restoreState()


def references(paper):
    others = [p for p in PAPERS if p['id'] != paper['id'] and p['year'] <= paper['year']]
    if paper['kind'] == 'manuscript':
        wanted = ['p-granularity', 'p-hybrid', 'p-citation', 'p-tables', 'p-polarity', 'p-grounded', 'p-reviewer', 'p-openweb']
        others = [p for wid in wanted for p in PAPERS if p['id'] == wid]
    return others[:8]


def column_of(paper):
    single = paper['kind'] in ('article', 'preprint', 'manuscript')
    return (W - 2 * MARGIN) if single else (W - 2 * MARGIN - GUTTER) / 2


def table_of(paper):
    name, rows = paper['table']
    width = min(column_of(paper), 104 * mm)
    first = width * 0.42
    rest = (width - first) / (len(rows[0]) - 1)
    grid = Table([[Paragraph(f'<b>{c}</b>' if r == 0 else c, cell) for c in row] for r, row in enumerate(rows)], colWidths=[first] + [rest] * (len(rows[0]) - 1))
    grid.setStyle(TableStyle([
        ('LINEABOVE', (0, 0), (-1, 0), 0.9, colors.black), ('LINEBELOW', (0, 0), (-1, 0), 0.5, colors.black),
        ('LINEBELOW', (0, -1), (-1, -1), 0.9, colors.black), ('TOPPADDING', (0, 0), (-1, -1), 2.5),
        ('BOTTOMPADDING', (0, 0), (-1, -1), 2.5), ('LEFTPADDING', (0, 0), (-1, -1), 3), ('RIGHTPADDING', (0, 0), (-1, -1), 3)]))
    return KeepTogether([Paragraph(name, caption), grid, Spacer(1, 8)])


INKS = [colors.HexColor(c) for c in ('#2F5D8C', '#C98A3B', '#6E9075', '#A34A4A')]


def number(text):
    found = re.search(r'\d[\d,.]*', text)
    return float(found.group().replace(',', '')) if found else None


def figure_of(paper):
    """A bar chart of the columns of the paper's table that share a scale."""
    name, rows = paper['table']
    values = [[number(c) for c in row[1:]] for row in rows[1:]]
    columns = [i for i in range(len(rows[0]) - 1) if all(v[i] is not None for v in values)]
    top = lambda i: max(v[i] for v in values)
    columns = [i for i in columns if 0.2 < top(i) / top(columns[-1]) < 5] or columns[-1:]
    width, height = min(column_of(paper), 118 * mm), 40 * mm
    drawing = Drawing(width, height + 22)
    limit = max(top(i) for i in columns) * 1.15
    slot = (width - 16) / len(values)
    bar = min(slot * 0.72 / len(columns), 20)
    for step in range(5):
        y = 14 + height * step / 4 / 1.0 * 0.86
        drawing.add(Line(8, y, width - 8, y, strokeColor=colors.HexColor('#D9D9D9') if step else colors.black, strokeWidth=0.4))
    for row, line in enumerate(values):
        left = 8 + slot * row + (slot - bar * len(columns)) / 2
        for place, column in enumerate(columns):
            drawing.add(Rect(left + place * bar, 14, bar * 0.9, height * 0.86 * line[column] / limit, fillColor=INKS[place], strokeColor=None))
        drawing.add(String(8 + slot * (row + 0.5), 4, rows[row + 1][0], fontName='Times-Roman', fontSize=7.4, textAnchor='middle'))
    for place, column in enumerate(columns):
        x = 10 + place * (width - 20) / max(3, len(columns))
        drawing.add(Rect(x, height + 13, 6, 6, fillColor=INKS[place], strokeColor=None))
        drawing.add(String(x + 9, height + 13.4, rows[0][column + 1], fontName='Times-Roman', fontSize=7.8))
    label = name.split('. ', 1)[1]
    return KeepTogether([Spacer(1, 4), drawing, Paragraph(f'Figure 1. {label}, shown as bars.', caption), Spacer(1, 6)])


def headline(paper):
    marks = dict(MARK.findall(' '.join(t for _, ps in paper['sections'] for t in ps)))
    return marks.get('main') or marks['cite']


def related(paper):
    """Related work written from what the cited sample papers report."""
    verbs = ['report that', 'found that', 'show that', 'observed that']
    lines = []
    for n, cited in enumerate(references(paper), 1):
        said = headline(cited)
        surname = cited['authors'][0].split()[-1]
        lines.append((cited['id'], f"{surname} et al. [{n}] {verbs[n % 4]} {said[0].lower()}{said[1:]}"))
    return lines[:4]


def print_paper(paper, path):
    single = column_of(paper) > W / 2
    text_style = draft if paper['kind'] == 'manuscript' else airy if single else body
    heading = [Paragraph(paper['title'], title), Paragraph(', '.join(paper['authors']), byline),
               Paragraph(f"{paper['venue']}, {paper['year']}", byline),
               Paragraph('Fictional sample paper. The authors, venue and results are invented.', notice),
               Paragraph(f"<b>Abstract.</b> {strip(paper['abstract'])}", abstract)]
    tall = sum(f.wrap(W - 2 * MARGIN, H)[1] + f.getSpaceBefore() + f.getSpaceAfter() for f in heading) + 16
    top, bottom = H - 15 * mm, 18 * mm
    column = column_of(paper)
    frame = lambda x, y, w, h: Frame(x, y, w, h, 0, 0, 0, 0)
    lefts = [MARGIN] if single else [MARGIN, MARGIN + column + GUTTER]
    doc = BaseDocTemplate(str(path), pagesize=(W, H), title=paper['title'], author=', '.join(paper['authors']),
                          subject='Fictional sample paper bundled with PaperBase', invariant=1)
    doc.addPageTemplates([
        PageTemplate('first', [frame(MARGIN, top - tall, W - 2 * MARGIN, tall)] + [frame(x, bottom, column, top - tall - bottom) for x in lefts], onPage=footer),
        PageTemplate('later', [frame(x, bottom, column, top - bottom) for x in lefts], onPage=footer)])
    story = heading + [NextPageTemplate('later'), FrameBreak()]
    sections = list(paper['sections'])
    lines = related(paper)
    if paper['kind'] != 'manuscript' and lines:
        sections.insert(1, ('Related Work', [' '.join(text + ('' if text.endswith('.') else '.') for _, text in lines)
                                             + ' We build on these observations and keep their terms where they fit.']))
    drawn = False
    for name, paragraphs in sections:
        story.append(OutlineHeading(name, head))
        for index, text in enumerate(paragraphs):
            if text == 'TABLE':
                story.append(table_of(paper))
                continue
            flow = Paragraph(strip(text), text_style)
            story.append(KeepTogether([flow]) if MARK.search(text) else flow)
        if not drawn and 'TABLE' in paragraphs and paper['kind'] != 'manuscript':
            story.append(figure_of(paper))
            drawn = True
    story.append(OutlineHeading('References', head))
    story += [Paragraph(f"[{n}] {', '.join(p['authors'])}. {p['title'].rstrip('?.')}{'?' if p['title'].endswith('?') else '.'} {p['venue']}, {p['year']}.", reference)
              for n, p in enumerate(references(paper), 1)]
    doc.build(story)
    return lines


def print_scan(stub, path):
    """Prints a page as a crooked, grainy picture, so there is no text to parse."""
    plain = io.BytesIO()
    SimpleDocTemplate(plain, pagesize=(W, H), leftMargin=24 * mm, rightMargin=24 * mm, topMargin=24 * mm, bottomMargin=20 * mm).build(
        [Paragraph(stub['title'], title), Paragraph(', '.join(stub['authors']), byline), Paragraph(f"{stub['venue']}, {stub['year']}", byline),
         Paragraph('Fictional sample report. The author, venue and results are invented.', notice), Spacer(1, 14)]
        + [Paragraph(text, airy) for text in stub['scan']], onFirstPage=footer)
    shot = pymupdf.open(stream=plain.getvalue())[0].get_pixmap(dpi=120, colorspace=pymupdf.csGRAY)
    picture = Image.frombytes('L', (shot.width, shot.height), shot.samples).rotate(0.8, Image.BICUBIC, fillcolor=255)
    noise = random.Random(7)
    picture.putdata([max(0, min(255, int(28 + value * 0.83 + noise.gauss(0, 5)))) for value in picture.tobytes()])
    jpeg = io.BytesIO()
    picture.save(jpeg, 'JPEG', quality=42)
    scan = pymupdf.open()
    page = scan.new_page(width=W, height=H)
    page.insert_image(page.rect, stream=jpeg.getvalue())
    scan.save(path, deflate=True, no_new_id=True)


class OutlineHeading(Paragraph):
    """A heading that also enters the PDF outline and stays with its text."""

    def __init__(self, text, style):
        super().__init__(text, style)
        self.keepWithNext = 1
        self.name = text

    def draw(self):
        key = re.sub(r'\W+', '-', self.name)
        self.canv.bookmarkPage(key, fit='XYZ', top=self.canv.absolutePosition(0, 0)[1] + 24)
        self.canv.addOutlineEntry(self.name, key, 0)
        super().draw()


def squash(text):
    return re.sub(r'\s+', '', text.replace('\u00ad', ''))


def locate(paper, path):
    """Marks of the paper as {key: (quote, page, section)}."""
    with pymupdf.open(path) as pdf:
        pages = [squash(page.get_text()) for page in pdf]
    found = {}
    for section, paragraphs in paper['sections']:
        for text in paragraphs:
            for key, quote in MARK.findall(text):
                on = [n for n, page in enumerate(pages, 1) if squash(quote) in page]
                if len(on) != 1:
                    raise SystemExit(f"{paper['id']}#{key}: found on pages {on}")
                found[key] = (quote, on[0], section)
    return found, len(pages)


def mentions(paper, path, lines):
    """Where the paper cites others of the library, with the sentence it does so in."""
    with pymupdf.open(path) as pdf:
        pages = [squash(page.get_text()) for page in pdf]
    out = []
    for cited, text in lines:
        on = [n for n, page in enumerate(pages, 1) if squash(text) in page]
        if len(on) == 1:
            out.append(dict(paperId=cited, quote=text, page=on[0]))
    return out


def record(paper, pages, size, cites):
    keys = ('id', 'title', 'authors', 'year', 'venue', 'kind', 'doi', 'tags', 'collections', 'starred', 'reading', 'progress')
    out = {k: paper[k] for k in keys}
    out.update(abstract=strip(paper['abstract']), arxiv=paper.get('arxiv', ''), volume=paper.get('volume', ''), issue=paper.get('issue', ''),
               pagesRange=paper['pages_range'], summary=paper.get('summary', ''), pages=pages, bytes=size,
               asset=f"assets/sample/{paper['id']}.pdf", addedDaysAgo=paper['added'], openedDaysAgo=paper['opened'],
               state='waiting' if paper['kind'] == 'manuscript' else 'ready',
               mentions=cites)
    return out


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    marks, papers = {}, []
    for paper in PAPERS + [MANUSCRIPT]:
        path = OUT / f"{paper['id']}.pdf"
        lines = print_paper(paper, path)
        marks[paper['id']], pages = locate(paper, path)
        cites = mentions(paper, path, lines) if paper['kind'] != 'manuscript' else []
        papers.append(record(paper, pages, path.stat().st_size, cites))

    def quote(pid, key):
        text, page, section = marks[pid][key]
        return dict(paperId=pid, quote=text, page=page, section=section)

    for stub in STUBS:
        same = next((paper for paper in papers if paper['id'] == stub.get('file_of')), dict(pages=0, bytes=0, asset=''))
        if 'scan' in stub:
            path = OUT / f"{stub['id']}.pdf"
            print_scan(stub, path)
            same = dict(pages=1, bytes=path.stat().st_size, asset=f'assets/sample/{path.name}')
        papers.append(dict(id=stub['id'], title=stub['title'], authors=stub['authors'], year=stub['year'], venue=stub['venue'], kind=stub['kind'],
                           doi=stub['doi'], arxiv=stub.get('arxiv', ''), tags=stub['tags'], collections=stub['collections'], starred=False, reading='unread',
                           progress=0.0, abstract=stub['abstract'], summary='', pagesRange='', volume='', issue='', pages=same['pages'], bytes=same['bytes'], asset=same['asset'],
                           addedDaysAgo=stub['added'], openedDaysAgo=None, state=stub['state'], stateNote=stub['note'],
                           duplicateOf=stub.get('duplicate_of', '')))
    concept_ids = {c[0] for c in CONCEPTS}
    items = []
    for paper in PAPERS:
        for kind, key, text, concepts in paper['knowledge']:
            assert set(concepts) <= concept_ids, (paper['id'], key, concepts)
            items.append(dict(id=f"{paper['id']}#{key}", kind=kind, text=text, concepts=concepts, **quote(paper['id'], key)))
    library = dict(
        papers=papers, collections=COLLECTIONS, items=items,
        concepts=[dict(id=i, name=n, english=e, definition=d) for i, n, e, d in CONCEPTS],
        links=[{'from': a, 'to': b, 'label': label} for a, b, label in LINKS],
        claims=[dict(id=i, text=t, topic=topic, evidence=[dict(stance=s, note=note, **quote(p, k)) for p, k, s, note in evidence])
                for i, t, topic, evidence in CLAIMS],
        highlights=[dict(color=color, note=note, daysAgo=days, **quote(p, k)) for p, k, color, note, days in HIGHLIGHTS],
        review=dict(id='r-localrev', title='LocalRev 投稿审阅', manuscriptId=MANUSCRIPT['id'], daysAgo=1, agent='审稿助手', seconds=212,
                    scope=[], findings=[dict(id=i, verdict=v, severity=sev, title=t, comment=c, suggestion=s, decision=d,
                                             evidence=[dict(stance=st, note='', **quote(p, k)) for p, k, st in ev], **quote(MANUSCRIPT['id'], key))
                                        for i, _, key, v, sev, t, c, s, ev, d in FINDINGS]),
        calls=[dict(minutesAgo=m, agent=a, tool=t, query=q, hits=h, ms=ms, ok=ok, papers=p) for m, a, t, q, h, ms, ok, p in CALLS],
        dailyCalls=DAILY_CALLS, keys=KEYS)
    (OUT / 'library.json').write_text(json.dumps(library, ensure_ascii=False, indent=1), encoding='utf-8', newline='\n')
    total = sum(p['bytes'] for p in papers)
    print(f"{len(papers)} papers, {len(items)} items, {len(CLAIMS)} claims, {sum(p['pages'] for p in papers)} pages, {total / 1024:.0f} KB of PDF")


if __name__ == '__main__':
    main()
