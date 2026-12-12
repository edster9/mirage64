#!/usr/bin/env python3
"""The Mirage 64's website: the blog, the lessons and the project pages (site/build.py).

  python3 site/build.py OUTDIR

Turns the repository's Markdown into a static site for GitHub Pages (published by
.github/workflows/pages.yml on every push to main):

  README.md               -> index.html        (the project)
  blog/*.md               -> blog/*.html       (the story: blog/README.md is its index)
  docs/**/*.md            -> docs/**/*.html    (the lessons and notes)
  ROADMAP.md              -> ROADMAP.html
  (the getting-started guide and the design proposals are in docs/ too)
  blog/images, docs/lessons/img  -> copied as they are

Links between Markdown pages become links between the HTML pages; links to anything
else in the repository (Verilog, C, the Makefile ...) go to that file on GitHub.
Front matter (the --- block at the top of a blog chapter) gives a page its title,
date and summary. Needs Python's `markdown` package. (Not Jekyll: its template
language reads "{{" as a command, and Verilog is full of them.)
"""
import html
import os
import re
import shutil
import sys

import markdown

REPO_URL = "https://github.com/edster9/mirage64"
AUTHOR = "Ed Sahakian"
AUTHOR_GITHUB = "https://github.com/edster9"
CONTACT = "ed.sahakian@gmail.com"
SITE_TITLE = "Mirage 64"
TAGLINE = "What if the Commodore 64 had kept going?"

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PAGES = ["README.md", "ROADMAP.md"]              # plus everything in blog/ and docs/ (below)
ASSET_DIRS = ["blog/images", "docs/lessons/img"]


def slugify(text, sep="-"):
    """Heading anchors the way GitHub makes them, so links like #9-phase-0b... keep working."""
    text = re.sub(r"<[^>]+>", "", text).strip().lower()
    text = re.sub(r"[^\w\- ]", "", text)
    return text.replace(" ", sep)


def front_matter(text):
    """Split a '---' block of 'key: value' lines off the top. Returns (dict, rest)."""
    meta = {}
    if text.startswith("---\n"):
        end = text.find("\n---\n", 4)
        if end > 0:
            for line in text[4:end].splitlines():
                if ":" in line:
                    k, v = line.split(":", 1)
                    meta[k.strip()] = v.strip().strip('"')
            text = text[end + 5:]
    return meta, text


def out_path(src):
    """Where a Markdown file lands on the site."""
    base, _ = os.path.splitext(src)
    if os.path.basename(base) == "README":
        base = os.path.join(os.path.dirname(base), "index")
    return base + ".html"


def all_pages():
    pages = list(PAGES)
    for top in ("blog", "docs"):
        for d, _, files in os.walk(os.path.join(ROOT, top)):
            for f in sorted(files):
                if f.endswith(".md"):
                    pages.append(os.path.relpath(os.path.join(d, f), ROOT))
    return pages


def rewrite_links(body, src, pages):
    """Relative links: to a page -> its .html; to another repo file -> GitHub."""
    srcdir = os.path.dirname(src)

    def fix(m):
        attr, url = m.group(1), m.group(2)
        plain = html.unescape(url)                              # (markdown hides e-mail links as &#..;)
        if re.match(r"^[a-z][a-z0-9+.-]*:", plain) or plain.startswith(("#", "/")):
            return m.group(0)                                   # absolute, mailto:, anchors
        path, _, frag = url.partition("#")
        target = os.path.normpath(os.path.join(srcdir, html.unescape(path)))
        if target.startswith(".."):
            return m.group(0)
        if target in pages:
            rel = os.path.relpath(out_path(target), srcdir or ".")
        elif os.path.join(target, "README.md") in pages:        # a folder with a README: its page
            rel = os.path.relpath(out_path(os.path.join(target, "README.md")), srcdir or ".")
        elif target == "docs/lessons":                          # the lessons index made below
            rel = os.path.relpath("docs/lessons/index.html", srcdir or ".")
        elif any(target == a or target.startswith(a + "/") for a in ASSET_DIRS):
            rel = os.path.relpath(target, srcdir or ".")
        else:                                                   # source code etc.: on GitHub
            kind = "tree" if os.path.isdir(os.path.join(ROOT, target)) else "blob"
            rel = f"{REPO_URL}/{kind}/main/{target}"
        return f'{attr}="{html.escape(rel)}{"#" + frag if frag else ""}"'

    return re.sub(r'(href|src)="([^"]+)"', fix, body)


