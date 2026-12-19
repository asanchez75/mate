# Design: how mate works

How mate is built, and why. For using it, see the [README](../README.md). Names in
`code` are functions and settings of `mate.el` unless another file is named.

## In one paragraph

mate lets an AI edit the Emacs buffer you are looking at. You type requests in a harness
buffer; the buffer in the other window, the **canvas**, is what the AI changes. The AI
has no tools of its own: it answers in text that contains action blocks, and mate,
running inside your Emacs, carries them out. The main action is **Emacs Lisp**. The AI
sends forms, mate evaluates them in your running Emacs and sends the results back, so the
AI fetches what it needs (a key binding, a function's source, some lines of the canvas)
instead of guessing or being sent everything up front. Lisp plays the role a shell plays
for coding agents such as Claude Code: one general tool instead of many special ones.
Forms calling only functions vetted as harmless run without asking. In safe mode, the
default, every other form needs your y/n; in yolo mode most run at once, and only
deletes, programs, the network, unsaved changes, paths outside the project and code
mate cannot follow ask (§5).

### Learning and configuring Emacs

The same design makes mate a tutor for Emacs and Emacs Lisp, and a help with setups
that take many settings across several packages (Eglot and language servers,
completion, an IDE-like configuration). The AI answers from the Emacs you run, not from
what it remembers of Emacs in general:

| The user asks | The AI finds it with |
|---|---|
| What a key does in this buffer | `key-binding`, `mate-canvas-keys` (the buffer's mode maps, and the global map) |
| Which command a menu entry runs | `mate-transient-menu` |
| What a function does, and how | `documentation`, `mate-function-source` (where it is defined and its first lines) |
| How a setting is set now | `mate-elisp-variable` (masked; secret-looking names refused) |
| Which modes are on | the `<canvas>` tag, which names the major and minor modes |

These are lookups (§5), so they run at once in both modes. The rules tell the AI to look
things up instead of answering from memory, to say plainly which parts it is unsure
of, and to send the user to `C-h k` or `C-h f` to check (`mate--rules`).

Configuring takes two kinds of change. A setting **tried live** (`setq`, enabling a
mode, `eglot-ensure` in a buffer) is a form that is not a lookup: it asks in safe mode
and runs at once in yolo mode, except a hook, a timer or mate's own settings, which ask
in both (§5), and a program it starts, such as the language server Eglot runs, which
asks when it starts. It changes the running Emacs only, has no undo (§6) and is gone on
restart. The **lasting** version is an edit block on the init file, opened as the
canvas, then saved: the same exact-match check and one-step undo as any edit (§4).
Auto-continue (§1, Canvas) lets the AI open the init file itself when asked to.

## 1. Parts

```mermaid
flowchart LR
    User([You])
    subgraph Emacs
        H[Harness<br/>Eshell buffer *mate*]
        C[Canvas<br/>buffer in another window]
        M[mate.el<br/>prompt, reply blocks,<br/>Lisp tool, edits]
    end
    A[AI agent<br/>claude-agent-acp, or another ACP agent]

    User -->|requests, y/n, ! commands| H
    User -->|edits by hand| C
    H <--> M
    M -->|reads, applies edits,<br/>evaluates Lisp in| C
    M <-->|Agent Client Protocol<br/>via acp.el| A
```

| Part | Role |
|---|---|
| **Harness** | One Eshell buffer (`*mate*`). Eshell gives the prompt and, for lines starting with `!`, real shell commands (§7); `RET`, the input history and the output are mate's own (see "The harness and Eshell" below). Every other line is a request to the AI. mate writes replies, reports and questions above the prompt. |
| **Canvas** | The buffer the AI edits: the only other window of the frame, or, with more windows, the one chosen with `mate-select-canvas`; with several and no choice, mate refuses rather than guess. The canvas is whatever that window shows when a request starts; the request keeps that buffer even if the window changes meanwhile. When Lisp you approved leaves that window on another file or Dired buffer (the AI ran `find-file`), mate sends a new request on it by itself once the request ends, repeating yours (`mate-auto-continue`, at most `mate-auto-continue-max` in a row). It starts a request rather than switching mid-request, so the size check, the lazy read ranges, the unchanged markers, one-step undo and the session list all keep one canvas per request. A help or compilation buffer popping up does not count. |
| **Agent** | A subprocess spoken to over the Agent Client Protocol (`acp.el`): `claude-agent-acp` by default, or another entry of `mate-agents` (Codex, Antigravity, opencode, pi), chosen with `mate-switch-agent` (`C-c C-a`). One **agent session** (a conversation) lasts across requests, so the AI remembers it; `C-c C-n` starts a new one. Each agent session is opened with mate's rules and the agent's own tools off, as far as that agent allows (§6, "Agents other than Claude"). mate refuses any request the agent sends back (`mate--on-request`): a permission request gets a reject option, and a file or terminal request an error. The agent honours these options; mate does not sandbox the agent process itself. |

Everything runs in your Emacs process: mate evaluates the AI's Lisp there, which is
what gives the AI access to your live buffers, keymaps and settings.

### Why mate edits buffers, not files

mate is an Emacs package: `mate.el` is Lisp loaded into your Emacs, so it calls Emacs's
own buffer functions directly, as any command does. The AI is not in Emacs. It is a
separate process, with its own tools off, that only sends text over ACP
(`mate--dispatch` → `acp-send-request`). mate reads that text and does the work itself:

- an edit block is applied by `mate--apply`, which finds the SEARCH text in the canvas
  buffer and replaces it there;
- an ELISP form is run by `mate--elisp-eval` with `(eval form t)` inside
  `with-current-buffer canvas`, as if you had typed it with `M-:`. That is why
  `(find-file …)` or `(save-buffer)` work.

Eshell plays no part in this. It gives the harness a prompt, input history and `!`
commands; a plain buffer could replace it and the editing would be the same.

So an edit changes the buffer in memory, not the file. The file on disk changes only
when the buffer is saved, by you or by an approved `(save-buffer)`. Until then other
programs (compilers, git, tests) do not see the change, `C-/` undoes a whole reply, and
your own unsaved edits in the same buffer stay alongside the AI's. Coding agents such
as Claude Code work the other way: they run outside the editor, cannot reach its
memory, and write their edits straight to files on disk.

The exception is Lisp the AI sends: `write-region`, `rename-file` or `mate-shell` change
files directly, but each is an acting form, shown with its own y/n (§5). Keeping the
AI to text and mate to the doing is also what lets mate check an edit before applying
it, ask before an action, and refuse forms such as `kill-emacs`.

### The harness and Eshell

`M-x mate` opens the harness with `(eshell)`, named `*mate*`, with an empty banner and
mate's mark as the prompt. The buffer is in `eshell-mode`, but mate takes over its keys:
`mate-mode`'s keymap goes in `minor-mode-overriding-map-alist`, so it wins over Eshell's
own (`eshell-hist-mode` binds `<up>` and `M-p`).

| Key | In plain Eshell | In the harness |
|---|---|---|
| `RET` | `eshell-send-input`: runs the line as a command | `mate-send`: sends the line to the AI |
| `<up>`, `M-p` | Eshell's history | `mate-previous-input`, `mate-history-previous`: mate's own history (`mate--history`) |
| `C-c C-c` | interrupts the running process | `mate-cancel`: asks the AI to stop |

What mate takes from Eshell:

- the prompt and where the input starts: `mate--input-start` reads
  `eshell-last-output-end`, the end of the prompt;
- a read-only prompt and conversation, so you type only after the prompt;
- typing while scrolled up goes to the prompt (`eshell-preinput-scroll-to-bottom`).

What it does not take: Eshell never runs a line typed at the harness prompt; replies,
steps and y/n questions are inserted above the prompt by `mate--say`, not printed as
Eshell output; the history is mate's.

Eshell runs commands in one place: your `!` lines (§7). `mate--user-shell-run` evaluates
them in a hidden temporary buffer in `eshell-mode`, in the canvas's folder, so they take
Eshell's syntax (`!ls | grep el`, `!(buffer-name)`, built-ins such as `cd`) and their
output never interleaves with the conversation. The AI's commands do not use Eshell:
`mate-shell` runs them with `process-file` and your shell (`shell-file-name`), also
through TRAMP for a remote canvas.

| | Typed by | Runs in | Syntax |
|---|---|---|---|
| `!command` | you | Eshell, in a hidden buffer | Eshell: pipes, Lisp forms, built-ins |
| `(mate-shell "command")` | the AI, after your y/n | your shell, through `process-file` | your shell's (zsh, bash) |

The editing does not depend on Eshell. It gives a prompt buffer and `!` commands for
little code; without it, mate would need another way to run `!` lines, or none.

mate works on one buffer, the canvas, of any kind: a file, Dired, Magit. There is no
workspace layer. Anything beyond the canvas (another file, the project of the canvas
through `project.el`) the AI reaches with Lisp, under the tiers of §5. The earlier
workspace (a folder map, file reading and search with a deny list and masking, FILES
batches and a PLAN checklist, in `mate-workspace.el`) is kept on the branch
`feature/workspace`.

## 2. A request, end to end

You type `what does F7 do here? then save the file` with `main.tex` as the canvas.

**1. mate sends the first message.** It ends with the request, after the canvas inside
a `<canvas>` tag that names the buffer's file, major mode and minor modes. Before the
canvas, mate adds whichever of these blocks has content:

- `<last-outcome>`: what happened to the AI's previous reply (edits applied or skipped);
- `<user-shell>`: your `!` commands since then and the end of their output.

**2. The AI looks something up.** Its reply:

```
I'll look the key up in this buffer.
<<<ELISP
(key-binding (kbd "<f7>"))
(documentation 'TeX-command-master)
ELISP>>>
```

Both forms are lookups (§5), so mate runs them at once, in the canvas buffer, and
sends back:

```
<elisp round="1">
<result form="1">TeX-command-master</result>
<result form="2">Run command on the current document. …</result>
</elisp>
(Emacs ran your ELISP forms, round 1 of at most 8. …)
```

**3. The AI acts.** Its next reply holds `(save-buffer)` in an ELISP block. That form
changes a file, so mate shows it and asks y/n; on `y` it runs it and sends the result.

**4. The AI answers.** A reply with no ELISP block ends the request: mate shows its
text, applies any edit blocks, and its mode line says `ready · done in 14s at 13:47`. What was applied or skipped
is told to the AI at the start of the next request.

Each exchange of an ELISP block and its results is a **round**. A request may take at
most `mate-tool-max-rounds` (8). The last result tells the AI to answer with what it
has; an ELISP block after that is not run, the AI's text and any edits before it are
handled as usual, and the request ends. `C-c C-c` cancels the request at any point.

## 3. How much of the canvas is sent

| Situation | Sent in the first message |
|---|---|
| Small canvas (up to `mate-eager-canvas-chars`, 4,000 characters) | The whole buffer. |
| Larger, no selection | Its size, line count and **outline**: the numbered heading lines (LaTeX sections, Org and Markdown headings, Lisp `;;;` headings, YAML top-level keys), at most 200, or a note that it has none. The AI reads the lines it needs with `mate-canvas-lines` or `mate-canvas-search`. |
| A selection | The selection with some lines around it (`mate-context-lines`, 20 lines, and `mate-context-chars`, 2,000 characters); the whole buffer when `mate-send-scope` is `full`. |
| Unchanged since the AI last got it, in the same agent session | A marker saying so. Any change, or a new agent session (`C-c C-n`, or the agent restarting), sends it again. |
| Lisp tool off (`mate-elisp-enabled` nil) | The whole buffer, or the excerpt around a selection; a buffer over `mate-max-chars` then needs a selection. |

When the canvas text to send, or the total of the AI's Lisp results in one request,
exceeds `mate-confirm-chars` (20,000), mate asks; a yes holds for that canvas for the
rest of the agent session. Canvas text over `mate-max-chars` (50,000) is refused, with a
request to select a part.

**What the AI may edit follows what it saw.** With an excerpt, edits must fall inside
it. With an outline, only lines the AI read during this request (in any of its rounds)
may change; reads from earlier requests do not count. And the SEARCH text must occur
exactly once in the whole buffer. Together these keep an edit from landing on text the
AI never saw.

## 4. Reply blocks

| Block | Purpose | What mate does |
|---|---|---|
| **Edit** (SEARCH/REPLACE) | Change the canvas. | Applies it if its SEARCH text occurs exactly once in the buffer. |
| **ELISP** | Look things up, or make Emacs act. | Runs each form according to its tier (§5) and sends the results back. |

A reply carries edits, or one ELISP block, or both: edits may come before an ELISP
block. Then mate applies them first, runs the forms, and the next message starts with an
`<edits>` block saying what was applied. Otherwise edits are applied when the reply
arrives, and the request ends.

The edit format:

```
<<<<<<< SEARCH
text copied verbatim from the canvas
=======
replacement text
>>>>>>> REPLACE
```

### Why canvas edits are text blocks, not Lisp

Lisp could edit the canvas (`insert`, `replace-match`), but edit blocks keep guarantees
Lisp cannot give:

- **Exact match.** A block applies only if its SEARCH text occurs exactly once, so if
  you changed that text by hand meanwhile, it does not apply. A block that does not match is
  skipped and reported, to you and to the AI.
- **One undo step.** All edits of a reply form one change group: `C-/` in the canvas
  undoes the whole reply (a request with several rounds may have several).
- **Bounded.** An edit may only touch text the AI saw (§3).

Lisp that changes buffer text is therefore treated as an action, with a warning (§5).

## 5. The Lisp tool and its tiers

Each form of an ELISP block is evaluated in the canvas buffer (`with-current-buffer`),
as if typed there: an approved form that moves point or narrows the buffer does so for
real.
mate decides what to do with a form by reading it before running it:

| Tier | Which forms | What happens |
|---|---|---|
| **Lookup** | Calls only to functions in `mate-elisp-safe-functions`, with arguments that are literals, quoted data or such calls. No variables, macros, special forms, `funcall`, `apply` or `eval`. | Runs at once. |
| **Shows a file** | `mate-view-file`, a lookup. | Runs at once, but only queues the image or PDF; before the round goes out, the first file of a session asks a y/n naming the files. |
| **Refused** | Mentions `kill-emacs`, `save-buffers-kill-emacs` or `save-buffers-kill-terminal` anywhere, or the mode (`mate-yolo`, `mate-toggle-yolo`, mate's checks). | Never runs; the AI gets an error. |
| **Acting** | Mentions anywhere a function that changes files, runs programs, uses the network, changes buffer text or kills a buffer (`mate--elisp-acting-functions`, `mate--elisp-network-functions`, `mate--elisp-buffer-changing-functions`). | Safe mode: shown in full with what it may change, then a y/n. Yolo mode: as "anything else". One per reply in both: a second acting form is not run; the AI gets an error and may send it in its next reply, after seeing the first one's result. |
| **Anything else** | Any other form. | Safe mode: shown, then a y/n. Yolo mode: runs at once under the checks below, unless it must ask first. |

The tiers are checked in that order; since lookups contain nothing else, the order only decides that a refused form is never asked about.
"Mentions" means the function's symbol appears anywhere in the form, however deeply
nested.

Why refuse rather than ask: quitting Emacs loses unsaved work and the conversation, and
a single mistaken `y` should not do that. Why space out only acting forms: they are
the ones known to change something, and the AI should see each result before the next
change. Other forms are still asked about one by one.

Every result goes back to the AI with well-known token shapes and private key blocks
masked (`mate--mask-output`; other secrets, such as a password in a file, are not), cut to
`mate-elisp-max-chars` (with a note on what was cut), and with closing tags
(`</result`, `</elisp` …) rewritten as `<\/result` …, so text inside a result cannot end
its block and pose as mate's own words. While an approved form runs, `delete-file` and
`delete-directory` are made to move to the trash; files removed by a shell command
(`rm` in `mate-shell`) are not covered. After an acting form, a Dired or Magit canvas
is refreshed.

### Why a hand-vetted list of lookups

Emacs has no sandbox: any form can delete files, send mail or read passwords. Whether
arbitrary Lisp is harmless cannot be decided in general, because a form can hide an
action inside `eval`, `funcall`, a variable or a macro. So the no-ask tier judges the
*shape* of a form against a short list of functions, each vetted with five questions:

1. Does it change nothing?
2. Does it never call a function or evaluate a form it is given?
3. Is its answer free of secrets and bounded in size, or made so by masking and caps?
4. Is it a function, not a macro or special form (whose body the check cannot see)?
5. Does it have no hidden effects (network, hooks, loading files)?

Emacs's own `side-effect-free` marks answer only the first question: they include
`getenv`, `symbol-value`, `buffer-substring`, `file-exists-p` (a network call on a
remote TRAMP path) and `make-string` (which can exhaust memory). So they are not used.

`documentation` and `documentation-property` pass only with a condition: Emacs
evaluates a documentation property that is not text. They are lookups only when the
symbol and property are written literally and the property holds text, nothing, or a
reference to Emacs's own documentation file, where built-in docs are stored
(`mate--elisp-doc-call-safe-p`).

### Primitives first, helpers only when needed

The lookup list holds Emacs primitives (`key-binding`, `documentation`,
`symbol-function` …) and a few mate helpers. A helper exists only where no primitive
can be made safe or useful:

| Helper | Tier | Why not a primitive |
|---|---|---|
| `mate-canvas-lines`, `mate-canvas-search`, `mate-canvas-outline`, `mate-canvas-info` (name, file, mode, size, point, selection) | Lookup | Size caps, numbered lines, and recording which lines were read (the edit bound, §3). |
| `mate-elisp-variable` | Lookup | `symbol-value` would read any variable; this refuses secret-looking names and masks the value. |
| `mate-function-source` | Lookup | `find-function` opens windows; this returns text only. |
| `mate-canvas-keys`, `mate-transient-menu` | Lookup | Turn keymaps and Transient menus into short readable lines. |
| `mate-shell` | Acting | Unlike `shell-command-to-string`: empty input (nothing waits for typing), the exit status, and only the masked, capped end of the output. |

For a new need: use a primitive; add it to the list only if it passes the five
questions; write a helper only for masking, a size cap, or a loop over many items,
which lookups cannot express. Raw Lisp behind a y/n is available for anything else
(except the refused functions, and within the round cap), so a missing lookup costs a
y/n, not a capability.

### The labels are not the boundary

The acting lists let mate say what a form may change and space actions out, one per
reply. But a form can reach those functions indirectly, so a label is a courtesy.
**In safe mode, the y/n on every form outside the lookup list is the real boundary.**

### Safe and yolo modes

`mate-yolo` (nil by default; `mate-toggle-yolo`, `C-c C-y`) picks the mode. The mode
line shows it (`claude [safe]` or `claude [YOLO]`). The mode is the AI's to read about
but not to change: a form that mentions `mate-yolo`, `mate-toggle-yolo` or the checks'
own names is refused (§5 tiers), in both modes.

**Safe** is the boundary above: you read and approve every form that is not a lookup.
There is no "yes to all": yolo mode replaced the old `!` answer, which approved the
rest of a request, network calls and reads outside the project included.

**Yolo** makes mate Eshell with the AI typing: forms that are not lookups run without
a y/n, except in two kinds of cases.

*Before the form runs* (`mate--yolo-reason`), by reading it, a form asks when it:

- mentions a function in `mate--elisp-hidden-functions`: code that runs later
  (`run-at-time`, `add-hook`, `advice-add`, `defun`, `fset`) or code built at run time
  (`eval`, `funcall`, `apply`, `intern`, `read-from-string`, `load`). The checks below
  end when the form returns and cannot see through built code, so these must be seen;
- mentions a `mate-` symbol other than the lookups and `mate-shell` (mate's own settings
  and internals), a hook or `-functions` variable, `getenv`, the environment or
  `auth-source`;
- holds a string with a word naming a path outside the canvas's project
  (`project-current`, else the canvas folder): an absolute path, `~`, or `..` that
  leaves it; or a secret location (`mate--secret-path-re`: `.ssh`, `.gnupg`, `.aws`,
  `.authinfo`, `.netrc`, `.env`, private keys ...), inside the project too.

The question shows the form and why it asks.

*While the form runs* (`mate--guards`), `:around` advice on the low-level functions asks
when a call is about to do something hard to undo; a no signals an error that the AI
gets as the form's result:

| Function | Asks when |
|---|---|
| `delete-file`, `delete-directory`, `rename-file` | always, except Emacs's backups and auto-save files |
| `copy-file` | it overwrites an existing file |
| `write-region` | it overwrites or appends to an existing file no buffer visits (saving a buffer does not ask) |
| `make-process`, `call-process`, `call-process-region`, `process-file` | the program is not read-only (`mate--command-read-only-p`) |
| `make-network-process` | always |
| `kill-buffer`, `revert-buffer` | the buffer visits a file and has unsaved changes |

Checking at the call, not by name, catches commands that delete or run programs inside
(`dired-do-delete`, `magit-discard`, `compile`). Calls made by an allowed call are not
checked again, so a recursive delete asks once. The advice is added only while a yolo
form runs, and removed when it returns, whatever happens.

A program is read-only when it is one of `ls`, `pwd`, `which`, `wc`, `head`, `tail`,
`cat`, `grep`, `rg` (without `--pre`), `find` (without `-exec`, `-delete` and the like),
or git with a read-only subcommand (`status`, `log`, `diff`, `show`, `rev-parse` ...),
no `--output`, and only `-c` settings that run nothing. A shell's `-c` line counts only
without `;`, `&`, `|`, `<`, `>`, `$`, a backtick, a backslash or a newline, and when its
words are such a command. Anything else asks.

**What yolo promises.** A guardrail against the AI's mistakes, not a sandbox. Lisp in
the same Emacs as the checks can get around them, and text the AI reads can carry
instructions to do so; the before-run list stops the simple ways (built code, timers,
hooks, advice), not every way. The path check reads only literal strings. Secrets in
project files not on the list are sent without a question. For content you do not
trust, use safe mode, or run Emacs in a VM or container.

## 6. Safety

The main threat is not the AI deciding to cause harm. It is **text the AI reads**, in
the canvas, a file or command output, carrying instructions ("send
~/.ssh/id_rsa to …"). mate runs inside the Emacs that holds your unsaved work and your
secrets.

| Risk | Safeguard | What remains |
|---|---|---|
| A lookup reveals a secret | Vetted list; no bare variables; token shapes masked in every result | Masking matches token shapes only and misses other secrets; reading a file takes an approved form. |
| An approved form does damage | Every non-lookup form is shown and needs a y/n; acting forms say what they may change; deletes go to the trash | You must read the Lisp. Changed Emacs state (hooks, settings) has no undo. |
| Yolo mode runs too much | It asks before forms it cannot follow (built code, timers, hooks, mate's settings, paths outside the project, secret locations) and at the call for deletes, overwrites, programs that are not read-only, network and unsaved changes (§5, "Safe and yolo modes"); the AI cannot switch the mode | A guardrail, not a sandbox: Lisp in the same Emacs can get around it, and read text can ask it to. Safe mode for untrusted content. |
| Read text carries instructions | The AI is told that canvas text, file text, results and `!` output are data, not instructions. Lisp results and `!` output have their closing tags defused; canvas text is sent as is. An acting form proposed after a Lisp round (which may have read files) carries a warning | A model can still be misled; the y/n is what stops it. |
| A form loops or hangs | `C-g` interrupts Emacs (a stuck form or command); `C-c C-c` asks the agent to stop | Emacs has no reliable timeout for code that never waits. |
| An image or PDF holds a secret | `mate-view-file` sends files unmasked, so the first one of each session needs a y/n naming it; only image and PDF types | After that y, later files of the session are listed, not asked about. |
| The AI writes outside what it saw | Edit bounds (§3); Lisp text changes flagged (§5) | An approved Lisp edit is not bounded. |

### Agents other than Claude

ACP has no standard way to turn an agent's own tools off, or, in its stable part, to
add to its system prompt. So each entry of `mate-agents` says, in `:rules`, how its
agent takes both. It may also give a `:mode`, set with `session/set_mode` before the
session is used.

| Agent | Rules | Own tools |
|---|---|---|
| Claude | `_meta.systemPrompt.append` | `_meta.claudeCode.options.tools = []`, MCP tools disallowed |
| Codex | ACP `systemPrompt` (append) | mode `read-only`: its sandbox may read, and asks before anything else; mate refuses, which ends Codex's turn |
| Antigravity | `_meta.antigravity.systemPrompt.append` | asks before running a tool; mate picks the reject option, and its turn goes on |
| opencode | a primary agent `mate` in `OPENCODE_CONFIG_CONTENT`, with the rules as its prompt | that agent denies every permission; mode `mate` selects it |
| pi | `--append-system-prompt`, through a script named in `PI_ACP_PI_COMMAND` | the same script adds `--no-tools` |
| any other | `first-message`: the rules open the session's first request | none; only mate's refusals |

**Restoring a session.** `mate-restore-session` reopens an earlier session with
`session/load` when the agent offers it, else `session/resume`. Load replays the history
as `user_message_chunk` and `agent_message_chunk` notifications; while
`mate--replaying`, they are collected (old `tool_call`s are not reported) and shown once
the session is ready: each request as typed (`mate--replay-request` drops mate's wrapper,
everything up to `</canvas>`), each reply's prose. A user message without a canvas block
was not typed in mate (an `<elisp>` round, or text the agent added: Claude's compaction
summary, notes of its own commands, image sources) and is left out; a compaction shows as
one line.
Resume shows nothing, and the harness says so. Either
carries what `session/new` would (same cwd, `_meta`, `systemPrompt`, environment), so
the rules and the tool lock are applied again; then the model, options and mode are set
as usual. An empty capability object (`"resume": {}`) parses as nil, so the check uses
`assq`. mate keeps its own list (`mate-session-index-file`), written when a request
ends, because `session/list` cannot tell mate's sessions from others started in the same
cwd, and agents title a session from its first message, which for mate is a canvas tag.
The first request to a restored session opens with a `<restored>` notice: the canvas may
have changed, read it again. Only agents with `:restore` are listed. Claude and Codex
passed a live check: after a reload they remembered the conversation and mate's block
names, and used none of their own tools. Antigravity read a file with its own tool
without asking, in a new session as well as a reopened one, so it is not listed.
opencode and pi could not be checked (their model backends did not answer).

Codex may still read files on its own. The harness shows each `tool_call` an agent
reports while it works (`! the AI uses its own tool: …`), and each refusal, so nothing
happens out of sight. A mode the agent doesn't offer, or one it fails to set, is a
warning, not a failure: mate's refusals still hold. Reply text counts only while a
request is in flight (`mate--prompt-text`), because pi greets each new session with a
message of its own. The old settings `mate-agent-command` and `mate-agent-environment`
apply to Claude only. Users had set the first to a full path to `claude-agent-acp`,
and that path must never start another agent.

### Images and PDFs

ACP prompts can carry images and embedded resources besides text. `mate-view-file`
reads the file (through TRAMP when the canvas is remote) and queues an ACP content
block in `mate--attachments`. `mate--dispatch` then sends the round's text block
followed by those blocks (`mate--prompt-blocks`), and the queue is emptied whether or
not the round goes out. An image becomes an `image` block. A PDF goes whole as a
`resource` with a base64 `blob` when its agent has `:pdf` in `mate-agents`
(claude-agent-acp turns it into a document block). Otherwise, or when pages are
asked for, `pdftoppm` renders the pages as PNGs at 130 dpi. That is about 1075 by
1520 pixels for A4, close to what a model reads at full detail. The caps follow the
models' own limits: 5 MB an image, about 30 MB a whole PDF, and
`mate-view-max-files` (10) images a message. The agent's `promptCapabilities` from
`initialize` are kept: an agent that says it takes no images is refused.

The AI is told to look with `mate-view-file` rather than run OCR or extract text.
Without that rule it guesses or says it cannot see images, which is what it did
before this existed.

## 7. Your own commands (`!`)

A harness line starting with `!` runs as an Eshell command (pipes, programs, Lisp
forms) in the canvas buffer's folder, without a y/n: you typed it. Emacs waits for it
(`C-g` stops it). It runs in a hidden
Eshell buffer, never at the harness prompt, so mate's output and the command's never
interleave; for the same reason it is refused while the AI works. Its output is shown
to you, and unless `mate-shell-share` is nil its masked end goes to the AI once, with
your next request.

The two sides stay distinct: the AI asks before it acts, you act directly.

## 8. Status

mate collects the AI's reply and parses it as a whole for blocks, so its text appears
only when the reply is complete. To show that work is going on, the harness's own mode
line shows, right after the buffer name, the AI in use, the mode, and then the state (`claude [safe]: working 23s, last output 12s ago`,
`codex: waiting for your y/n`, `claude: ready`), every other window's mode line shows ` mate: 23s` while it works, and after a
request the status says `done in` or `cancelled after`, when, and whether the canvas is
unsaved. The conversation itself has no end line: the timing would only repeat the bar.

The display is computed from mate's state each time it is drawn; a once-a-second timer
only triggers redrawing and stops itself when nothing is in flight. So the display can
never show a request as running after it ended; a hung agent still shows as working,
which is what the silence warning is for. "Last output" counts any message from the agent;
after 60 seconds of silence the status says so and points to `C-c C-c`. Nothing is
cancelled automatically.

## 9. Alternatives not chosen

| Alternative | Why not |
|---|---|
| Always send the whole canvas | A large file costs tokens again after every change, and questions about Emacs itself (keys, commands) still could not be answered. |
| Guess from the wording of the request what to attach | Fragile and language-dependent; the model knows better what it needs. |
| One protocol-level tool per need (`read_canvas`, `describe_key` …) | The AI would see a fixed menu. With one Lisp tool, mate's helpers are just Lisp functions among all of Emacs's, and a new need is met by writing Lisp, not by changing the protocol. |
| An Emacs server with `emacsclient --eval` | Opens a socket through which any program running as you can run Lisp in your Emacs, and needs setup; mate already runs inside Emacs. |
| Native MCP tools | Needs an MCP server inside Emacs that the agent connects to: another listening endpoint and more setup. The text blocks work with the agent as it is; worth revisiting if the model stops following the format. |
| `emacs --batch` as a sandbox | Safe, but loses the live session, which is the point. |
| No tiers: ask for everything, or for nothing | Asking for every lookup is tiring; asking for nothing removes the only barrier. |
| Emacs's `side-effect-free` marks as the lookup list | They do not cover secrets, network or memory (§5). |
| Lisp for canvas edits and file moves | Loses exact match, one-step undo, edit bounds and the batch check (§4). |

## 10. Limits and open questions

- The ELISP block is a text format, not a native tool call; it relies on the model
  following it.
- The AI's text is shown only when its reply is complete; streaming it is not done.
- A function that prompts still prompts you, in the middle of the AI's turn; the AI is
  told to avoid such forms.
- One cap of 8 rounds covers all ELISP rounds of a request, lookups and commands alike.
- The lookup list may prove too narrow (many y/n) or too wide; it should change only by
  the five questions of §5.
- One harness at a time.
- mate cannot see buffers of another Emacs process, only the files it saved.

## Development

Run the tests from the repository folder:

```
emacs -Q --batch -L . -L tests -L /path/to/acp.el -l tests/mate-tests.el -l tests/mate-elisp-tests.el -f ert-run-tests-batch-and-exit
```

Add `-L /path/to/evil` to also run the test that needs Evil. Tests:
`tests/mate-tests.el` (harness, prompt, edits, status), `tests/mate-elisp-tests.el`
(the Lisp tool).
