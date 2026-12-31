<!-- cspell:words fonttools instancer wdth wght pyftsubset unicodes liga calt tnum healthz -->

# Segno website

The site at <https://segno.aquiles.dev>: one page and a devlog. It is plain
HTML and CSS, with one script for the home page, and the server serves the
files in `public/` as they are committed.

```
public/index.html   the home page
public/home.css     and home.js, for the home page only
public/404.html     the not-found page
public/styles.css   the devlog and the not-found page
public/robots.txt   and sitemap.xml (written by build_log.py)
public/log/         the devlog pages (written by build_log.py)
public/feed.xml     the devlog's RSS feed (written by build_log.py)
public/media/       the film, wide and tall (MP4)
public/img/         renders, app captures, the film's first pictures
public/fonts/       Instrument Sans and JetBrains Mono, subset to Latin-1 (OFL)
log/                the devlog entries, in Markdown
nginx.conf          the server block inside the image
Dockerfile          nginx:alpine with public/ baked in
stamp.py            versions asset references by content hash
build_log.py        builds the devlog pages, the feed and the sitemap
```

## Devlog

The devlog lives at `/log/`, with an RSS feed at `/feed.xml`. To add an entry,
write `log/YYYY-MM-DD-slug.md`:

```markdown
---
title: What changed this week
date: 2026-11-24
summary: One or two sentences. They show in the list, the feed and link previews.
---

The body, in Markdown.
```

Then build and commit the Markdown together with the output:

```bash
python3 site/build_log.py
```

The entry is published at `/log/<slug>/`, so the slug is permanent once the
entry is live. The date in the front matter must match the file name. To
remove an entry, delete its Markdown and run the script again; it deletes the
page.

