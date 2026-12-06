"""Atom-level operations: create, archive, delete, split, merge.

None of these silently destroys text: archive is the default way to retire an
atom, merge archives the originals, and delete refuses while anything still
refers to the atom.
"""

from __future__ import annotations

from .atoms import ARCHIVED, canonical, create_atom, load_atom, set_header_field, type_of_name, write_body
from .project import Project, ProjectError


def new_atom(p: Project, type_name: str, title: str = "", link: str | None = None, rel: str = "related",
             view: str | None = None, after: str | None = None, body: str | None = None) -> tuple[str, list[str]]:
    """Create an atom; optionally link it from `link` and insert it into a view (after `after`)."""
    if link:
        p.require(link)
    if view:
        p.view(view)
    path = create_atom(p.atoms_dir, type_name, title, p.known_ids(), body)
    new_id = path.stem
    p.atoms[new_id] = load_atom(path)
    msgs = [f"created {p.rel(path)}"]
    if link:
        msgs.append(p.link(link, new_id, rel))
    if view:
        msgs.append(view_add(p, view, [new_id], after=after))
    return new_id, msgs


def set_status(p: Project, atom_id: str, status: str) -> str:
    atom = p.require(atom_id)
    set_header_field(atom.path, "status", status)
    return f"{atom_id} status: {status}"


def set_title(p: Project, atom_id: str, title: str) -> str:
    atom = p.require(atom_id)
    set_header_field(atom.path, "title", title)
    return f"{atom_id} title: {title}"


def archive(p: Project, atom_id: str) -> str:
    atom = p.require(atom_id)
    if atom.archived:
        return f"{atom_id} is already archived"
    set_header_field(atom.path, "status", ARCHIVED)
    if atom.status:
        set_header_field(atom.path, "archived_from", atom.status)
    views = [name for name, _ in p.views_of(atom_id)]
    note = f" (still listed in view {', '.join(views)})" if views else ""
    return f"archived {atom_id}{note}"


def unarchive(p: Project, atom_id: str) -> str:
    atom = p.require(atom_id)
    if not atom.archived:
        return f"{atom_id} is not archived"
    prev = atom.meta.get("archived_from")
    if not prev:
        t = type_of_name(atom.type)
        prev = t.status if t else "draft"
    set_header_field(atom.path, "status", prev)
    set_header_field(atom.path, "archived_from", None)
    return f"unarchived {atom_id} (status: {prev})"


def delete(p: Project, atom_id: str, force: bool = False) -> list[str]:
    """Hard delete. Refuses while edges, views or materialized blocks refer to the
    atom unless force=True, which also removes those edges and view entries."""
    atom = p.require(atom_id)
    edges = p.edges_of(atom_id)
    views = [name for name, _ in p.views_of(atom_id)]
    p.load_manuscripts()
    blocks = [f for f, _ in p.block_locations().get(atom_id, [])]
    if blocks:
        raise ProjectError(f"{atom_id} is materialized in {', '.join(blocks)}; remove it from the view and run 'atom materialize' first")
    if (edges or views) and not force:
        refs = [f"{len(edges)} edge(s)"] if edges else []
        refs += [f"view {', '.join(views)}"] if views else []
        raise ProjectError(f"{atom_id} is referenced by {' and '.join(refs)}; archive it instead, or delete --force")
    msgs = []
    for e in edges:
        if e.origin == "header" and e.src != atom_id:
            msgs += p.unlink(e.src, e.dst)
    p.edges = [e for e in p.edges if atom_id not in (e.src, e.dst)]
    p.save_graph()
    for name in views:
        p.views[name].atoms = [a for a in p.views[name].atoms if a != atom_id]
    if views:
        p.save_views()
    atom.path.unlink()
    p.state.pop(atom_id, None)
    p.save_state()
    return msgs + [f"deleted atoms/{atom_id}.tex" + (f" and its {len(edges)} edge(s)" if edges else "") + (f"; removed from view {', '.join(views)}" if views else "")]


