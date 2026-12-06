"""Atom files: a commented-YAML header followed by an ordinary LaTeX fragment.

    %---
    % id: T019
    % type: theorem
    % status: tentative
    % title: Convex representation of accessible kernels
    % uses: [D004, L011]
    %---

    \\begin{theorem} ... \\end{theorem}

Only the leading header is parsed. The body is never interpreted; it is kept
byte-for-byte except where a command explicitly replaces it.
"""

from __future__ import annotations

import hashlib
import re
from dataclasses import dataclass
from pathlib import Path

import yaml

DELIM = "%---"


@dataclass(frozen=True)
class AtomType:
    prefix: str
    name: str
    status: str  # default status of a new atom
    env: str | None = None  # theorem-like environment used as the starting body
    label: str | None = None  # \label prefix for that environment


# The whole type ontology. Adding a type is one line here (or `types:` in atomic.yaml).
TYPE_LIST = [
    AtomType("P", "prose", "draft"),
    AtomType("D", "definition", "draft", "definition", "def"),
    AtomType("T", "theorem", "tentative", "theorem", "thm"),
    AtomType("L", "lemma", "tentative", "lemma", "lem"),
    AtomType("PF", "proof", "draft", "proof"),
    AtomType("C", "claim", "tentative", "claim", "clm"),
    AtomType("E", "example", "draft", "example", "ex"),
    AtomType("Q", "question", "open"),
    AtomType("X", "calculation", "scratch"),
    AtomType("N", "note", "draft"),
    AtomType("I", "idea", "open"),
    AtomType("S", "heading", "draft"),
]
TYPES: dict[str, AtomType] = {t.prefix: t for t in TYPE_LIST}
ALIASES = {
    "paragraph": "P", "par": "P", "def": "D", "thm": "T", "lem": "L", "pf": "PF",
    "evidence": "E", "calc": "X", "scratch": "X", "section": "S",
}
ID_RE = re.compile(r"^([A-Z]{1,4})(\d+)$")
ARCHIVED = "archived"


class AtomError(Exception):
    pass


def register_types(extra: dict) -> None:
    """Add project-specific types from atomic.yaml, e.g. {"R": "remark"}."""
    for prefix, spec in (extra or {}).items():
        name = spec if isinstance(spec, str) else str(spec.get("name"))
        status = "draft" if isinstance(spec, str) else str(spec.get("status", "draft"))
        if not re.fullmatch(r"[A-Z]{1,4}", str(prefix)):
            raise AtomError(f"atomic.yaml: type prefix {prefix!r} must be 1-4 capital letters")
        t = AtomType(str(prefix), name, status)
        TYPES[t.prefix] = t
        TYPE_LIST.append(t)


def type_names() -> set[str]:
    return {t.name for t in TYPES.values()}


def type_of_name(name: str) -> AtomType | None:
    if name in ALIASES:
        return TYPES[ALIASES[name]]
    return next((t for t in TYPES.values() if t.name == name), None)


@dataclass
class Atom:
    id: str  # from the filename
    path: Path
    meta: dict
    header: str  # raw header text, delimiters included, kept byte-for-byte
    body: str  # raw text after the header
    mtime: float = 0.0

    @property
    def type(self) -> str:
        t = type_of_name(str(self.meta.get("type") or ""))
        return t.name if t else str(self.meta.get("type") or "")

    @property
    def title(self) -> str:
        return str(self.meta.get("title") or "")

    @property
    def status(self) -> str:
        return str(self.meta.get("status") or "")

    @property
    def archived(self) -> bool:
        return self.status == ARCHIVED

    def excerpt(self, n: int = 3, width: int = 100) -> list[str]:
        lines = [l.rstrip() for l in self.body.splitlines() if l.strip() and not l.lstrip().startswith("%")]
        return [l[:width] for l in lines[:n]]


def canonical(body: str) -> str:
    """Body with leading/trailing blank lines and trailing whitespace removed.

    All comparisons and hashes use this form, so blank lines around markers
    or after the header are never treated as edits.
    """
    lines = body.split("\n")
    while lines and not lines[0].strip():
        lines.pop(0)
    return "\n".join(lines).rstrip()


def body_hash(body: str) -> str:
    return hashlib.sha256(canonical(body).encode()).hexdigest()


def _header_bounds(lines: list[str], source: str) -> tuple[int, int]:
    start = 0
    while start < len(lines) and not lines[start].strip():
        start += 1
    if start == len(lines) or lines[start].strip() != DELIM:
        raise AtomError(f"{source}:{start + 1}: missing metadata header (expected '{DELIM}')")
    end = start + 1
    while end < len(lines) and lines[end].strip() != DELIM:
        end += 1
    if end == len(lines):
        raise AtomError(f"{source}:{start + 1}: metadata header is not closed with '{DELIM}'")
    return start, end


def split_header(text: str, source: str = "<atom>") -> tuple[dict, str, str]:
    """Split atom text into (metadata, raw header, raw body). Raises AtomError."""
    lines = text.splitlines(keepends=True)
    start, end = _header_bounds(lines, source)
    yaml_lines = []
    for n in range(start + 1, end):
        line = lines[n].rstrip("\n")
        if not line.lstrip().startswith("%"):
            raise AtomError(f"{source}:{n + 1}: metadata line does not start with '%'")
        line = line.lstrip()[1:]
        yaml_lines.append(line[1:] if line.startswith(" ") else line)
    try:
        meta = yaml.safe_load("\n".join(yaml_lines)) or {}
    except yaml.YAMLError as e:
        raise AtomError(f"{source}: malformed metadata YAML: {e}") from None
    if not isinstance(meta, dict):
        raise AtomError(f"{source}: metadata must be a YAML mapping")
    return meta, "".join(lines[: end + 1]), "".join(lines[end + 1 :])