def nav(depth):
    up = "../" * depth
    items = [("index.html", "The project"), ("blog/index.html", "The story"),
             ("docs/lessons/index.html", "Lessons"), ("ROADMAP.html", "Roadmap")]
    links = "".join(f'<a href="{up}{href}">{label}</a>' for href, label in items)
    return links + f'<a href="{REPO_URL}">GitHub</a>'


PAGE = """<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{title}</title>
<meta name="description" content="{description}">
<meta name="author" content="{author}">
<link rel="stylesheet" href="{up}style.css">
</head>
<body>
<header class="bar">
  <a class="brand" href="{up}index.html">{site} <span>{tagline}</span></a>
  <nav>{nav}</nav>
</header>
<main>
{meta}{body}
</main>
<footer>
  <p>The Mirage 64, by <a href="{author_url}">{author}</a> with Claude &middot;
  <a href="mailto:{contact}">{contact}</a> &middot; <a href="{repo}">source on GitHub</a> &middot;
  MIT licence (the blog: CC BY 4.0) &middot; <a href="{repo}/{srckind}/main/{src}">this page's source</a></p>
</footer>
</body>
</html>
"""


def build(outdir):
    if os.path.isdir(outdir):
        shutil.rmtree(outdir)
    os.makedirs(outdir)
    pages = all_pages()
    lessons = []
    for src in pages:
        with open(os.path.join(ROOT, src), encoding="utf-8") as f:
            meta, text = front_matter(f.read())
        md = markdown.Markdown(extensions=["tables", "fenced_code", "sane_lists", "attr_list", "toc"],
                               extension_configs={"toc": {"slugify": slugify}})
        body = rewrite_links(md.convert(text), src, pages)
        h1 = re.search(r"<h1[^>]*>(.*?)</h1>", body, re.S)
        title = meta.get("title") or (re.sub(r"<[^>]+>", "", h1.group(1)) if h1 else SITE_TITLE)
        if src.startswith("docs/lessons/") and src.endswith(".md"):
            lessons.append((src, title))
        info = ""
        if meta.get("date"):
            info = f'<p class="meta">{html.escape(meta.get("series", ""))} &middot; {html.escape(meta["date"])}</p>\n'
        depth = src.count("/")
        page = PAGE.format(title=html.escape(f"{title} | {SITE_TITLE}" if title != SITE_TITLE else SITE_TITLE),
                           description=html.escape(meta.get("summary", TAGLINE)), author=AUTHOR,
                           up="../" * depth, site=SITE_TITLE, tagline=TAGLINE, nav=nav(depth), meta=info,
                           body=body, author_url=AUTHOR_GITHUB, contact=CONTACT, repo=REPO_URL, src=src, srckind="blob")
        dst = os.path.join(outdir, out_path(src))
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        with open(dst, "w", encoding="utf-8") as f:
            f.write(page)

    # The lessons have no index of their own in the repo: make one.
    items = "".join(f'<li><a href="{os.path.basename(out_path(s))}">{html.escape(t)}</a></li>'
                    for s, t in sorted(lessons))
    body = ("<h1>Lessons</h1>\n<p>Every phase of the Mirage 64 comes with a lesson: what was built, why, and what "
            "went wrong on the way. The story of the same days, told for everyone, is the "
            '<a href="../../blog/index.html">blog</a>.</p>\n<ul>' + items + "</ul>")
    with open(os.path.join(outdir, "docs/lessons/index.html"), "w", encoding="utf-8") as f:
        f.write(PAGE.format(title=f"Lessons | {SITE_TITLE}", description="The Mirage 64's lessons", author=AUTHOR,
                            up="../../", site=SITE_TITLE, tagline=TAGLINE, nav=nav(2), meta="", body=body,
                            author_url=AUTHOR_GITHUB, contact=CONTACT, repo=REPO_URL, src="docs/lessons",
                            srckind="tree"))

    for a in ASSET_DIRS:
        shutil.copytree(os.path.join(ROOT, a), os.path.join(outdir, a))
    shutil.copy(os.path.join(ROOT, "site/style.css"), outdir)
    open(os.path.join(outdir, ".nojekyll"), "w").close()      # serve the files as they are
    print(f"site: {len(pages) + 1} pages -> {outdir}")


if __name__ == "__main__":
    build(sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "build/site"))
