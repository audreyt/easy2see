# Easy2See site: design record

Five static pages (`/`, `/security/`, `/download/`, `/support/`, `/privacy/`), two stylesheets (`assets/site.css` for tokens, fonts and reading pages; `assets/voices.css` for the illustrated layouts every page opts into with `body.voices`) and one small script (`assets/voices.js`, the EN / 華文 toggle). No framework, no analytics, no third-party requests. This file is not a served page; `.assetsignore` and the deploy step decide what ships.

## Direction

Easy2See reads as a sibling publication of [audreyt.org](https://audreyt.org/) and follows its "Civic Broadsheet" system (`audreyt.org/DESIGN.md`): warm cream paper, midnight ink, Spectral display and body type at weight 400, Outfit for navigation and buttons, Monaspace Argon caps for eyebrows with a vermilion tick, cobalt links, terracotta accents, hairline rules, and always-dark ink chambers for narrative turns. Where audreyt.org and this file disagree, audreyt.org wins.

What we deliberately do not copy: the vertical `唐鳳` seal (Audrey's personal chop, not the product's mark) and the dark theme (the site stays light, `color-scheme: light`).

## Tokens (`:root` of `assets/site.css`, values from audreyt.org light mode)

| Token          | Value     | Use                                                                    |
| -------------- | --------- | ---------------------------------------------------------------------- |
| `--paper`      | `#f9f7ef` | page ground                                                            |
| `--warm`       | `#f1ede1` | lifted band (`.listening`, notes)                                      |
| `--surface`    | `#ffffff` | ticket, skip link                                                      |
| `--ink`        | `#0b1425` | headings, pill button, always-dark chambers (`.tomorrow`, colophons)   |
| `--text`       | `#22313f` | body                                                                   |
| `--slate`      | `#394751` | italic intros and ledes                                                |
| `--muted`      | `#525f6d` | receipts, meta                                                         |
| `--border`     | `#dcd7c9` | hairlines                                                              |
| `--cobalt`     | `#184b90` | links (38% underline, full on hover), focus ring                       |
| `--gold`       | `#b0361b` | eyebrows, `h1 em`, hover, list markers                                 |
| `--gold-light` | `#ffa380` | accents on ink                                                         |
| `--teal`       | `#146572` | illustration mineral hue                                               |
| `--seal`       | `#c23a1c` | the Easy2See glasses mark                                              |
| `--sun`        | `#f7532b` | decorative strokes only: eyebrow ticks, nav underline, ticket shadow   |

Font stacks: `--serif` / `--display` (Spectral, then Iansui), `--sans` (Outfit), `--mono` (Monaspace Argon).

The illustrations in `assets/pqai/` (`room`, `people`, `captions`) and the inline RSA / ML-DSA print use the same palette: line ink `#0b1425`, cobalt and teal for the blues, `--sun` / `--seal` / `--gold` for the vermilions, skin tones unchanged. `social.svg` / `social.png` still carry the previous palette.

## Fonts: self-hosted

All in `assets/fonts/`, same-origin, `font-display: swap`. Latin faces carry audreyt.org's Latin `unicode-range` so CJK punctuation falls through to Iansui.

| Family          | File                                                          | License (SIL OFL 1.1) |
| --------------- | ------------------------------------------------------------- | --------------------- |
| Spectral        | `spectral-400.woff2`, `spectral-400i.woff2`, `spectral-600.woff2` | `OFL-Spectral.txt`    |
| Outfit          | `outfit.woff2` (variable)                                     | `OFL-Outfit.txt`      |
| Monaspace Argon | `monaspace-argon-400.woff2`, `monaspace-argon-500.woff2`      | `OFL-Monaspace.txt`   |
| Iansui          | `iansui-site.woff2` (subset)                                  | `OFL-Iansui.txt`      |

The Latin files are copied from `audreyt.org/fonts/`. `iansui-site.woff2` contains only the CJK characters used on these five pages. After changing Chinese copy, rebuild it from `Iansui-Regular.ttf` (https://github.com/ButTaiwan/iansui):

```sh
cd cloud-v2/websites/easy2see
python3 -c "import re,pathlib; t=''.join(pathlib.Path(p).read_text() for p in ['index.html','security/index.html','download/index.html','support/index.html','privacy/index.html']); print(''.join(sorted({c for c in t if ord(c)>=0x2E80 or 0x2000<=ord(c)<=0x206F})),end='')" > /tmp/e2s-cjk.txt
pyftsubset Iansui-Regular.ttf --text-file=/tmp/e2s-cjk.txt --flavor=woff2 --layout-features='*' --output-file=assets/fonts/iansui-site.woff2
```

## Content rules

- Upstream license: Apache-2.0 (the default branch `dev` of MentraOS; links use `blob/HEAD/LICENSE`, not `main`, which still holds an older MIT copy).
- Credit Mentra, MentraOS and its contributors prominently on the home page and concisely in the footer, linking https://github.com/Mentra-Community/MentraOS and its Apache-2.0 license.
- Explain the fork: an account-free, on-device variant focused on captions, translation, teleprompter and local conversation AI; Mentra cloud sessions and telemetry are disabled so speech and transcripts stay on the phone; targets display glasses such as Even G2, with phone-only use supported.
- Describe the upstream platform respectfully and only with claims we can support; do not promise "no networking" (model downloads and update hosting remain, as the privacy page says).
- Mentra Live has no display and cannot show captions or teleprompter text.
- Support and privacy wording, domains and paths (`/support/`, `/privacy/`, canonical `easy2see.app`) are preserved.