def load_atom(path: Path) -> Atom:
    meta, header, body = split_header(path.read_text(), str(path))
    return Atom(id=path.stem, path=path, meta=meta, header=header, body=body, mtime=path.stat().st_mtime)


def write_body(atom: Atom, body: str) -> None:
    """Replace the body of an atom file, keeping its header exactly."""
    c = canonical(body)
    atom.body = "\n" + c + "\n" if c else "\n"
    atom.path.write_text(atom.header + atom.body)


def yaml_scalar(s: str) -> str:
    if s and re.fullmatch(r"[A-Za-z0-9_][\w .,()/+-]*", s) and s.lower() not in ("yes", "no", "true", "false", "null", "on", "off"):
        return s.rstrip()
    return "'" + s.replace("'", "''") + "'"


def yaml_value(v) -> str:
    if isinstance(v, list):
        return "[" + ", ".join(yaml_scalar(str(x)) for x in v) + "]"
    return yaml_scalar(str(v)) if v not in (None, "") else ""


KEY_RE = re.compile(r"^\s*%\s*([A-Za-z_][\w-]*)\s*:")


def set_header_field(path: Path, key: str, value) -> None:
    """Set one metadata field, rewriting only that header line (and any
    continuation lines of a block-style value). value=None removes the field."""
    text = path.read_text()
    lines = text.splitlines(keepends=True)
    start, end = _header_bounds(lines, str(path))
    new_line = f"% {key}: {yaml_value(value)}".rstrip() + "\n"
    for n in range(start + 1, end):
        m = KEY_RE.match(lines[n])
        if m and m.group(1) == key:
            stop = n + 1
            while stop < end and not KEY_RE.match(lines[stop]):
                stop += 1  # continuation lines such as "%   - D004"
            lines[n:stop] = [] if value is None else [new_line]
            break
    else:
        if value is None:
            return
        lines.insert(end, new_line)
    new_text = "".join(lines)
    split_header(new_text, str(path))  # never write a header we cannot read back
    path.write_text(new_text)


def resolve_prefix(type_or_prefix: str) -> str:
    s = type_or_prefix.strip()
    if s.upper() in TYPES:
        return s.upper()
    if t := type_of_name(s.lower()):
        return t.prefix
    known = ", ".join(f"{t.name} ({t.prefix})" for t in TYPES.values())
    raise AtomError(f"unknown atom type {type_or_prefix!r}; known: {known}")


def id_sort_key(atom_id: str) -> tuple:
    m = ID_RE.match(atom_id)
    order = list(TYPES)
    if not m:
        return (len(order) + 1, 0, atom_id)
    p = m.group(1)
    return (order.index(p) if p in order else len(order), int(m.group(2)), atom_id)


def next_id(prefix: str, existing: set[str]) -> str:
    """Highest existing number for this prefix plus one. Gaps are never reused."""
    numbers = [int(m.group(2)) for i in existing if (m := ID_RE.match(i)) and m.group(1) == prefix]
    return f"{prefix}{max(numbers, default=0) + 1:03d}"


def format_header(atom_id: str, type_name: str, title: str = "", status: str = "draft") -> str:
    lines = [DELIM, f"% id: {atom_id}", f"% type: {type_name}", f"% status: {status}", f"% title: {yaml_value(title)}".rstrip(), DELIM]
    return "\n".join(lines) + "\n"


def template(t: AtomType, title: str, atom_id: str) -> str:
    """Starting body for a new atom of this type."""
    if t.name == "heading":
        return f"\\section{{{title}}}"
    if t.name == "proof":
        return "\\begin{proof}\n\n\\end{proof}"
    if t.env:
        slug = re.sub(r"[^a-z0-9]+", "-", title.lower()).strip("-")[:40] or atom_id.lower()
        opt = f"[{title}]" if title else ""
        return f"\\begin{{{t.env}}}{opt}\\label{{{t.label}:{slug}}}\n\n\\end{{{t.env}}}"
    return ""


def create_atom(atoms_dir: Path, type_or_prefix: str, title: str, existing: set[str], body: str | None = None) -> Path:
    """Create a new atom file with the next free ID. Never overwrites.
    Without an explicit body, the file starts from the type's template."""
    t = TYPES[resolve_prefix(type_or_prefix)]
    atoms_dir.mkdir(parents=True, exist_ok=True)
    atom_id = next_id(t.prefix, existing | {p.stem for p in atoms_dir.glob("*.tex")})
    path = atoms_dir / f"{atom_id}.tex"
    if body is None:
        body = template(t, title, atom_id)
    c = canonical(body)
    with path.open("x") as f:  # "x" fails if the file exists
        f.write(format_header(atom_id, t.name, title, t.status) + "\n" + (c + "\n" if c else "\n"))
    return path


def body_start_line(path: Path) -> int:
    """1-based line number of the first body line (just after the header)."""
    lines = path.read_text().splitlines(keepends=True)
    _, end = _header_bounds(lines, str(path))
    return end + 2
