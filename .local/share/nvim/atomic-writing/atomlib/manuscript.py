"""Manuscript files: ordinary LaTeX with atom boundary comments.

    % <atom id="P001">
    ...body...
    % </atom>

A file parses into an ordered list of Text and Block segments; render()
reproduces the original text byte-for-byte.
"""

from __future__ import annotations

import re
from dataclasses import dataclass

from .atoms import ID_RE, canonical

BEGIN_RE = re.compile(r'^\s*%\s*<atom id="([^"]*)">\s*$')
END_RE = re.compile(r"^\s*%\s*</atom>\s*$")
LOOSE_RE = re.compile(r"^\s*%\s*<\s*/?\s*atom\b")

# Lines outside atoms that are document structure rather than prose.
STRUCTURAL_RE = re.compile(
    r"^\s*\\(?:(?:part|chapter|section|subsection|subsubsection|paragraph|label|maketitle"
    r"|tableofcontents|title|author|affiliation|thanks|date|bibliography|bibliographystyle"
    r"|appendix|onecolumngrid|twocolumngrid|clearpage|newpage|input|include)(?![A-Za-z])"
    r"|(?:begin|end)\{(?:document|abstract)\})"
)
BEGIN_DOC_RE = re.compile(r"^\s*\\begin\{document\}")
END_DOC_RE = re.compile(r"^\s*\\end\{document\}")


class ManuscriptError(Exception):
    pass


@dataclass
class Text:
    text: str
    line: int  # 1-based line number of the first line


@dataclass
class Block:
    id: str
    begin: str  # begin marker line (with newline)
    body: str
    end: str  # end marker line
    line: int  # 1-based line number of the begin marker


Segment = Text | Block


@dataclass
class Untracked:
    file: str
    start: int  # 1-based, inclusive
    end: int
    before: str | None  # id of the preceding block in the file
    after: str | None  # id of the following block in the file
    text: str

    def where(self) -> str:
        if self.before and self.after:
            return f"between {self.before} and {self.after}"
        if self.after:
            return f"before {self.after}"
        if self.before:
            return f"after {self.before}"
        return "(file has no atoms)"


def parse(text: str, source: str = "<manuscript>") -> list[Segment]:
    segments: list[Segment] = []
    seen: set[str] = set()
    buf: list[str] = []
    buf_line = 1
    block: Block | None = None

    for n, line in enumerate(text.splitlines(keepends=True), start=1):
        if m := BEGIN_RE.match(line):
            if block:
                raise ManuscriptError(f"{source}:{n}: nested atom marker inside {block.id} (opened line {block.line})")
            atom_id = m.group(1)
            if not ID_RE.match(atom_id):
                raise ManuscriptError(f"{source}:{n}: invalid atom id {atom_id!r}")
            if atom_id in seen:
                raise ManuscriptError(f"{source}:{n}: duplicate atom block {atom_id}")
            seen.add(atom_id)
            if buf:
                segments.append(Text("".join(buf), buf_line))
            buf = []
            block = Block(atom_id, line, "", "", n)
        elif END_RE.match(line):
            if not block:
                raise ManuscriptError(f"{source}:{n}: '% </atom>' without a matching begin marker")
            block.body, block.end = "".join(buf), line
            segments.append(block)
            block, buf, buf_line = None, [], n + 1
        elif LOOSE_RE.match(line):
            raise ManuscriptError(f"{source}:{n}: malformed atom marker: {line.strip()!r}")
        else:
            buf.append(line)
    if block:
        raise ManuscriptError(f"{source}:{block.line}: atom {block.id} is never closed with '% </atom>'")
    if buf:
        segments.append(Text("".join(buf), buf_line))
    return segments


def render(segments: list[Segment]) -> str:
    return "".join(s.text if isinstance(s, Text) else s.begin + s.body + s.end for s in segments)


def blocks(segments: list[Segment]) -> list[Block]:
    return [s for s in segments if isinstance(s, Block)]


def block_body(body: str) -> str:
    """Body text as stored between markers."""
    c = canonical(body)
    return c + "\n" if c else ""


def make_block(atom_id: str, body: str) -> Block:
    return Block(atom_id, f'% <atom id="{atom_id}">\n', block_body(body), "% </atom>\n", 0)


def untracked(segments: list[Segment], file: str) -> list[Untracked]:
    """Find prose outside atom blocks.

    Ignored: the preamble and anything after \\end{document}, blank lines,
    comment lines, and lines starting with a structural command (STRUCTURAL_RE).
    Prose lines separated only by blank/comment lines form one region; a
    structural line or an atom block ends a region.
    """
    has_doc = any(isinstance(s, Text) and any(BEGIN_DOC_RE.match(l) for l in s.text.splitlines()) for s in segments)
    in_doc = not has_doc  # fragment files are all "document"
    regions: list[Untracked] = []
    prev_id: str | None = None
    open_regions: list[Untracked] = []  # regions waiting to learn their following block

    for seg in segments:
        if isinstance(seg, Block):
            for r in open_regions:
                r.after = seg.id
            open_regions = []
            prev_id = seg.id
            continue
        lines = seg.text.splitlines(keepends=True)
        current: list[int] = []  # indices of lines in the current region

        def close() -> None:
            nonlocal current
            prose = [i for i in current if _is_prose(lines[i])]
            if prose:
                first, last = prose[0], prose[-1]
                r = Untracked(file, seg.line + first, seg.line + last, prev_id, None, "".join(lines[first : last + 1]))
                regions.append(r)
                open_regions.append(r)
            current = []

        for i, line in enumerate(lines):
            if BEGIN_DOC_RE.match(line):
                in_doc = True
                close()
            elif END_DOC_RE.match(line):
                close()
                in_doc = False
            elif not in_doc or STRUCTURAL_RE.match(line):
                close()
            else:
                current.append(i)
        close()
    return regions


def _is_prose(line: str) -> bool:
    s = line.strip()
    return bool(s) and not s.startswith("%")
