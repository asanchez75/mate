# Design

How mate works and why. Usage is in the [README](../README.md). Names in `code` are
in `mate.el` unless stated otherwise.

## 1. Overview

The AI has no tools of its own. It replies with text blocks, and mate, running inside
Emacs, carries them out: **edit blocks** change the canvas, **ELISP blocks** are
evaluated in the live Emacs and their results sent back. Lisp is the one general tool,
as a shell is for coding agents, so the AI fetches what it needs (a key binding, a
function's source, some canvas lines) instead of guessing or being sent everything.
Forms that call only vetted functions run at once; the rest depend on the mode (§5).

```mermaid
flowchart LR
    User([You])
    subgraph Emacs
        H[Harness<br/>Eshell buffer *mate*]
        C[Canvas<br/>buffer in another window]
        M[mate.el]
    end
    A[AI agent<br/>over ACP]
    User -->|requests, y/n, ! commands| H
    User -->|edits by hand| C
    H <--> M
    M -->|edits, evaluates Lisp in| C
    M <-->|acp.el| A
```

| Part | |
|---|---|
| Harness | `*mate*`, an Eshell buffer. Every line is a request, except `!` lines (§7). |
| Canvas | The buffer in the other window, or the one chosen with `mate-select-canvas`; with several windows and no choice, mate refuses. Fixed when a request starts. Any buffer: file, Dired, Magit. |
| Agent | A subprocess spoken to over ACP: `claude-agent-acp` or another entry of `mate-agents`. One session spans requests; `C-c C-n` starts a new one. Its own tools are off where the agent allows (§6), and mate refuses every request it sends back (`mate--on-request`). The agent process itself is not sandboxed. |

### Buffers, not files

`mate.el` runs in Emacs and edits with Emacs's own buffer functions: `mate--apply`
replaces SEARCH text in the canvas; `mate--elisp-eval` runs a form with `(eval form t)`
in `with-current-buffer canvas`, as `M-:` would. So an edit changes the buffer, not the
file: the file changes when the buffer is saved, `C-/` undoes a reply, and your unsaved
edits stay alongside the AI's. Agents that run outside the editor (Claude Code) write
files on disk instead. Lisp the AI sends (`write-region`, `rename-file`, `mate-shell`)
can still change files, under §5.

### The harness and Eshell

`mate` opens the harness with `(eshell)`, an empty banner and mate's mark as the prompt.
`mate-mode`'s keymap goes in `minor-mode-overriding-map-alist`, ahead of Eshell's
(`eshell-hist-mode` binds `<up>` and `M-p`):

| Key | Eshell | Harness |
|---|---|---|
| `RET` | `eshell-send-input` | `mate-send` |
| `<up>`, `M-p` | Eshell history | `mate--history` |
| `C-c C-c` | interrupt process | `mate-cancel`: stops the request; when idle, clears the prompt |

From Eshell mate uses the prompt (`mate--input-start` reads `eshell-last-output-end`),
the read-only conversation and `eshell-preinput-scroll-to-bottom`. Replies are inserted
above the prompt by `mate--say`; Eshell never runs a harness line. Eshell runs only `!`
lines, in a hidden buffer (§7). The AI's commands use `mate-shell`, which calls
`process-file` with `shell-file-name` (and so works through TRAMP).

| | Typed by | Runs in |
|---|---|---|
| `!cmd` | you | Eshell, hidden buffer: Eshell syntax |
| `(mate-shell "cmd")` | the AI | your shell, via `process-file` |

### Changing canvas

A request keeps its canvas. When Lisp the AI ran leaves the canvas window on another
file or Dired buffer (`find-file`), mate sends a follow-up request on it once the
request ends, repeating yours (`mate-auto-continue`, at most `mate-auto-continue-max` in
a row; `mate--note-opened`, `mate--continue`). A new request, rather than a switch
mid-request, keeps one canvas per request for the size check, read ranges, unchanged
markers, undo and the session list. Help or compilation buffers do not count.

There is no workspace layer: other files and the project (`project.el`) are reached
with Lisp. The earlier workspace (folder map, file reads with a deny list, FILES
batches, PLAN checklist) is on the `feature/workspace` branch.

### Learning and configuring Emacs

The AI answers from the running Emacs, through lookups (§5):

| Question | Lookup |
|---|---|
| What a key does here | `key-binding`, `mate-canvas-keys` |
| What a menu entry runs | `mate-transient-menu` |
| What a function does | `documentation`, `mate-function-source` |
| A variable's value | `mate-elisp-variable` (masked; secret-looking names refused) |
| Active modes | the `<canvas>` tag |

The rules tell the AI to look up rather than recall, and to say what it is unsure of.
A setting changed live (`setq`, a mode, `eglot-ensure`) is a non-lookup form under §5,
has no undo and is lost on restart; the lasting version is an edit block on the init
file as canvas.

## 2. A request

You type `what does F7 do here? then save the file` with `main.tex` as canvas.

1. mate sends the request after a `<canvas>` tag (file, major and minor modes, text or
   outline), preceded when non-empty by `<last-outcome>` (what happened to the previous
   reply's edits) and `<user-shell>` (your `!` commands since).
2. The AI replies:
   ```
   <<<ELISP
   (key-binding (kbd "<f7>"))
   (documentation 'TeX-command-master)
   ELISP>>>
   ```
   Both are lookups; mate runs them and sends back
   `<elisp round="1"><result form="1">TeX-command-master</result>…</elisp>`.
3. The AI sends `(save-buffer)`: an acting form, asked about in safe mode.
4. A reply without an ELISP block ends the request; its edits are applied and reported
   to the AI with the next request.

Each ELISP exchange is a round; at most `mate-tool-max-rounds` (8) per request. The last
result tells the AI to answer; a later ELISP block is not run.

## 3. What is sent of the canvas

| Canvas | Sent |
|---|---|
| Up to `mate-eager-canvas-chars` (4,000) | Whole |
| Larger | Size, line count and outline (LaTeX, Org, Markdown, `;;;` headings, YAML keys; at most 200); the AI reads lines with `mate-canvas-lines` and `mate-canvas-search` |
| With a region | Region plus context (`mate-context-lines`, `mate-context-chars`), or whole with `mate-send-scope` `full` |
| Unchanged since last sent, same session | A marker |
| `mate-elisp-enabled` nil | Whole, or the region; over `mate-max-chars` needs a region |

Over `mate-confirm-chars` (20,000), of canvas or of Lisp results in a request, mate asks
once per canvas and session. Over `mate-max-chars` (50,000) is refused.

**Edits follow what the AI saw.** With an excerpt, edits must fall inside it; with an
outline, only lines read in this request may change; and the SEARCH text must occur
exactly once in the buffer.

## 4. Reply blocks

```
<<<<<<< SEARCH
text copied verbatim from the canvas
=======
replacement
>>>>>>> REPLACE
```

A reply holds edits, an ELISP block, or edits then an ELISP block (applied first, then
reported in an `<edits>` block with the results).

Edits are blocks, not Lisp, because blocks give:

- **exact match**: applied only if the text occurs once, so text you changed meanwhile
  is not overwritten; misses are reported;
- **one undo step** per reply;
- **bounds**: only text the AI saw (§3).

Lisp that changes buffer text is therefore treated as acting.

## 5. Lisp tiers and modes

Forms run in the canvas buffer. mate reads each form before running it:

| Tier | Forms | Safe mode | Yolo mode |
|---|---|---|---|
| Lookup | Only calls to `mate-elisp-safe-functions`, with literal or nested-lookup arguments | runs | runs |
| Refused | Mentions `kill-emacs` and friends, `mate-yolo`, `mate-toggle-yolo` or mate's checks | never | never |
| Acting | Mentions a function that changes files, runs programs, uses the network or changes buffer text (`mate--elisp-acting-functions`, `-network-`, `-buffer-changing-`) | y/n, labelled | as below |
| Other | Anything else | y/n | runs, under the checks below |

"Mentions" means the symbol appears anywhere in the form. In safe mode one acting form
runs per reply; a second is refused so the AI sees each result first. In yolo mode
several run, in order, until one fails or is declined. Refusal rather than a y/n
for quitting: one wrong `y` should not lose unsaved work.

Results are masked for token shapes and private keys (`mate--mask-output`), capped at
`mate-elisp-max-chars`, and their closing tags defused (`</result` → `<\/result`) so a
result cannot pose as mate. While a form you approved, or a yolo form, runs, deletes go
to the trash (not `rm` in a shell). A Dired or Magit canvas is refreshed after an
acting form.

### The lookup list

Emacs has no sandbox, and whether Lisp is harmless is undecidable (`eval`, `funcall`,
macros, variables hide actions). The no-ask tier therefore judges a form's shape
against a short list, each function vetted by five questions:

1. Does it change nothing?
2. Does it never call a function or evaluate a form it is given?
3. Is its answer free of secrets and bounded, or made so?
4. Is it a function, not a macro or special form?
5. Does it have no hidden effects (network, hooks, loading)?

Emacs's `side-effect-free` marks answer only the first: they include `getenv`,
`symbol-value`, `buffer-substring`, `file-exists-p` (network on TRAMP) and
`make-string`. `documentation` and `documentation-property` pass only for literal
arguments and text properties (`mate--elisp-doc-call-safe-p`).

Helpers exist only where no primitive can be made safe:

| Helper | Why |
|---|---|
| `mate-canvas-lines`, `-search`, `-outline`, `-info` | caps, line numbers, recording what was read (§3) |
| `mate-elisp-variable` | refuses secret-looking names, masks |
| `mate-function-source` | text only; `find-function` opens windows |
| `mate-canvas-keys`, `mate-transient-menu` | keymaps and menus as short lines |
| `mate-shell` (acting) | empty stdin, exit status, masked tail of output |

A missing lookup costs a y/n, not a capability.

### Safe mode

The y/n on every non-lookup form is the boundary; the acting labels are hints, since a
form can reach those functions indirectly. There is no "yes to all": it approved
network calls and outside reads along with the rest.

### Yolo mode

`mate-yolo`, toggled by `mate-toggle-yolo` (`C-c C-y`), shown in the mode line. Non-lookup
forms run without a y/n except:

**Before running** (`mate--yolo-reason`), a form asks when it mentions

- `mate--elisp-hidden-functions`: deferred code (`run-at-time`, `add-hook`,
  `advice-add`, `fset`) or code built at run time (`eval`, `intern`,
  `read-from-string`, `load`), which the run-time checks cannot follow. `defun`,
  `funcall` and `apply` are not there: what they call is checked at the call;
- a `mate-` symbol other than the lookups and `mate-shell`, a `-hook`/`-functions`
  variable, `getenv`, the environment, `auth-source`;
- a string word matching `mate--secret-path-re` (`.ssh`, `.authinfo`, `.env`, keys …).

**At the call** (`mate--guards`, `:around` advice present only while the form runs):

| Function | Asks when |
|---|---|
| `delete-file`, `delete-directory`, `rename-file` | always, except backups, auto-saves and the form's own temporary files |
| `copy-file` | overwriting, from a secret file, or to outside the project |
| `write-region` | overwriting or appending, unless a buffer saves its own file; saving with nothing, or under a fifth, of the text left; writing outside the project |
| `set-visited-file-name` | the file exists |
| `make-directory`, `make-symbolic-link`, `add-name-to-file`, `set-file-modes` | outside the project |
| `insert-file-contents` | the file, links followed, may hold secrets |
| `make-process`, `start-file-process`, `call-process`, `call-process-region`, `process-file` | not `mate--command-read-only-p` |
| `url-retrieve-internal`, `make-network-process`, `mate-yolo-web-functions`, a new Tramp connection | the host is new (`mate--sites-allowed`) |
| `kill-buffer`, `revert-buffer` | dropping unsaved changes, or typed text in no file that was there before the form |

Checking at the call catches commands that act indirectly (`dired-do-delete`,
`magit-discard`, `compile`). Calls inside an allowed call are not checked again, nor
those of a few functions that only serve one already checked: `after-find-file` and
`vc-refresh-state` (modes, your hooks, the branch in the mode line), unpacking, Tramp,
and Servo's exchanges with its own programs.

Reading outside the project does not ask: it was most of the questions, and nearly all
were for harmless files. What remains is that read text could make the AI send a file
that is not on the secret list in a web address, hence the question per website.

Read-only programs are `mate--read-only-programs`, less the arguments in
`mate--read-only-refused`; git's subcommands that read, or that list with the given
arguments; and `sed` that only prints. None may name or reach a secret file, through a
link or a pattern, or search your whole home. A shell `-c` line qualifies when
`mate--shell-commands` can split it into such commands, joined by `;`, `&&`, `||` or
`|`; variables, substitutions, escapes and redirections other than to `/dev/null` are
not understood, so they ask.

Yolo is a guardrail against mistakes, not a sandbox: Lisp in the same Emacs can get
around it, read text can ask it to, redirects and page scripts can reach other sites,
and project secrets off the list are sent.

## 6. Safety

The threat is text the AI reads (canvas, files, command output) carrying instructions,
in an Emacs that holds your unsaved work and secrets.

| Risk | Safeguard | Remains |
|---|---|---|
| A lookup leaks a secret | vetted list, no bare variables, masking | masking catches token shapes only |
| A form does damage | safe: y/n on every form; yolo: checks of §5; trash | yolo is bypassable; Emacs state changes have no undo |
| Read text carries instructions | the AI is told results are data; tags defused; acting forms after a Lisp round carry a warning | a model can be misled |
| A form hangs | `C-g`; `C-c C-c` stops the agent | no timeout for code that never waits |
| An image holds a secret | first file of a session asks | later files only listed |
| An edit outside what was seen | edit bounds (§3) | Lisp edits are unbounded |

### Agents

ACP has no standard way to switch an agent's tools off or extend its system prompt, so
each `mate-agents` entry says how (`:rules`, optional `:mode` via `session/set_mode`):

| Agent | Rules | Own tools |
|---|---|---|
| Claude | `_meta.systemPrompt.append` | `_meta.claudeCode.options.tools = []`, MCP disallowed |
| Codex | ACP `systemPrompt` | mode `read-only`; mate refuses the rest |
| Antigravity | `_meta.antigravity.systemPrompt.append` | mate rejects each tool request |
| opencode | agent `mate` in `OPENCODE_CONFIG_CONTENT` | that agent denies every permission |
| pi | `--append-system-prompt` via `PI_ACP_PI_COMMAND` script | `--no-tools` |
| other | `first-message` | mate's refusals only |

Tool calls an agent reports are shown, with each refusal. A mode that cannot be set is
a warning. Reply text counts only while a request is in flight (`mate--prompt-text`),
since pi greets new sessions. `mate-agent-command` and `mate-agent-environment` apply to
Claude only.

### Restoring

`mate-restore-session` uses `session/load`, else `session/resume`, with the same cwd,
`_meta`, system prompt and environment as `session/new`, so rules and tool lock apply
again. Replayed chunks are collected while `mate--replaying` and shown once ready:
requests as typed (`mate--replay-request` strips up to `</canvas>`), replies' prose, and
the Lisp they sent as folded steps, paired with the results in the next message
(`mate--replay-results`); nothing is run again. Edits are not shown. Other messages
without a canvas block (compaction summaries) are dropped. The
first request opens with a `<restored>` notice. mate keeps its own index
(`mate-session-index-file`) because `session/list` cannot tell mate's sessions apart
and titles them by their first message. Only `:restore` agents are listed: Claude and
Codex passed a live check; Antigravity used its own tools; opencode and pi were not
checked.

### The conversation tree

`mate-tree` keeps one node per request, per reply and per thing a reply made Emacs do
(Lisp forms, edits), each under what came before it, as pi's session entries. A reply holds
the session it was sent in and the agent's cursor after its last message. mate declares
`clientCapabilities.session.cursors`, so Claude, Codex and pi announce cursors
(`cursor_update`). "Before a request" is the end of its parent; a Lisp or edit node has no
cursor and uses its reply's (`mate--tree-owner`), so the results of that Lisp are not in the
fork. Moving reuses an open session that ends there, else forks (`session/fork` with
`cursorId`, and the parameters of `session/new`, so rules and tool lock apply), else, at the
start, opens a new session. Sessions are never changed, so every branch stays. A move clears
`mate--last-sent`, so the canvas is sent whole, and the next request opens with a `<moved>`
notice: files are not rolled back. Checked live with Claude, Codex and pi (a `pi-acp` that
announces cursors; with an older one, a move is refused with a message).

Summaries of the branch left follow pi's (`mate--tree-summarize`): the entries from here back
to the common ancestor go as text to a session made for it, with its own system prompt, so no
branch holds the question; the session is deleted afterwards (`session/delete`, else
`session/close`). The summary is a node after the target. ACP cannot add a message to a
session without a turn, so `mate--summary-blocks` puts the summaries right before the next
request in it, as `<branch-summary>` after the `<moved>` notice; returning to a summary later
forks its parent and sends it again. Its closing tags are defused, and a replayed history
gives its summaries back (`mate--summary-replayed`). A summary that fails or is cancelled
moves nothing. Unlike pi, mate asks only when something would be left, and the summary's line
starts with its text, not with a fixed sentence.

A restored session replays its history, with a cursor before each user message (Claude and
Codex): `mate--tree-from-replay` makes nodes of it. pi-acp sends none there. The tree is
saved after each request and label (`mate--tree-save`), and the session list names its file
(`:tree`), so all its sessions share one tree; `mate--tree-restore` prefers it to the
replay, and takes from the replay a last request the file lacks. After a restore only one
session is open: other branches are forked from their cursors. Files no listed session uses
go after a day.

The view is a port of pi's tree-selector component (1.12.0): order, connectors, folding,
filters and search were compared with it on random trees and keys. Its control keys clash
with Emacs's, so the filters are the same letters after `C-c`. The buffer starts in Evil's
Emacs state, since letters search. A lone ESC is told from Meta by a short wait, as in Evil.

### Images and PDFs

`mate-view-file` queues an ACP content block in `mate--attachments`, sent after the
round's text (`mate--prompt-blocks`). Images go as `image` blocks; a PDF goes whole as
a base64 `resource` for agents with `:pdf`, else as pages rendered by `pdftoppm` at 130
dpi (about 1075×1520 for A4). Caps: 5 MB an image, 30 MB a PDF, `mate-view-max-files`
(10) per message. Agents whose `promptCapabilities` exclude images are refused. The
rules tell the AI to look rather than OCR, which it otherwise did.

## 7. `!` commands

A `!` line runs in a hidden Eshell buffer in the canvas directory, without a y/n, and
is refused while the AI works so outputs never interleave. Its masked tail goes to the
AI with the next request unless `mate-shell-share` is nil.

## 8. Status

Replies are parsed whole, so text appears when complete. The harness mode line shows
AI, mode and state (`claude [safe]: working 23s, last output 12s ago`); other windows
show ` mate: 23s`. The display is computed from state when drawn; a one-second timer
only redraws and stops when idle, so it never shows a finished request as running.
After 60 s of silence it points to `C-c C-c`; nothing is cancelled automatically.

## 9. Alternatives not chosen

| Alternative | Why not |
|---|---|
| Always send the whole canvas | Costly on large files, and no answers about Emacs itself |
| Guess what to attach from the request | Fragile; the model knows what it needs |
| One protocol tool per need | A fixed menu instead of all of Lisp |
| `emacsclient --eval` | A socket any local program can use; mate is already inside Emacs |
| MCP tools | Another endpoint and setup; text blocks work with agents as they are |
| `emacs --batch` sandbox | Loses the live session |
| Ask for everything, or nothing | Tiring, or no barrier |
| `side-effect-free` as lookup list | Misses secrets, network, memory |
| Lisp for canvas edits | Loses exact match, undo and bounds |

## 10. Limits

- ELISP blocks are a text format; they rely on the model following it.
- No streaming of reply text.
- A form that prompts prompts you mid-turn.
- One round cap covers lookups and actions alike.
- One harness per Emacs; buffers of other Emacs processes are invisible.

## Tests

```
emacs -Q --batch -L . -L tests -L /path/to/acp.el \
  -l tests/mate-tests.el -l tests/mate-elisp-tests.el -f ert-run-tests-batch-and-exit
```

Add `-L /path/to/evil` for the Evil test. `tests/mate-tests.el` covers the harness,
prompt, edits, modes and status; `tests/mate-elisp-tests.el` the Lisp tool.
