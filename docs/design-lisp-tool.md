# Design note: Lisp as mate's primary tool

Status: **phases 1–7 implemented** (2026-12-15). Phases 1–5 in `c4183dd`; 6 and 7 on branch `lisp-tool-run-to-lisp`. Not yet tried live with the agent after phase 6.
Tests: `tests/mate-elisp-tests.el`.

## tl;dr

Today mate decides for the model what it sees: it always sends the whole canvas
file, guesses with a regex when to attach key bindings, and offers five separate
reply formats (edits, RUN, READ, FILES, OPEN) with three separate multi-turn loops.
The model cannot look anything up on its own.

Proposal: give the model **one tool, Emacs Lisp**. It plays the role in mate that Bash
plays in Claude Code. The model asks for what it needs (`(key-binding (kbd "<f7>"))`,
a range of the canvas, a function's source), mate evaluates it inside Emacs, and the
result goes back in the next message. Read-only lookups run without asking; anything
else needs a y/n. Edits keep the existing SEARCH/REPLACE blocks, and file moves keep
the checked FILES batch.

This simplifies the architecture **only if** the Lisp tool *replaces* the
special-purpose mechanisms (key lists, menus, READ, OPEN, RUN) one by one. Adding it
alongside them would make mate bigger and less safe.

## 1. Problem

Observed on 2026-12-15: the request *"how can I reset the tex file to be compiled with
F7? you do not need to send the content of the file"* produced
`Send 41k chars, ~10k-13k tokens of main_v2.tex to the AI? (y or n)`.

Causes found in the code:

| # | Cause | Where |
|---|---|---|
| 1 | The model has no tools: `tools: []`, MCP tools disallowed, and every agent request is refused. | `mate--session-meta`, `mate--on-request` |
| 2 | The canvas goes into the first message before the model sees the question. Without a selection, that means the whole buffer. | `mate-send` → `mate--make-scope` → `mate--prompt` |
| 3 | The y/n checks only the size, never the request. | `mate--confirm-size` |
| 4 | READ lets the model pull text on demand, but only from *other* workspace files, never from the canvas. | `mate--serve-read`, system prompt |
| 5 | `unchanged` applies only when the canvas is byte-identical (md5). After any edit the whole file is sent again, and old copies stay in the session. | `mate--prompt`, `mate-new-session` docstring |
| 6 | **The F7 question is probably unanswerable even with the file left out.** The key list skips the global keymap (`remq (current-global-map)`), and the model has no way to look up a key. | `mate--key-list` |

The git history (first commit 2026-12-13, README: "tested on small files only") records
no reason for always sending the canvas. It looks like an early default, not a decision.

## 2. Goals and non-goals

Goals
- The model decides what context it needs and fetches it.
- It can answer questions about Emacs itself (keys, commands, modes, variables) from the
  live session rather than from memory.
- Fewer reply formats and loops; less guesswork code.
- No new process, socket or Emacs server. Evaluation happens inside mate's own Emacs.

Non-goals
- Replacing SEARCH/REPLACE edits. Their guarantees (unique match, bounded to the text
  the model was shown, one undo step per reply, skipped edits reported) stay.
- Replacing the FILES batch checker (simulated tree, no overwrite, deny list).
- Native MCP tools. That is possible later (see §9) and is not needed for this design.

## 3. Design

### 3.1 Protocol

A new reply block, parsed by mate like READ:

```
<<<ELISP
(key-binding (kbd "<f7>"))
(mate-canvas-lines 120 160)
ELISP>>>
```

- One or more forms, each evaluated in the canvas buffer (`with-current-buffer canvas`).
- mate answers in the next message of the same request:

```
<elisp round="1">
<result form="1">compile-latex-f7</result>
<result form="2">…lines 120-160…</result>
</elisp>
```

- Each result is the value printed with `prin1` (or `princ` for strings). An error
  becomes `<error>…</error>`, so the model can correct itself.
- Results are capped (new `mate-elisp-max-chars`) and pass through
  `mate-workspace-mask`.

### 3.2 One loop

The ELISP rounds, the READ rounds (`mate-read-max-rounds`) and the shell "more" loop
(`mate-run-max-rounds`) become **one** tool loop with one cap (`mate-tool-max-rounds`)
and one cancel path (C-c C-c). A reply then holds either tool calls (the loop continues)
or a final answer with edits, which ends the request. The rule that a reply may carry
only one kind of action disappears.

### 3.3 Policy: what runs without asking

| Tier | What | Gate |
|---|---|---|
| **0: lookups** | A form whose head and every nested call are on the hand-written read-only list `mate-elisp-safe-functions`, with arguments that are literals or such calls. No macros, no special forms except `quote` and `function`, no `funcall`, `apply`, `eval` or `intern`. | Runs at once. The result is masked and capped. |
| **1: anything else** | Any other form. | The form is shown in the harness and needs a y/n every time. |
| **Refused** | Calls that obviously change files (`delete-file`, `rename-file`, `copy-file`, `write-region`, `make-directory`, `shell-command`, `call-process` …) get an error telling the model to use FILES or RUN. | This is *advice to the model*, not a guarantee (see §5). *Superseded in phase 6*: such forms now ask a y/n that says they change files (see phase 6, as built); only `kill-emacs` and its kin are refused. |

The safe list is written by hand. The byte compiler's `side-effect-free` property is no
help: it is `nil` for `key-binding`, `documentation`, `symbol-function`,
`buffer-substring-no-properties` and `where-is-internal` (checked 2026-12-15).

`documentation` and `documentation-property` evaluate a documentation
property that is not text (`function-documentation` for the first), so
any loaded package's stored form could run.  They are lookups only when
the symbol and property are quoted and the property is text, nothing or
a doc-file position; otherwise they ask (fixed 2026-12-15).

Starting list (to refine with tests): `key-binding`, `lookup-key`, `where-is-internal`,
`key-description`, `kbd`, `documentation`, `documentation-property`, `symbol-function`,
`indirect-function`, `commandp`, `fboundp`, `boundp`, `func-arity`,
`find-lisp-object-file-name`, `major-mode`-style variable reads through a
`mate-elisp-variable` helper, plus mate's own helpers:

| Helper | Returns |
|---|---|
| `mate-canvas-info` | Name, file, mode, minor modes, size, line count, point, selection bounds |
| `mate-canvas-lines (from to)` | Those lines of the canvas, numbered |
| `mate-canvas-search (text)` | Matching lines, as `LINE: text` |
| `mate-canvas-outline` | Section outline (reuses the workspace LaTeX/YAML outliners) |
| `mate-function-source (fn &optional n)` | First N lines of the function's definition, if its file is readable |
| `mate-read-file (rel &optional from to)` | Wraps `mate-workspace-read-check`, `mate-workspace-read-source` and `mate-workspace-mask`, so the existing deny list and masking still apply |
| `mate-search-files (text)` | Wraps `mate-workspace-search` |
| `mate-elisp-variable (sym)` | A variable's value, masked; refused for symbols matching password, token, secret or key patterns |

`getenv`, `symbol-value`, `auth-source-*` and reading other buffers are **not** in
tier 0, because the Emacs process holds secrets (auth-source caches, mail buffers,
TRAMP sessions, environment variables).

### 3.4 Lazy canvas

- Up to `mate-eager-canvas-chars` (default 4000, the same as
  `mate-read-auto-approve-chars`): the canvas is sent up front, as today.
- Above it, and only with **no selection**, the Lisp tool on and `mate-send-scope` at
  `excerpt`: the first message holds the size, the line range and the outline (capped
  at `mate-lazy-outline-chars`). The model fetches text with `mate-canvas-lines` or
  `mate-canvas-search`. *As built:* a selection keeps today's excerpt, because the user
  has pointed at the text.
- Edits may touch only the lines the model read **in the current request**: the scope
  keeps a list of `:ranges` (markers), merged when they touch. An edit elsewhere is
  skipped with "the AI did not read those lines in this request".
- `unchanged`: a lazy scope's digest is the md5 of the whole visible text, not of the
  description, so a same-size change is still seen as a change. The description is always
  sent, with a note when the buffer is unchanged.
- The existing `mate-confirm-chars` y/n applies to the total Lisp results of one request,
  once per canvas and session, like a large canvas sent at once.

### 3.5 Unchanged parts

SEARCH/REPLACE edits (`mate--apply`), the FILES batch and its simulated-tree checker,
PLAN, the agent connection, the harness buffer, history, table rendering and the
workspace map.

## 4. What it replaces (by section size, approximate)

| Area | Lines | Fate |
|---|---|---|
| Key list, Transient menus, `mate--question-re` | ~200 | Deleted; replaced by lookups |
| RUN with faked prompt answers (`mate--answer-string`, `mate--answer-yes-or-no`) | ~270 | Mostly deleted; a tier-1 form calls the function with arguments. RUN for `shell-command` may stay until replaced. |
| Shell "more" loop | ~140 | Merged into the tool loop |
| READ parse/serve, `<files>` answer | ~250 | Replaced by the `mate-read-file` and `mate-search-files` helpers; the path checks and masking (~170) stay underneath |
| OPEN | small | Replaced by a tier-1 `find-file` |
| Excerpt and size logic | ~100 | Simplified by the lazy canvas |

Estimate: 600–900 of ~4,300 lines removed, ~300 added (tool loop, policy, helpers).
This is a rough figure from section sizes, not a measurement.

## 5. Safety

Threat model: text the model reads (the canvas, workspace files, command output) can
contain instructions. The model may then propose harmful forms, and mate runs inside
the Emacs that holds your unsaved work and your secrets.

| Risk | Mitigation | Remaining risk |
|---|---|---|
| A tier-0 form reads secrets | Hand-written safe list; no `getenv`/`symbol-value`/auth-source; masking on every result | Masking is pattern-based and can miss things |
| A tier-1 form does damage | A y/n for every form, showing the exact form | Confirmation fatigue; the user must read Lisp |
| **Two doors**: Lisp file operations bypass the FILES checker | Known file-changing functions are refused with "use FILES" | Unsound: `(funcall (intern "delete-file") …)` in tier 1 gets through on a yes. **The y/n is the real boundary.** Same as `shell-command` today. |
| Runaway loop freezes Emacs | `C-g` | **No timeout is reliable.** `with-timeout` "will not be detected" if the code loops without waiting (its docstring). Emacs threads are cooperative and do not help. Tier-0 functions are bounded by design; tier-1 relies on the user. |
| Live state is changed (hooks, advice, globals) | Tier 1 only, with a y/n | No undo for session state; unlike files, git cannot restore it |
| The model writes wrong Lisp | Errors return to the model; the round cap | More turns; models know Elisp less well than Bash |

Off switch: `mate-elisp-enabled` (default `t` once phase 2 ships). When off, the old
paths are kept only until they are deleted; afterwards, off means no tool use at all.

## 6. Migration (replace, then delete)

Each phase ships with tests and **deletes** what it replaces. No phase leaves two ways
to do the same thing.

1. **Failing test.** Request "what does F7 do in this buffer?" with F7 bound globally:
   assert that the prompt lacks the binding today. A second test asserts that a 41k
   canvas is sent whole today.
2. **ELISP block, tool loop, tier-0 policy, canvas helpers.** The F7 test passes.
3. **Lazy canvas** above `mate-eager-canvas-chars`. Edit scope = ranges read.
4. **Keys and menus.** Delete `mate--key-list`, `mate--relevant-menus`,
   `mate--question-re` and the `<keys>`/`<menus>` blocks.
   *As built:* the guesswork (question regex, stop words, stemming, menu scoring, the
   `mate-max-key-chars`/`mate-max-menu-chars` settings) is deleted. The data access
   stays as two lookups the AI calls: `mate-canvas-keys` (now with the global map on
   request, one line per key as the binding that wins; key text matched with case,
   command names without) and `mate-transient-menu`. With the Lisp tool off, no key
   list reaches the AI any more.
5. **READ and OPEN** move to helpers. Delete the READ parser, `<files>` answer and
   `mate--serve-read`; the deny list and masking stay.
   *As built:* `mate-read-file`, `mate-search-files` (lookups) and `mate-open-file`
   (asks its own y/n, so it skips the generic one: `mate--elisp-asking-functions`).
   One loop, one round cap (`mate-tool-max-rounds`; `mate-read-max-rounds` and
   `mate-read-max-chars` are gone: a read is capped per form at `mate-elisp-max-chars`,
   with a visible cut saying which lines to ask for next). The y/n above
   `mate-read-auto-approve-chars` of file text per round is kept. Opening a file ends the
   request, as OPEN did; a declined or refused open is now told to the AI in the same
   request, so it can carry on. Mutation-checked: bypassing the deny list, the masking,
   the file-text y/n, or the end-of-request after an open each makes a test fail.
6. **RUN.** Delete the prompt-answer simulation; keep `mate--allowed-commands` only if
   still useful as tier-1 hints.
   *As built (decision: allow file-changing Lisp):* RUN blocks, the prompt answering, the
   allowed-command checks (`mate-command-scope`, `mate-file-commands`,
   `mate-extra-commands`) and the separate shell loop (`mate-run-max-rounds`) are gone. A
   form that mentions a function of `mate--elisp-acting-functions` (file changes,
   processes, `call-interactively`) is shown in full and asks "Run this Lisp, which
   changes files or runs programs, in BUF?"; one such form runs per reply (a second gets
   an error result without a y/n); every approved form runs with deletes forced to the
   trash (`delete-file`/`delete-directory` advised during the form); Dired, Magit and
   workspace views are refreshed after it. Inside a workspace, a form that moves or
   deletes files (or a shell line with mv, rm, ...) is flagged, as RUN was; so is an
   acting form after a Lisp round, which may have read files. Functions that change,
   discard or kill buffer text (`insert`, `delete-region`, `erase-buffer`, `revert-buffer`,
   `kill-buffer`, ... in `mate--elisp-buffer-changing-functions`) are acting too (added
   2026-12-16): the y/n says "changes buffer text", and a note says such Lisp has no
   exact-match check, is not in the reply's one-step undo and may change a buffer other
   than the canvas. `mate-shell` replaces the
   probe loop: it returns the exit status and the masked end of the output as the form's
   result, with empty input. Edits may now come before an ELISP block: they are applied
   first and the next message starts with `<edits>`. Results now defuse `</result>`,
   `</elisp>` and similar closing tags (a gap that predates this phase). A stale RUN block
   is reported and not run. Known limits: the probe loop now shares the 8-round cap;
   a function that prompts still prompts the user (the rules tell the AI to avoid such
   forms); the acting list is a label, not a guarantee, as before.
