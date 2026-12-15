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

Also needed: `npm install -g @agentclientprotocol/claude-agent-acp` (uses your Claude login by default; see `mate-agent-command`, `mate-agent-environment`).

## Keys

| Key | Action |
|---|---|
| `RET` | Send everything after the prompt (empty prompt: "Nothing to send") |
| `Up` / `Down`, `M-p` / `M-n` | Browse earlier requests |
| `C-c C-c` | Cancel the current turn (also counts as `n` at a `y/n`) |
| `C-c C-n` | New session: the AI forgets the conversation |
| `C-/` in the canvas | Undo a whole AI reply in one step |

Kill the harness buffer to stop the agent. Nothing is saved for you. A selected region in the canvas is sent along ("make the selection uppercase").

## What the AI can do

- **Edit the canvas** with SEARCH/REPLACE blocks. A block applies only if its SEARCH text occurs exactly once, so your hand edits are never overwritten. Skipped blocks are reported: trust that report over the AI's wording.
- **Run one Emacs command** (rename file, save, Dired copy, `shell-command`, ...). Emacs checks it, shows exactly what it will run, and asks `y/n`. Deletes go to the trash. `mate-command-scope` widens the allowed set.
- **Probe in a loop**: a `shell-command` with `"more": true` sends its output back so the AI can continue. Every step needs its own `y/n`. Capped by `mate-run-max-rounds` (100).
- **Learn what happened**: the next request carries a short `<last-outcome>` (edits applied/skipped, command result with secrets masked).

## Workspace (optional, read-only map of a folder)

- `M-x mate-set-workspace` / `mate-clear-workspace` / `mate-show-workspace-context`.
- The AI gets a file tree with outlines (LaTeX, YAML) and can **READ** parts of other listed files (masked, size-capped), **move/rename/trash** files via a previewed `FILES` batch (one `y/n`, no undo, reverse shell lines are shown), keep a **PLAN** checklist, and **OPEN** another file in the canvas window.
- Secrets are never listed or read (`mate-workspace-deny`, content masking). It still edits only the canvas.

## Size and cost

- With a selection, an excerpt is sent (`mate-context-lines`, `mate-context-chars`); `mate-send-scope` = `full` sends everything.
- Above `mate-confirm-chars` (20000) you are asked once; above `mate-max-chars` (50000) the send is refused.
- An unchanged canvas is not resent. The AI's own tools and MCP tools are switched off.

## Limits

- The canvas must be the only other window.
- Every line typed in the harness goes to the AI; Eshell commands do not run.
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
        W[mate-workspace.el<br/>map, READ, FILES,<br/>masking]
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
    opt AI needs more files
        A-->>M: READ block
        M->>A: masked file text (next round)
    end
    A-->>M: reply (SEARCH/REPLACE, optional RUN / FILES / PLAN / OPEN)
    M->>C: apply edits (unique match only)
    opt RUN, FILES or OPEN proposed
        M->>U: show exact action, ask y/n
        U-->>M: y or n
        M->>M: check again, then run
        opt RUN with "more": true
            M->>A: exit status + output tail
        end
    end
    M->>H: report applied / skipped / result
    Note over M,A: Outcome is sent with the next request
```

## Files and tests

- `mate.el`: harness, prompt, edits, commands, command loop, READ/FILES/PLAN/OPEN handling.
- `mate-workspace.el`: pure helpers for the map, reading, masking and file batches.
- `tests/mate-tests.el`, `tests/mate-workspace-tests.el`.

```
emacs -Q --batch -L . -L tests -L /path/to/acp.el -l tests/mate-tests.el -l tests/mate-workspace-tests.el -f ert-run-tests-batch-and-exit
```

Add `-L /path/to/evil` to also run the one test that needs Evil.
