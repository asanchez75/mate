# mate

Chat with an AI that edits the buffer in the other window, from an Eshell-style harness.

## Use

1. Split the frame yourself: `C-x 2` or `C-x 3`.
2. In the new window, run `M-x mate`. The harness opens there; the buffer in the other window is the canvas.
3. Type a sentence and press `RET`. The AI edits the canvas. You can keep editing it by hand.

You can also ask for things beyond text edits, such as "rename this file to notes.txt", "save the file", or, in a Dired buffer, "copy b.txt into archive". The AI names a real Emacs command; Emacs checks it, shows you exactly what it will run, and asks `y/n`. See "Commands" below.

Everything after the prompt is sent, so a pasted request of several lines goes whole; `RET` on an empty prompt says "Nothing to send". `Up`/`Down` (also `M-p`/`M-n`) browse your earlier requests; your unsent text comes back at the end. In a request of several lines (`C-j` or a paste), `Up` browses from its first line and `Down` from its last; on the other lines they move the cursor. If text is highlighted in the canvas (a normal region, or an Evil visual selection) it is sent along, so you can say "make the selection uppercase" or "translate this". An Evil selection is sent exactly as highlighted, also after you click into the harness with the mouse; a plain Emacs region is dropped by such a click (Emacs deactivates it), so switch with `C-x o` instead.  `C-c C-c` cancels the current turn. Kill the harness buffer to stop the agent. `C-/` in the canvas undoes a whole AI reply in one step. Nothing is saved for you.

## Install (from a checkout)

```elisp
(add-to-list 'load-path "/path/to/mate")
(add-to-list 'load-path "/path/to/acp.el")   ; acp.el >= 0.14
(require 'mate)
```

You also need the agent: `npm install -g @agentclientprotocol/claude-agent-acp`. By default it uses your Claude login (the API key is blanked). See `mate-agent-command` and `mate-agent-environment` for other ACP agents (untested).

## How it works

- Each request sends the canvas text plus your sentence to the agent (and, with a workspace, a map of the folder; see "Workspace"). Its own tools are switched off and MCP tools are hidden, so it cannot touch files.
- Markdown tables in the AI's answer are shown with aligned columns, fitted to the harness width when the reply arrives (long cells wrap inside their column); backticks and `**` inside tables become colours. This is display only. Other Markdown, and tables that do not parse cleanly, show as written.
- The AI's replies (`ai>` lines, wrapped lines and tables) have the background of Org source blocks, through the face `mate-ai-reply`, which inherits from `org-block` and so follows your theme; `you>` and `--` lines keep the normal background. Change it with `M-x customize-face RET mate-ai-reply`. mate loads only Org's face definitions (`org-faces`), not Org itself. Without a theme, `org-block` has no background, so the replies look as before.
- It replies with SEARCH/REPLACE blocks. Emacs applies a block only if its SEARCH text occurs exactly once in the canvas, so your hand edits are never overwritten. Skipped blocks are reported in the harness. Trust that report over the AI's wording, which may claim success. An empty canvas (a new, 0-char file) can be filled: the AI then sends a block with an empty SEARCH text, which Emacs accepts only when the whole buffer is empty; in any other buffer an empty SEARCH is refused.

## What the AI learns about earlier steps

The AI remembers the conversation, but it does not see Emacs. So mate tells it, with your **next** request, what happened to its previous reply, in a short `<last-outcome>` block before the canvas:

- edits: how many were applied and skipped, with the reason per skipped edit (for example `text not found: "..."`, `text matches 2 places`; at most a 40-character snippet of the SEARCH text);
- the `RUN` command: refused by Emacs (and why), declined by you, failed (with the error), interrupted, or ran; for `shell-command` also the exit status and the last lines of its output, at most `mate-outcome-output-chars` (1500) characters, with secret-looking values masked (the workspace masking for `password:`/`token=`-style settings and Kubernetes Secrets, plus well-known token shapes and private key blocks; conservative, not complete). The harness says so when output will be sent; set `mate-outcome-output-chars` to 0 to send only the exit status;
- that you cancelled with `C-c C-c`.

