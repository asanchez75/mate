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
- It replies with SEARCH/REPLACE blocks. Emacs applies a block only if its SEARCH text occurs exactly once in the canvas, so your hand edits are never overwritten. Skipped blocks are reported in the harness. Trust that report over the AI's wording, which may claim success. An empty canvas (a new, 0-char file) can be filled: the AI then sends a block with an empty SEARCH text, which Emacs accepts only when the whole buffer is empty; in any other buffer an empty SEARCH is refused.

## Commands

- The AI may name any interactive command of the canvas buffer's active major and minor modes (for example `dired-do-rename` in Dired), plus `save-buffer`, `write-file`, `rename-visited-file` and `revert-buffer` when the buffer visits a file (`mate-file-commands`). Emacs builds that list itself; nothing is sent to the AI except a line naming the file, the modes and the active minor modes.
- `shell-command` (`M-!`) is also allowed (`mate-extra-commands`): the AI supplies the command line as its answer, and you see it in the `y/n` line before it runs. Use it for whole-folder work such as `du -sh *`; Dired's own shell command acts only on marked files.
- Set `mate-command-scope` to `any` to allow any interactive command. Every command still needs your `y/n`, and the harness shows its name, file and the AI's answers first.
- The command runs through Emacs's own function; the AI's answers are given to its prompts in order. If the command asks for more than the AI supplied, it stops with a message. Single-key prompts still reach you.
- Deletes always go to the trash (`delete-by-moving-to-trash` is forced on while the command runs).
- One command per reply, after the text edits. No multi-step loop: ask again for the next step.
- Modes that keep their state in a variable with a different name (for example `auto-fill-mode`) are not seen as active minor modes. Commands from libraries that are not loaded are refused.
- Some mode commands run shell code (`dired-do-shell-command`, or the whole `evil-` namespace if you use Evil). The `y/n` prompt is the only guard for those.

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

Limits of the workspace map: no moving or renaming of files across the folder (planned: a `FILES` batch); no per-workspace sessions yet; no TRAMP; outlines for LaTeX and YAML only (other files are tree entries); references made by plain strings or label selectors (a ServiceMonitor selecting a Service by label) are not in the outlines; `\import`/`\subimport` are reported as unresolved; LaTeX includes are resolved relative to the master's folder; the outline regexps were tested on synthetic trees only, not on real large LaTeX projects or Helm charts; the map is rebuilt at every request (about 0.2 s for a 2,000-file folder, much less for small ones); the deny list goes by name only, so a key file with an unusual name is listed (add it to `mate-workspace-deny`).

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

- `mate.el` (about 1,750 lines): the harness, prompt, edits, commands, workspace state and commands, the read loop.
- `mate-workspace.el` (about 1,000 lines): pure helpers for the workspace map (tree, outlines, include order, open buffers) and for reading (READ parsing, path checks, masking, search, the `<files>` answer); it does not require `mate`.
- `tests/mate-tests.el` (74 tests) and `tests/mate-workspace-tests.el` (43 tests).

## Tests

```
emacs -Q --batch -L . -L tests -L /path/to/acp.el -l tests/mate-tests.el -l tests/mate-workspace-tests.el -f ert-run-tests-batch-and-exit
```

Add `-L /path/to/evil` to also run the one test that needs real Evil (skipped otherwise). The workspace tests create and delete throwaway folders under `temporary-file-directory`; one of them runs `git init` inside such a folder (skipped without git).