The script supports a small part of Markdown: paragraphs, `##` to `####`
headings (the title is the page's only `#`), lists, block quotes, fenced code,
inline code, links, `<https://…>` links, `**bold**` and `*emphasis*`. A
picture goes on a line of its own, with alt text and an optional caption, and
follows the rules under [Pictures](#pictures):

```markdown
![What the picture shows.](/img/name-1200.webp "Render of the console design. This is not a photo.")
```

HTML in an entry is shown as text, not passed through. The logo and the
footer's text are copied from `public/index.html`, so after changing either
one, run the script.

The Site workflow runs `python3 site/build_log.py --check` and fails when the
committed output does not match the entries.

## Home page

It shows the product, one part per screen, and says nothing about how it was
made. Keep these when you change it:

- One push of the wheel, a swipe or a key moves one whole part. Each part fits
  the screen, from 375 x 667 up. Below 620 pixels of height the parts may be
  taller, and the page scrolls freely.
- A phone's browser bars shrink while the visitor scrolls. A part is as tall as
  the screen without them (`100lvh`), or the next part shows below it. What sits
  at the bottom edge adds `--b`, so the bars never cover it. Desktop browsers
  cannot show this: check it in Safari on an iPhone, bars open and shrunk.
- Nothing is invisible while it loads. `home.js` waits for every picture (four
  seconds at most) before it asks for the film and Dash. The film's
  first picture is the part's background, and Dash stands still until his
  pictures are there.
- Dash hops in once (`dash.webp`) and then dances in a loop (`dash-dance.webp`,
  four seconds, eight beats). The hop ends where the dance starts, and
  `dash-still.webp` is the dance's first picture. The dance loads after the
  film. `HOP` in `home.js` is the length of the hop. With reduced motion he
  stands still.
- The words of a part come in when the visitor arrives, not when it loads. Its
  pictures are there before that.
- A touch surface keeps sending movement for a second after the fingers leave. The
  wheel handler in `home.js` must tell that glide from the next swipe: test
  three swipes in a row, not one at a time. One uneven swipe must move one part
  only, and a brush of the fingers none.
- `nginx.conf` allows no inline script and no `style` attribute.
- Without JavaScript, or with reduced motion, every part still reads.

The captions over the film are timed in `home.js` (`LINES`, in seconds). The
film has no sound: 35 seconds, wide (1920 x 1080) and tall (864 x 1536).

A laptop or desktop screen of more than 2200 real pixels across gets both films
in 4K (`*-4k.mp4`), and Dash and the song's first picture at about twice the size
(`*-2x.*`), when the pictures before them came at 2 MB a second or more. Every
other screen gets the small files. A changed film needs both sizes, with the
same length.

Sound starts only when the visitor presses something, and stops when they move
on to another part:

- `media/hear.mp4` is the console playing a whole song, one picture per frame
  of the music. `SAID`, `START` and `DONE` in `home.js` hold its times, in
  seconds. An upright screen shows the same film, fitted to the console.
- `media/fx-*.mp3` are one loop, plain and through one Segno effect each. They
  run together and only one is heard, so a press changes the sound at once.
  Each holds the loop three times and the page repeats the middle one, so the
  silence that a compressed file adds at its ends is never heard.
- The music is made from library recordings that may not be handed out on
  their own. Serve only whole mixes here, never one instrument.

## Asset versions

Every reference to a local asset carries `?v=<hash>`, and nginx caches assets
for a year. After changing any file under `public/`, run (it covers the devlog
pages too):

```bash
python3 site/stamp.py
```

The Site workflow runs `python3 site/stamp.py --check` and fails on a stale
version.

## Preview

```bash
docker build -t segno-site site && docker run --rm -p 8766:80 segno-site
```

Python's `http.server` cannot send part of a file, so the film does not loop
or seek there.

## Pictures

Label every picture for what it is. The console on the home page is
computer-rendered from the design, its screens are the app's own, and the page
says so. The pictures of the app come from its UI tests. None of them is a
photo. Do not use generated art.

## Fonts

The fonts are subset to keep the pages small. JetBrains Mono comes from
`assets/fonts`; Instrument Sans is the variable font from
[Google Fonts](https://github.com/google/fonts/tree/main/ofl/instrumentsans),
kept at its normal width. Regenerate them after adding characters outside
Latin-1:

```bash
fonttools varLib.instancer "InstrumentSans[wdth,wght].ttf" wdth=100 -o InstrumentSans.ttf
pyftsubset InstrumentSans.ttf --flavor=woff2 \
  --unicodes="U+0020-007E,U+00A0-00FF,U+2013,U+2014,U+2018,U+2019,U+201C,U+201D,U+2026,U+2192,U+00D7" \
  --layout-features='kern,liga,calt,tnum' --output-file=site/public/fonts/InstrumentSans.woff2
```

WOFF2 output needs the `brotli` Python package next to `fonttools`.

## Deploy

`segno.aquiles.dev` is also the appliance update mirror
([`tomassasovsky/segno-updates`](https://github.com/tomassasovsky/segno-updates)),
behind Nginx Proxy Manager on the home server. Appliances poll
`/updates/appliance/<channel>/manifest.json` and CI posts to `/hooks/sync`, so
the site takes over `/` only:

1. A push to `site/` on `master` runs `.github/workflows/site.yaml`,
   which publishes `ghcr.io/tomassasovsky/segno-site:latest`.
2. The `segno-updates` stack runs that image as `segno-site`. Its nginx proxies
   `/` to `segno-site:80` and keeps `/updates/`, `/hooks/sync` and `/healthz`.
3. The watchtower container on the same host pulls a new `latest` once a day, at
   05:00. To publish sooner, use "Pull and redeploy" with "Re-pull image" on the
   `segno-updates` stack in Portainer.

Check a deploy:

```bash
curl -sI https://segno.aquiles.dev/ | grep -i content-type
curl -s https://segno.aquiles.dev/healthz
curl -s https://segno.aquiles.dev/updates/appliance/experimental/manifest.json
```

The first prints `text/html`, the second `ok`, and the third the current
manifest.
