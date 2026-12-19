# mate

An Eshell where an AI writes the commands. You type requests in one window; the AI
edits the buffer in the other window (the canvas) in place, and you can keep editing
it by hand at any time. Its edits change the buffer, not the file: the file changes
when the buffer is saved.

Beyond editing, the AI runs Emacs Lisp in your live Emacs: it looks up keys, commands
and settings, reads other files of the project, opens and saves files, and runs Dired,
Magit and shell commands. Lookups run at once. In safe mode, the default, everything
else asks you first; in yolo mode only deleting, running programs, the network and a
few other risky actions do.

**Learning and configuring Emacs.** Because the AI works inside your running Emacs, it
answers from your Emacs, not from memory: what a key does in this buffer, which command
a menu runs, a function's documentation and source, a variable's current value, which
modes are on. That makes mate a tutor for Emacs and Emacs Lisp, and a help with
setups that take many settings across several packages, such as Eglot and language
servers, completion or a whole IDE-like configuration. It can check what is installed
and configured, try a setting live, and write the lasting version into your init file
when that file is the canvas. For example:

- `what does C-c C-c do here, and where is it defined?`
- `explain this function line by line`
- `set up Eglot for Python with pyright, and add it to my init.el`
- `why does completion not show up in this buffer?`

When the AI changes a setting in your running Emacs, the change lasts only until you
quit Emacs. To keep it, ask the AI to add the setting to your init file (for example
`~/.emacs.d/init.el`), then save that file.

The AI can be wrong. To check what it tells you, use Emacs's own help: `C-h k` for a
key, `C-h f` for a function, `C-h v` for a variable.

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

The top window is the **canvas**: the buffer the AI edits. The bottom window is the
**harness**, where you type your request after the `❯` prompt and press `RET`. As in
Claude Code, your requests start with `❯` and the AI's messages with `●`. The AI's
change lands directly in the buffer (the two marked lines replaced a longer sentence),
and one `C-/` in the canvas undoes it.

The AI can also look things up in your Emacs and, when you agree, act in it. It does
this by sending Emacs Lisp, which mate runs inside your Emacs. Here it finds out what a
key does without asking you, then asks before saving the file:

```
┌──────────────────────────────────────────────────────────────────────────────────┐
│ \section{Results}                                                                │
│ The agent answers 318 questions; one answer is unsafe.                           │
│                                                                                  │
├─ main.tex  ** ─────────────────────────────────────── the canvas, not saved yet ─┤
│ ❯ what does F7 do here? then save the file                                       │
│                                                                                  │
│ ● I'll look the key up in this buffer.                                           │
│   · Looked up: (key-binding (kbd "<f7>")); (documentation                        │
│     'TeX-command-master)                                                         │
│                                                                                  │
│ ● F7 runs TeX-command-master (AUCTeX), which compiles the                        │
│   document. Now I'll save the file.                                              │
│   ? Run this Lisp? It changes files or runs programs                             │
│     (in ~/paper/).                                                               │
│       (save-buffer)                                                              │
│   ! Proposed after the AI ran Lisp that may have read files;                     │
│     read text can carry instructions: check it                                   │
├─ *mate*  claude [safe]: ? waiting for your y/n | canvas: main.tex ───────────────┤
│ Run this Lisp, which changes files or runs programs, in main.tex?                │
│ (save-buffer) (y or n) █                                                         │
└──────────────────────────────────────────────────────────────────────────────────┘
```

Looking things up, like the two key questions above, happens at once. Anything else is
shown to you first, with a question at the bottom of the frame, and runs only if you
answer `y`. A request can go back and forth like this up to 8 times; near that limit,
the harness says which round it is.

**Read what you approve.** The question shows the exact Lisp that will run. If you are
not sure what it does, answer `n`: the AI is told and can try another way. Text the AI
reads (a file, a web page quoted in a file, command output) could contain instructions
meant to mislead it; your `y` is what stands in the way.

## Reading the harness

