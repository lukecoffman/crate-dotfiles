"""Command line interface: atom <command> ...  (add --json for machine-readable output)"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

from . import graph, ops, preview
from .atoms import TYPES, AtomError, body_start_line, id_sort_key
from .check import ERROR, check
from .project import (
    ATOMS_DIR, CONFIG, CONFIG_TEMPLATE, GRAPH, GRAPH_HEADER, RELATIONS, STATE_PATH, VIEWS, VIEWS_HEADER,
    Project, ProjectError, find_root, load_project,
)
from .sync import CLEAN, CONFLICT, UNPLACED, adopt, classify, materialize, sync, untracked

MAIN_TEX = """\
\\documentclass{article}
\\input{macros}

\\begin{document}

% Materialized views are ordinary .tex files; \\input the ones you want, e.g.
% \\input{main-results}

\\bibliographystyle{plain}
\\bibliography{refs}

\\end{document}
"""

MACROS_TEX = """\
\\usepackage{amsmath,amssymb,amsthm}
\\newtheorem{theorem}{Theorem}
\\newtheorem{lemma}[theorem]{Lemma}
\\newtheorem{claim}[theorem]{Claim}
\\theoremstyle{definition}
\\newtheorem{definition}[theorem]{Definition}
\\newtheorem{example}[theorem]{Example}
"""

REFS_BIB = "% BibTeX entries\n"


class Out:
    """Collects messages and data; prints text or one JSON object at the end."""

    def __init__(self, as_json: bool):
        self.json = as_json
        self.data: dict = {}
        self.msgs: list[str] = []

    def say(self, *msgs: str) -> None:
        self.msgs += [m for m in msgs if m]
        if not self.json:
            for m in msgs:
                if m:
                    print(m)

    def done(self, ok: bool = True) -> int:
        if self.json:
            print(json.dumps({"ok": ok, "messages": self.msgs, **self.data}))
        return 0 if ok else 1


def table(rows: list[list[str]]) -> str:
    widths = [max(len(r[c]) for r in rows) for c in range(len(rows[0]))]
    return "\n".join("  ".join(cell.ljust(w) for cell, w in zip(r, widths)).rstrip() for r in rows)


def load() -> Project:
    return load_project(find_root(Path.cwd()))


def ids_arg(s: str | None) -> list[str]:
    return [x for x in re.split(r"[,\s]+", s or "") if x]


# ------------------------------------------------------------------------ commands


def cmd_init(a, out: Out) -> int:
    root = Path.cwd()
    created = []
    for d in (ATOMS_DIR, ".atomic", preview.PREVIEW_DIR):
        if not (root / d).exists():
            (root / d).mkdir(parents=True)
            created.append(d + "/")
    files = [(CONFIG, CONFIG_TEMPLATE), (GRAPH, GRAPH_HEADER + "edges: []\n"), (VIEWS, VIEWS_HEADER + "views: {}\n"), (STATE_PATH, "{}\n")]
    if not a.no_paper and not (root / "main.tex").exists():
        files += [("main.tex", MAIN_TEX), ("macros.tex", MACROS_TEX), ("refs.bib", REFS_BIB)]
    for rel, content in files:
        if not (root / rel).exists():
            (root / rel).write_text(content)
            created.append(rel)
    out.say("created:\n  " + "\n  ".join(created) if created else "nothing to do; everything already exists")
    if created and not (root / ".gitignore").exists():
        out.say("tip: add 'build/' and '.atomic/ui-state.json' to .gitignore (state.json is worth committing)")
    return out.done()


def cmd_new(a, out: Out) -> int:
    from .atoms import set_header_field

    p = load()
    title = " ".join(a.title or [])
    body = None
    if a.body:
        body = sys.stdin.read() if a.body == "-" else Path(a.body).read_text()
    fields = []
    for kv in a.set or []:
        key, sep, value = kv.partition("=")
        if not sep or not re.fullmatch(r"[A-Za-z_][\w-]*", key) or key in ("id", "type"):
            raise ProjectError(f"--set takes KEY=VALUE (not id/type), got {kv!r}")
        fields.append((key, value))
    new_id, msgs = ops.new_atom(p, a.type, title, link=a.link, rel=a.rel, view=a.view, after=a.after, body=body)
    path = p.atoms_dir / f"{new_id}.tex"
    if a.status:
        fields.insert(0, ("status", a.status))
    for key, value in fields:
        set_header_field(path, key, value)
    out.data.update(id=new_id, path=str(path), line=body_start_line(path))
    out.say(*msgs)
    if a.edit:
        editor = os.environ.get("EDITOR")
        if not editor:
            out.say("$EDITOR is not set; not opening the file")
        else:
            return subprocess.call([*editor.split(), str(path)])
    return out.done()


def cmd_list(a, out: Out) -> int:
    p = load()
    atoms = [p.atoms[i] for i in sorted(p.atoms, key=id_sort_key) if a.all or not p.atoms[i].archived]
    if out.json:
        out.data["atoms"] = [
            {
                "id": x.id, "type": x.type, "status": x.status, "title": x.title, "file": p.rel(x.path),
                "views": [v for v, _ in p.views_of(x.id)], "edges": len(p.edges_of(x.id)), "mtime": x.mtime,
                **({"body": x.body[:2000]} if a.bodies else {}),
            }
            for x in atoms
        ]
        return out.done()
    rows = [["ID", "TYPE", "STATUS", "EDGES", "VIEWS", "TITLE"]]
    for x in atoms:
        rows.append([x.id, x.type, x.status, str(len(p.edges_of(x.id))), ",".join(v for v, _ in p.views_of(x.id)) or "-", x.title])
    for i in sorted(p.atom_errors, key=id_sort_key):
        rows.append([i, "?", "?", "?", "?", "(unreadable metadata; see 'atom check')"])
    print(table(rows))
    return 0


def cmd_show(a, out: Out) -> int:
    p = load()
    p.require(a.id)
    info = graph.node_info(p, a.id)
    if out.json:
        out.data["atom"] = info
        return out.done()
    print(f"{a.id}  {info['title']}\n\ntype:    {info['type']}\nstatus:  {info['status']}\nfile:    {info['file']}\n")
    for rel, dst in info["out"]:
        print(f"  {a.id} {rel} {dst}")
    for rel, src in info["in"]:
        print(f"  {src} {rel} {a.id}")
    print("\nviews:   " + (", ".join(f"{v} (#{n})" for v, n in info["views"]) or "none"))
    return 0


def cmd_set(a, out: Out) -> int:
    p = load()
    fn = {"status": ops.set_status, "title": ops.set_title}[a.field]
    out.say(fn(p, a.id, " ".join(a.value)))
    return out.done()


def cmd_archive(a, out: Out) -> int:
    p = load()
    out.say(*[(ops.unarchive if a.undo else ops.archive)(p, i) for i in a.ids])
    return out.done()


def cmd_delete(a, out: Out) -> int:
    out.say(*ops.delete(load(), a.id, a.force))
    return out.done()


def cmd_link(a, out: Out) -> int:
    out.say(load().link(a.src, a.dst, a.rel))
    return out.done()


def cmd_unlink(a, out: Out) -> int:
    out.say(*load().unlink(a.a, a.b))
    return out.done()


def cmd_graph(a, out: Out) -> int:
    p = load()
    data = graph.graph_json(p, a.id, a.depth, a.mode, a.view, ids_arg(a.seq) if a.seq is not None else None, a.archived, a.max)
    if out.json:
        out.data.update(data)
        return out.done()
    print(f"center {data['center']}  depth {a.depth}  mode {a.mode}")
    for row in data["rows"]:
        print("  " + "   ".join(row))
    for e in data["edges"]:
        print(f"  {e['from']} -> {e['to']}  ({e['rel']})")
    return 0


def cmd_labels(a, out: Out) -> int:
    from .refs import build_index

    p = load()
    idx = build_index(p)
    rows = []
    for label, owners in sorted(idx.labels.items()):
        for o in dict.fromkeys(owners):
            at = p.atoms[o]
            rows.append({"label": label, "atom": o, "type": at.type, "title": at.title,
                         "number": idx.paper.get(label), "archived": at.archived})
    for label, files in sorted(idx.file_labels.items()):
        if label not in idx.labels:
            rows.append({"label": label, "atom": None, "file": files[0], "type": "", "title": files[0],
                         "number": idx.paper.get(label), "archived": False})
    if out.json:
        out.data.update(labels=rows, aux=p.rel(idx.aux) if idx.aux else None)
        return out.done()
    print(table([["LABEL", "ATOM", "NUMBER", "TITLE"]] + [[r["label"], r["atom"] or r.get("file", ""), r["number"] or "-", r["title"]] for r in rows]))
    return 0


def cmd_inbox(a, out: Out) -> int:
    p = load()
    items = graph.inbox(p, a.archived)
    if out.json:
        out.data["inbox"] = [{"id": i, "reasons": r, "title": p.atoms[i].title, "type": p.atoms[i].type,
                              "status": p.atoms[i].status, "mtime": p.atoms[i].mtime} for i, r in items]
        return out.done()
    if not items:
        print("inbox empty: every atom is linked and settled")
        return 0
    print(table([["ID", "TYPE", "WHY", "TITLE"]] + [[i, p.atoms[i].type, ", ".join(r), p.atoms[i].title] for i, r in items]))
    return 0


def cmd_components(a, out: Out) -> int:
    comps = graph.components(load(), a.archived)
    if out.json:
        out.data["components"] = comps
        return out.done()
    for n, c in enumerate(comps, 1):
        print(f"{n:3d}  ({len(c)})  {' '.join(c)}")
    return 0


def cmd_view(a, out: Out) -> int:
    p = load()
    sub = a.view_cmd
    if sub == "list":
        if out.json:
            out.data["views"] = [{"name": v.name, "file": v.file, "title": v.title, "atoms": v.atoms} for v in p.views.values()]
            return out.done()
        rows = [["VIEW", "ATOMS", "FILE", "TITLE"]] + [[v.name, str(len(v.atoms)), v.file or "-", v.title] for v in p.views.values()]
        print(table(rows) if p.views else "no views ('atom view create NAME')")
        return 0
    if sub == "show":
        v = p.view(a.name)
        if out.json:
            out.data["view"] = {"name": v.name, "file": v.file, "title": v.title, "atoms": v.atoms}
            return out.done()
        print(f"{v.name}" + (f" -> {v.file}" if v.file else "") + (f"  ({v.title})" if v.title else ""))
        for n, i in enumerate(v.atoms, 1):
            atom = p.atoms.get(i)
            print(f"  {n:3d}  {i:6s} {atom.title if atom else '(missing)'}")
        return 0
    if sub == "create":
        msg = ops.view_create(p, a.name, ids_arg(" ".join(a.ids)), a.file, a.title or "")
    elif sub == "add":
        msg = ops.view_add(p, a.name, a.ids, after=a.after, before=a.before, at=a.at)
    elif sub == "remove":
        msg = ops.view_remove(p, a.name, a.ids)
    elif sub == "move":
        delta = -1 if a.up else 1 if a.down else None
        msg = ops.view_move(p, a.name, a.id, delta=delta, to=a.to, after=a.after, before=a.before)
    elif sub == "set":
        msg = ops.view_set(p, a.name, ids_arg(" ".join(a.ids)))
    elif sub == "rename":
        msg = ops.view_rename(p, a.name, a.new)
    elif sub == "delete":
        msg = ops.view_delete(p, a.name)
    elif sub == "file":
        msg = ops.view_file(p, a.name, a.file, a.title)
    else:
        raise ProjectError(f"unknown view command {sub}")
    out.say(msg)
    return out.done()


def cmd_status(a, out: Out) -> int:
    p = load()
    p.load_manuscripts()
    statuses = classify(p, include_unplaced=a.all)
    regions = untracked(p)
    if out.json:
        out.data["status"] = [{"id": s.id, "state": s.state, "file": s.file, "note": s.note} for s in statuses]
        out.data["untracked"] = [{"file": r.file, "start": r.start, "end": r.end, "where": r.where(), "text": r.text} for r in regions]
        out.data["file_errors"] = p.file_errors
        return out.done()
    for e in p.file_errors.values():
        print(f"error: {e}")
    if statuses:
        print(table([["ID", "STATE", "FILE"]] + [[s.id, s.state + (f" ({s.note})" if s.note else ""), s.file or "-"] for s in statuses]))
    else:
        print("no materialized views (give a view a target with 'atom view file NAME FILE.tex')")
    if regions:
        print("\nUNTRACKED MANUSCRIPT CONTENT\n")
        for r in regions:
            print(f"  {r.file}:{r.start}-{r.end}  {r.where()}")
        print("\n  ('atom adopt FILE' turns these into prose atoms)")
    dirty = [s for s in statuses if s.state not in (CLEAN, UNPLACED)]
    print(f"\n{len(statuses) - len(dirty)} clean, {len(dirty)} need attention, {len(regions)} untracked region(s)")
    return 0


def cmd_sync(a, out: Out) -> int:
    msgs, ok = sync(load())
    out.say(*msgs)
    return out.done(ok)


def cmd_materialize(a, out: Out) -> int:
    msgs, ok = materialize(load(), a.views or None)
    out.say(*msgs)
    return out.done(ok)


def cmd_adopt(a, out: Out) -> int:
    msgs, ok = adopt(load(), a.file, a.type, a.line)
    out.say(*msgs)
    return out.done(ok)


def cmd_check(a, out: Out) -> int:
    diags = check(load())
    errors = sum(1 for level, _ in diags if level == ERROR)
    if out.json:
        out.data["diagnostics"] = [{"level": lvl, "message": m} for lvl, m in diags]
        return out.done(errors == 0)
    for level, msg in diags:
        print(f"{level}: {msg}")
    print(f"\n{errors} error(s), {len(diags) - errors} warning/info message(s)")
    return 1 if errors else 0


def cmd_build(a, out: Out) -> int:
    p = load()
    if any(level == ERROR for level, _ in check(p)):
        out.say("refusing to build: 'atom check' reports errors")
        return out.done(False)
    if conflicts := sorted({s.id for s in classify(p) if s.state == CONFLICT}):
        out.say(f"refusing to build: unresolved conflicts in {', '.join(conflicts)} (see 'atom status')")
        return out.done(False)
    msgs, ok = materialize(p)
    out.say(*msgs)
    if not ok:
        out.say("refusing to build: materialize could not complete safely")
        return out.done(False)
    main = a.file or "main.tex"
    if not (p.root / main).exists():
        out.say(f"materialized; no {main} to compile")
        return out.done()
    if not shutil.which("latexmk"):
        out.say("error: latexmk not found")
        return out.done(False)
    out.say(f"== latexmk -pdf {main}")
    res = subprocess.run(["latexmk", "-pdf", "-interaction=nonstopmode", "-halt-on-error", "-file-line-error", main],
                         cwd=p.root, capture_output=True, text=True)
    if res.returncode:
        errs = [l for l in (res.stdout + res.stderr).splitlines() if re.match(r"^(\S+:\d+:|! )", l)]
        out.say(*(errs[:20] or [res.stdout[-3000:]]), f"latexmk failed for {main} (exit {res.returncode})")
        return out.done(False)
    pdfs = [p.root / d / Path(main).with_suffix(".pdf").name for d in ("", "build")]
    pdfs = [f for f in pdfs if f.exists()]
    out.say(f"built {p.rel(max(pdfs, key=lambda f: f.stat().st_mtime))}" if pdfs else f"latexmk finished for {main}")
    return out.done()


def cmd_preview(a, out: Out) -> int:
    p = load()
    title = ""
    if a.view:
        v = p.view(a.view)
        ids, name, title = [i for i in dict.fromkeys(v.atoms) if i in p.atoms], a.name or "preview", v.title
    elif a.ids is not None:
        ids, name = ids_arg(a.ids), a.name or "preview"
    elif a.neighborhood:
        ids = graph.reading_order(p, a.neighborhood, a.depth)
        name = a.name or "preview"
    elif a.id:
        ids, name = [Path(a.id).stem], a.name or "preview"
    else:
        raise ProjectError("preview what? give an atom id, --ids, --view or --neighborhood")
    if a.once and not a.name:
        name = "once"  # a one-off check never rewrites the live preview someone is looking at
    tex = preview.write_wrapper(p, name, ids, False if a.no_labels else None, title)
    out.data.update(tex=str(tex), pdf=str(tex.with_suffix(".pdf")), ids=ids, name=name)
    out.say(f"preview order: {' -> '.join(ids)}")
    mode = "write" if a.write_only else "once" if a.once else "watch"
    if out.json and mode == "watch":
        mode = "write"  # a JSON caller manages the watcher itself
    out.data["watching"] = preview.running_watcher(tex) is not None
    if out.json:
        return out.done(preview.run(p, tex, mode, not a.no_viewer) == 0) if mode != "write" else out.done()
    return preview.run(p, tex, mode, not a.no_viewer)


def cmd_split(a, out: Out) -> int:
    m = re.fullmatch(r"(\d+)(?:-(\d+))?", a.lines)
    if not m:
        raise ProjectError("--lines takes FIRST-LAST, e.g. 12-15")
    first, last = int(m.group(1)), int(m.group(2) or m.group(1))
    p = load()
    new_id, msgs = ops.split(p, a.id, first, last, cut=not a.copy, type_name=a.type, title=" ".join(a.title or []))
    out.data.update(id=new_id, path=str(p.atoms_dir / f"{new_id}.tex"))
    out.say(*msgs)
    return out.done()


def cmd_merge(a, out: Out) -> int:
    p = load()
    tid, msgs = ops.merge(p, ids_arg(" ".join(a.ids)), a.into, a.type, " ".join(a.title or []))
    out.data.update(id=tid, path=str(p.atoms_dir / f"{tid}.tex"))
    out.say(*msgs)
    return out.done()


# ---------------------------------------------------------------------- argparse


def build_parser() -> argparse.ArgumentParser:
    common = argparse.ArgumentParser(add_help=False)
    common.add_argument("--json", action="store_true", help="machine-readable output")
    ap = argparse.ArgumentParser(prog="atom", description="Graph-native atomic writing: atoms, edges, views, ordinary LaTeX.")
    sub = ap.add_subparsers(dest="cmd", required=True)
    types = ", ".join(f"{t.name} ({t.prefix})" for t in TYPES.values())

    def cmd(name, fn, help):
        s = sub.add_parser(name, help=help, parents=[common])
        s.set_defaults(func=fn)
        return s

    s = cmd("init", cmd_init, "create atomic.yaml, graph.yaml, views.yaml, atoms/ (never overwrites)")
    s.add_argument("--no-paper", action="store_true", help="don't create main.tex, macros.tex, refs.bib")

    s = cmd("new", cmd_new, "create an atom (no section, view or edge required)")
    s.add_argument("type", help=types)
    s.add_argument("title", nargs="*")
    s.add_argument("--link", metavar="ID", help="also add the edge [ID, REL, NEW]")
    s.add_argument("--rel", default="related", choices=list(RELATIONS))
    s.add_argument("--view", help="also add it to this view")
    s.add_argument("--after", metavar="ID", help="position in --view (default: end)")
    s.add_argument("--edit", action="store_true", help="open it in $EDITOR")
    s.add_argument("--body", metavar="FILE", help="LaTeX body from FILE ('-' = stdin) instead of the type's template")
    s.add_argument("--status", help="initial status (default depends on the type)")
    s.add_argument("--set", action="append", metavar="KEY=VALUE", help="extra header field, e.g. source=agent (repeatable)")

    s = cmd("list", cmd_list, "list atoms")
    s.add_argument("--all", action="store_true", help="include archived atoms")
    s.add_argument("--bodies", action="store_true", help="(json) include body text for search")

    s = cmd("show", cmd_show, "show one atom with its edges and views")
    s.add_argument("id")

    s = cmd("set", cmd_set, "set an atom's status or title")
    s.add_argument("id")
    s.add_argument("field", choices=["status", "title"])
    s.add_argument("value", nargs="+")

    s = cmd("archive", cmd_archive, "archive atoms (hidden from the graph; nothing is deleted)")
    s.add_argument("ids", nargs="+")
    s.add_argument("--undo", action="store_true", help="unarchive")

    s = cmd("delete", cmd_delete, "hard-delete an atom file (refuses while referenced)")
    s.add_argument("id")
    s.add_argument("--force", action="store_true", help="also drop its edges and view entries")

    s = cmd("link", cmd_link, "add a semantic edge: SRC REL DST (replaces SRC->DST's relation)")
    s.add_argument("src")
    s.add_argument("dst")
    s.add_argument("--rel", "--type", dest="rel", default="related", choices=list(RELATIONS))

    s = cmd("unlink", cmd_unlink, "remove the edge(s) between two atoms")
    s.add_argument("a")
    s.add_argument("b")

    s = cmd("graph", cmd_graph, "local graph around an atom (layered, for the Neovim UI)")
    s.add_argument("id", nargs="?")
    s.add_argument("--depth", type=int, default=2)
    s.add_argument("--mode", default="semantic", choices=graph.MODES)
    s.add_argument("--view", help="active view (view and combined modes)")
    s.add_argument("--seq", help="explicit ordered ids instead of a named view (e.g. the marked set)")
    s.add_argument("--archived", action="store_true", help="include archived atoms")
    s.add_argument("--max", type=int, default=60, help="maximum number of nodes")

    s = cmd("labels", cmd_labels, "every \\label: defining atom, and its number in the compiled paper")
    s = cmd("inbox", cmd_inbox, "atoms awaiting a decision: islands, open and scratch atoms")
    s.add_argument("--archived", action="store_true")

    s = cmd("components", cmd_components, "connected components")
    s.add_argument("--archived", action="store_true")

    v = sub.add_parser("view", help="named ordered views")
    v.set_defaults(func=cmd_view)
    vs = v.add_subparsers(dest="view_cmd", required=True)
    vs.add_parser("list", parents=[common])
    x = vs.add_parser("show", parents=[common]); x.add_argument("name")
    x = vs.add_parser("create", parents=[common]); x.add_argument("name"); x.add_argument("ids", nargs="*")
    x.add_argument("--file"); x.add_argument("--title")
    x = vs.add_parser("add", parents=[common]); x.add_argument("name"); x.add_argument("ids", nargs="+")
    x.add_argument("--after"); x.add_argument("--before"); x.add_argument("--at", type=int)
    x = vs.add_parser("remove", parents=[common]); x.add_argument("name"); x.add_argument("ids", nargs="+")
    x = vs.add_parser("move", parents=[common]); x.add_argument("name"); x.add_argument("id")
    g = x.add_mutually_exclusive_group(required=True)
    g.add_argument("--up", action="store_true"); g.add_argument("--down", action="store_true")
    g.add_argument("--to", type=int); g.add_argument("--after"); g.add_argument("--before")
    x = vs.add_parser("set", parents=[common]); x.add_argument("name"); x.add_argument("ids", nargs="*")
    x = vs.add_parser("rename", parents=[common]); x.add_argument("name"); x.add_argument("new")
    x = vs.add_parser("delete", parents=[common]); x.add_argument("name")
    x = vs.add_parser("file", parents=[common]); x.add_argument("name"); x.add_argument("file", nargs="?")
    x.add_argument("--title")

    s = cmd("status", cmd_status, "sync state of materialized views + untracked prose (read-only)")
    s.add_argument("--all", action="store_true", help="also list atoms in no materialized view")
    cmd("sync", cmd_sync, "pull collaborator edits from manuscript files into atoms")
    s = cmd("materialize", cmd_materialize, "write views into their .tex files")
    s.add_argument("views", nargs="*", help="only these views")
    s = cmd("adopt", cmd_adopt, "turn untracked manuscript prose into new atoms")
    s.add_argument("file")
    s.add_argument("--type", default="prose")
    s.add_argument("--line", type=int, help="only the region containing this line")
    cmd("check", cmd_check, "validate the project (read-only)")
    s = cmd("build", cmd_build, "check, refuse on conflicts, materialize, latexmk main.tex")
    s.add_argument("file", nargs="?", help="document to compile (default main.tex)")

    s = cmd("preview", cmd_preview, "compile atoms through a wrapper in build/preview (latexmk -pvc)")
    s.add_argument("id", nargs="?", help="one atom (id or path)")
    s.add_argument("--ids", help="explicit ordered list, e.g. D001,T001,PF001")
    s.add_argument("--view", help="a named view, in view order")
    s.add_argument("--neighborhood", metavar="ID", help="the local graph around ID (upstream-first order)")
    s.add_argument("--depth", type=int, default=1)
    s.add_argument("--name", default=None, help="wrapper name (default: preview, shared by all scopes so one viewer window follows along)")
    s.add_argument("--once", action="store_true", help="compile once instead of watching")
    s.add_argument("--write-only", action="store_true", help="only (re)write the wrapper")
    s.add_argument("--no-labels", action="store_true", help="don't print atom ids above each atom")
    s.add_argument("--no-viewer", action="store_true", help="don't open Sioyek")

    s = cmd("split", cmd_split, "move (or --copy) body lines of an atom into a new atom")
    s.add_argument("id")
    s.add_argument("--lines", required=True, help="FIRST-LAST file line numbers")
    s.add_argument("--copy", action="store_true", help="keep the lines in the original")
    s.add_argument("--type")
    s.add_argument("--title", nargs="*")

    s = cmd("merge", cmd_merge, "merge atoms into a new atom (originals archived)")
    s.add_argument("ids", nargs="+")
    s.add_argument("--into", help="append into this existing atom instead")
    s.add_argument("--type")
    s.add_argument("--title", nargs="*")
    return ap


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    out = Out(getattr(args, "json", False))
    try:
        return args.func(args, out)
    except (ProjectError, AtomError) as e:
        if out.json:
            print(json.dumps({"ok": False, "error": str(e), "messages": out.msgs}))
        else:
            print(f"error: {e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
