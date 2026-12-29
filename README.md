# mate

mate is an Emacs package that puts an AI assistant (Claude by default) in a window
next to the buffer you are working on. You type requests in one window, the
*harness*. The AI edits the buffer in the other window, the *canvas*, in place. The
canvas can hold code, prose or notes, or be any other buffer, such as Org, Dired or
Magit. To look things up and act, the AI runs Emacs Lisp in your running Emacs. It
reads documentation and key bindings, searches project files, saves, and runs
commands. Its edits change the buffer, not the file, until you save. By default you
approve every action that is not a lookup; in yolo mode, most actions run without
asking.

```
┌──────────────────────────────────────────────────────────────────────────────────┐
│ # Results                                                                        │
│                                                                                  │
│ The agent answered 318 questions with one serious error.                         │
│ It does best on factual and trick questions, and is weaker                       │ ◀ rewritten
│ on open questions that combine several sources.                                  │ ◀ in place
│                                                                                  │
│ ## Discussion                                                                    │
├─ report.md  ** ────────────────────────────────── the canvas: the file you edit ─┤
│ ❯ make the second sentence shorter and plainer                                   │
│                                                                                  │
│ ● I shortened it and removed the jargon.                                         │
│   ✓ 1 edit applied  (C-/ in report.md undoes this reply's edits)                 │
│                                                                                  │
│ ❯ █                                                                              │
├─ *mate*  claude [safe]: ready · done in 9s · report.md not saved | canvas: report┤
└──────────────────────────────────────────────────────────────────────────────────┘
```

The AI answers from your Emacs, not from memory: key bindings, documentation, function
source, variable values, active modes. That makes mate useful for learning Emacs and
Emacs Lisp, and for configuring things that span several packages (Eglot and language
servers, completion):

- `what does C-c C-c do here, and where is it defined?`
- `set up Eglot for Python with pyright, and add it to my init.el`
- `why does completion not show up in this buffer?`

A setting changed in the running Emacs is lost on restart; ask the AI to write it to
your init file too.

## Install