def split(p: Project, atom_id: str, first: int, last: int, cut: bool = True, type_name: str | None = None,
          title: str = "") -> tuple[str, list[str]]:
    """Move (cut=True) or copy lines first..last (1-based, file line numbers, body only)
    of an atom into a new atom. The new atom gets [new, split_from, original]; when
    text is cut, it is also placed right after the original in every view, so
    materialized manuscripts keep the same text."""
    atom = p.require(atom_id)
    lines = atom.path.read_text().splitlines(keepends=True)
    header_lines = atom.header.count("\n")
    if first > last or first <= header_lines or last > len(lines):
        raise ProjectError(f"lines {first}-{last} are not inside the body of atoms/{atom_id}.tex (body starts at line {header_lines + 1})")
    chunk = "".join(lines[first - 1 : last])
    if not canonical(chunk):
        raise ProjectError("the selected lines are empty")
    new_id, msgs = new_atom(p, type_name or atom.type or "prose", title, body=chunk)
    msgs.append(p.link(new_id, atom_id, "split_from"))
    if cut:
        rest = "".join(lines[header_lines : first - 1] + lines[last:])
        write_body(atom, rest)
        for name, _ in p.views_of(atom_id):
            msgs.append(view_add(p, name, [new_id], after=atom_id))
        msgs.append(f"cut lines {first}-{last} from atoms/{atom_id}.tex")
    return new_id, msgs


def merge(p: Project, ids: list[str], into: str | None = None, type_name: str | None = None,
          title: str = "") -> tuple[str, list[str]]:
    """Merge atoms (bodies concatenated in the given order). Into a new atom by
    default, or appended to the existing atom `into`. Every merged-away atom is
    archived and gets [old, merged_into, target]; its edges are copied onto the
    target. Views are not changed (check reports archived atoms still in views)."""
    ids = list(dict.fromkeys(ids))
    for i in ids:
        p.require(i)
    if len(ids) + (1 if into and into not in ids else 0) < 2:
        raise ProjectError("merge needs at least two atoms")
    sources = [i for i in ids if i != into]
    body = "\n\n".join(canonical(p.atoms[i].body) for i in sources if canonical(p.atoms[i].body))
    msgs: list[str] = []
    if into:
        target = p.require(into)
        write_body(target, canonical(target.body) + ("\n\n" + body if body else ""))
        msgs.append(f"appended {', '.join(sources)} to atoms/{into}.tex")
        tid = into
    else:
        first = p.atoms[sources[0]]
        tid, more = new_atom(p, type_name or first.type or "prose", title or first.title, body=body)
        msgs += more
    group = set(sources) | {tid}
    for e in list(p.edges):
        if e.rel in ("merged_into", "split_from"):
            continue
        if e.src in sources and e.dst not in group:
            if not any(x.src == tid and x.dst == e.dst for x in p.edges):
                msgs.append(p.link(tid, e.dst, e.rel))
        elif e.dst in sources and e.src not in group:
            if not any(x.src == e.src and x.dst == tid for x in p.edges):
                msgs.append(p.link(e.src, tid, e.rel))
    for i in sources:
        msgs.append(p.link(i, tid, "merged_into"))
        msgs.append(archive(p, i))
    return tid, msgs


# ------------------------------------------------------------------------ views


def view_create(p: Project, name: str, ids: list[str] | None = None, file: str | None = None, title: str = "") -> str:
    from .project import VIEW_NAME_RE, View

    if not VIEW_NAME_RE.match(name):
        raise ProjectError(f"invalid view name {name!r} (letters, digits, . _ -)")
    if name in p.views:
        raise ProjectError(f"view {name} already exists")
    ids = list(dict.fromkeys(ids or []))
    for i in ids:
        p.require(i)
    if file:
        _check_file(p, file, name)
    p.views[name] = View(name, ids, file, title)
    p.save_views()
    return f"created view {name}" + (f" with {len(ids)} atom(s)" if ids else "") + (f" -> {file}" if file else "")