7. Shrink the system prompt to: edits, FILES, PLAN, ELISP and the helper list.
   *As built:* one prompt, `mate--system-prompt` = `mate--rules` (core, sent alone when Lisp
   is off) + `mate--elisp-rules` (sections: format, lookups, helpers, keys, the canvas,
   other files, acting). Each rule is stated once (a test counts them); where the core and
   the Lisp rules give two ways (asking the user to open a file, or `mate-open-file`), the
   Lisp rules say which wins; the excerpt rule now says Lisp may read other lines but edits
   stay inside, backed by a behaviour test. The size barely moved, 10,947 to 10,680
   characters (about 2,700 tokens, sent once per session): what remains is the lookup list,
   the helpers, the FILES format and the safety rules, none of which was cut for size.

## 7. Testing and evaluation

- Unit tests: the tier-0 classifier (accept and reject cases, including `funcall`,
  macros, `intern`, nested unsafe calls), masking of results, caps, refusal messages and
  scope union.
- Integration tests with the existing fake agent setup (`acp-fakes.el`): ELISP rounds,
  errors returned, round cap, C-c C-c mid-loop.
- Real-question set, built from the ` *mate-log*` buffer plus hand-written cases, in
  three groups: does not need the canvas; needs it; ambiguous. Measure:
  - under-fetch: answered about the file without reading it;
  - over-fetch: read the whole canvas when not needed;
  - forms needing a y/n per request;
  - characters sent per request, compared with today.
  Thresholds are to be set **after** a baseline run, not guessed now.

