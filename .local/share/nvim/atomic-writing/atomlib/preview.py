"""Previews: a generated wrapper document in build/preview/ that \\inputs atoms in
an explicit order, compiled with latexmk from the project root (so macros and
relative paths resolve exactly as in the paper).

Scopes: one atom, an explicit ordered list (e.g. the marked selection), a
neighborhood (deterministic upstream-first order), or a named view.

With a watcher running (latexmk -pvc), re-running a preview with a new order
only rewrites the wrapper; latexmk notices and recompiles, and the viewer
refreshes.
"""

from __future__ import annotations

import os
import re
import shutil
import subprocess
from pathlib import Path

from .project import Project, ProjectError

PREVIEW_DIR = "build/preview"
SIOYEK_APP = "/Applications/sioyek.app/Contents/MacOS/sioyek"
FALLBACK_PREAMBLE = "\\documentclass{article}\n\\usepackage{amsmath,amssymb,amsthm}\n"
BEGIN_DOC = re.compile(r"^\s*\\begin\{document\}", re.M)
BIB_LINE = re.compile(r"^\s*\\bibliography(style)?\{.*$", re.M)
LABEL_MACRO = "\\providecommand{\\atomlabel}[1]{\\par\\noindent{\\tiny\\ttfamily\\textbf{#1}}\\par\\nobreak}\n"


def _before_document(text: str) -> str:
    return text[: m.start()] if (m := BEGIN_DOC.search(text)) else text


def preamble(p: Project) -> str:
    """atomic.yaml 'preamble:' file; else preamble.tex; else main.tex's preamble;
    else a minimal article that \\inputs macros.tex if present."""
    configured = p.config.get("preamble")
    if configured:
        path = p.root / str(configured)
        if not path.exists():
            raise ProjectError(f"atomic.yaml: preamble file {configured} does not exist")
        return _before_document(path.read_text())
    for name in ("preamble.tex", "main.tex"):
        if (p.root / name).exists():
            text = (p.root / name).read_text()
            if name == "preamble.tex" or BEGIN_DOC.search(text):
                return _before_document(text)
    extra = "\\input{macros}\n" if (p.root / "macros.tex").exists() else ""
    theorems = "".join(f"\\newtheorem{{{env}}}{{{env.capitalize()}}}\n" for env in ("theorem", "lemma", "definition", "claim", "example")) if not extra else ""
    return FALLBACK_PREAMBLE + extra + theorems


def bibliography(p: Project) -> list[str]:
    main = p.root / "main.tex"
    if main.exists():
        return [m.group(0).strip() for m in BIB_LINE.finditer(main.read_text())]
    return ["\\bibliographystyle{plain}", "\\bibliography{refs}"] if (p.root / "refs.bib").exists() else []


def wrapper(pre: str, ids: list[str], labels: bool, bib: list[str], title: str = "", external: list[str] | None = None) -> str:
    out = [pre.rstrip() + "\n", LABEL_MACRO if labels else ""]
    if external:
        out += ["% Labels referred to from outside this preview (so nothing shows as ??)\n", "\\makeatletter\n",
                *[l + "\n" for l in external], "\\makeatother\n"]
    out.append("\\begin{document}\n")
    if title:
        out.append(f"\\section*{{{title}}}\n")
    for i in ids:
        if labels:
            out.append(f"\n\\atomlabel{{{i}}}\n")
        out.append(f"\\input{{atoms/{i}}}\n")
    out += ["\n", *[b + "\n" for b in bib], "\\end{document}\n"]
    return "".join(out)


def safe_name(name: str) -> str:
    return re.sub(r"[^A-Za-z0-9._-]+", "-", name).strip("-") or "preview"


