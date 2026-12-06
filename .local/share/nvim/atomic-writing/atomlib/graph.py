"""Graph queries: local neighborhoods, layered layout, components.

Only *layering* happens here (which row a node goes in and the order within
each row). Drawing characters, coordinates and highlighting are the
frontend's job.

Layering is "upstream above, downstream below" around a center atom: a BFS
from the center over semantic edges, where stepping to an upstream neighbour
moves one row up and stepping to a downstream neighbour one row down. The
direction of an edge comes from its relation (Edge.upstream): for
[T019, uses, D004] D004 is drawn above T019.
"""

from __future__ import annotations

from collections import deque

from .atoms import id_sort_key
from .project import RELATIONS, Edge, Project, ProjectError

MODES = ("semantic", "view", "combined", "inbox", "components")
UNSETTLED = ("open", "scratch")  # statuses that keep an atom in the inbox


def visible(p: Project, atom_id: str, show_archived: bool, keep: set[str]) -> bool:
    if atom_id not in p.atoms:
        return False
    return show_archived or not p.atoms[atom_id].archived or atom_id in keep


def adjacency(edges: list[Edge]) -> dict[str, list[tuple[str, int, Edge]]]:
    """id -> [(neighbour, +1 if neighbour is downstream else -1, edge)], deterministic order."""
    adj: dict[str, list[tuple[str, int, Edge]]] = {}
    for e in edges:
        up, down = e.upstream, e.downstream
        adj.setdefault(up, []).append((down, +1, e))
        adj.setdefault(down, []).append((up, -1, e))
    for k in adj:
        adj[k].sort(key=lambda t: (id_sort_key(t[0]), t[2].rel))
    return adj


def bfs_layers(center: str, adj, depth: int, ok, max_nodes: int) -> tuple[dict[str, int], dict[str, int], int]:
    """Return (layer by id, distance by id, number of reachable nodes left out)."""
    layer, dist = {center: 0}, {center: 0}
    queue = deque([center])
    skipped: set[str] = set()
    while queue:
        u = queue.popleft()
        if dist[u] >= depth:
            continue
        for v, step, _ in adj.get(u, []):
            if v in layer or not ok(v):
                continue
            if len(layer) >= max_nodes:
                skipped.add(v)
                continue
            layer[v] = layer[u] + step
            dist[v] = dist[u] + 1
            queue.append(v)
    return layer, dist, len(skipped - set(layer))


def order_layers(layer: dict[str, int], edges: list[tuple[str, str]], discovery: list[str]) -> list[list[str]]:
    """Rows top to bottom; within a row a few barycenter sweeps reduce crossings."""
    if not layer:
        return []
    lo, hi = min(layer.values()), max(layer.values())
    rows = [[i for i in discovery if layer[i] == k] for k in range(lo, hi + 1)]
    nbrs: dict[str, set[str]] = {i: set() for i in layer}
    for a, b in edges:
        if a in nbrs and b in nbrs:
            nbrs[a].add(b), nbrs[b].add(a)
    pos = {i: n for row in rows for n, i in enumerate(row)}

    def sweep(indices):
        for k in indices:
            ref_ids = {i for j in (k - 1, k + 1) if 0 <= j < len(rows) for i in rows[j]}

            def bary(i):
                ns = [pos[n] for n in nbrs[i] if n in ref_ids]
                return sum(ns) / len(ns) if ns else pos[i]

            rows[k].sort(key=lambda i: (bary(i), pos[i]))
            for n, i in enumerate(rows[k]):
                pos[i] = n

    for _ in range(3):
        sweep(range(1, len(rows)))
        sweep(range(len(rows) - 2, -1, -1))
    return rows


def components(p: Project, show_archived: bool = False) -> list[list[str]]:
    """Connected components (ignoring direction), largest/most recent first."""
    ok = lambda i: visible(p, i, show_archived, set())  # noqa: E731
    adj = adjacency([e for e in p.edges if ok(e.src) and ok(e.dst)])
    seen: set[str] = set()
    comps = []
    for i in sorted((i for i in p.atoms if ok(i)), key=id_sort_key):
        if i in seen:
            continue
        comp, queue = [], deque([i])
        seen.add(i)
        while queue:
            u = queue.popleft()
            comp.append(u)
            for v, _, _ in adj.get(u, []):
                if v not in seen:
                    seen.add(v), queue.append(v)
        comps.append(sorted(comp, key=id_sort_key))
    comps.sort(key=lambda c: -max(p.atoms[i].mtime for i in c))
    return comps


