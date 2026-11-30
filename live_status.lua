-- Test module for the Lua detail bar host (workspacex PR #499).
--
-- `interval` is a minute on purpose: if the "rendered" time and render
-- count jump within about a second of the workspace's status, diff or
-- git counts changing, the data-triggered re-render is working. If they
-- only move once a minute, it isn't.

local renders = 0 -- top-level state survives between renders

local status_style = {
  question = "question bold",
  stalled = "stalled bold",
  waiting = "waiting",
  thinking = "thinking",
  complete = "complete",
  idle = "idle",
}

return {
  title = "LIVE STATUS",
  description = "Test module: status, git state and when it last rendered",
  interval = 60,

  render = function(ctx, width)
    renders = renders + 1
    local lines = {}

    lines[#lines + 1] = {
      { "status  ", "dim" },
      { ctx.status, status_style[ctx.status] or "" },
    }

    if ctx.diff then
      lines[#lines + 1] = {
        { "diff    ", "dim" },
        { "+" .. ctx.diff.added, "ok" },
        " ",
        { "-" .. ctx.diff.removed, "err" },
      }
    end

    if ctx.git then
      local g = ctx.git
      lines[#lines + 1] = {
        { "tree    ", "dim" },
        g.modified .. " mod  " .. g.untracked .. " untr  ",
        { "⇡" .. g.ahead, g.ahead > 0 and "warn" or "dim" },
      }
    end

    if ctx.pr and ctx.pr.number then
      lines[#lines + 1] = {
        { "pr      ", "dim" },
        { "#" .. ctx.pr.number .. " " .. (ctx.pr.state or ""), "merged" },
      }
    end

    -- Proves wsx.exec works and runs in the worktree.
    local head = wsx.exec({ "git", "log", "-1", "--format=%h %s" })
    if head.code == 0 then
      local text = head.stdout:gsub("\n", "")
      if #text > width - 8 then text = text:sub(1, math.max(width - 9, 1)) .. "…" end
      lines[#lines + 1] = { { "head    ", "dim" }, { text, "path" } }
    end

    lines[#lines + 1] = {
      { "render  ", "dim" },
      { "#" .. renders .. " at " .. os.date("%H:%M:%S"), "header" },
    }
    return lines
  end,
}
