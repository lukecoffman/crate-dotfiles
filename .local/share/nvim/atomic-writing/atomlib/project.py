"""A project on disk: atoms, semantic edges, views, and (disposable) sync state.

Authored, version-controlled content:

    atoms/*.tex     the atoms themselves
    graph.yaml      semantic edges  [source, relation, target]
    views.yaml      named ordered selections of atoms (+ optional target file)
    atomic.yaml     project settings (preview preamble, extra atom types)

Disposable state (deleting it never loses research content):

    .atomic/state.json     last synchronized body hash per (atom, manuscript file)
    .atomic/ui-state.json  Neovim graph state
    build/                 previews and PDFs
"""

from __future__ import annotations

import json
import os
import re
from dataclasses import dataclass, field
from pathlib import Path

import yaml

from . import manuscript
from .atoms import ID_RE, Atom, AtomError, id_sort_key, load_atom, register_types, yaml_scalar
from .manuscript import Block, ManuscriptError, Segment

CONFIG = "atomic.yaml"
GRAPH = "graph.yaml"
VIEWS = "views.yaml"
ATOMS_DIR = "atoms"
STATE_PATH = ".atomic/state.json"
VIEW_NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")

# relation -> (which end is drawn upstream/above, phrase seen from the target)
# Every edge is stored as a sentence: [T019, uses, D004] = "T019 uses D004".
RELATIONS: dict[str, tuple[str, str]] = {
    "uses": ("dst", "used by"),
    "supports": ("src", "supported by"),
    "motivates": ("src", "motivated by"),
    "elaborates": ("dst", "elaborated by"),
    "contradicts": ("src", "contradicted by"),
    "alternative_to": ("src", "alternative to"),
    "related": ("src", "related"),
    "merged_into": ("src", "merged from"),
    "split_from": ("dst", "split into"),
}
SYMMETRIC = {"alternative_to", "related"}


class ProjectError(Exception):
    pass


@dataclass
class Edge:
    src: str
    rel: str
    dst: str
    origin: str = "graph"  # "graph" (graph.yaml) or "header" (the source atom's metadata)

    @property
    def upstream(self) -> str:
        return self.dst if RELATIONS.get(self.rel, ("src",))[0] == "dst" else self.src

    @property
    def downstream(self) -> str:
        return self.src if self.upstream == self.dst else self.dst


@dataclass
class View:
    name: str
    atoms: list[str]
    file: str | None = None
    title: str = ""


