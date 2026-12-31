#!/usr/bin/env python3
"""Version every local asset reference in the site by content hash.

Each reference to a file under site/public with an extension nginx caches
(css, js, mp4, mp3, webp, jpg, png, svg, woff2) gets `?v=<first 8 hex of its sha256>`, so
nginx can cache assets for a year and a changed file still reaches visitors
at once.

    python3 site/stamp.py           rewrite the references in place
    python3 site/stamp.py --check   exit 1 if any reference is stale (CI)

The style sheets and home.js are stamped before the pages because their own
hashes cover the references inside them. The devlog pages and feed.xml are stamped here and
by build_log.py, so either script leaves them current.
"""

import hashlib
import pathlib
import re
import sys

PUBLIC = pathlib.Path(__file__).resolve().parent / "public"
# The files the pages reference come first, so their hashes are final. The
# devlog output (build_log.py) is stamped too, so one run covers every page.
FILES = ["styles.css", "home.css", "home.js", "index.html", "404.html", "feed.xml"] + sorted(
    str(p.relative_to(PUBLIC)) for p in PUBLIC.glob("log/**/index.html")
)
# A relative or root-relative path, or a URL on the site's own host (og:image),
# with an extension nginx caches for a year (nginx.conf). Paths that do not
# name a file under public/ are left alone.
ASSET = re.compile(
    r"(?P<prefix>https://segno\.aquiles\.dev/|(?<![\w./:-])/?)"
    r"(?P<path>[\w-][\w./-]*\.(?:css|js|mp4|mp3|webp|jpg|png|svg|woff2))"
    r"(?:\?v=[0-9a-f]*)?"
)


def version(path: str) -> str:
    return hashlib.sha256((PUBLIC / path).read_bytes()).hexdigest()[:8]


def stamp(text: str) -> str:
    def replace(m: re.Match) -> str:
        if not (PUBLIC / m["path"]).is_file():
            return m[0]
        return f"{m['prefix']}{m['path']}?v={version(m['path'])}"

    return ASSET.sub(replace, text)


def main() -> int:
    check = "--check" in sys.argv[1:]
    stale = []
    for name in FILES:
        file = PUBLIC / name
        before = file.read_text(encoding="utf-8")
        after = stamp(before)
        if after != before:
            stale.append(name)
            if not check:
                file.write_text(after, encoding="utf-8")
    if check and stale:
        print(f"stale asset versions in {', '.join(stale)}; run python3 site/stamp.py")
        return 1
    if not check:
        print(f"stamped {', '.join(stale) or 'nothing (already current)'}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
