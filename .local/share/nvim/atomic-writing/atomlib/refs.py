"""Reference index: which atom defines which \\label, which atoms \\ref or \\cite
what, and what the compiled paper numbered each label.

Nothing here writes files. The index feeds `atom check` warnings, suggested
graph edges ("T002 refers to L001"), the label picker, and previews (labels
defined outside the preview are given their number from the paper, or the
atom id, instead of ??).
"""

from __future__ import annotations

import re
from dataclasses import dataclass, field
from pathlib import Path

from .project import Project

LABEL_RE = re.compile(r"\\label\s*\{([^}]*)\}")
REF_RE = re.compile(r"\\(?:ref|eqref|pageref|autoref|nameref|[cC]ref|labelcref|[cC]pageref)\*?\s*\{([^}]*)\}")
CITE_RE = re.compile(r"\\[A-Za-z]*cite[A-Za-z]*\*?\s*(?:\[[^\]]*\]\s*){0,2}\{([^}]*)\}")
BIB_ENTRY_RE = re.compile(r"@\s*(\w+)\s*[{(]\s*([^,\s]+)\s*,")
BIBLIO_RE = re.compile(r"\\(?:bibliography|addbibresource)\s*(?:\[[^\]]*\])?\s*\{([^}]*)\}")


def strip_comments(text: str) -> str:
    """Drop % comments (but not \\%) so commented-out \\label/\\ref don't count."""
    return "\n".join(re.sub(r"(?<!\\)%.*$", "", line) for line in text.splitlines())


def _keys(match: str) -> list[str]:
    return [k.strip() for k in match.split(",") if k.strip()]


@dataclass
class RefIndex:
    labels: dict[str, list[str]] = field(default_factory=dict)  # label -> atom ids defining it
    file_labels: dict[str, list[str]] = field(default_factory=dict)  # label -> non-atom .tex files
    refs: dict[str, list[str]] = field(default_factory=dict)  # atom -> labels it refers to
    cites: dict[str, list[str]] = field(default_factory=dict)  # atom -> citation keys
    bib_keys: set[str] | None = None  # None: no .bib found
    paper: dict[str, str] = field(default_factory=dict)  # label -> number in the compiled paper
    paper_entries: dict[str, str] = field(default_factory=dict)  # label -> \newlabel line
    aux: Path | None = None

    def defined(self, label: str) -> bool:
        return label in self.labels or label in self.file_labels or label in self.paper

    def targets(self, atom_id: str) -> list[tuple[str, str]]:
        """(label, atom defining it) for each reference this atom makes to another atom."""
        out = []
        for label in self.refs.get(atom_id, []):
            for other in self.labels.get(label, []):
                if other != atom_id:
                    out.append((label, other))
        return out


def bib_files(p: Project) -> list[Path]:
    names: list[str] = []
    for tex in [p.root / "main.tex", *(p.root / str(f) for f in [p.config.get("preamble")] if f)]:
        if tex.exists():
            for m in BIBLIO_RE.finditer(strip_comments(tex.read_text(errors="replace"))):
                names += _keys(m.group(1))
    files = [p.root / (n if n.endswith(".bib") else n + ".bib") for n in names]
    files = [f for f in files if f.exists()]
    return files or sorted(p.root.glob("*.bib"))


def paper_aux(p: Project) -> Path | None:
    """The compiled paper's .aux: atomic.yaml `paper_aux:`, else the newest of
    <stem>.aux / build/<stem>.aux for the preamble file and main.tex."""
    if p.config.get("paper_aux"):
        f = p.root / str(p.config["paper_aux"])
        return f if f.exists() else None
    stems = []
    for name in (p.config.get("preamble"), "main.tex"):
        if name:
            stems.append(Path(str(name)).stem)
    cands = [p.root / d / f"{s}.aux" for s in stems for d in ("", "build")]
    cands = [c for c in cands if c.exists()]
    return max(cands, key=lambda c: c.stat().st_mtime) if cands else None


def _braced(s: str, i: int) -> tuple[str, int]:
    """The {...} group starting at s[i] == '{' -> (content, index after it)."""
    depth, j = 0, i
    while j < len(s):
        if s[j] == "{":
            depth += 1
        elif s[j] == "}":
            depth -= 1
            if depth == 0:
                return s[i + 1 : j], j + 1
        j += 1
    return s[i + 1 :], len(s)


def parse_aux(text: str) -> tuple[dict[str, str], dict[str, str]]:
    """\\newlabel entries -> ({label: number}, {label: \\newlabel line without link target})."""
    numbers, entries = {}, {}
    for line in text.splitlines():
        if not line.startswith("\\newlabel{"):
            continue
        name, k = _braced(line, len("\\newlabel"))
        if k >= len(line) or line[k] != "{":
            continue
        payload, _ = _braced(line, k)
        fields, j = [], 0
        while j < len(payload) and payload[j] == "{":
            f, j = _braced(payload, j)
            fields.append(f)
        if not fields:
            continue
        numbers[name] = fields[0]
        # Keep number/page/title, drop the hyperref anchor: the preview has no such target.
        fields = (fields + ["", "", "", "", ""])[:5]
        fields[3] = ""
        entries[name] = "\\newlabel{%s}{%s}" % (name, "".join("{%s}" % f for f in fields))
    return numbers, entries


def build_index(p: Project) -> RefIndex:
    idx = RefIndex()
    for i, atom in p.atoms.items():
        body = strip_comments(atom.body)
        for m in LABEL_RE.finditer(body):
            idx.labels.setdefault(m.group(1).strip(), []).append(i)
        refs = [k for m in REF_RE.finditer(body) for k in _keys(m.group(1))]
        if refs:
            idx.refs[i] = list(dict.fromkeys(refs))
        cites = [k for m in CITE_RE.finditer(body) for k in _keys(m.group(1))]
        if cites:
            idx.cites[i] = list(dict.fromkeys(cites))
    # Labels in hand-written .tex files (main.tex, sections) are valid targets too.
    for tex in sorted(p.root.glob("*.tex")):
        for m in LABEL_RE.finditer(strip_comments(tex.read_text(errors="replace"))):
            idx.file_labels.setdefault(m.group(1).strip(), []).append(tex.name)
    files = bib_files(p)
    if files:
        idx.bib_keys = {m.group(2) for f in files for m in BIB_ENTRY_RE.finditer(f.read_text(errors="replace"))
                        if m.group(1).lower() not in ("comment", "string", "preamble")}
    idx.aux = paper_aux(p)
    if idx.aux:
        idx.paper, idx.paper_entries = parse_aux(idx.aux.read_text(errors="replace"))
    return idx


def preview_labels(p: Project, ids: list[str], idx: RefIndex | None = None) -> list[str]:
    """\\newlabel lines for labels the previewed atoms refer to but don't define:
    the paper's number when the compiled paper has it, otherwise the defining
    atom's id (so a preview never shows ??)."""
    idx = idx or build_index(p)
    inside = {label for i in ids for label, owners in idx.labels.items() if i in owners}
    out, seen = [], set(inside)
    for i in ids:
        for label in idx.refs.get(i, []):
            if label in seen:
                continue
            seen.add(label)
            if label in idx.paper_entries:
                out.append(idx.paper_entries[label] + f"  % number from {p.rel(idx.aux)}")
                if label + "@cref" in idx.paper_entries:
                    out.append(idx.paper_entries[label + "@cref"])
            elif label in idx.labels:
                owner = idx.labels[label][0]
                out.append("\\newlabel{%s}{{%s}{}{}{}{}}  %% defined in atoms/%s.tex" % (label, owner, owner))
    return out