Requires Emacs 29+, [acp.el](https://github.com/xenodium/acp.el) 0.14+, and an AI
program that speaks the Agent Client Protocol (below).

```elisp
(straight-use-package '(acp :type git :host github :repo "xenodium/acp.el"))
(straight-use-package '(mate :type git :host github :repo "asanchez75/mate"))
(require 'mate)
```

or

```elisp
(use-package acp :straight (:host github :repo "xenodium/acp.el"))
(use-package mate :straight (:host github :repo "asanchez75/mate") :commands mate)
```

### AI programs

Install one, log in once by running its own program in a terminal, and select it in
mate with `C-c C-a` (`mate-switch-agent`) or `(setq mate-agent 'codex)`. Claude is the default.

| `mate-agent` | Install | Log in from a terminal (once, outside mate) | Its own tools are off by |
|---|---|---|---|
| `claude` | `npm install -g @agentclientprotocol/claude-agent-acp` | `claude`, then `/login` ([Claude Code](https://docs.claude.com/en/docs/claude-code)) | session options |
| `codex` | `npm install -g @agentclientprotocol/codex-acp` | `codex` | read-only mode |
| `agy` | Antigravity's `agy` | `agy` | mate refusing each tool request |
| `opencode` | [opencode](https://opencode.ai) | `opencode auth login` | an agent with every permission denied |
| `pi` | pi and `npm install -g https://github.com/asanchez75/pi-acp/releases/download/v0.0.37-cursors.1/pi-acp-0.0.37-cursors.1.tgz`<br>This is a [fork of `pi-acp`](https://github.com/asanchez75/pi-acp/releases), used because the official package (0.0.36) cannot go back to an earlier point of a conversation, which `mate-tree` needs. | `pi`, then `/login` | `--no-tools` |

- [claude-agent-acp](https://github.com/agentclientprotocol/claude-agent-acp) needs
  Node.js 22+, or use a standalone build from its releases page (keep its `claude`
  next to it on `PATH`). Only Claude Code's login is needed, not Claude Code.
- If Emacs cannot find the program (Emacs started from a desktop menu, nvm), set
  `mate-agent-command` to its full path.
- Claude uses your subscription even when `ANTHROPIC_API_KEY` is set; set
  `mate-agent-environment` to nil to use the key.
- Switching starts a fresh session. Whatever an AI still tries with its own tools is
  shown and refused.
- Other ACP programs: add an entry to `mate-agents` (`:command`, `:rules`, `:mode`,
  `:model`). `:rules first-message` works with any of them but cannot switch their
  tools off.

## Usage

Open a file, split the frame (`C-x 2` or `C-x 3`), and run `M-x mate` in the new
window: it becomes the harness, and the other window is the canvas. With more windows,
pick the canvas with `C-c C-v`. With an active region, the request is about the region.

The canvas can be any buffer: a file, Dired, Magit. To change canvas, show another
buffer in that window (`C-x p f` and `C-x p b` from `project.el` work well), or ask the
AI to open one: after its `find-file`, mate continues the request on the new buffer by
itself (`mate-auto-continue`, at most `mate-auto-continue-max` times in a row).

| Key | Command |
|---|---|
| `RET` | Send the request |
| `Up` / `Down`, `M-p` / `M-n` | Request history |
| `C-c C-c` | Cancel the request; when idle, clear the prompt (also answers `n`) |
| `C-c C-y` | Toggle safe/yolo mode |
| `C-c C-n` | New conversation, in an emptied harness (your draft stays) |
| `C-c C-r` | Restore an earlier conversation |
| `C-c C-t` | Show the conversation as a tree and go back to any point |
| `C-c C-a` | Switch AI |
| `C-c C-f` | Attach an image or PDF (`C-u`: choose PDF pages) |
| `C-c C-v` | Choose the canvas window |
| `!cmd RET` | Run `cmd` yourself, in Eshell |

In the canvas, `C-/` undoes one AI reply. Kill the harness to stop mate.

## What the AI can do

- **Edit the canvas** with search/replace blocks. A block applies only if its text
  occurs exactly once; otherwise it is skipped and reported.
- **Look things up**: keys, documentation, function source, variables, canvas lines.
  Lookups run at once. A large canvas is sent as an outline and read on demand.
- **Act**: read and search project files, save, rename, run Dired, Magit and shell
  commands, one action per reply. Deletes through Emacs go to the trash.
- **See images and PDFs** (PNG, JPEG, GIF, WebP, PDF) as they are, not as extracted
  text. Claude reads a PDF whole; other AIs get pages rendered by `pdftoppm`. At most 10
  images per message.

```
● I'll look the key up in this buffer.
  · Looked up: (key-binding (kbd "<f7>")); (documentation 'TeX-command-master)

● F7 runs TeX-command-master (AUCTeX), which compiles the document. Now I'll save.
  ? Run this Lisp? It changes files or runs programs (in ~/paper/).
      (save-buffer)
```

## Safe and yolo modes

The harness mode line shows the mode: `claude [safe]` or `claude [YOLO]`. `C-c C-y`
(`mate-toggle-yolo`) toggles it; `(setq mate-yolo t)` starts in yolo. The AI cannot
change the mode: forms that mention it are refused.

**Safe** (default): every form that is not a lookup is shown and needs `y`.

**Yolo**: forms run without asking. Opening and reading files, inside or outside the
project, harmless shell commands and pipes (`ls`, `grep`, `sort`, `git log | head`) and
several actions in one reply all go through. It still asks to

- delete, move or overwrite a file, also one open in Emacs;
- save a file with nothing or little left in it, drop unsaved changes, or kill a buffer
  whose text is in no file;
- run a program that does more than read (`git push`, `make`, `python`), or one it does
  not know;
- change or create files outside the project;
- read a file that may hold secrets (`~/.ssh`, `.authinfo`, `.env`, keys), the
  environment or `auth-source`;
- visit a website for the first time: once per site, until the session ends or you
  switch mode. Redirects, and what a page loads by itself, are not checked;
- run code later or hide it (`eval`, `intern`, `advice-add`, `add-hook`, timers), or
  change a hook or mate's settings.

Most of these are checked when the call happens, so `dired-do-delete` or
`magit-discard` ask too. When one form of a reply fails or is declined, the actions
after it do not run. If you browse with another package, add its function that opens a
URL to `mate-yolo-web-functions`.

Yolo guards against the AI's mistakes; it is not a sandbox. Lisp running in your Emacs
can get around checks made in the same Emacs, and text the AI reads can tell it to. Use
safe mode, or a VM, for content you do not trust.

## The harness

Requests start with `❯`, replies with `●`. Each step gets a line:

| | |
|---|---|
| `·` | lookup |
| `✓` | done |
| `?` | waiting for your y/n |
| `!` | read this before answering |
| `✗` | failed or not applied |
| `–` | declined |

An answered question folds to one line ending in `▸`; `TAB` unfolds it. Code blocks are
fontified with their language's major mode (`mate-code-colors`). Bold, italics, inline
code, headings, lists, quotes and web links are shown without their Markdown markers;
`RET` or a click opens a link. To see the raw text, set `mate-render-markdown` to nil. Set
`mate-step-symbols` to `ascii` if your font lacks these symbols.

The mode line shows the AI, the mode and the state: `working 23s, last output 12s
ago`, `waiting for your y/n`, `ready · done in 21s at 13:47 · main.tex not saved`.
After 60 seconds of silence it suggests `C-c C-c`. Other windows show ` mate: 23s`
while it works.

`!cmd` lines run in a hidden Eshell buffer in the canvas's directory, without asking.
Their output's tail goes to the AI with your next request (`mate-shell-share`). They
are refused while the AI works. `\!` sends a request starting with `!`.
Completion offers commands and their arguments after `!`; in a request, only file names.

## Going back in a conversation

`C-c C-t` (`M-x mate-tree`) shows the conversation as a tree in the harness window, as
pi's `/tree` does:

```
  • user: Shorten the introduction
  • assistant: Done: two sentences instead of five.
  ├⊟ • user: Now translate it to Spanish
› │     • assistant: Translated.
  └⊟ user: Now translate it to French
        assistant: Translated.
```

`•` marks what the AI remembers now, `›` the selected entry; the current branch comes
first. The Lisp the AI ran and its edits are entries too (`[elisp: …]`, `[edit: …]`).

| Key | Action |
|---|---|
| `RET` | On a request: go back to just before it, its text at the prompt to edit and send again. On another entry: continue after it |
| `↑` `↓`, `C-p` `C-n` | Move; `←` `→`, `PgUp` `PgDn`, `M-v` `C-v`: by a window |
| any character | Search (every word must match); `DEL` erases |
| `TAB`, `S-TAB` | Next, previous filter: default, no tools, user, labeled, all |
| `C-c C-d` / `C-t` / `C-u` / `C-l` / `C-a` | Default, no tools, user, labeled, all (each after `C-c`) |
| `C-c C-p`, `C-c C-n` | Fold or go up a branch, unfold or go down |
| `L`, `T` | Label the entry, show when labels were set |
| `M-w` | Copy the entry's whole text |
| `C-g`, `Esc` | Clear the search, then close |

When a move leaves something behind, mate offers to summarize it for the AI, as pi does:
`RET` or `n` moves without a summary, `s` summarizes, `c` asks what the summary should focus
on, `C-g` goes back to the tree. The AI writes it in a session of its own, which mate then
deletes; `C-c C-c` cancels, and you stay where you were. The summary is an entry of the tree
where you land, and the AI gets it with your next request. It is made from your requests, the
replies, the Lisp and the names of edited files, not from Lisp results or the canvas. Set
`mate-tree-ask-summary` to nil to never be asked.

The branch you leave stays in the tree. Only the conversation moves: your files stay as
they are, and the AI is told so and gets the canvas again. After going to a Lisp entry, the
AI remembers asking for that Lisp, not its result. Claude, Codex and pi only (`:tree` in
`mate-agents`); pi needs the
[`pi-acp` build with session cursors](https://github.com/asanchez75/pi-acp/releases).

Restoring a session brings back all its branches and labels. mate keeps them in `trees/`
next to the session list, readable by you only: your requests, the AI's replies and the
Lisp it ran, not the results. Set `mate-tree-save` to nil to keep none. A new conversation
or a switch of AI starts a new tree.

## Restoring a conversation

`C-c C-r` lists recent conversations (time, AI, canvas, first request). The chosen one
is reopened with the same AI, its history is shown, and its canvas file is opened. The
next request tells the AI to read the canvas again, since it may have changed. Only
Claude and Codex are listed; add `:restore t` to another entry of `mate-agents` once
you have checked it. The list is kept in `~/.emacs.d/mate/sessions.eld`
(`mate-session-index-file`, last 50) and holds no buffer text.

## What is sent to the AI

Your request; the canvas (whole if small, else an outline and the parts read; with a
region, the region and some context); results of lookups and actions; the tail of
your `!` commands; images and PDFs it asks for (after one `y` per session) or that you
attach. Known token shapes (API keys, private key blocks) are masked in command output
and Lisp results; nothing else is. mate asks before sending more than 20,000
characters of a buffer and never sends more than 50,000 at once.

## Customization

| Variable | Default | |
|---|---|---|
| `mate-agent` | `claude` | AI to use |
| `mate-agents` | five entries | How to start each AI |
| `mate-agent-command` | nil | Full path to `claude-agent-acp` |
| `mate-agent-environment` | hides `ANTHROPIC_API_KEY` | nil: Claude uses the API key |
| `mate-tree-ask-summary` | t | Offer to summarize the branch a move in the tree leaves |
| `mate-yolo` | nil | Start in yolo mode |
| `mate-yolo-web-functions` | `browse-url`, Servo | Functions that open a URL: yolo asks once per site |
| `mate-auto-continue` | t | Continue on a buffer the AI opens |
| `mate-view-enabled` | t | Let the AI see images and PDFs |
| `mate-shell-share` | t | Send `!` output to the AI |
| `mate-elisp-enabled` | t | nil: no Lisp, edits only |
| `mate-confirm-chars` | 20000 | Ask before sending more |
| `mate-status-in-mode-line` | t | nil: status in the header line |
| `mate-minibuffer-questions` | t | All y/n questions in the minibuffer, never a dialog |
| `mate-minibuffer-code-height` | 0.5 | Most height the minibuffer takes to show Lisp that needs your y/n (fraction of the frame, or lines) |
| `mate-step-symbols` | `auto` | `ascii` for plain symbols |

`M-x customize-group RET mate` for the rest.

## Limits

- One harness per Emacs; it sees only the Emacs it runs in.
- No Emacs server: the AI's Lisp runs in mate's own Emacs.
- A command that prompts will prompt you in the middle of the AI's turn.
- Tested with Emacs 29.3, claude-agent-acp 0.117.1 and acp.el 0.14.3, mostly on small
  files.

The closest relative is Claude Code, whose one general tool is a shell; mate's is
Emacs Lisp, aimed at the buffer you are editing. Design and tests:
[docs/design.md](docs/design.md).

## License

GPL-3.0-or-later. See [LICENSE](LICENSE).