def _check_file(p: Project, file: str, name: str) -> None:
    if not file.endswith(".tex"):
        raise ProjectError("a view's target file must be a .tex file")
    other = p.targets().get(file)
    if other and other.name != name:
        raise ProjectError(f"{file} is already the target of view {other.name}")
    if file.startswith(("atoms/", "build/", ".atomic/")):
        raise ProjectError(f"{file}: target files must not live in atoms/, build/ or .atomic/")


def view_add(p: Project, name: str, ids: list[str], after: str | None = None, before: str | None = None,
             at: int | None = None) -> str:
    v = p.view(name)
    for i in ids:
        p.require(i)
    new = [i for i in dict.fromkeys(ids) if i not in v.atoms]
    if not new:
        return f"{', '.join(ids)} already in view {name}"
    if after and after in v.atoms:
        k = v.atoms.index(after) + 1
    elif before and before in v.atoms:
        k = v.atoms.index(before)
    elif at is not None:
        k = max(0, min(at - 1, len(v.atoms)))
    else:
        k = len(v.atoms)
    v.atoms[k:k] = new
    p.save_views()
    return f"added {', '.join(new)} to view {name}"


def view_remove(p: Project, name: str, ids: list[str]) -> str:
    v = p.view(name)
    gone = [i for i in ids if i in v.atoms]
    if not gone:
        return f"{', '.join(ids)} not in view {name}"
    v.atoms = [a for a in v.atoms if a not in gone]
    p.save_views()
    return f"removed {', '.join(gone)} from view {name} (the atoms themselves are untouched)"


def view_move(p: Project, name: str, atom_id: str, delta: int | None = None, to: int | None = None,
              after: str | None = None, before: str | None = None) -> str:
    v = p.view(name)
    if atom_id not in v.atoms:
        raise ProjectError(f"{atom_id} is not in view {name}")
    k = v.atoms.index(atom_id)
    v.atoms.pop(k)
    if delta is not None:
        k2 = max(0, min(k + delta, len(v.atoms)))
    elif to is not None:
        k2 = max(0, min(to - 1, len(v.atoms)))
    elif after:
        k2 = v.atoms.index(after) + 1
    elif before:
        k2 = v.atoms.index(before)
    else:
        k2 = k
    v.atoms.insert(k2, atom_id)
    p.save_views()
    return f"{atom_id} is now #{k2 + 1} of {len(v.atoms)} in view {name}"


def view_set(p: Project, name: str, ids: list[str]) -> str:
    v = p.view(name)
    for i in ids:
        p.require(i)
    v.atoms = list(dict.fromkeys(ids))
    p.save_views()
    return f"view {name}: {' '.join(v.atoms) or '(empty)'}"


def view_rename(p: Project, old: str, new: str) -> str:
    from .project import VIEW_NAME_RE

    v = p.view(old)
    if not VIEW_NAME_RE.match(new):
        raise ProjectError(f"invalid view name {new!r}")
    if new in p.views:
        raise ProjectError(f"view {new} already exists")
    p.views = {(new if k == old else k): val for k, val in p.views.items()}
    v.name = new
    p.save_views()
    return f"renamed view {old} -> {new}"


def view_delete(p: Project, name: str) -> str:
    v = p.view(name)
    del p.views[name]
    p.save_views()
    note = f"; {v.file} was left as it is" if v.file else ""
    return f"deleted view {name} ({len(v.atoms)} atom(s) untouched{note})"


def view_file(p: Project, name: str, file: str | None, title: str | None = None) -> str:
    v = p.view(name)
    if file:
        _check_file(p, file, name)
    v.file = file or None
    if title is not None:
        v.title = title
    p.save_views()
    return f"view {name} -> {file}" if file else f"view {name} no longer materializes into a file"