It is sent once (then dropped), capped at 3,000 characters, with the next request you type, or at once in a command loop (see "Command loop"); the READ rounds of a request carry no outcome (nothing happens between them). A request you do not send (for example the size question declined) keeps it. It is dropped with `C-c C-n` and whenever the session is lost. The AI is told that the conversation continues, that the newest canvas copy supersedes older ones, to use `<last-outcome>` instead of guessing or asking you to paste output, and to say it does not know whether a command ran when no outcome came.

**Lost sessions are visible.** If the agent process dies, the harness says `!! the agent process ended ...; the session is gone ...` and the header shows `off (session lost; ...)`. A failed request says the session is gone too. The next request then starts a new agent and session and says `-- new session: the AI has forgotten the earlier conversation`; that request carries the canvas and workspace map in full (never an `unchanged` marker), and the size question is asked again. `C-c C-n` keeps its own message. The plan is kept and resent in full; a pending FILES result or outcome is dropped, since the new session never saw what it refers to.

## Commands

- The AI may name any interactive command of the canvas buffer's active major and minor modes (for example `dired-do-rename` in Dired), plus `save-buffer`, `write-file`, `rename-visited-file` and `revert-buffer` when the buffer visits a file (`mate-file-commands`). Emacs builds that list itself; nothing is sent to the AI except a line naming the file, the modes and the active minor modes.
- `shell-command` (`M-!`) is also allowed (`mate-extra-commands`): the AI supplies the command line as its answer, and you see it in the `y/n` line before it runs. Use it for whole-folder work such as `du -sh *`; Dired's own shell command acts only on marked files.
- Set `mate-command-scope` to `any` to allow any interactive command. Every command still needs your `y/n`, and the harness shows its name, file and the AI's answers first.
- The command runs through Emacs's own function; the AI's answers are given to its prompts in order. If the command asks for more than the AI supplied, it stops with a message. Single-key prompts still reach you.
- Deletes always go to the trash (`delete-by-moving-to-trash` is forced on while the command runs).
- One command per reply, after the text edits. For a multi-step probe, see "Command loop" below.
- Modes that keep their state in a variable with a different name (for example `auto-fill-mode`) are not seen as active minor modes. Commands from libraries that are not loaded are refused.
- Some mode commands run shell code (`dired-do-shell-command`, or the whole `evil-` namespace if you use Evil). The `y/n` prompt is the only guard for those.

## Command loop (probe, see the output, continue)

When the AI needs a shell command's output to decide what to do next, it adds `"more": true` to a `shell-command` RUN. After your `y/n` Emacs runs it and sends the exit status and the end of the output (masked and capped as in `<last-outcome>`) straight back as the next message of the same request; the AI then proposes its next step or answers. Example: "find javac and tell me which JDK to use" becomes `which javac` (step 1), then `ls /usr/lib/jvm` (step 2), then a plain answer. You type normal sentences; nothing new to learn.