def write_wrapper(p: Project, name: str, ids: list[str], labels: bool | None = None, title: str = "") -> Path:
    if not ids:
        raise ProjectError("nothing to preview (empty selection)")
    for i in ids:
        p.require(i)
    if labels is None:
        labels = len(ids) > 1
    cites = any("\\cite" in p.atoms[i].body for i in ids)
    path = p.root / PREVIEW_DIR / f"{safe_name(name)}.tex"
    path.parent.mkdir(parents=True, exist_ok=True)
    from .refs import preview_labels

    text = wrapper(preamble(p), ids, labels, bibliography(p) if cites else [], title, preview_labels(p, ids))
    if not path.exists() or path.read_text() != text:  # don't poke a watching latexmk needlessly
        path.write_text(text)
    return path


def find_sioyek() -> str | None:
    return shutil.which("sioyek") or (SIOYEK_APP if os.path.exists(SIOYEK_APP) else None)


def running_watcher(tex: Path) -> int | None:
    pid_file = tex.with_suffix(".pid")
    try:
        pid = int(pid_file.read_text())
        os.kill(pid, 0)
    except (OSError, ValueError):
        return None
    cmd = subprocess.run(["ps", "-p", str(pid), "-o", "command="], capture_output=True, text=True).stdout
    if "latexmk" not in cmd or tex.name not in cmd:
        return None
    # Only a watcher running in *this* project counts (a copied pid file must not match).
    cwd = subprocess.run(["lsof", "-a", "-p", str(pid), "-d", "cwd", "-Fn"], capture_output=True, text=True).stdout
    paths = [l[1:] for l in cwd.splitlines() if l.startswith("n")]
    root = tex.parent.parent.parent  # build/preview/<name>.tex -> project root
    if paths and Path(paths[0]).resolve() != root.resolve():
        return None
    return pid


def latexmk_cmd(rel: Path) -> list[str]:
    return ["latexmk", "-pdf", "-interaction=nonstopmode", "-file-line-error", f"-outdir={PREVIEW_DIR}", str(rel)]


def run(p: Project, tex: Path, mode: str = "watch", viewer: bool = True) -> int:
    """mode: 'watch' (latexmk -pvc, replaces this process), 'once', or 'write' (wrapper only)."""
    rel = tex.relative_to(p.root)
    pdf = tex.with_suffix(".pdf")
    if mode == "write":
        print(f"wrote {rel}")
        return 0
    if pid := running_watcher(tex):
        print(f"updated {rel}; latexmk (pid {pid}) is already watching it -> {p.rel(pdf)}")
        return 0
    if not shutil.which("latexmk"):
        print(f"error: latexmk not found; wrapper written to {rel}")
        return 1
    sioyek = find_sioyek() if viewer else None
    if mode == "once":
        res = subprocess.run(latexmk_cmd(rel), cwd=p.root, capture_output=True, text=True)
        if res.returncode:
            print("\n".join(_latex_errors(res.stdout + res.stderr)) or res.stdout[-2000:])
            print(f"latexmk failed (exit {res.returncode}); log: {p.rel(tex.with_suffix('.log'))}")
            return res.returncode
        print(f"preview: {p.rel(pdf)}")
        if sioyek:
            subprocess.Popen([sioyek, "--new-window", str(pdf)], start_new_session=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        return 0
    cmd = latexmk_cmd(rel)[:-1]
    if sioyek:
        # A window of its own, so previews never replace the paper you have open.
        cmd += ["-view=pdf", "-e", f"$pdf_previewer=q['{sioyek}' --new-window %S]", "-e", "$pdf_update_method=0"]
    else:
        cmd += ["-view=none"]
        print("sioyek not found; open this PDF in any auto-reloading viewer:")
    print(f"preview: {p.rel(pdf)}  (latexmk -pvc is watching; Ctrl-C to stop)", flush=True)
    tex.with_suffix(".pid").write_text(str(os.getpid()))
    os.chdir(p.root)
    os.execvp("latexmk", [*cmd, "-pvc", str(rel)])  # replaces this process, so the pid stays valid


def _latex_errors(log: str) -> list[str]:
    return [l for l in log.splitlines() if re.match(r"^(\S+:\d+:|! )", l)][:20]
