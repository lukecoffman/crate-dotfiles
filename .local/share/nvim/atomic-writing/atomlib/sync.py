"""Synchronization between atoms/*.tex and materialized manuscript files.

A view with `file: main-results.tex` materializes into that file: each atom
becomes a block of real LaTeX between invisible marker comments

    % <atom id="T019">
    ...body...
    % </atom>

For every (atom, file) location there are three versions of the body:

    A0      last synchronized body (only its hash, in .atomic/state.json)
    A_atom  body in atoms/ID.tex
    A_file  body between the markers in the manuscript file

Comparing A_atom and A_file with A0 gives clean / atom modified /
manuscript modified / conflict. Nothing is ever merged automatically and
text outside markers is never deleted.
"""

from __future__ import annotations

import re
from dataclasses import dataclass

from . import manuscript
from .atoms import body_hash, canonical, create_atom, id_sort_key, resolve_prefix, write_body
from .manuscript import Block, Segment, Text, block_body, make_block
from .project import Project, View

CLEAN = "clean"
ATOM_MODIFIED = "atom modified"
MANUSCRIPT_MODIFIED = "manuscript modified"
CONFLICT = "conflict"
NOT_MATERIALIZED = "not materialized"
UNPLACED = "in no materialized view"
ORPHAN = "orphan block"  # block in a manuscript, but no atoms/ID.tex
STRAY = "not in view"  # block in a manuscript whose view does not list the atom
MISSING = "missing atom"  # listed in a view, but no atoms/ID.tex
BROKEN = "atom error"  # atoms/ID.tex could not be parsed
FILE_ERROR = "file error"  # the manuscript file could not be parsed


@dataclass
class Status:
    id: str
    state: str
    file: str | None
    note: str = ""


def compare(atom_body: str, file_body: str, base: str | None) -> str:
    h_atom, h_file = body_hash(atom_body), body_hash(file_body)
    if base is None and not canonical(file_body) and h_atom != h_file:
        return NOT_MATERIALIZED  # an empty block with no history is a placeholder
    if h_atom == h_file:
        return CLEAN
    if base is None:
        return CONFLICT  # no baseline: impossible to tell which side changed
    if h_file == base:
        return ATOM_MODIFIED
    if h_atom == base:
        return MANUSCRIPT_MODIFIED
    return CONFLICT


def _base(p: Project, atom_id: str, file: str) -> str | None:
    return p.state.get(atom_id, {}).get(file)


def classify(p: Project, include_unplaced: bool = False) -> list[Status]:
    """One status per (atom, manuscript file) location. Read-only."""
    if not p.segments and not p.file_errors:
        p.load_manuscripts()
    out: list[Status] = []
    for file, view in p.targets().items():
        listed = list(dict.fromkeys(view.atoms))
        if file in p.file_errors:
            out += [Status(a, FILE_ERROR, file) for a in listed]
            continue
        blocks = {b.id: b for b in manuscript.blocks(p.segments.get(file, []))}
        for a in listed:
            if a in p.atom_errors:
                out.append(Status(a, BROKEN, file))
            elif a not in p.atoms:
                out.append(Status(a, MISSING, file, f"listed in view {view.name}"))
            elif a not in blocks:
                out.append(Status(a, NOT_MATERIALIZED, file))
            else:
                base = _base(p, a, file)
                st = Status(a, compare(p.atoms[a].body, blocks[a].body, base), file)
                if st.state == CONFLICT and base is None:
                    st.note = "no baseline"
                out.append(st)
        for b in blocks.values():
            if b.id in listed:
                continue
            if b.id not in p.atoms:
                out.append(Status(b.id, ORPHAN, file))
            else:
                out.append(Status(b.id, STRAY, file, f"view {view.name} does not list it"))
    if include_unplaced:
        placed = {s.id for s in out}
        out += [Status(i, UNPLACED, None) for i in p.atoms if i not in placed]
    out.sort(key=lambda s: (id_sort_key(s.id), s.file or ""))
    return out