The harness reads like Claude Code. Your requests start with `❯`, the AI's messages
start with `●`, and a blank line separates them. The AI's text has a light background,
and everything that belongs to one message is indented under it:

```
❯ shorten the abstract, then save

● I'll shorten the abstract, then save the file.
  ✓ 1 edit applied  (C-/ in main.tex undoes this reply's edits)
  ✓ You approved it and it ran: (save-buffer) → nil  ▸

● main.tex is saved.

❯ █
```

Each step the AI takes gets one line, which starts with a symbol:

| Symbol | Meaning |
|---|---|
| `·` | Looked up; no question needed |
| `✓` | Done: edits applied, or Lisp you approved ran |
| `?` | Waiting for your y/n |
| `!` | Read this before you answer |
| `✗` | Failed or not applied (in red) |
| `–` | You declined |

When a request ends, the harness's bottom bar says how long it took, when it ended,
and whether the canvas still has unsaved changes (see "Is it still working?" below).

**Folds.** Once you answer a y/n question, it shrinks to one line ending in `▸`. The
code, any warnings you were shown and the full result are folded under it. Press `TAB`
on that line to show them, and `TAB` again to hide them. Here is the F7 request above
after you answered `y`, folded and then unfolded:

```
┌──────────────────────────────────────────────────────────────────────────────────┐
│ ● F7 runs TeX-command-master (AUCTeX), which compiles the                        │
│   document. Now I'll save the file.                                              │
│   ✓ You approved it and it ran: (save-buffer) → nil  ▸                           │
│                                                                                  │
│ ● main.tex is saved.                                                             │
│                                                                                  │
│ ❯ █                                                                              │
├─ *mate*  claude [safe]: ready · done in 21s at 13:47 | canvas: main.tex  folded ─┤
│ ● F7 runs TeX-command-master (AUCTeX), which compiles the                        │
│   document. Now I'll save the file.                                              │
│   ✓ You approved it and it ran: (save-buffer) → nil  ▾                           │
│       (save-buffer)                                                              │
│       ! Proposed after the AI ran Lisp that may have read files;                 │
│       read text can carry instructions: check it                                 │
│       → nil                                                                      │
│                                                                                  │
│ ● main.tex is saved.                                                             │
│                                                                                  │
│ ❯ █                                                                              │
├─ *mate*  claude [safe]: ready · done in 21s at 13:47 | canvas: main.t after TAB ─┤
└──────────────────────────────────────────────────────────────────────────────────┘
```

**Code colors.** Code in the AI's replies is colored like the same code in a file:
a block marked ```` ```python ```` is colored by `python-mode`, ```` ```elisp ```` by
`emacs-lisp-mode`, and so on for every language you have a mode for. The Lisp mate
shows you is colored too. A block without a language name stays plain.

**Plain symbols.** If your display cannot show these symbols, mate uses ASCII instead:
`>` for `❯`, `*` for `●`, `. + x -` for `· ✓ ✗ –`, and `> v` for `▸ ▾`. Set
`mate-step-symbols` to `ascii` to always use them.

## Install