@dataclass
class Project:
    root: Path
    config: dict = field(default_factory=dict)
    atoms: dict[str, Atom] = field(default_factory=dict)
    atom_errors: dict[str, str] = field(default_factory=dict)  # atom id -> parse error
    edges: list[Edge] = field(default_factory=list)
    graph_errors: list[str] = field(default_factory=list)
    views: dict[str, View] = field(default_factory=dict)
    view_errors: list[str] = field(default_factory=list)
    state: dict[str, dict[str, str]] = field(default_factory=dict)  # id -> {file: hash}
    # Manuscript files targeted by views (filled by load_manuscripts()).
    texts: dict[str, str] = field(default_factory=dict)
    segments: dict[str, list[Segment]] = field(default_factory=dict)
    file_errors: dict[str, str] = field(default_factory=dict)

    @property
    def atoms_dir(self) -> Path:
        return self.root / ATOMS_DIR

    # ------------------------------------------------------------------ queries

    def known_ids(self) -> set[str]:
        """Every id that is or was in use, so it is never handed out again."""
        refs = {e.src for e in self.edges} | {e.dst for e in self.edges}
        refs |= {a for v in self.views.values() for a in v.atoms}
        return set(self.atoms) | set(self.atom_errors) | set(self.state) | refs | {p.stem for p in self.atoms_dir.glob("*.tex")}

    def require(self, atom_id: str) -> Atom:
        if atom_id not in self.atoms:
            if atom_id in self.atom_errors:
                raise ProjectError(self.atom_errors[atom_id])
            raise ProjectError(f"no atom {atom_id}")
        return self.atoms[atom_id]

    def view(self, name: str) -> View:
        if name not in self.views:
            raise ProjectError(f"no view {name!r} (views: {', '.join(self.views) or 'none'})")
        return self.views[name]

    def edges_of(self, atom_id: str) -> list[Edge]:
        return [e for e in self.edges if atom_id in (e.src, e.dst)]

    def views_of(self, atom_id: str) -> list[tuple[str, int]]:
        return [(v.name, v.atoms.index(atom_id) + 1) for v in self.views.values() if atom_id in v.atoms]

    def targets(self) -> dict[str, View]:
        """Manuscript file -> the view that materializes into it (first one wins)."""
        out: dict[str, View] = {}
        for v in self.views.values():
            if v.file and v.file not in out:
                out[v.file] = v
        return out

    def rel(self, path: Path) -> str:
        try:
            return str(path.relative_to(self.root))
        except ValueError:
            return str(path)

    # -------------------------------------------------------------- manuscripts

    def load_manuscripts(self) -> None:
        self.texts.clear(), self.segments.clear(), self.file_errors.clear()
        for file in self.targets():
            path = self.root / file
            if not path.exists():
                continue
            text = path.read_text()
            self.texts[file] = text
            try:
                self.segments[file] = manuscript.parse(text, file)
            except ManuscriptError as e:
                self.file_errors[file] = str(e)

    def block_locations(self) -> dict[str, list[tuple[str, Block]]]:
        locs: dict[str, list[tuple[str, Block]]] = {}
        for file, segs in self.segments.items():
            for b in manuscript.blocks(segs):
                locs.setdefault(b.id, []).append((file, b))
        return locs

    # -------------------------------------------------------------------- edits

    def link(self, src: str, dst: str, rel: str) -> str:
        """Add src -rel-> dst. One relation per pair of atoms: an edge already stored in
        graph.yaml between the two (either direction) is replaced."""
        if rel not in RELATIONS:
            raise ProjectError(f"unknown relation {rel!r}; known: {', '.join(RELATIONS)}")
        if src == dst:
            raise ProjectError("an atom cannot be linked to itself")
        for a in (src, dst):
            self.require(a)
        old = [e for e in self.edges if {e.src, e.dst} == {src, dst} and e.origin == "graph"]
        self.edges = [e for e in self.edges if e not in old]
        self.edges.append(Edge(src, rel, dst))
        self.save_graph()
        if old and (old[0].src, old[0].rel, old[0].dst) != (src, rel, dst):
            return f"relinked {src} {rel} {dst} (was: {old[0].src} {old[0].rel} {old[0].dst})"
        return f"linked {src} {rel} {dst}" if not old else f"already linked: {src} {rel} {dst}"

    def unlink(self, a: str, b: str) -> list[str]:
        """Remove every edge between a and b (either direction), including ones
        declared in an atom header (that header line is rewritten)."""
        from .atoms import set_header_field

        gone = [e for e in self.edges if {e.src, e.dst} == {a, b}]
        if not gone:
            raise ProjectError(f"no edge between {a} and {b}")
        self.edges = [e for e in self.edges if e not in gone]
        if any(e.origin == "graph" for e in gone):
            self.save_graph()
        msgs = []
        for e in gone:
            if e.origin == "header":
                atom = self.atoms[e.src]
                keep = [x for x in _as_list(atom.meta.get(e.rel)) if x != e.dst]
                set_header_field(atom.path, e.rel, keep)
                msgs.append(f"unlinked {e.src} {e.rel} {e.dst} (edited the header of atoms/{e.src}.tex)")
            else:
                msgs.append(f"unlinked {e.src} {e.rel} {e.dst}")
        return msgs

    # ------------------------------------------------------------------ saving

    def save_graph(self) -> None:
        edges = sorted((e for e in self.edges if e.origin == "graph"), key=lambda e: (id_sort_key(e.src), id_sort_key(e.dst)))
        lines = [f"  - [{e.src}, {e.rel}, {e.dst}]" for e in edges]
        body = "edges:\n" + "\n".join(lines) + "\n" if lines else "edges: []\n"
        _write(self.root / GRAPH, _leading_comments(self.root / GRAPH, GRAPH_HEADER) + body)

    def save_views(self) -> None:
        out = []
        for v in self.views.values():
            out.append(f"  {yaml_scalar(v.name)}:")
            if v.title:
                out.append(f"    title: {yaml_scalar(v.title)}")
            if v.file:
                out.append(f"    file: {yaml_scalar(v.file)}")
            if v.atoms:
                out.append("    atoms:")
                out += [f"      - {a}" for a in v.atoms]
            else:
                out.append("    atoms: []")
        body = "views:\n" + "\n".join(out) + "\n" if out else "views: {}\n"
        text = _leading_comments(self.root / VIEWS, VIEWS_HEADER) + body
        parse_views(text)  # never write something we cannot read back
        _write(self.root / VIEWS, text)

    def save_state(self) -> None:
        clean = {i: dict(sorted(f.items())) for i, f in sorted(self.state.items(), key=lambda kv: id_sort_key(kv[0])) if f}
        _write(self.root / STATE_PATH, json.dumps(clean, indent=2) + "\n")


GRAPH_HEADER = """\
# Semantic relationships between atoms, one per line: [source, relation, target].
# Read each as a sentence: [T019, uses, D004] = "T019 uses D004".
# Relations: uses supports motivates elaborates contradicts alternative_to related
#            merged_into split_from
# Exposition order is NOT stored here; it belongs to views (views.yaml).
"""

VIEWS_HEADER = """\
# Views: named, ordered selections of atoms. An atom may be in any number of views, or none.
# Removing an atom from a view never deletes the atom.
# file: (optional) the ordinary .tex file the view materializes into.
"""

