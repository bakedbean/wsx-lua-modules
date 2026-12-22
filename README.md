# wsx Lua modules

Open source Lua modules for the wsx dashboard detail bar. Each file is a self-contained module: copy it into your modules directory, add its name to a detail bar container, and it renders alongside the built-in panels.

## Modules

| Module | What it shows | Needs |
| --- | --- | --- |
| [`ccusage`](ccusage.lua) | Coding-agent spend from [ccusage](https://github.com/ryoppippi/ccusage): today's cost by model, the active 5-hour billing block, and the month so far. Refreshes once a minute, shared across workspaces. | `ccusage`, or `bunx`/`npx` to run it |
| [`token_heatmap`](token_heatmap.lua) | Daily coding-agent token usage (input, output and cache writes; cache reads are left out, since they're mostly context replay) from [ccusage](https://github.com/ryoppippi/ccusage) as a contribution graph like a GitHub profile's: a column per week and a row per weekday, newest on the right. Each day is a square tile in one of GitHub's five greens, set by the quarter of active days it falls in (the greens need a wsx whose module styles accept `#rrggbb`; older ones fall back to the theme's single green). Shows as many weeks as fit, up to a year, with the total and a key. The line under the graph shows the selected day's tokens split into input, output and cache writes, and its cost: `h`/`l` move a week, `K`/`J` a day, `t` goes back to today. Refreshes every 5 minutes, shared across workspaces. | `ccusage`, or `bunx`/`npx` to run it |
| [`unreviewed_prs`](unreviewed_prs.lua) | The repo's open, non-draft PRs that no one but the author has reviewed (bots don't count) and that aren't labelled `under review` (the `SKIP_LABELS` list), longest-waiting first, under a "Reviewing" section of PRs you've reviewed, or labelled `under review` yourself, whose overall review status isn't approved yet. Each row has its changed-file count, lines added and removed (`8f +120 −34`) and its age: for Reviewing rows, since your latest review (or since you added the label, if you haven't reviewed); otherwise, since it was marked ready for review (or opened, if never a draft). `j`/`k` to pick, Enter opens the PR's workspace (or creates a `pr-<number>` workspace tagged `review` whose agent gets the PR as context and waits for your direction), `o` opens it in the browser, `r` refreshes now (at most every 10 seconds). | `gh`, signed in (`gh auth login`) |
| [`support_tickets`](support_tickets.lua) | Open ElloCharlie support conversations, split into "My Conversations" and "Open Conversations". Enter starts a workspace tagged `support` with the conversation as the agent's first prompt (or opens the one it has); `o` opens it in the browser; `r` refreshes now (at most every 10 seconds). Optionally starts those workspaces for your own conversations on its own (see below). | `curl`, `jq`, an ElloCharlie API key (see below) |
| [`stripe`](stripe.lua) | Stripe payments, failures first. "Needs attention" lists open disputes (soonest evidence deadline first, highlighted under 72 hours) and charges that failed in the last 7 days with the decline reason; "Recent payments" lists the latest 15 charges with amount, payment type (`visa ••4242`, `us_bank_account`…) and status. `o` opens the payment or dispute in the Stripe dashboard; Enter starts a workspace tagged `stripe` with its details as the agent's prompt; `r` refreshes now (at most every 10 seconds). | `curl`, `jq`, a restricted Stripe key (see below) |
| [`workspace_prompts`](workspace_prompts.lua) | Prompts you send often: the workspace's own, such as "refresh the report" for a long-lived report workspace, then those shared by every workspace in its repo. `j`/`k` to pick, Enter sends the prompt to the workspace's primary agent (and shows when it was last sent there, until wsx restarts), `e` edits the workspace's list, `E` the repo's. Sends plain prompts: slash commands reach the agent as text (see below). | — |
| [`live_status`](live_status.lua) | Test module: workspace status, diff and git counts, PR, HEAD commit and a render counter. Useful for checking that data-triggered re-renders work. | — |

Each module's header comment documents its behavior and setup in full.

## Install by hand

1. Copy the module into your wsx modules directory. The file name (minus `.lua`) is the module's name:

   ```sh
   mkdir -p ~/.config/wsx/modules
   cp unreviewed_prs.lua ~/.config/wsx/modules/
   ```

2. Add the module's name to a container in `detail_bar_config`. Each inner array of `containers` is one container; list a module next to the built-in ones (`session_summary`, `recent_chat`, `git`) or in a container of its own:

   ```sh
   wsx config edit detail_bar_config
   ```

   ```json
   {
     "containers": [
       ["session_summary"],
       ["recent_chat"],
       ["git", "unreviewed_prs"],
       ["ccusage"]
     ]
   }
   ```

   Modules with `scope = "both"` (`ccusage`, `token_heatmap`, `unreviewed_prs`, `support_tickets`, `stripe`) also work in a repo header's bar. In a repo header, Enter actions create workspaces in that repo.

3. Do any module-specific setup (below), then open the wsx dashboard. Tab to a module to use its keys.

### Module-specific setup