def node_info(p: Project, i: str, idx=None) -> dict:
    a = p.atoms[i]
    refs = []
    if idx is not None:
        for label in idx.refs.get(i, []):
            owners = [o for o in idx.labels.get(label, []) if o != i]
            where = owners[0] if owners else ("" if label in idx.labels else
                    "paper" if label in idx.paper else "file" if label in idx.file_labels else "undefined")
            refs.append([label, where])
    cites = []
    if idx is not None:
        cites = [[k, idx.bib_keys is None or k in idx.bib_keys] for k in idx.cites.get(i, [])]
    return {
        "refs": refs,  # [label, defining atom | "" (itself) | "paper" | "file" | "undefined"]
        "cites": cites,  # [key, found in .bib]
        "mtime": a.mtime,
        "id": i,
        "type": a.type,
        "status": a.status,
        "title": a.title,
        "archived": a.archived,
        "file": p.rel(a.path),
        "excerpt": a.excerpt(),
        "out": [[e.rel, e.dst] for e in p.edges if e.src == i],
        "in": [[e.rel, e.src] for e in p.edges if e.dst == i],
        "views": [[name, pos] for name, pos in p.views_of(i)],
    }


def inbox(p: Project, show_archived: bool = False) -> list[tuple[str, list[str]]]:
    """Atoms still waiting for a decision, newest first: islands (no edges) and
    atoms whose status is open/scratch. Linking an atom and settling its status
    (or archiving it) takes it off the list."""
    out = []
    for i, a in p.atoms.items():
        if a.archived and not show_archived:
            continue
        reasons = []
        if not p.edges_of(i):
            reasons.append("island")
        if a.status in UNSETTLED:
            reasons.append(a.status)
        if reasons:
            out.append((i, reasons))
    out.sort(key=lambda t: (-p.atoms[t[0]].mtime, id_sort_key(t[0])))
    return out


def ref_edges(p: Project, idx) -> list[Edge]:
    """Suggested edges from \\ref: [A, uses, B] when A refers to a label in B and
    no edge between A and B is stored yet. Shown faintly; never written."""
    linked = {frozenset((e.src, e.dst)) for e in p.edges}
    out = []
    for a in idx.refs:
        for _, b in idx.targets(a):
            if b in p.atoms and frozenset((a, b)) not in linked:
                linked.add(frozenset((a, b)))
                out.append(Edge(a, "uses", b, "ref"))
    return out


def component_cards(p: Project, show_archived: bool = False, depth: int = 2, max_nodes: int = 12):
    """One small layered graph per connected component (largest-degree atom in
    the middle), most recently edited component first; single unlinked atoms
    are returned separately as islands."""
    sem = [e for e in p.edges if e.src in p.atoms and e.dst in p.atoms]
    adj = adjacency(sem)
    cards, islands, dist = [], [], {}
    for comp in components(p, show_archived):
        if len(comp) == 1:
            islands.append(comp[0])
            continue
        hub = max(comp, key=lambda i: (len(adj.get(i, [])), p.atoms[i].mtime, i))
        newest = max(comp, key=lambda i: p.atoms[i].mtime)
        ok = lambda i: visible(p, i, show_archived, {hub})  # noqa: E731
        layer, d, _ = bfs_layers(hub, adj, depth, ok, max_nodes)
        drawn = [e for e in sem if e.src in layer and e.dst in layer]
        rows = order_layers(layer, [(e.upstream, e.downstream) for e in drawn], sorted(layer, key=lambda i: (d[i], id_sort_key(i))))
        cards.append({
            "hub": hub, "size": len(comp), "shown": len(layer), "newest": newest, "mtime": p.atoms[newest].mtime,
            "rows": rows,
            "edges": [{"from": e.upstream, "to": e.downstream, "rel": e.rel, "kind": "semantic", "src": e.src} for e in drawn],
        })
        dist.update(d)
    islands.sort(key=lambda i: (-p.atoms[i].mtime, id_sort_key(i)))
    return cards, islands, dist


def most_recent(p: Project, show_archived: bool = False) -> str | None:
    cands = [a for a in p.atoms.values() if show_archived or not a.archived]
    return max(cands, key=lambda a: (a.mtime, id_sort_key(a.id))).id if cands else None