def conflict_message(atom_id: str, file: str) -> str:
    return (
        f"CONFLICT {atom_id}\n\n"
        f"Both representations changed since the last synchronization:\n\n"
        f"  atoms/{atom_id}.tex\n  {file}\n\n"
        f"No files were overwritten."
    )


def _record(p: Project, atom_id: str, file: str, body: str) -> bool:
    h = body_hash(body)
    changed = p.state.get(atom_id, {}).get(file) != h
    p.state.setdefault(atom_id, {})[file] = h
    return changed


def _refuse_if_unparsable(p: Project) -> list[str]:
    return [f"error: {e}\n  refusing to synchronize until this is fixed" for e in p.file_errors.values()]


# --------------------------------------------------------------------------- sync


def sync(p: Project) -> tuple[list[str], bool]:
    """Pull collaborator edits from manuscript files into atom bodies. Returns (messages, ok)."""
    p.load_manuscripts()
    if errors := _refuse_if_unparsable(p):
        return errors, False
    msgs: list[str] = []
    ok = True
    changed = False
    locs = p.block_locations()
    by_atom: dict[str, list[Status]] = {}
    for st in classify(p):
        if st.id in p.atoms and st.state in (CLEAN, MANUSCRIPT_MODIFIED, CONFLICT, ATOM_MODIFIED):
            by_atom.setdefault(st.id, []).append(st)
    for i, sts in by_atom.items():
        body_in = {f: b.body for f, b in locs.get(i, [])}
        if conflicts := [s for s in sts if s.state == CONFLICT]:
            msgs += [conflict_message(i, s.file) for s in conflicts]
            ok = False
            continue
        pulled = [s for s in sts if s.state == MANUSCRIPT_MODIFIED]
        if len({canonical(body_in[s.file]) for s in pulled}) > 1:
            msgs.append(
                f"CONFLICT {i}\n\nCollaborators changed it differently in {', '.join(s.file for s in pulled)}.\n\n"
                "No files were overwritten."
            )
            ok = False
            continue
        for s in sts:
            if s.state == CLEAN:
                changed |= _record(p, i, s.file, body_in[s.file])
            elif s.state == ATOM_MODIFIED:
                msgs.append(f"skipped {i}  atom modified (run 'atom materialize' to push it into {s.file})")
        if pulled:
            new = body_in[pulled[0].file]
            write_body(p.atoms[i], new)
            for s in pulled:
                changed |= _record(p, i, s.file, new)
            others = [s.file for s in sts if s not in pulled]
            msgs.append(f"pulled  {i}  {pulled[0].file} -> atoms/{i}.tex" + (f" (also in {', '.join(others)}: run 'atom materialize')" if others else ""))
    if changed:
        p.save_state()
    return msgs or ["nothing to sync"], ok


# -------------------------------------------------------------------- materialize


def _remove(segs: list[Segment], atom_id: str) -> list[Segment]:
    i = next(k for k, s in enumerate(segs) if isinstance(s, Block) and s.id == atom_id)
    rest = segs[i + 1 :]
    if rest and isinstance(rest[0], Text) and rest[0].text.startswith("\n"):
        rest = [Text(rest[0].text[1:], 0), *rest[1:]]
    return segs[:i] + rest


def _reorder(segs: list[Segment], order: list[str]) -> list[Segment] | None:
    """Put blocks in view order. Only when nothing but whitespace lies between them."""
    idx = [k for k, s in enumerate(segs) if isinstance(s, Block)]
    first, last = idx[0], idx[-1]
    middle = segs[first : last + 1]
    if any(isinstance(s, Text) and s.text.strip() for s in middle):
        return None
    by_id = {b.id: b for b in manuscript.blocks(middle)}
    ordered = [by_id[a] for a in order if a in by_id] + [b for b in by_id.values() if b.id not in order]
    new_middle: list[Segment] = []
    for k, b in enumerate(ordered):
        new_middle += [Text("\n", 0), b] if k else [b]
    return segs[:first] + new_middle + segs[last + 1 :]


