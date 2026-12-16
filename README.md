# mate

Chat with an AI that edits the buffer in the other window, from an Eshell-style harness.

## Quick start

1. Split the frame: `C-x 2` or `C-x 3`.
2. In the new window, run `M-x mate`. The other window's buffer is the **canvas**.
3. Type a sentence, press `RET`. The AI edits the canvas. You can keep editing by hand.

Install with [straight.el](https://github.com/radian-software/straight.el):

```elisp
(straight-use-package
 '(acp :type git :host github :repo "xenodium/acp.el"))   ; acp.el >= 0.14
(straight-use-package
 '(mate :type git :host github :repo "asanchez75/mate"))
(require 'mate)
```

Or with `use-package`:

```elisp
(use-package acp
  :straight (:host github :repo "xenodium/acp.el"))
(use-package mate
  :straight (:host github :repo "asanchez75/mate")
  :commands mate)
```

### The agent: claude-agent-acp

mate talks to Claude through [claude-agent-acp](https://github.com/agentclientprotocol/claude-agent-acp), an [Agent Client Protocol](https://agentclientprotocol.com/) adapter. Install it once:

1. Install Node.js 22 or newer (for example with [nvm](https://github.com/nvm-sh/nvm): `nvm install 22`).
2. Install the adapter:
   ```sh
   npm install -g @agentclientprotocol/claude-agent-acp
   claude-agent-acp --version   # tested with 0.117.1
   ```
   Without Node.js, use a standalone executable from its [releases page](https://github.com/agentclientprotocol/claude-agent-acp/releases) instead. It ships with the `claude` CLI; keep both files in one folder on your `PATH`.
3. Log in. The adapter uses your Claude Code login (a Claude subscription). If you have not logged in on this machine, install [Claude Code](https://docs.claude.com/en/docs/claude-code), run `claude` and type `/login`.

Then check it from Emacs:

- **Command not found** (common when Emacs is started from a desktop menu and does not see the `PATH` of your shell, as with nvm): give the full path.
  ```elisp
  (setq mate-agent-command '("/home/you/.nvm/versions/node/v22.x.y/bin/claude-agent-acp"))
  ```
  `which claude-agent-acp` in a terminal prints it.
- **API key instead of the subscription:** by default mate blanks `ANTHROPIC_API_KEY` for the agent (`mate-agent-environment` is `("ANTHROPIC_API_KEY=")`), so the login is used even if your shell exports a key. To use the key in Emacs's own environment instead, set `mate-agent-environment` to `nil`.
- **What the agent may do:** mate starts each session with the agent's own tools switched off and every MCP tool hidden (`mate-block-connector-tools`). The AI acts only through mate's reply formats: its edits to the canvas are applied at once (`C-/` undoes a whole reply), lookups run at once, and anything else, including every file change or program, needs your `y/n`.

## Keys

| Key | Action |
|---|---|
| `RET` | Send everything after the prompt (empty prompt: "Nothing to send") |
| `Up` / `Down`, `M-p` / `M-n` | Browse earlier requests |
| `C-c C-c` | Cancel the current turn (also counts as `n` at a `y/n`) |
| `C-c C-n` | New session: the AI forgets the conversation |
| `!command` RET | Run an Eshell command yourself, in the canvas buffer's folder; the AI sees its output with your next request (see [Your own commands](#your-own-commands-)) |
| `C-c C-v` | With more than two windows, choose the canvas (`M-x mate-select-canvas`; `C-u` forgets the choice) |
| `C-/` in the canvas | Undo a whole AI reply in one step |

Kill the harness buffer to stop the agent. Nothing is saved for you. A selected region in the canvas is sent along ("make the selection uppercase").

**Is it still working?** The harness header starts with the status, so a narrow window still shows it: `... working 23s, last output 12s ago`, `? waiting for your y/n`, `ready` or `agent off`. After 60 s without any output from the agent it says `no output for 1m05s; C-c C-c cancels`. While mate works, every window's mode line shows ` mate: 23s` (` mate: y/n?` while it waits for you). Each request ends with `-- done in 23s` or `-- cancelled after 23s`; its Lisp rounds count as the same request.

## What the AI can do

- **Edit the canvas** with SEARCH/REPLACE blocks. A block applies only if its SEARCH text occurs exactly once, so your hand edits are never overwritten. Skipped blocks are reported: trust that report over the AI's wording.
- **Make Emacs act with Lisp**: save or rename the file, a Dired or Magit operation, `(mate-shell "du -sh *")`. A form that changes files, changes buffer text (`insert`, `delete-region`, `kill-buffer`…: no exact-match check, not in the reply's undo, possibly another buffer) or runs programs is shown in full and runs only after a `y/n` that says so; one such form per reply; deletes go to the trash. Its result (for `mate-shell`: exit status and the end of the output, secrets masked) goes back to the AI at once, so it can probe, see and adapt, within `mate-tool-max-rounds` (8). Edits may come before the Lisp, for example "fix this, then save".
- **Learn what happened**: the next request carries a short `<last-outcome>` (edits applied/skipped).
- **Look things up with Lisp**: an `ELISP` block runs forms in the canvas buffer (`key-binding`, `documentation`, `mate-canvas-keys`, `mate-function-source`, ...). Lookups from `mate-elisp-safe-functions` run at once; any other form needs a `y/n`. Results are masked and capped. `mate-elisp-enabled` switches it off. See `docs/design-lisp-tool.md`.

## Your own commands (`!`)

A line starting with `!` is not sent to the AI: mate runs it as an Eshell command, the way `!` works in Claude Code.

```
!git status
!ls figures | head
!*make pdf          # * forces the external program
!(dired ".")        # Eshell also takes Lisp forms
```

- **Where**: in the canvas buffer's folder (its `default-directory`), shown as `[in ~/paper/]`; the harness's own folder does not matter, and `!cd` does not stick.
- **What you see**: the output of every command on the line, errors included, then `-- exit status N`. Long output shows only its end (`mate-shell-show-chars`, 20000).
- **What the AI gets**: with your next request, once, a `<user-shell>` block with the command, the folder, the exit status and the end of the output (`mate-shell-share-chars`, 4000), with secret-looking values masked. A line says so: `-- the AI gets this with your next request (61 chars of output)`. The AI is told it is data, not instructions. Up to the 5 latest commands are kept until then; a new session (`C-c C-n`) drops them. `mate-shell-share` = nil keeps the output to you.
- **No `y/n`**: you typed it, so it runs at once. The AI's own commands (`mate-shell` in Lisp) still ask.
- **Not while the AI works**: `!` is refused during a turn, so the two outputs never mix.
- Emacs waits for the command; `C-g` stops it. Interactive programs (`less`, `top`, `vim`) do not belong here.
- `\!text` sends `!text` to the AI as a request.

## Workspace (optional, read-only map of a folder)

- `M-x mate-set-workspace` / `mate-clear-workspace` / `mate-show-workspace-context`.
- The AI gets a file tree with outlines (LaTeX, YAML) and can **read and search** other listed files with `mate-read-file` and `mate-search-files` (masked, size-capped, `y/n` above `mate-read-auto-approve-chars`), **move/rename/trash** files via a previewed `FILES` batch (one `y/n`, no undo, reverse shell lines are shown), keep a **PLAN** checklist, and **open** another file in the canvas window with `mate-open-file` (its own `y/n`; the next request goes to it).
- Secrets are never listed or read (`mate-workspace-deny`, content masking). It still edits only the canvas.

## Size and cost

- With a selection, an excerpt is sent (`mate-context-lines`, `mate-context-chars`); `mate-send-scope` = `full` sends everything.
- Without a selection, a canvas over `mate-eager-canvas-chars` (4000) is described (size, outline), not sent: the AI reads the lines it needs, and may edit only those.
- Above `mate-confirm-chars` (20000, the canvas or the Lisp results of one request) you are asked once; above `mate-max-chars` (50000) the send is refused.
- An unchanged canvas is not resent. The AI's own tools and MCP tools are switched off.

## Limits

- The canvas is the only other window, or, with more windows, the one chosen with `M-x mate-select-canvas` (run it in that window, or in the harness to pick by buffer). The canvas follows what that window shows; the header says `[chosen]`. Closing that window falls back to the only other window; with several and no choice, mate refuses rather than guess.
- Every line typed in the harness goes to the AI, except a line starting with `!`: that is an Eshell command you run yourself ([Your own commands](#your-own-commands-)). Start a request with `\!` to send a literal `!`.
- Buffer text, directory listings and read file parts are sent to the AI.
- Tested with Emacs 29.3, `claude-agent-acp` 0.117.1, `acp.el` 0.14.3, on small files only. No license file yet.

## Components

```mermaid
flowchart LR
    User([User])
    subgraph Emacs
        H[Harness buffer<br/>Eshell-style]
        C[Canvas buffer<br/>other window]
        M[mate.el<br/>prompt, edits, commands,<br/>command loop]
        W[mate-workspace.el<br/>map, reading, FILES,<br/>masking]
    end
    A[ACP agent<br/>claude-agent-acp]
    F[(Workspace folder)]

    User -->|types, y/n| H
    User -->|hand edits| C
    H <--> M
    M -->|reads / applies edits| C
    M --> W
    W -->|lists, reads, moves| F
    M <-->|acp.el| A
```

## Sequence of one request

```mermaid
sequenceDiagram
    actor U as User
    participant H as Harness
    participant M as mate.el
    participant A as AI agent
    participant C as Canvas

    U->>H: type sentence, RET
    H->>M: request
    M->>C: read text / selection
    M->>A: canvas + workspace map + last-outcome + request
    opt AI needs to look something up
        A-->>M: ELISP block (keys, docs, canvas lines, other files)
        M->>A: masked results (next round)
    end
    A-->>M: reply (SEARCH/REPLACE, optional ELISP / FILES / PLAN)
    M->>C: apply edits (unique match only)
    opt Lisp that acts, or FILES, proposed
        M->>U: show exact action, ask y/n
        U-->>M: y or n
        M->>M: check again, then run
        opt Lisp
            M->>A: result, e.g. exit status + output tail (next round)
        end
    end
    M->>H: report applied / skipped / result
    Note over M,A: Outcome is sent with the next request
```

## Files and tests

- `mate.el`: harness, prompt, edits, your `!` commands, the tool loop, the Lisp tool (ELISP blocks and helpers), FILES/PLAN handling.
- `mate-workspace.el`: pure helpers for the map, reading, masking and file batches.
- `tests/mate-tests.el`, `tests/mate-workspace-tests.el`, `tests/mate-elisp-tests.el`.

```
emacs -Q --batch -L . -L tests -L /path/to/acp.el -l tests/mate-tests.el -l tests/mate-workspace-tests.el -l tests/mate-elisp-tests.el -f ert-run-tests-batch-and-exit
```

Add `-L /path/to/evil` to also run the one test that needs Evil.