def graph_json(
    p: Project,
    center: str | None,
    depth: int = 2,
    mode: str = "semantic",
    view: str | None = None,
    sequence: list[str] | None = None,
    show_archived: bool = False,
    max_nodes: int = 60,
) -> dict:
    """Everything the frontend needs to draw one screen of the graph."""
    if mode not in MODES:
        raise ProjectError(f"unknown mode {mode!r}; known: {', '.join(MODES)}")
    if sequence is None and view:
        sequence = list(p.view(view).atoms)
    seq = [a for a in dict.fromkeys(sequence or []) if a in p.atoms]
    if center and center not in p.atoms:
        center = None
    if center is None:
        center = seq[0] if mode == "view" and seq else most_recent(p, show_archived)
    keep = {center} if center else set()
    ok = lambda i: visible(p, i, show_archived, keep)  # noqa: E731

    from .refs import build_index

    idx = build_index(p)
    edges_out: list[dict] = []
    truncated = 0
    dist: dict[str, int] = {}
    items = inbox(p, show_archived)
    reasons = dict(items)  # shown in every mode, so the detail pane can say why an atom is in the inbox
    cards, islands = [], []
    if mode == "components":
        cards, islands, dist = component_cards(p, show_archived)
        rows = []
    elif mode == "inbox":
        rows = [[i] for i, _ in items]
    elif mode == "view":
        ids = [a for a in seq if ok(a) or a == center]
        rows = [[a] for a in ids]
        edges_out = [{"from": a, "to": b, "rel": "next", "kind": "order"} for a, b in zip(ids, ids[1:])]
    elif center is None:
        rows = []
    else:
        sem = [e for e in p.edges if e.src in p.atoms and e.dst in p.atoms] + ref_edges(p, idx)
        order_pairs: list[tuple[str, str]] = []
        if mode == "combined" and center in seq:
            k = seq.index(center)
            if k > 0:
                order_pairs.append((seq[k - 1], center))
            if k + 1 < len(seq):
                order_pairs.append((center, seq[k + 1]))
        bfs_edges = sem + [Edge(a, "motivates", b, "order") for a, b in order_pairs]
        adj = adjacency(bfs_edges)
        layer, dist, truncated = bfs_layers(center, adj, max(depth, 0), ok, max_nodes)
        discovery = sorted(layer, key=lambda i: (dist[i], id_sort_key(i)))
        drawn = [e for e in sem if e.src in layer and e.dst in layer]
        if mode == "combined":
            pairs = list(zip(seq, seq[1:]))
            order_pairs = [(a, b) for a, b in pairs if a in layer and b in layer and (a == center or b == center)]
        rows = order_layers(layer, [(e.upstream, e.downstream) for e in drawn] + order_pairs, discovery)
        for e in drawn:
            kind = "ref" if e.origin == "ref" else "semantic"
            edges_out.append({"from": e.upstream, "to": e.downstream, "rel": e.rel, "kind": kind, "src": e.src})
        for a, b in order_pairs:
            edges_out.append({"from": a, "to": b, "rel": "next", "kind": "order"})

    shown = [i for row in rows for i in row] + [i for c in cards for row in c["rows"] for i in row] + islands
    return {
        "cards": cards,
        "islands": islands,
        "center": center,
        "depth": depth,
        "mode": mode,
        "view": view,
        "sequence": seq,
        "rows": rows,
        "edges": edges_out,
        "truncated": truncated,
        "nodes": {i: {**node_info(p, i, idx), "dist": dist.get(i), "reasons": reasons.get(i, [])} for i in shown},
        "inbox_count": len(items),
        # Every atom (titles for the detail pane, marks, pickers): small even for large projects.
        "index": {
            i: {"type": a.type, "status": a.status, "title": a.title, "archived": a.archived}
            for i, a in sorted(p.atoms.items(), key=lambda kv: id_sort_key(kv[0]))
        },
        "relations": {r: {"upstream": up, "inverse": inv} for r, (up, inv) in RELATIONS.items()},
        "views": [{"name": v.name, "file": v.file, "title": v.title, "count": len(v.atoms)} for v in p.views.values()],
        "stats": {
            "atoms": len(p.atoms),
            "archived": sum(1 for a in p.atoms.values() if a.archived),
            "edges": len(p.edges),
            "components": len(components(p, show_archived)),
        },
    }


def reading_order(p: Project, center: str, depth: int, show_archived: bool = False) -> list[str]:
    """Deterministic fallback order for previewing a neighborhood: rows top to
    bottom (upstream first), left to right. Only used when no explicit order exists."""
    data = graph_json(p, center, depth, "semantic", show_archived=show_archived)
    return [i for row in data["rows"] for i in row]