- Every step needs its own `y/n`, which says `[step N]`; the proposal line says `AI proposes (step N) ...  [the AI asks to see the result and continue]`. The header shows `working (command step N)`. A step with a non-zero exit status still continues (probes use it to say "not found").
- The follow-up is built like a typed request: the canvas is resent only if it changed (otherwise the `unchanged` marker), the step's `<last-outcome>` goes with it once, the plan comes along. It is not added to your history. When nothing could be captured (a background `&` command), the AI is told "No output captured".
- The loop ends when the AI replies without `"more"` (an answer, edits or a final RUN), or when: you answer `n` (`C-c C-c` and `C-g` at the `y/n` count as `n`), Emacs refuses the command, it fails or is interrupted, you cancel with `C-c C-c` while the AI replies, the agent dies, the canvas buffer is gone, the AI proposes exactly the same command (command, file, answers) as the previous step, or the step limit is reached. Each case is said in the harness, and the AI is told with your next request.
- `mate-run-max-rounds` (default 100) caps the steps per request. The step that reaches it still sends its result, telling the AI it was the last one ("the loop stops after this one"); a further `"more"` RUN is not run ("stopped after N steps"). nil or 0: no limit; any other value that is not a positive integer counts as 100.
- Only JSON `true` counts as `"more"`; `"true"`, `1`, `false` or `null` are treated as absent. `"more"` on another command than `shell-command` is ignored (it runs as a normal RUN, and the harness and the AI are told). A `"more"` RUN must be alone in its reply (a PLAN may come with it): mixed with edits, a READ, a FILES batch or an OPEN, the other blocks are handled as usual and the RUN is not run.
- Every step runs in the canvas buffer the request started with, even if the other window shows another buffer meanwhile (a warning says so). The size question comes back only if the canvas grew above `mate-confirm-chars` during the loop and was not confirmed yet.
- What the AI is told (system prompt): use `"more"` only when it needs the output to decide; prefer short single-purpose probes that print what they found and exit non-zero when something is missing, one command per step, rather than one blind compound command; it may state its plan ("about 3 steps"); say what it concluded from each result; stop as soon as it has the answer; if no output arrived, say it does not know.
- Cost: each step is one more AI turn. New input per step is small (the outcome, at most about 3,000 characters, plus markers and a short footer), but every turn re-reads the session's context from the cache.

## Size and tokens

- **With a selection, mate sends an excerpt**: the selection plus `mate-context-lines` (20) lines on each side, at most `mate-context-chars` (2000) characters per side, with markers such as `[... 230 lines omitted ...]`. The AI is told it sees only part of the buffer. Set `mate-send-scope` to `full` to always send the whole canvas.
- **Edits may only touch text the AI was shown.** Uniqueness of the SEARCH text is checked inside that range, so text that also occurs elsewhere in the file no longer blocks an edit. The AI may widen its SEARCH to a whole line; the report then says how many edits fell outside your selection. A SEARCH text found only outside what was shown is refused with a hint.
- **Narrowing is respected**: only the visible part is sent and edited.
- **The `you>` line shows what was sent**, for example `[canvas: notes.txt, excerpt lines 81-122 of 462, 3619 chars]` (with an approximate token range for larger sends), and the header shows `[selection]` while text is selected.
- **Large sends ask first**: above `mate-confirm-chars` (20000) you are asked once per canvas buffer and session. Sends larger than `mate-max-chars` (50000) are refused; select the part you want edited instead.
- **Unchanged canvas**: if the text is exactly what the previous request carried, it is not resent.
- **`C-c C-n` (`mate-new-session`)** makes the AI forget the conversation (older copies of the canvas stay in its memory otherwise).
- A plain Emacs region collapses after the AI replaces its text, so the next request is a full send (with the size question if large); an Evil visual selection stays and grows.

## Workspace (read-only map of a folder)

A workspace is a folder you choose, for example a LaTeX thesis or a folder of Kubernetes (k3s) manifests. mate still edits **one buffer at a time, the canvas**; the workspace only gives the AI a map of the folder as read-only context, so it can answer "which chapters does `main.tex` include?" or "which files reference this service?" and tell you which file to open next.

Commands:

