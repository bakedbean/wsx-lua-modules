# Repo-wide prompts in `workspace_prompts`

Status: approved 2026-12-22.

**Why:** some saved prompts are useful in every workspace of a repo, but each
list belongs to one workspace, so they have to be copied into each file.

**Goal:** the panel lists the workspace's own prompts, then the repo's.

**Non-goals:** sending to several workspaces at once, prompts shared by all
repos, use in a repo header's bar, moving existing files.

## Design

- Repo prompts live in `$XDG_CONFIG_HOME/wsx/repo-prompts/<repo>`, in the same
  format. `prompts/<repo>` is already a directory of workspace lists. `<repo>`
  is the same directory name the workspace lists use.
- `e` edits the workspace's list, `E` the repo's; both create a missing file.
- Enter sends to the selected workspace's primary agent only. Sent times and
  the repeat guard are per workspace.
- A prompt in both lists shows once, in the workspace's section with its label.
- The "every workspace in <repo>" heading isn't selectable, and shows only when
  there are repo prompts (or their file can't be read).
- A file that can't be read shows its error; the other list still works. Enter
  on the error opens that file.

## Approaches

1. **A second section in this module (chosen):** one panel, one code path.
2. A separate `repo_prompts` module: duplicates the code, takes another panel.
3. Marking lines as shared in a workspace's file: the shared prompts would
   depend on that workspace's file.