ANCHOR_RE = re.compile(r"^\s*\\(bibliography|bibliographystyle|end\{document\})(?![A-Za-z])")


def _insert(segs: list[Segment], new: Block, order: list[str]) -> list[Segment]:
    """Insert after the preceding atom (view order), else before the following one,
    else before \\bibliography / \\end{document}, else at the end of the file."""
    present = {s.id: k for k, s in enumerate(segs) if isinstance(s, Block)}
    pos = order.index(new.id)
    for prev in reversed(order[:pos]):
        if prev in present:
            k = present[prev]
            return segs[: k + 1] + [Text("\n", 0), new] + segs[k + 1 :]
    for nxt in order[pos + 1 :]:
        if nxt in present:
            k = present[nxt]
            return segs[:k] + [new, Text("\n", 0)] + segs[k:]
    for k, s in enumerate(segs):
        if isinstance(s, Text):
            lines = s.text.splitlines(keepends=True)
            for n, line in enumerate(lines):
                if ANCHOR_RE.match(line):
                    before, after = "".join(lines[:n]), "".join(lines[n:])
                    return segs[:k] + [Text(before, 0), new, Text("\n" + after, 0)] + segs[k + 1 :]
    text = manuscript.render(segs)
    sep = "" if not text or text.endswith("\n\n") else "\n" if text.endswith("\n") else "\n\n"
    return segs + ([Text(sep, 0)] if sep else []) + [new]


def _new_file(view: View) -> list[Segment]:
    """Starting content for a manuscript file that does not exist yet: a plain
    fragment meant to be \\input from main.tex."""
    return [Text(f"\\section{{{view.title}}}\n\n", 0)] if view.title else []


def materialize(p: Project, only: list[str] | None = None) -> tuple[list[str], bool]:
    """Write atom content into the files of views that have `file:`. Returns (messages, ok)."""
    p.load_manuscripts()
    targets = p.targets()
    if only:
        for name in only:
            v = p.view(name)
            if not v.file:
                return [f"error: view {name} has no target file (set one with 'atom view file {name} FILE.tex')"], False
        targets = {f: v for f, v in targets.items() if v.name in only}
    errors = [e for f, e in p.file_errors.items() if f in targets]
    if errors:
        return [f"error: {e}\n  refusing to materialize until this is fixed" for e in errors], False
    statuses = {(s.id, s.file): s for s in classify(p)}
    msgs: list[str] = []
    ok = True
    changed = False

    for file, view in targets.items():
        order = [a for a in dict.fromkeys(view.atoms)]
        segs = list(p.segments.get(file) or _new_file(view))
        listed = set(order)

        # 1. Blocks the view no longer lists: remove only if no text would be lost.
        for b in manuscript.blocks(segs):
            if b.id in listed:
                continue
            atom = p.atoms.get(b.id)
            if atom and canonical(atom.body) == canonical(b.body):
                segs = _remove(segs, b.id)
                p.state.get(b.id, {}).pop(file, None)
                changed = True
                msgs.append(f"removed {b.id}  from {file} (not in view {view.name}; its text is in atoms/{b.id}.tex)")
            else:
                why = "the block differs from" if atom else "there is no"
                msgs.append(f"kept    {b.id}  in {file}: {why} atoms/{b.id}.tex; run 'atom sync' or fix it by hand")
                ok = False

        # 2. Body updates in place.
        for b in manuscript.blocks(segs):
            if b.id not in listed or b.id not in p.atoms:
                continue
            st = statuses.get((b.id, file))
            state = st.state if st else CLEAN
            atom = p.atoms[b.id]
            if state in (ATOM_MODIFIED, NOT_MATERIALIZED):  # NOT_MATERIALIZED here = empty placeholder block
                b.body = block_body(atom.body)
                changed |= _record(p, b.id, file, atom.body)
                msgs.append(f"pushed  {b.id}  atoms/{b.id}.tex -> {file}")
            elif state == CLEAN:
                changed |= _record(p, b.id, file, atom.body)
            elif state == CONFLICT:
                msgs.append(conflict_message(b.id, file))
                ok = False
            elif state == MANUSCRIPT_MODIFIED:
                msgs.append(f"skipped {b.id}  manuscript modified (run 'atom sync' to pull it)")

        # 3. Reorder, 4. insert missing atoms after their view predecessor.
        present = [b.id for b in manuscript.blocks(segs)]
        if present and present != [a for a in order if a in present]:
            reordered = _reorder(segs, order)
            if reordered is None:
                msgs.append(f"kept order of {file}: blocks differ from view order but text lies between them (adopt or move it, then rerun)")
                ok = False
            else:
                segs = reordered
                msgs.append(f"reordered {file}")
        for a in order:
            if a in present or a not in p.atoms:
                if a not in p.atoms:
                    msgs.append(f"skipped {a}  listed in view {view.name} but atoms/{a}.tex is missing or unreadable")
                    ok = False
                continue
            segs = _insert(segs, make_block(a, p.atoms[a].body), order)
            present.append(a)
            changed |= _record(p, a, file, p.atoms[a].body)
            msgs.append(f"added   {a}  -> {file}")

        text = manuscript.render(segs)
        if text != p.texts.get(file):
            path = p.root / file
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
            msgs.append(f"wrote   {file}")
    if changed:
        p.save_state()
    return msgs or ["nothing to materialize"], ok