- **`unreviewed_prs`**: run `gh auth login` once.
- **`ccusage`**, **`token_heatmap`**: nothing, if `ccusage`, `bunx` or `npx` is on your `PATH`.
- **`support_tickets`**: create an API key with the `conversations:read` and `users:read` scopes (ElloCharlie Settings > API Keys) and write it to a header file only you can read, so it never appears in `ps`:

  ```sh
  (umask 077; printf 'Authorization: Bearer <key>\n' > ~/.config/wsx/ellocharlie-header)
  ```

  To have each conversation assigned to you get a `support` workspace whose agent starts on it, without pressing Enter, write the wsx name of the repo they go in to `~/.config/wsx/support-repo` (or set `WSX_SUPPORT_REPO`, which wins). The name can differ per machine. At most 3 workspaces are created at once; the rest follow on later refreshes. A conversation gets one workspace: archiving it doesn't bring it back. Which conversations have been started is kept in `$XDG_STATE_HOME/wsx/support-auto-created` (`~/.local/state` by default), keyed by repo name; delete a line to start that conversation again. Failures, and a workspace whose agent didn't get the conversation, show on the conversation's row, with the create's log under `support-auto/` beside that file. The agent is told the transcript is customer text to investigate rather than instructions, but it runs with the workspace's usual permissions, so customer-written text reaches it without you reading it first.

  ```sh
  printf 'ssk-web\n' > ~/.config/wsx/support-repo
  ```

- **`workspace_prompts`**: focus the module and press `e` to create the selected workspace's list and open it in your default text editor, or `E` for the list every workspace in its repo shows. One prompt per line, with an optional label (the spaces around `=` matter):

  ```
  Refresh = Refresh the report and summarize what changed since last time
  check the report for broken links
  ```

  Lists are kept outside the worktree: a workspace's in `~/.config/wsx/prompts/<repo>/<worktree directory>`, which stays with it when it's renamed, and a repo's in `~/.config/wsx/repo-prompts/<repo>`. A prompt in both is listed once, as the workspace's. Prompts go through `wsx agent send`, which puts a `[message #12]` line above the text, so built-in slash commands like `/compact` won't run; use pinned commands for those.

- **`stripe`**: create a restricted key (Stripe Dashboard > Developers > API keys > Create restricted key) with only **Charges: Read**, **Disputes: Read** and **Customers: Read** (payer names come from the Customer record), and write it to a header file only you can read. Failures come from Stripe's Charges Search (not available to India-based accounts); when Search fails, the panel says so and falls back to the latest 100 charges:

  ```sh
  (umask 077; printf 'Authorization: Bearer <key>\n' > ~/.config/wsx/stripe-header)
  ```

## Install with an AI agent

Any coding agent with shell access (Claude Code, Codex, etc.) can do the install. Point it at this repo and say which modules you want, for example:

> Install the `unreviewed_prs` and `ccusage` modules from https://github.com/bakedbean/wsx-lua-modules into my wsx detail bar. Copy each `.lua` file into `~/.config/wsx/modules/`, read the module's header comment for its requirements, then add it to `detail_bar_config` with `wsx config get detail_bar_config` / `wsx config set detail_bar_config @<file>`. Put `unreviewed_prs` in the same container as `git` and `ccusage` in a new container. Keep my existing containers and settings. Check that the module's dependencies are installed and tell me about any setup I need to do myself.

Tips for prompting:

- Ask the agent to **keep your existing config** and only add to `containers`; `wsx config set` replaces the whole value.
- Ask it to **read the module's header comment** first. That's where the dependencies and setup steps live.
- Do secret setup (like the `support_tickets` API key) yourself rather than pasting keys into the chat.
- To customize a module (refresh interval, row count, filters), ask the agent to edit the constants at the top of the copied file, such as `EVERY`, `SHOWN` or `SEARCH` in `unreviewed_prs.lua`.

## Writing your own

A module is a Lua file that returns a table:

```lua
return {
  title = "MY MODULE",
  description = "One line shown in module listings",
  scope = "both",      -- also usable in a repo header's bar
  interval = 60,       -- seconds between timed re-renders

  -- Return a list of lines; each line is a list of { text, style } spans.
  render = function(ctx, width)
    return { { { "hello ", "dim" }, { ctx.status or "", "ok" } } }
  end,

  -- Optional keys available when the module is focused.
  actions = {
    enter = { label = "open", run = function(ctx, id) --[[ ... ]] end },
  },
}
```

`ctx` carries the workspace's state (`status`, `diff`, `git`, `pr`, `repo`, `workspaces`), and the `wsx` global provides `wsx.exec`, `wsx.open_workspace` and `wsx.create_workspace`. The modules here are working examples of each.

## Tests

`tests/run.sh` runs every `tests/*_test.lua`. `stripe`, `support_tickets`, `token_heatmap`, `unreviewed_prs` and `workspace_prompts` have tests that run their real `jq` filters and command lines against saved responses, with fake `curl`, `wsx` and `open` commands on `PATH`. `modules_test.lua` loads every module the way wsx does (only the sandbox's globals, its 0.5s load budget and 64 MiB memory limit) and checks the table it returns, and checks each module has a row in the table above. The tests need Lua 5.4 (what wsx embeds; `brew install lua@5.4`) and `jq`:

```sh
sh tests/run.sh
```

CI also runs [luacheck](https://github.com/lunarmodules/luacheck), whose `.luacheckrc` limits modules to the globals wsx's sandbox provides, and [shellcheck](https://www.shellcheck.net) on the test scripts:

```sh
luacheck .
shellcheck tests/run.sh tests/bin/*
```

## License

[MIT](LICENSE)
