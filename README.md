# mate

Chat with an AI that edits the buffer in the other window, from an Eshell-style harness.

## Use

1. Split the frame yourself: `C-x 2` or `C-x 3`.
2. In the new window, run `M-x mate`. The harness opens there; the buffer in the other window is the canvas.
3. Type a sentence and press `RET`. The AI edits the canvas. You can keep editing it by hand.

You can also ask for things beyond text edits, such as "rename this file to notes.txt", "save the file", or, in a Dired buffer, "copy b.txt into archive". The AI names a real Emacs command; Emacs checks it, shows you exactly what it will run, and asks `y/n`. See "Commands" below.

`Up`/`Down` (also `M-p`/`M-n`) browse your earlier requests; your unsent text comes back at the end. If text is highlighted in the canvas (a normal region, or an Evil visual selection) it is sent along, so you can say "make the selection uppercase" or "translate this". An Evil selection is sent exactly as highlighted, also after you click into the harness with the mouse; a plain Emacs region is dropped by such a click (Emacs deactivates it), so switch with `C-x o` instead.  `C-c C-c` cancels the current turn. Kill the harness buffer to stop the agent. `C-/` in the canvas undoes a whole AI reply in one step. Nothing is saved for you.

## Install (from a checkout)

```elisp
(add-to-list 'load-path "/path/to/mate")
(add-to-list 'load-path "/path/to/acp.el")   ; acp.el >= 0.14
(require 'mate)
```

You also need the agent: `npm install -g @agentclientprotocol/claude-agent-acp`. By default it uses your Claude login (the API key is blanked). See `mate-agent-command` and `mate-agent-environment` for other ACP agents (untested).

## How it works

- Each request sends the canvas text plus your sentence to the agent. Its own tools are switched off, so it cannot touch files.
- Markdown tables in the AI's answer are shown with aligned columns, fitted to the harness width when the reply arrives (long cells wrap inside their column); backticks and `**` inside tables become colours. This is display only. Other Markdown, and tables that do not parse cleanly, show as written.
- It replies with SEARCH/REPLACE blocks. Emacs applies a block only if its SEARCH text occurs exactly once in the canvas, so your hand edits are never overwritten. Skipped blocks are reported in the harness. Trust that report over the AI's wording, which may claim success.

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

## Questions about keys

If your request looks like a question about keys, commands or menus ("which key...", "how do I...", "transient"), mate also sends the real key bindings of the canvas's active modes (up to `mate-max-key-chars`). The AI has no tools and cannot look anything up, so it is told to take keys from that list, to say what it is unsure of, and to point you to `C-h k` and `C-h f`. For Transient menus (Magit and other packages) it also reads the menu definitions straight from Transient and sends the entries of the most relevant ones (up to `mate-max-menu-chars`), so it can say "press `M`, then `a`". Which menus are sent is chosen by words in your question.

## Limits

- The canvas must be the only other window; otherwise the request is refused and your text stays at the prompt.
- Without a selection every request resends the whole canvas (see "Size and tokens"); it is refused above `mate-max-chars` (50000).
- Every line typed in the harness goes to the AI; Eshell commands do not run there.
- Reports name the canvas buffer (`you> ... [canvas: NAME]`, `applied 1 edit in NAME`, and the `y/n` line also shows its folder). Whatever buffer is in the other window is sent in full, so check the header before you send.
- Directory listings and buffer text are sent to the AI.
- Tested with Emacs 29.3, `claude-agent-acp` 0.117.1, `acp.el` 0.14.3 only, on small text files.
- The agent may still see tools from your own connector settings; not restricted. It also loads your global Claude instructions, so its replies follow your style rules.
- No license file yet.

## Tests

```
emacs -Q --batch -L . -L tests -L /path/to/acp.el -l tests/mate-tests.el -f ert-run-tests-batch-and-exit
```
