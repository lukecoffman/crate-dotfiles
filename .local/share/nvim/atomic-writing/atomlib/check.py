"""Validation. Read-only: returns diagnostics, never writes files.

Disconnected, unused and duplicate-looking atoms are normal and never errors.
"""

from __future__ import annotations

import json
from collections import Counter

from .atoms import ID_RE, TYPES, type_names, type_of_name
from .graph import components
from .project import RELATIONS, STATE_PATH, Project
from .sync import (
    ATOM_MODIFIED,
    CONFLICT,
    MANUSCRIPT_MODIFIED,
    MISSING,
    NOT_MATERIALIZED,
    ORPHAN,
    STRAY,
    classify,
    untracked,
)

ERROR, WARNING, INFO = "error", "warning", "info"
Diagnostic = tuple[str, str]  # (level, message)


def check(p: Project) -> list[Diagnostic]:
    out: list[Diagnostic] = []
    err = lambda m: out.append((ERROR, m))  # noqa: E731
    warn = lambda m: out.append((WARNING, m))  # noqa: E731
    info = lambda m: out.append((INFO, m))  # noqa: E731

    # Atom files.
    for msg in p.atom_errors.values():
        err(msg)
    meta_ids: Counter = Counter()
    for i, atom in p.atoms.items():
        rel = f"atoms/{i}.tex"
        m = ID_RE.match(i)
        if not m:
            err(f"{rel}: filename is not a valid atom id (e.g. P001, PF003)")
        meta_id = atom.meta.get("id")
        meta_ids[str(meta_id)] += 1
        if meta_id is None:
            err(f"{rel}: metadata has no 'id'")
        elif str(meta_id) != i:
            err(f"{rel}: metadata id {meta_id} does not match the filename")
        t = type_of_name(str(atom.meta.get("type") or ""))
        if not atom.meta.get("type"):
            err(f"{rel}: metadata has no 'type'")
        elif t is None:
            err(f"{rel}: unknown type {atom.meta.get('type')!r} (known: {', '.join(sorted(type_names()))})")
        elif m and m.group(1) in TYPES and TYPES[m.group(1)].name != t.name:
            info(f"{rel}: type {t.name!r} differs from what the id prefix {m.group(1)} suggests ({TYPES[m.group(1)].name})")
    for meta_id, n in meta_ids.items():
        if n > 1 and meta_id != "None":
            err(f"duplicate atom id {meta_id} in {n} atom files")

    # Graph.
    for msg in p.graph_errors:
        err(msg)
    pairs: Counter = Counter()
    for e in p.edges:
        where = "graph.yaml" if e.origin == "graph" else f"atoms/{e.src}.tex header"
        if e.rel not in RELATIONS:
            err(f"{where}: unknown relation {e.rel!r} in [{e.src}, {e.rel}, {e.dst}]")
        for end in (e.src, e.dst):
            if end not in p.atoms and end not in p.atom_errors:
                err(f"{where}: edge [{e.src}, {e.rel}, {e.dst}] refers to missing atom {end}")
        pairs[(e.src, e.dst)] += 1
    for (a, b), n in pairs.items():
        if n > 1:
            warn(f"graph.yaml: {n} edges from {a} to {b}; only one relation per ordered pair is expected")

    # Views.
    for msg in p.view_errors:
        err(msg)
    files: Counter = Counter(v.file for v in p.views.values() if v.file)
    for f, n in files.items():
        if n > 1:
            err(f"views.yaml: {n} views materialize into {f}; only the first is used")
    for v in p.views.values():
        for a, n in Counter(v.atoms).items():
            if n > 1:
                warn(f"view {v.name}: {a} appears {n} times; only the first is used")
        for a in dict.fromkeys(v.atoms):
            if a not in p.atoms and a not in p.atom_errors:
                err(f"view {v.name}: {a} does not exist in atoms/")
            elif a in p.atoms and p.atoms[a].archived:
                warn(f"view {v.name}: {a} is archived but still listed")

    # Manuscripts and synchronization.
    p.load_manuscripts()
    for v in p.views.values():
        if v.file and not (p.root / v.file).exists():
            info(f"{v.file}: does not exist yet ('atom materialize' will create it from view {v.name})")
    for msg in p.file_errors.values():
        err(msg)
    for r in untracked(p):
        warn(f"{r.file}:{r.start}: untracked manuscript content {r.where()} ('atom adopt {r.file}' turns it into an atom)")
    for st in classify(p):
        if st.state == MISSING:
            pass  # reported above
        elif st.state == ORPHAN:
            err(f"{st.file}: block {st.id} has no atoms/{st.id}.tex")
        elif st.state == STRAY:
            warn(f"{st.file}: block {st.id} is not in the view ({st.note}); 'atom materialize' removes it if its text is safe in atoms/")
        elif st.state == CONFLICT:
            warn(f"{st.id}: conflict between atoms/{st.id}.tex and {st.file}" + (f" ({st.note})" if st.note else ""))
        elif st.state in (ATOM_MODIFIED, MANUSCRIPT_MODIFIED, NOT_MATERIALIZED):
            info(f"{st.id}: {st.state} ({st.file} out of sync)")
    for i, files_ in p.state.items():
        if not all(isinstance(h, str) and len(h) == 64 for h in files_.values()):
            err(f"{STATE_PATH}: corrupt baseline for {i} (delete that entry; the atom then shows as conflict until both copies agree)")

    # References and citations.
    from .refs import build_index

    idx = build_index(p)
    for label, owners in sorted(idx.labels.items()):
        live = [o for o in owners if not p.atoms[o].archived]
        if len(set(live)) > 1:
            warn(f"label {label} is defined in {len(set(live))} atoms ({', '.join(sorted(set(live)))}); \\ref picks one at random in the paper")
    for i, labels in sorted(idx.refs.items()):
        for label in labels:
            if not idx.defined(label):
                warn(f"atoms/{i}.tex: \\ref{{{label}}} refers to a label that is defined nowhere")
    if idx.bib_keys is not None:
        for i, keys in sorted(idx.cites.items()):
            for k in keys:
                if k not in idx.bib_keys:
                    warn(f"atoms/{i}.tex: \\cite{{{k}}} is not in the bibliography")
    in_paper = {a for v in p.views.values() if v.file for a in v.atoms}
    for v in p.views.values():
        if not v.file:
            continue
        for a in v.atoms:
            for label, owner in idx.targets(a):
                if owner not in in_paper and label not in idx.file_labels and not any(o in in_paper for o in idx.labels[label]):
                    warn(f"view {v.name}: {a} refers to {label} in {owner}, which is in no materialized view (the paper will show ??)")

    # Information only: the graph is allowed to be messy.
    unused = [i for i in p.atoms if not p.atoms[i].archived and not p.edges_of(i) and not p.views_of(i)]
    if unused:
        info(f"{len(unused)} atom(s) with no edges and in no view (fine): {' '.join(sorted(unused))}")
    comps = components(p)
    if len(comps) > 1:
        info(f"{len(comps)} connected components (fine)")
    return out


def check_json(p: Project) -> str:
    return json.dumps([{"level": lvl, "message": msg} for lvl, msg in check(p)], indent=1)