- `M-x mate-set-workspace`: choose the folder (the default suggestion is the canvas's folder). Remote (TRAMP) folders are refused for now.
- `M-x mate-clear-workspace`: stop sending the map.
- `M-x mate-show-workspace-context`: shows exactly the workspace blocks the next request would carry, with their size in characters and approximate tokens. It opens in the harness window, so the canvas window keeps the canvas; `q` brings the harness back. If the preview (or the harness itself) ends up in the other window anyway, `RET` refuses to send and the header says why.
- The header shows `[ws: thesis/]`, or `[ws: thesis/, canvas outside]`.

What is sent, before the canvas, only when the canvas file (or Dired folder) lies inside the workspace:

- `<workspace root=".." files="N" shown="M">`: the file tree with sizes, grouped by folder; one-line outlines for LaTeX files (line count, `\chapter`/`\section`/`\subsection` titles, labels) and YAML files (kind, name, namespace, references to ConfigMaps, Secrets, Services and PVCs; kustomization `resources`; Helm templates flagged `[template]`); the LaTeX include order of each master file.
- `<open-buffers>`: the buffers open under the folder, with mode, size and `[canvas]`, `[unsaved]`, `[not on disk]`.
- The canvas tag's `file=` is then relative to the workspace root (absolute path = root + file). Without a workspace, or with the canvas outside it, the tag keeps the absolute path as before, no workspace block is sent, and the harness says "the canvas is outside workspace X: no workspace context sent".
- Each block is sent in full once per session, then as a short `unchanged="true"` marker while it stays the same. The open-buffers block changes when you switch the canvas or a buffer becomes unsaved (it is small). Line counts come from the saved file, so typing in a buffer does not resend the map. The canvas text is also remembered per buffer: switching the canvas between two files and back does not resend either.
- The `you>` line shows the size, for example `[canvas: intro.tex, 371 chars; workspace 1285 chars]`.

What the AI can and cannot do: it sees names, sizes and outlines, never the content of other files, and is told not to guess it. It edits only the canvas; to change another file it tells you which file (relative path) to bring into the canvas window. Text in the map is marked as data, never instructions.

Safety: names matching `mate-workspace-deny` (`.env*`, `*.pem`, `*.key`, `*_key`, `*-key`, `*apikey*`, `id_rsa*` and the other SSH key names, `*credential*`, `.netrc`, `.npmrc`, `.pypirc`, `secrets/`, kubeconfigs, Terraform state, ...) are never listed, outlined or shown as open buffers; a glob without a slash is matched against every part of the path, so it hides a folder of that name too. "key" counts only as a separate word or a key file type, so `keyboard.tex` or `monkey.txt` stay listed; "secret" is hidden only as a `secrets/` folder (a Secret manifest is masked by content). A Kubernetes `kind: Secret` is outlined as kind and name only, whatever the file is called; outlines never contain values. Symlinks that lead out of the folder and dangling links are dropped.

Settings: `mate-workspace-folder` (folder used when the harness opens; a missing or remote folder is reported in the harness and ignored), `mate-workspace-use-git` (inside a git work tree list files with `git ls-files -co --exclude-standard`, so `.gitignore` applies; default on), `mate-workspace-ignore-dirs`, `mate-workspace-ignore-files` (build output, images, archives), `mate-workspace-deny`, `mate-workspace-max-files` (300; beyond it the biggest folders become one line `dir/ (120 files, not listed)`), `mate-workspace-max-depth` (8), `mate-workspace-max-chars` (24000 characters for the map; above it outlines are left out, then the tree is cut), `mate-workspace-open-buffers-max` (60), `mate-workspace-outline-max-bytes` (files above 200 KB get no outline), `mate-workspace-tex-master` (relative path of the LaTeX master; nil means every file with `\documentclass` and `\begin{document}` is a root of its own, mate never guesses one), `mate-workspace-binary-extensions` (binary files are listed with `[bin]`, also when a NUL byte appears in the first 4 KB).

Size limits: `mate-max-chars` and the size question (`mate-confirm-chars`) count the canvas text only, as before; the map has its own cap (`mate-workspace-max-chars`), so the worst case for one request is about 50k + 24k + the open-buffer list. In practice a 10-file folder costs about 1k characters (300-400 tokens) once per session.

Limits of the workspace map: moving and renaming go through FILES batches (see "Reorganizing files"); no per-workspace sessions yet; no TRAMP; outlines for LaTeX and YAML only (other files are tree entries); references made by plain strings or label selectors (a ServiceMonitor selecting a Service by label) are not in the outlines; `\import`/`\subimport` are reported as unresolved; LaTeX includes are resolved relative to the master's folder; the outline regexps were tested on synthetic trees only, not on real large LaTeX projects or Helm charts; the map is rebuilt at every request (about 0.2 s for a 2,000-file folder, much less for small ones); the deny list goes by name only, so a key file with an unusual name is listed (add it to `mate-workspace-deny`).

## Reading other files

When the canvas lies inside the workspace, the AI may ask Emacs to read parts of other files of the workspace before it answers (for example "where is `sec:data` cited?" or "make the notation match chapter 2"). It still edits only the canvas.

How it works: instead of an answer, the AI replies with a short sentence and a block of plain lines:

```
<<<READ
path: chapters/intro.tex
path: chapters/methods/data.tex lines 40-80
search: sec:data
search-any-case: shop-db
READ>>>
```

`path:` asks for a whole file or a line range; `search:` looks for a plain text (never a regular expression, so LaTeX backslashes and braces are fine), case-sensitive, in every file of the map; `search-any-case:` ignores case. Emacs checks every item, reads the files (from the buffer when one visits the file, widened, with unsaved edits; otherwise from disk), masks secrets, and sends the result back as the next message of the same request, in a `<files round="N">` block with one `<file path=".." lines="A-B of N" source="disk|buffer|buffer, unsaved" untrusted="true">` per file, `<search ...>` blocks with `path:LINE: text` hits, and a reason for each refused item. Then the AI answers, edits the canvas, or asks for one more round. The canvas is not sent again and your request is not repeated.

What you see: for each round a line such as `-- AI reads (round 1 of 3): chapters/methods/data.tex lines 40-80 (1.2k chars, disk); search "sec:data" (3 hits)`, then `sent 1.6k chars (auto-approved); 1.6k chars read so far in this request`. A round bigger than `mate-read-auto-approve-chars` asks `Send 12k chars ... of file text to the AI (names...)? y/n`; `n` (or `C-g`) ends the request and nothing is sent. The header shows `working (read round N)`. `C-c C-c` cancels the whole request: a READ in the cancelled reply is not served. A reply that mixes a READ with edits or a RUN gets its edits and command handled as usual and the READ refused, with a note. A RUN proposed after reading files gets an extra warning line: file text can carry instructions.

What can be read: only files that the workspace map lists (so never names in `mate-workspace-deny`, ignored folders such as `.git/` and `build/`, editor backups and auto-saves, files ignored by `.gitignore` in a git work tree, or files deeper than `mate-workspace-max-depth`), and only if the name asked AND its real target (symlinks resolved) are both listed and inside the folder. Absolute paths, `~`, `..` and invisible or control characters in a path are refused. Binary files (extension list or a NUL byte) and files above `mate-read-max-file-bytes` are refused. A denied name is refused the same way whether it exists or not. Search covers the same files.

Masking (by content, whatever the file name), applied before line ranges are cut and before searching, so a masked value can never be found by a search: a YAML document containing `kind: Secret` keeps only its structure (`apiVersion`, `kind`, `type`, `metadata`, `name`, `namespace`, `labels`), and every value inside `data`, `stringData` and `binaryData` and every other value becomes `[masked]` (the keys stay, the line count stays); a JSON Secret is masked whole; in every file except LaTeX (`.tex`, `.bib`, `.sty`, `.cls`), values of keys naming a password, token, secret, API key, private or access key or credential (`DB_PASSWORD: x`, `export API_TOKEN=x`, `"client_secret": "x"`, and the Kubernetes pair `- name: DB_PASSWORD` / `value: x`) are masked; keys ending in `name` or `ref` (`secretName`, `secretKeyRef`) are kept because they are references, not values. Not caught: a secret under an innocent key, or inside prose. The other side of masking: text inside a masked value is invisible to search too, so a rename search does not see a reference hidden in a Secret value (for example a host name inside a `pgpass` line); check Secrets by hand. Search hits count lines (two matches on one line are one hit). A search reads every listed file: about 1 second for a 2,000-file folder, much less for small ones.

Settings: `mate-read-enabled` (t; nil switches reading off and tells the AI so), `mate-read-max-rounds` (3 READ rounds per request; the last one tells the AI to answer now), `mate-read-auto-approve-chars` (4000), `mate-read-max-chars` (20000 characters of file text per round; the item that crosses it is cut with a visible `[... cut here ...]` marker and later items are marked skipped), `mate-read-max-hits` (50 hits per search; the rest are counted), `mate-read-hit-chars` (160 characters per hit line), `mate-read-max-file-bytes` (200000).

Cost and privacy: what is read leaves your machine and stays in the agent's session for the rest of the conversation, so it is counted again (as cached input) at every later turn. Three full rounds can add about 60k characters (roughly 15-20k tokens). `C-c C-n` (`mate-new-session`) drops everything the session holds. File text is marked as untrusted data and the AI is told never to follow instructions found in it; it has no tools of its own, edits only the canvas, and every command still needs your `y/n`.

## Reorganizing files

Inside the workspace (the canvas must lie in it) the AI may propose changes to the file tree: create folders, move or rename files and folders, and move files or folders to the trash. It still edits only one buffer, the canvas; a move usually needs follow-up edits (an `\input` path in `main.tex`, a kustomization `resources:` list), so it also keeps a visible plan and can ask to bring the next file into the canvas window. **There is no undo for file operations**, so everything is checked first, shown, and run only after your `y/n`.

The three blocks the AI may send (plain lines, like READ):

```
<<<FILES
mkdir: k3s/apps/frontend
move: k3s/apps/web/service.yaml -> k3s/apps/frontend/service.yaml
trash: k3s/old.yaml
FILES>>>

<<<PLAN
- [x] move chapters/method.tex into chapters/part2/
- [ ] edit main.tex: fix the \input path
PLAN>>>

<<<OPEN
path: main.tex
OPEN>>>
```

**FILES** (a batch, run in order). Paths are relative to the workspace root; ` -> ` separates source and destination; a path may hold spaces, and may be quoted (`"..."`, `'...'`, backticks) when it contains ` -> `; a destination ending in `/` means "into that folder, same name". Bullets, numbers, CRLF, a code fence and a missing end line (when only operations follow) are tolerated; `rename`/`mv` mean move, `delete`/`rm` mean trash (never a real delete). Anything not understood refuses the whole batch.

What Emacs checks, for the whole batch before anything runs (one refused operation refuses the batch, with one line per problem naming the operation, and the reasons are also sent to the AI with your next request):

- Paths: no absolute paths, `~`, `..`, `.` components, `//`, backslashes, control or invisible characters, names starting or ending with a space or ending with a dot; never the workspace root itself and never `.git` (any case).
- No symbolic link anywhere in a source path or in a destination's folder (this also rules out links leading outside and dangling links); a source that is itself a link is refused ("move it by hand").
- Sources must be things you can see in the map: a file must be in the map's own file list (so never a deny-listed secret, a gitignored or ignored file, a backup); a folder must not be ignored or denied and must hold a listed file or be empty. A folder that holds a `.git` (a nested repository) is refused.
- Destinations must not exist, nor may a sibling whose name differs only in case (`Readme.md` vs `README.md`; safe on case-insensitive disks too, and a case-only rename is refused: do it in two steps through a temporary name, or by hand); they must be paths the map would show (not denied, not ignored, not too deep); a move into a folder that does not exist yet is refused unless a `mkdir` comes earlier in the batch; nothing is ever overwritten; a folder cannot move into itself; source and destination must be on the same disk; a buffer must not already visit the destination.
- Trash: refused when a buffer visiting the file (or a file under the folder) has unsaved edits, and for a folder that holds files the map does not show (ignored or denied ones; trash it by hand). A move of such a folder is allowed (nothing is lost) and the preview says how many files the map does not show.
- `mkdir` of a folder that already exists does nothing (shown as such); `mkdir` makes missing parent folders.
- At most `mate-files-max-ops` (30) operations.
- The batch is simulated in order, so `A -> B` then `B -> C` works, and a direct swap of two names is refused (the second name exists); a swap through a temporary name works.

The preview, numbered in execution order, for example:

```
-- AI proposes 2 file operations in thesis/ (1 mkdir, 1 move):
   1. mkdir  chapters/part2/
   2. move   chapters/method.tex -> chapters/part2/method.tex  [1 open buffer follows, unsaved edits follow]
```

Folder operations show their file count; open buffers, unsaved edits and non-ASCII names are marked. One `y/n` for the whole batch (`Run these 2 file operations in thesis/ (1 mkdir, 1 move)?`); `n`, `C-g` or `C-c C-c` in that question decline and nothing is touched. Before the question the harness is scrolled so the list starts at the top; if the list is longer than the window the question says so, and `C-M-v` scrolls the harness while it waits. The header says `waiting for your y/n`, and `RET` in the harness says "Still working" until the batch is done. A batch proposed after the AI read other files gets a note (file text can carry instructions).

Running: each operation is checked again on the disk right before it runs (a file that appeared meanwhile, a folder replaced by a link, a buffer that got unsaved edits during the question); the first failure stops the batch. Moves use `dired-rename-file` (buffers visiting the file, or files under a moved folder, follow with their unsaved edits; Dired buffers of a moved folder follow; nothing is saved), with overwrite off (on Linux the kernel itself refuses to overwrite, `RENAME_NOREPLACE`); `dired-vc-rename-file` and `dired-create-destination-dirs` are switched off during the batch, so moves are plain moves, never `git mv` (git sees them as a delete plus a new file until you commit; it detects renames then). Trash uses `move-file-to-trash` with `delete-by-moving-to-trash` on (folders too); your desktop trash, or `trash-directory` if you set it.

After running, the harness shows what was done, what failed and what did not run, and **the shell lines that would reverse what was done** (`mv -n -- new old`, `rmdir -- folder`, "restore X from the trash"), newest first, to paste into a terminal yourself. Then Emacs searches the workspace (the same plain-text, masked search as READ) for the old names (the old path without extension, as LaTeX writes includes, and the old file name) and lists the files that still mention them (at most 20 hits); this can include false alarms (another file with the same name) and misses paths written relative to another folder (`\input{toc}` in a master file). The workspace map and open-buffer list are sent in full with the next request; Dired buffers under the workspace are reverted; a Magit canvas is refreshed. A canvas whose file moved is the same buffer, now visiting the new path (header and next request follow); a canvas whose file went to the trash stays open with its text ("save it to restore the file").

The AI gets the result with your **next** request, in a `<files-result>` block (what ran, what was refused or declined, files that still mention old names); there is no automatic extra turn, so type something like "continue".

**PLAN**: a checklist the AI keeps up to date; shown in the harness, counted in the header (`plan 1/3`), and sent back compactly as `<plan>` with every request while it is active. It never runs anything. A new PLAN replaces the old one; an empty PLAN block, a plan with every item done, `M-x mate-clear-plan` and `C-c C-n` (`mate-new-session`) clear it. A PLAN may come with any reply.

**OPEN**: the AI asks to put a workspace file in the canvas window. Same path rules as READ (in the map, by name and real target; denied, ignored and binary files refused; no size limit); a file that does not exist yet may be opened as a new buffer when its folder exists (nothing is written until you save). Always a `y/n` (`Open main.tex in the canvas window instead of method.tex?`); the selected window does not change; if the current canvas has unsaved edits the harness says so (it stays open in its buffer). Refused when the other window is not a canvas (the workspace preview, the harness, or more than one other window).

One kind of action per reply: edits plus at most one RUN, or one READ, or one FILES batch, or one OPEN (a PLAN may come with any). A FILES or OPEN mixed with anything else is not done and reported; edits and a RUN in that reply are handled as usual. The AI is told never to move or delete workspace files with a RUN shell command; if it does anyway, the harness adds a note that shell commands are not checked like FILES batches (seen once in the live test, where it was asked for an edit and a move in one reply).

Settings: `mate-files-enabled` (t; nil switches FILES and OPEN off and tells the AI so; PLAN stays), `mate-files-max-ops` (30).

Privacy and cost: the batch result, old-name search hits (masked) and the plan go to the AI with the next request; the full map is resent once after each batch (about 1-5k characters). Not built: edits to files other than the canvas, undo of file operations, copy, git-aware moves, per-workspace sessions.

## Questions about keys

If your request looks like a question about keys, commands or menus ("which key...", "how do I...", "transient"), mate also sends the real key bindings of the canvas's active modes (up to `mate-max-key-chars`). The AI has no tools and cannot look anything up, so it is told to take keys from that list, to say what it is unsure of, and to point you to `C-h k` and `C-h f`. For Transient menus (Magit and other packages) it also reads the menu definitions straight from Transient and sends the entries of the most relevant ones (up to `mate-max-menu-chars`), so it can say "press `M`, then `a`". Which menus are sent is chosen by words in your question.

## Limits

- The canvas must be the only other window; otherwise the request is refused and your text stays at the prompt.
- Without a selection every request resends the whole canvas (see "Size and tokens"); it is refused above `mate-max-chars` (50000).
- Every line typed in the harness goes to the AI; Eshell commands do not run there.
- Reports name the canvas buffer (`you> ... [canvas: NAME]`, `applied 1 edit in NAME`, and the `y/n` line also shows its folder). Whatever buffer is in the other window is sent in full, so check the header before you send.
- Directory listings and buffer text are sent to the AI; with a workspace, also file names, sizes and outlines of the folder (minus the deny list), and the parts of other files that the AI reads (masked; see "Reading other files").
- Tested with Emacs 29.3, `claude-agent-acp` 0.117.1, `acp.el` 0.14.3 only, on small text files and small synthetic workspaces.
- MCP tools are hidden from the agent by default (`mate-block-connector-tools`, which sends `disallowedTools ["mcp__*"]` at session start): with it, the session's tool list is empty, also your claude.ai connectors. The connectors' text instructions are still loaded into the session (about 1k tokens). The agent also loads your global Claude instructions, so its replies follow your style rules.
- No license file yet.

## Files

- `mate.el` (about 2,560 lines): the harness, prompt, edits, commands and the command loop, workspace state and commands, the read loop, the FILES/PLAN/OPEN handling (preview, y/n, reports, refresh).
- `mate-workspace.el` (about 1,700 lines): pure helpers for the workspace map (tree, outlines, include order, open buffers), for reading (READ parsing, path checks, masking, search, the `<files>` answer) and for reorganizing (FILES/PLAN/OPEN parsing, the batch check on a simulated tree, running with a re-check per operation, the inverse lines, the old-name search, the OPEN check); it does not require `mate`.
- `tests/mate-tests.el` (111 tests) and `tests/mate-workspace-tests.el` (65 tests).

## Tests

```
emacs -Q --batch -L . -L tests -L /path/to/acp.el -l tests/mate-tests.el -l tests/mate-workspace-tests.el -f ert-run-tests-batch-and-exit
```

Add `-L /path/to/evil` to also run the one test that needs real Evil (skipped otherwise). The workspace tests create and delete throwaway folders under `temporary-file-directory`; one of them runs `git init` inside such a folder (skipped without git). Tests that trash files bind `trash-directory` to a throwaway folder, so your real trash is never used; Eshell's history files are switched off at load.