# -------------------------------------------------------------------------- adopt


def untracked(p: Project) -> list[manuscript.Untracked]:
    if not p.segments and not p.file_errors:
        p.load_manuscripts()
    return [r for f, segs in p.segments.items() for r in manuscript.untracked(segs, f)]


def adopt(p: Project, file: str, type_name: str = "prose", line: int | None = None) -> tuple[list[str], bool]:
    """Turn untracked prose in a materialized file into new atoms, wrapped in
    markers and listed in the file's view next to their neighbours."""
    p.load_manuscripts()
    resolve_prefix(type_name)  # fail early on an unknown type
    view = p.targets().get(file)
    if view is None:
        return [f"error: no view materializes into {file}"], False
    if file in p.file_errors:
        return [f"error: {p.file_errors[file]}\n  refusing to adopt until this is fixed"], False
    segs = p.segments.get(file)
    if segs is None:
        return [f"error: {file} does not exist"], False
    regions = manuscript.untracked(segs, file)
    if line is not None:
        regions = [r for r in regions if r.start <= line <= r.end]
    if not regions:
        return ["no untracked manuscript content" + (f" at {file}:{line}" if line else f" in {file}")], True
    msgs: list[str] = []
    known = p.known_ids()
    out: list[Segment] = []
    for seg in segs:
        if isinstance(seg, Block):
            out.append(seg)
            continue
        lines = seg.text.splitlines(keepends=True)
        cursor = 0
        for r in regions:
            lo, hi = r.start - seg.line, r.end - seg.line
            if not (0 <= lo < len(lines)):
                continue
            path = create_atom(p.atoms_dir, type_name, "", known, body=r.text)
            new_id = path.stem
            known.add(new_id)
            if r.before in view.atoms:
                view.atoms.insert(view.atoms.index(r.before) + 1, new_id)
            elif r.after in view.atoms:
                view.atoms.insert(view.atoms.index(r.after), new_id)
            else:
                view.atoms.append(new_id)
            out.append(Text("".join(lines[cursor:lo]), 0))
            out.append(make_block(new_id, r.text))
            cursor = hi + 1
            _record(p, new_id, file, r.text)
            msgs.append(f"adopted {file}:{r.start}-{r.end} ({r.where()}) as {p.rel(path)}, listed in view {view.name}")
        out.append(Text("".join(lines[cursor:]), 0))
    p.save_views()
    (p.root / file).write_text(manuscript.render(out))
    p.save_state()
    return msgs, True