## 8. Risks and open questions

- Does the model reliably emit ELISP blocks? It is a text protocol, not a native tool
  call. Measured in phase 2.
- Is the hand-written safe list too narrow (too many y/n prompts) or too wide?
- Who owns the repository? It lives in `straight/repos`, so `straight-pull` can conflict
  with local work, and there is no license file yet.
- Should tier 1 allow `shell-command`, or keep RUN for it? *Decided 2026-12-15: allow it, behind a y/n that says so (phase 6).*
- Should existing Emacs agent clients be checked before building this?

## 9. Alternatives considered

| Alternative | Why not (now) |
|---|---|
| Keep sending the canvas, add a "no canvas" key (`C-u RET`) | Puts the decision on the user every time; F7-style questions are still unanswerable. Kept only as a possible fallback. |
| Regex to detect requests that need no file | The fragility that motivates this design; English-only, while requests are partly French |
| Bespoke tools (`read_canvas`, `describe_key` …) | Each is one Lisp call; one Lisp tool covers them all |
| Native MCP tool for the agent | Needs an MCP server that can reach the live Emacs; not verified with `claude-agent-acp`. Worth revisiting if text blocks prove unreliable. |
| `emacsclient --eval` | Needs an Emacs server; not wanted, and not needed since mate evaluates in-process |
| `emacs --batch` sandbox | Safe, but loses the live session state, which is the point |
| Raw eval with no tiers | Every lookup would need a y/n, or none would; both are worse |
