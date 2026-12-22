# How to add a script to the Prompter app

The app reads every `scripts/*.md` file in the GitHub repo **Bamksy/teleprompter** (public).
It refreshes when the app opens, and when Banks pulls down on the Scripts list.
Adding a script never needs an app build (Codemagic ignores `scripts/**` and `*.md`).

## File
- Path: `scripts/YYYY-MM-DD-<name>.md`, for example `scripts/2026-12-22-histamine-1.md` (shows as "Histamine 1").
  The date prefix sorts the newest first, and the app shows the rest of the file name as the title.
- `<name>` = the 1-2 plain words Banks would call the topic out loud (histamine, binge eating, bloating), never a side detail or a
  clever nickname (not leptin, waypoints, tribal-loyalty). Another video on a topic that's already there gets the next number:
  `histamine-4`, `bloating-2` (Banks 2026-12-22, asked for it many times).
- Same name again = update that script (overwrite it).
- Plain text, UTF-8. Lines starting with `#` are ignored.

## Format (full sentences, decided 2026-12-11)
```
BODY
Your brain has its own immune cells, called MICROGLIA.
They're super sensitive and pick up inflammation at the PICOGRAM level.
...

HOOKS
First hook, one line, said as written.
Second hook.
```
- `BODY` line, then the body: full sentences in Banks's voice, one sentence per line, KEY TERMS in CAPS. No arrows, no numbering.
- `HOOKS` line, then **one hook per line**. Each becomes its own take (Hook 1, Hook 2, ...).
- Without BODY/HOOKS headers the whole file is one section.
- Voice follow keys on the CAPS terms and words used only once, so keep key terms in CAPS.

## From the Claude session in C:\Users\banks\Reels (local clone at `teleprompter/`)
```powershell
cd C:\Users\banks\Reels\teleprompter
git pull
# write scripts/YYYY-MM-DD-<reel>.md
git add scripts
git commit -m "Script: <reel>"
git push
```
Commit only files under `scripts/`. Any other change starts an app build.

## From Jarvis (or any web app): GitHub API
`PUT https://api.github.com/repos/Bamksy/teleprompter/contents/scripts/<YYYY-MM-DD-reel>.md`
with header `Authorization: Bearer <token>` and JSON body
`{"message": "Script: <reel>", "content": "<file text, base64>"}`.
To overwrite an existing file, add `"sha": "<sha from GET of the same path>"`.
Use a fine-grained GitHub token limited to this one repo, with Contents: read and write.
Banks creates it on GitHub. Never commit the token.

The phone shows the new script within a few minutes (GitHub caches the raw file for up to 5 minutes).