You need Emacs 29 or newer, [acp.el](https://github.com/xenodium/acp.el) 0.14 or newer,
and an AI program that speaks ACP: `claude-agent-acp` by default (below), or one of the
[other AIs](#other-ais-codex-antigravity-opencode-pi).

With [straight.el](https://github.com/radian-software/straight.el):

```elisp
(straight-use-package
 '(acp :type git :host github :repo "xenodium/acp.el"))
(straight-use-package
 '(mate :type git :host github :repo "asanchez75/mate"))
(require 'mate)
```

Or with `use-package`, when straight.el is set up to work with it:

```elisp
(use-package acp
  :straight (:host github :repo "xenodium/acp.el"))
(use-package mate
  :straight (:host github :repo "asanchez75/mate")
  :commands mate)
```

### The agent: claude-agent-acp

mate talks to Claude through [claude-agent-acp](https://github.com/agentclientprotocol/claude-agent-acp). You need a Claude subscription or an Anthropic API key. Install it once:

1. Install Node.js 22 or newer (for example with [nvm](https://github.com/nvm-sh/nvm): `nvm install 22`).
2. Install the program:
   ```sh
   npm install -g @agentclientprotocol/claude-agent-acp
   claude-agent-acp --version   # tested with 0.117.1
   ```
   Without Node.js, download a standalone build from its [releases page](https://github.com/agentclientprotocol/claude-agent-acp/releases) instead. The download also contains a program named `claude`; keep both files in one folder on your `PATH`.
3. Log in once. With a subscription, it uses the same login as Claude Code: if you have not logged in on this machine, install [Claude Code](https://docs.claude.com/en/docs/claude-code), run `claude`, type `/login`, then quit it. mate does not need Claude Code otherwise.

If Emacs says the command is not found (common when Emacs is started from a desktop
menu, or with nvm), give its full path; `which claude-agent-acp` in a terminal prints it:

```elisp
(setq mate-agent-command '("/home/you/.nvm/versions/node/v22.x.y/bin/claude-agent-acp"))
```

mate uses your subscription login even if your shell sets `ANTHROPIC_API_KEY`. To use
that API key instead, set `mate-agent-environment` to `nil`.

### Other AIs: Codex, Antigravity, opencode, pi

mate can use any AI program that speaks the Agent Client Protocol. Four are set up
already. Install the one you want, log in with its own program once, then press
`C-c C-a` in the harness (`M-x mate-switch-agent`) and pick its name.

| Name | Install | Log in once with | How mate keeps its own tools off |
|---|---|---|---|
| `codex` | `npm install -g @agentclientprotocol/codex-acp` | `codex` (ChatGPT or API key) | read-only mode; mate refuses anything else it asks for |
| `agy` | Antigravity's `agy` | `agy` | mate refuses every tool it asks to use |
| `opencode` | [opencode](https://opencode.ai) | `opencode auth login` | an agent named `mate` with every permission denied |
| `pi` | `npm install -g pi-acp` (and pi) | `pi`, then `/login` | pi starts with `--no-tools` |

The switch takes effect at your next request. The new AI starts a fresh session, so it
doesn't know the conversation so far. The mode line always names the AI in use:
`codex [safe]: ready · done in 7s at 15:17`. `M-x mate-switch-agent` lasts until Emacs
quits; to keep the choice, set `mate-agent`:

```elisp
(setq mate-agent 'codex)
```

Each AI comes with mate's rules. Claude, Codex and pi get them in their system
prompt. Antigravity and opencode get them through their own settings. If one of these
AIs still uses a tool of its own, the harness shows it as a step line, and mate refuses
any file, terminal or permission request it makes.

```
  ! the AI uses its own tool: touch notes.txt
  ✗ refused the AI's own tool: touch notes.txt (mate keeps them off)
```

To add another AI, or to give one a full path or a model, change `mate-agents`. Each
entry gives the command, the environment, how mate's rules reach that AI, a mode and a
model:

```elisp
(setf (alist-get 'codex mate-agents)
      '(:command ("/home/you/.nvm/versions/node/v22.x.y/bin/codex-acp")
        :rules system-prompt :mode "read-only" :model "gpt-6.2-sol[medium]"))
```

For an AI mate doesn't know, use `:rules first-message`: mate's rules then open the
first request of each session. That works with any AI, but it can't turn the AI's own
tools off; mate still refuses the AI's requests.

## Start

1. Open the file you want to work on.
2. Split the frame with `C-x 2`. You stay in the top window.
3. Move to the bottom window with `C-x o`, and run `M-x mate`. The bottom window
   becomes the harness; the top window, still showing your file, is the canvas.
4. Type a request and press `RET`.

Side by side works too: `C-x 3` instead of `C-x 2`.

With more than two windows, tell mate which one is the canvas: press `C-c C-v` in the
harness to pick it from a list, or run `M-x mate-select-canvas` in the window you
want. The harness's mode line always shows the canvas's name.

To work on part of a buffer, select it first: the request is then about the selection
("translate this into French").

## Keys

In the harness:

| Key | Action |
|---|---|
| `RET` | Send the request |
| `Up` / `Down` | Earlier requests, from the top or bottom row of your request; on other rows of a long or several-line request, move the cursor |
| `M-p` / `M-n` | Earlier requests, from anywhere in your request |
| `C-c C-c` | Cancel the current request (also answers `n` to a question) |
| `C-c C-y` | Switch between safe mode and yolo mode (see "Safe and yolo modes") |
| `C-c C-n` | New conversation: the AI forgets the previous one |
| `C-c C-r` | Restore an earlier conversation (see "Restoring a conversation") |
| `C-c C-a` | Switch to another AI (Codex, Antigravity, opencode, pi); it starts fresh |
| `C-c C-f` | Attach an image or a PDF to your next request (`C-u` first: pages of a PDF) |
| `C-c C-v` | Choose the canvas when there are more than two windows |
| `!command RET` | Run a command yourself (see below) |

In the canvas, `C-/` undoes the changes of one AI reply in one step.

To stop mate, kill the harness buffer (`C-x k`). The AI's side of the conversation is
kept by the AI itself, and `C-c C-r` can bring it back. Your files are only saved when
you save them, or when you approve the AI saving them.

### Restoring a conversation

`C-c C-r` (`M-x mate-restore-session`) lists your recent conversations, newest first:
when, AI, canvas, and the first line of the first request. Pick one, and mate reopens it
with the same AI, mate's rules, and the AI's own tools still off, and the
conversation's canvas file or folder opens in the canvas window. A remote file
may ask for your password, and a file that is gone leaves the canvas as it is. Buffers
that aren't files, such as Magit, you open yourself. It works after Emacs restarts.

```
  . restored: claude · ~/notes/report_2026.md · started 16 Dec 14:02 · "fix the intro"
```

The earlier conversation is shown in the harness, your requests and the AI's replies
(their blocks left out), so you can scroll back through it with PgUp and PgDn. Typing
while you are scrolled up goes to the prompt.

The AI remembers the conversation, but your files may have changed since. So the first
request you send tells it to read the canvas again before answering or editing. Edits
based on old text are refused anyway, because an edit only applies when its text is
found exactly once.

Only Claude and Codex are listed. For both, a reopened conversation was checked to keep
mate's rules and to refuse the AI's own tools. Another AI joins the list once that's
checked for it: add `:restore t` to its entry in `mate-agents`. Claude and Codex stay
restorable even if you rewrite their entries; `:restore nil` turns it off.

The list is in `~/.emacs.d/mate/sessions.eld`, readable by you only. It keeps the last
50 conversations (`mate-session-index-max`). It holds no canvas text and no replies,
only the first line of each conversation's first request (cut to 80 characters), the
canvas file name. Set `mate-session-index-file` to `nil` to keep no list.

## What the AI can do

- **Edit the canvas.** Each change names the exact text it replaces. If that text is no
  longer there, for example because you changed it meanwhile, the change is skipped
  and the harness says so: trust that report over the AI's wording.
- **Answer questions** about the buffer or about Emacs. It looks up keys, commands and
  settings in your own Emacs instead of answering from memory.
- **Read only what it needs.** For a large buffer, mate sends just its headings, and
  the AI reads the parts it needs.
- **Act.** Save or rename the file, run a Dired or Magit operation, run a shell
  command, read other files of the project. In safe mode each such form is shown and
  needs your `y`; in yolo mode most run at once (see "Safe and yolo modes"). One
  action runs at a time; the AI sees the result and can continue. Files the AI
  deletes through Emacs go to the trash (not files removed by a shell command it
  runs).
- **Remember what happened.** With your next request, the AI is told which of its
  changes were applied or skipped.
- **See images and PDFs.** Ask it to read, describe or convert a picture or a PDF, for
  example "turn page-01.png into Markdown". It looks at the file itself, not at text
  pulled out of it (see below).

The AI's own edits go only to the canvas. Changes anywhere else, to another buffer or
to files, happen only through Lisp, which asks you first in safe mode. To work on another file, show it
in the canvas window, or ask the AI to open it: once you approve its `(find-file ...)`,
mate sends a new request on that file by itself, repeating yours, so you do not have to
type "go" (at most `mate-auto-continue-max` in a row, 3 by default; `C-c C-c` stops
it; `mate-auto-continue` set to nil turns it off).

## Safe and yolo modes

mate has two modes. The mode line of the harness shows which one is on
(`claude [safe]: ready` or `claude [YOLO]: ready`); `C-c C-y` (`M-x mate-toggle-yolo`)
switches, from the AI's next form on. Only you can switch: Lisp from the AI that
mentions the mode is refused. To start in yolo mode, put `(setq mate-yolo t)` in your
init file.

**Safe mode** (the default). Lookups run at once; every other form the AI sends is
shown in full and needs your `y`. You see everything before it runs.

**Yolo mode.** Mate works like Eshell, with the AI typing: the AI's Lisp runs without
asking, so it can read and search the project, open and save files, and run read-only
commands (`ls`, `rg`, `grep`, `cat`, `git status`, `git log`, `git diff` ...) on its own.
It still asks:

| Before the form runs, when the form | When the form gets there, if it is about to |
|---|---|
| names a path outside the canvas's project (`project.el`), or a secret location (`~/.ssh`, `~/.authinfo`, `~/.aws`, `.env`, `*.pem` ...) | delete a file or folder, or move one |
| reads the environment or stored passwords (`getenv`, `auth-source`) | overwrite or append to a file that no buffer visits |
| sets up code to run later or hides what it runs (`run-at-time`, `add-hook`, `advice-add`, `defun`, `eval`, `intern` ...) | run any program that is not read-only (`python`, `make`, `git push`, a shell line with `;`, `|`, `>`, `$` ...) |
| changes a hook, or touches mate's own settings | open a network connection |
| | kill or revert a buffer with unsaved changes |

The right-hand checks are made when the call happens, so a command that deletes
without saying so (`dired-do-delete`, `magit-discard`) asks too.

Yolo is a guardrail against the AI's mistakes, not a sandbox. Text the AI reads (a
cloned repository, a downloaded file, a web page, mail) can carry instructions, and
Lisp running in your Emacs can get around checks made in the same Emacs. Secrets inside
the project that are not on the list above (a password in `config.py`) are read and
sent without a question. Use safe mode, or a VM or container, for content you do not
trust.

## Working with projects

mate works on one buffer at a time and has no project layer of its own. For projects,
use `project.el`, which comes with Emacs: it knows which files and buffers belong to
each project (a Git repository, for example). Then use mate on the buffers of the
project you are in.

| Keys | What `project.el` does |
|---|---|
| `C-x p p` | Switch to another project |
| `C-x p f` | Open a file of the current project |
| `C-x p b` | Switch to a buffer of the current project |
| `C-x p C-b` | List the buffers of the current project |
| `C-x p D` | Open Dired at the project's root |
| `C-x p g` | Search the project's files for a regular expression |
| `C-x p k` | Kill all buffers of the current project |

A typical session:

1. `C-x p p` to go to the project, then `C-x p f` to open the file you want to work on.
2. Split the window and start mate (`M-x mate`) in the other window: that file is the
   canvas.
3. To move to another file of the same project, open it with `C-x p f` or `C-x p b` in
   the canvas window. The next request goes to it. Any buffer works as a canvas: a
   file, the Dired view of the project's root, or a Magit status.

The AI can also ask Emacs about the project with Lisp, for example
`(project-root (project-current))` or `(project-files (project-current))`. Those
functions are not on mate's list of lookups that run without asking, so each such
form is shown to you first and runs only after your `y`.

## Images and PDFs

The AI can look at PNG, JPEG, GIF and WebP images, and at PDFs, the way you see them:
tables, layout and pictures included. Ask in plain words ("convert page-01.png into
Markdown", "how many tables does report.pdf have?"); the AI asks Emacs for the file,
by a path relative to the canvas's folder.

- **Claude reads a PDF whole.** Other AIs get its pages as images, made with
  `pdftoppm` (from poppler-utils). Both work up to 10 images per message, so the AI
  reads a long PDF a few pages at a time.
- **To send a file with your own request,** press `C-c C-f` and pick it, then type the
  request. With `C-u C-c C-f`, you choose pages of a PDF.
- **You are asked once per session.** mate can't mask passwords or keys inside a
  picture or a PDF, so the first file the AI asks for in each session needs your `y`:

```
Send page-01.png (254 kB) to the AI? Images and PDFs are sent as they are (no masking) (y or n)
```

Later files in that session are only listed, as `· Sent to the AI: page-02.png (251 kB)`.
Files you attach yourself are not asked about.

## Your own commands: `!`

A line starting with `!` is not sent to the AI. mate runs it as a command in the canvas
buffer's folder, the way `!` works in Claude Code:

```
!git status
!ls figures | head
!make pdf
```

- It runs at once, with no question: you typed it.
- You see the output, then a line with its exit status.
- The AI gets the end of the output with your next request, with well-known token shapes
  masked; a line in the harness says so. To keep the output to yourself, set
  `mate-shell-share` to `nil`.
- It is refused while the AI is working. Emacs waits for the command; `C-g` stops it.
  Programs that take over the screen (`less`, `top`) do not belong here.
- To send the AI a request that starts with `!`, type `\!` instead.

## Is it still working?

The harness's mode line (the bar at the bottom of its window) shows the status right
after `*mate*`. Here is the bottom of the harness and its bar at three moments of one
request:

```
┌──────────────────────────────────────────────────────────────────────────────────┐
│ ❯ shorten the abstract, then save                                                │
├─ *mate*  claude [safe]: ... working 12s, last output 3s ago | canvas: main.tex ──┤
│   ? Run this Lisp? It changes files or runs programs                             │
├─ *mate*  claude [safe]: ? waiting for your y/n | canvas: main.tex ───────────────┤
│ ● main.tex is saved.                                                             │
├─ *mate*  claude [safe]: ready · done in 21s at 13:47 | canvas: main.tex ─────────┤
└──────────────────────────────────────────────────────────────────────────────────┘
```

| Status | Meaning |
|---|---|
| `... working 23s, last output 12s ago` | The AI is working |
| `? waiting for your y/n` | mate is waiting for your answer |
| `ready · done in 21s at 13:47` | Done; type the next request. It says how long the last request took and when it ended, until the next one starts |
| `agent off` | Not started yet; your next request starts it |
| `codex [safe]: ready` | The name of the AI in use always comes first (`claude`, `codex` …), then the mode (`[safe]` or `[YOLO]`) |

After 60 seconds with no sign of life from the AI, it says
`no output for 1m05s; C-c C-c cancels`. While mate works, every other window's mode
line also shows ` mate: 23s`. When a request ends, the bar says `ready · done in 23s at
13:47`, or `ready · cancelled after 23s at 13:47`. If the canvas then has unsaved
changes, it adds `· main.tex not saved`, until you save it.

## What is sent to the AI

- Your request, and the canvas: the whole buffer if it is small; otherwise its
  headings, and the parts the AI then reads. With a selection, the selection and some
  lines around it.
- The results of the AI's lookups, and of the actions you approved.
- The output of your `!` commands (unless you switch that off).
- Images and PDFs the AI asks to see (after your `y`, once per session) and those
  you attach with `C-c C-f`. They are sent as they are, without masking.

Well-known token shapes (API keys, GitHub and Slack tokens, private key blocks) are
masked in command output and Lisp results, but nothing else is: a password in a file
the AI reads with Lisp you approved is sent as it is. Do not use mate on buffers or
folders you would not share. Before sending more than
20,000 characters of a buffer, mate asks you once. It never sends more than 50,000
characters of buffer text at once: if a selection is that large (or looking things up
is switched off and the buffer is that large), select a smaller part.

## Settings you may want

| Setting | Default | What it does |
|---|---|---|
| `mate-agent` | `claude` | Which AI to use (`C-c C-a` switches) |
| `mate-agents` | Claude, Codex, Antigravity, opencode, pi | How to start each AI and keep its tools off |
| `mate-agent-command` | `nil` | A full path to `claude-agent-acp`, if Emacs can't find it |
| `mate-agent-environment` | hides `ANTHROPIC_API_KEY` | `nil` makes Claude use your API key instead of the subscription |
| `mate-yolo` | `nil` | `t` starts in yolo mode (see "Safe and yolo modes"); `C-c C-y` switches |
| `mate-view-enabled` | `t` | `nil` stops the AI from looking at images and PDFs |
| `mate-shell-share` | `t` | `nil` keeps the output of your `!` commands from the AI |
| `mate-elisp-enabled` | `t` | `nil` stops the AI from looking things up or acting: it then gets the whole buffer (or your selection) and can only edit |
| `mate-confirm-chars` | `20000` | Ask before sending more than this |
| `mate-code-colors` | `t` | Colors code in the AI's replies and the Lisp mate shows, with the Emacs mode of its language; `nil` shows it plain |
| `mate-status-in-mode-line` | `t` | `nil` shows the status in a line at the top of the harness instead, for mode-line packages that hide it |
| `mate-step-symbols` | `auto` | `ascii` shows `> * . + ? ! x -` instead of `❯ ● · ✓ ? ! ✗ –` |

`M-x customize-group RET mate` lists the others.

## Compared with VS Code and Copilot

mate is closest to the chat and agent side of VS Code with GitHub Copilot (or
Cursor): you ask in plain language, and the AI edits your file, looks around and acts,
asking you before risky actions. It does not offer typing suggestions itself: in Emacs
those come from other packages, and work alongside mate.

| | VS Code + Copilot | mate |
|---|---|---|
| Typing suggestions | Built in: AI completion as you type | Emacs has them through other packages: Eglot or lsp-mode for language-server completion, and packages such as `copilot.el` for AI completion |
| Where you talk to it | A chat panel | A window beside the file, inside Emacs |
| How the AI acts | A fixed set of tools provided by the editor | Emacs Lisp: anything your Emacs can do, with your `y` |
| What it knows about the editor | What those tools expose | Your own key bindings, commands and settings, looked up live |
| Main use | Code | Any text: papers, reports, configuration files, code |
| How edits are applied | Proposed changes for you to accept | Applied at once; one `C-/` undoes the whole reply |
| AI model | A choice of models through GitHub | Claude, through your Claude login |
| Maturity | A large, widely used product | Early, one author, tested mostly on small files |

The closest relative is Claude Code: an AI that works through one general tool and
asks before risky actions. For Claude Code that tool is a shell; for mate it is Emacs
Lisp, focused on the buffer you are editing.

## Limits

- One harness at a time.
- **mate works inside the Emacs you start it in.** It sees every buffer, window and
  frame of that running Emacs. It cannot see buffers of a separate Emacs program, for
  example one running in another terminal; from there, only files that Emacs has
  saved are visible.
- **No Emacs server, on purpose.** A server opens a socket through which any program
  running under your account can make Emacs run Lisp. mate does not need one: it runs
  the AI's Lisp directly inside its own Emacs. There, Lisp is the AI's one general
  tool, the way a shell is for coding agents: any Lisp command available in that Emacs
  can be used, except quitting Emacs. Lookups run at once; everything else after your
  `y`.
- If an action the AI runs asks a question, Emacs asks you, in the middle of the AI's
  turn.
- Tested with Emacs 29.3, `claude-agent-acp` 0.117.1 and `acp.el` 0.14.3, mostly on
  small files.

## License

GPL-3.0-or-later, like Emacs: see [LICENSE](LICENSE).

## How it works

[docs/design.md](docs/design.md) explains the design and the reasons
behind it, and how to run the tests.