CONFIG_TEMPLATE = """\
# Atomic writing project settings.
#
# preamble: file whose preamble (text before \\begin{document}) previews use.
#           Default: preamble.tex if it exists, else main.tex's preamble.
# preamble: preamble.tex
#
# Extra atom types (ID prefix: name), e.g.
# types:
#   R: remark
"""


def _leading_comments(path: Path, default: str) -> str:
    if not path.exists():
        return default
    lines = []
    for line in path.read_text().splitlines(keepends=True):
        if line.startswith("#") or (lines and not line.strip()):
            lines.append(line)
        else:
            break
    while lines and not lines[-1].strip():
        lines.pop()
    return "".join(lines) or default


def _write(path: Path, text: str) -> None:
    """Write via a temporary file so a crash never leaves a half-written file."""
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(f".{path.name}.tmp")
    tmp.write_text(text)
    os.replace(tmp, path)


def _as_list(v) -> list[str]:
    if v is None:
        return []
    return [str(x) for x in v] if isinstance(v, list) else [str(v)]


def parse_graph(text: str, source: str = GRAPH) -> tuple[list[Edge], list[str]]:
    try:
        data = yaml.safe_load(text) or {}
    except yaml.YAMLError as e:
        raise ProjectError(f"{source}: malformed YAML: {e}") from None
    if not isinstance(data, dict) or not isinstance(data.get("edges", []), list):
        raise ProjectError(f"{source}: expected a mapping with an 'edges:' list")
    edges, errors = [], []
    for n, item in enumerate(data.get("edges") or [], start=1):
        if not (isinstance(item, list) and len(item) == 3 and all(isinstance(x, str) for x in item)):
            errors.append(f"{source}: edge {n} must be [source, relation, target], got {item!r}")
            continue
        edges.append(Edge(item[0], item[1], item[2]))
    return edges, errors


def parse_views(text: str, source: str = VIEWS) -> dict[str, View]:
    try:
        data = yaml.safe_load(text) or {}
    except yaml.YAMLError as e:
        raise ProjectError(f"{source}: malformed YAML: {e}") from None
    raw = data.get("views") if isinstance(data, dict) else None
    if raw is None:
        raw = {}
    if not isinstance(raw, dict):
        raise ProjectError(f"{source}: expected 'views:' to be a mapping of view name -> view")
    views: dict[str, View] = {}
    for name, spec in raw.items():
        name = str(name)
        if not VIEW_NAME_RE.match(name):
            raise ProjectError(f"{source}: invalid view name {name!r} (letters, digits, . _ -)")
        spec = spec or {}
        if isinstance(spec, list):
            spec = {"atoms": spec}
        if not isinstance(spec, dict):
            raise ProjectError(f"{source}: view {name} must be a mapping")
        atoms = spec.get("atoms") or []
        if not isinstance(atoms, list) or not all(isinstance(a, str) for a in atoms):
            raise ProjectError(f"{source}: 'atoms' of view {name} must be a list of atom ids")
        file = spec.get("file")
        views[name] = View(name, list(atoms), str(file) if file else None, str(spec.get("title") or ""))
    return views


def find_root(start: Path) -> Path:
    for d in [start, *start.parents]:
        if (d / CONFIG).exists():
            return d
    raise ProjectError(f"no {CONFIG} found in {start} or any parent directory (run 'atom init')")


def load_state(root: Path) -> dict[str, dict[str, str]]:
    path = root / STATE_PATH
    if not path.exists():
        return {}
    try:
        data = json.loads(path.read_text())
    except json.JSONDecodeError:
        return {}  # disposable: a corrupt baseline only means "no baseline" (reported by check)
    return {i: f for i, f in data.items() if isinstance(f, dict)}


def load_project(root: Path) -> Project:
    try:
        config = yaml.safe_load((root / CONFIG).read_text()) or {}
    except yaml.YAMLError as e:
        raise ProjectError(f"{CONFIG}: malformed YAML: {e}") from None
    if not isinstance(config, dict):
        raise ProjectError(f"{CONFIG}: expected a mapping")
    try:
        register_types(config.get("types") or {})
    except AtomError as e:
        raise ProjectError(str(e)) from None
    p = Project(root, config, state=load_state(root))
    for path in sorted(p.atoms_dir.glob("*.tex")):
        try:
            p.atoms[path.stem] = load_atom(path)
        except AtomError as e:
            p.atom_errors[path.stem] = str(e)
    if (root / GRAPH).exists():
        p.edges, p.graph_errors = parse_graph((root / GRAPH).read_text())
    if (root / VIEWS).exists():
        p.views = parse_views((root / VIEWS).read_text())
    # Edges declared in atom headers, e.g. "% uses: [D004, L011]".
    stored = {(e.src, e.dst) for e in p.edges}
    for i, atom in p.atoms.items():
        for rel in RELATIONS:
            for dst in _as_list(atom.meta.get(rel)):
                if (i, dst) not in stored:
                    p.edges.append(Edge(i, rel, dst, "header"))
                    stored.add((i, dst))
    return p


def is_atom_id(s: str) -> bool:
    return bool(ID_RE.match(s))
