-- The repo's open pull requests that nobody has reviewed yet, via `gh`:
-- number, title, author, changed-file count, lines added and removed and
-- how long each has waited since it was marked ready for review (or opened,
-- if it never was a draft), longest first.
-- Above them, under "Reviewing", the PRs you've reviewed or labelled "under
-- review" yourself that nobody has approved yet, aged from your latest
-- review, or from the label without one; the section is left out when there
-- are none. Drafts are left out of both sections and your own PRs
-- out of Reviewing. PRs labelled "under review" are left out of Unreviewed
-- (edit SKIP_LABELS below to change the labels).
-- Tab to the module, pick one with j/k, and press Enter to open the PR's workspace: the one whose branch the PR is from, or
-- the `pr-<number>` one an earlier Enter created. With neither, Enter creates
-- `pr-<number>`, tagged "review", whose agent gets the PR's description and
-- changed files as context and waits for your direction rather than starting
-- a review. `o` opens the PR in the browser. `r` fetches the list again now
-- rather than waiting out the minute between fetches (at most every 10
-- seconds).
-- Matching is a heuristic: a workspace counts once wsx has seen its PR, and
-- any `pr-<number>` workspace counts whatever its branch.
--
-- Copy to ~/.config/wsx/modules/unreviewed_prs.lua and add "unreviewed_prs"
-- to a container, in a workspace's bar or a repo header's bar. Needs `gh`,
-- signed in (`gh auth login`).

local EVERY = 60 -- seconds between fetches
local SOONEST = 10 -- seconds after a fetch before `r` fetches again
local SHOWN = 50 -- pull requests listed in each section
local AUTHOR = 16 -- widest the author column gets

-- `review:none` only means no approval or change request: a comment-only
-- review still matches, so ROWS drops PRs that a person other than the
-- author has reviewed. Filtering after the search means 100 PRs that all
-- had comment-only reviews would hide any unreviewed PR behind them.
local SEARCH = "review:none draft:false sort:created-asc"
-- Unreviewed leaves out PRs with any of these labels (case doesn't matter):
-- some reviewers mark a PR before leaving a review. Reviewing keeps them,
-- and adds the ones where you put the label on.
local SKIP_LABELS = { "under review" }
local QUOTED = {}
for i, label in ipairs(SKIP_LABELS) do
  SEARCH = SEARCH .. ' -label:"' .. label .. '"'
  QUOTED[i] = '"' .. label .. '"'
end
local FETCHED = 100 -- search results asked for, before ROWS drops reviewed ones
-- PRs you've reviewed; ROWS drops those whose overall review status is approved.
local MINE = "reviewed-by:@me -author:@me draft:false sort:updated-desc"
-- PRs with any of SKIP_LABELS; search can't say who added a label, so ROWS
-- keeps only the ones you labelled.
local LABELLED = "-author:@me draft:false sort:updated-desc label:" .. table.concat(QUOTED, ",")

-- `gh pr list` can't say when a draft was marked ready, so search through
-- GraphQL and take the last ReadyForReviewEvent. gh fills in `{owner}` and
-- `{repo}` from the current directory's repo.
local QUERY = [[
query($q: String!, $mine: String!, $labelled: String!, $n: Int!) {
  viewer { login }
  search(query: $q, type: ISSUE, first: $n) { nodes { ...pr } }
  reviewing: search(query: $mine, type: ISSUE, first: $n) { nodes { ...pr } }
  labelled: search(query: $labelled, type: ISSUE, first: $n) { nodes { ...pr ...labels } }
}
fragment pr on PullRequest {
  number title createdAt changedFiles additions deletions reviewDecision
  author { login }
  latestReviews(first: 100) { nodes { state submittedAt author { login __typename } } }
  timelineItems(itemTypes: [READY_FOR_REVIEW_EVENT], last: 1) {
    nodes { ... on ReadyForReviewEvent { createdAt } }
  }
}
fragment labels on PullRequest {
  labels(first: 100) { nodes { name } }
  labelEvents: timelineItems(itemTypes: [LABELED_EVENT], last: 100) {
    nodes { ... on LabeledEvent { createdAt actor { login } label { name } } }
  }
}
]]
-- The age counts from the last time the PR was marked ready, or from when it
-- was opened if it was never a draft. Reviews by bots, or by the author
-- replying in a review thread, don't count.
-- Each row starts with its section: "reviewing" rows age from your latest
-- review, or from when you added the label. Whoever added a label last is
-- the one reviewing. `latestReviews` holds one review per person, so 100 assumes no
-- PR has more than 100 reviewers.
-- Pending reviews don't count; a deleted reviewer (null author) does.
local ROWS = "([" .. table.concat(QUOTED, ",") .. "] | map(ascii_downcase)) as $skip |" .. [[

  def row($kind):
    [$kind, .number, (.title | gsub("[\t\n\r]+"; " ")),
     ((.author.login // "ghost") | ltrimstr("app/")),
     ((now - (.ready | fromdateiso8601)) | floor), .changedFiles,
     .additions, .deletions];
  # When $me added a skipped label that's still on, if nobody re-added it since.
  def marked($me):
    [.labels.nodes[].name | ascii_downcase] as $on
    | [.labelEvents.nodes[] | .name = (.label.name | ascii_downcase)
        | select(.name | IN($skip[])) | select(.name | IN($on[]))]
    | group_by(.name) | map(max_by(.createdAt) | select(.actor.login == $me) | .createdAt)
    | max;
  .data.viewer.login as $me
  | ([(.data.labelled.nodes // [])[] | select(.number) | .marked = marked($me) | select(.marked)]
      + (.data.reviewing.nodes // [])
      | map(select(.number and .reviewDecision != "APPROVED"))
      | unique_by(.number)
      | map((.marked // .createdAt) as $created
          | .ready = ([.latestReviews.nodes[]
              | select(.author.login == $me and .submittedAt) | .submittedAt]
              | max // $created))
      | sort_by(.ready) | .[] | row("reviewing")),
    (.data.search.nodes
      | map(select(.number)
          | select(.author.login as $author
              | all(.latestReviews.nodes[] | select(.state != "PENDING");
                  (.author.__typename // "User") != "User"
                    or ($author != null and .author.login == $author)))
          | .ready = (.timelineItems.nodes[0].createdAt // .createdAt))
      | sort_by(.ready) | .[] | row("unreviewed"))
  | @tsv
]]

-- Tells the agent to wait so you can steer it: wording like "Review this PR"
-- would set off a review skill before you've said anything.
local HOLD = "Don't start reviewing or run any review skill yet. Read this, "
  .. "reply with one line saying you have the context, and wait for my instructions."

-- The new workspace's prompt: the PR's details, description and files.
local PROMPT = [[
  "Context for GitHub pull request #\(.number): \(.title)\n\n"
  + "Author: \(.author.login | ltrimstr("app/"))\n"
  + "Branch: \(.headRefName) → \(.baseRefName)\n"
  + "URL: \(.url)\n"
  + "Size: +\(.additions) −\(.deletions) in \(.files | length) files\n\n"
  + (if (.body // "") != "" then "Description:\n\n\(.body[:4000])\n\n" else "" end)
  + "Changed files:\n"
  + ([.files[:100][] | "  \(.path) (+\(.additions) −\(.deletions))"] | join("\n"))
  + "\n\nCheck it out with `gh pr checkout \(.number)`; `gh pr diff \(.number)` shows the diff."
]]

-- Repo path -> { at, fetched, prs, reviewing, err }: `at` is the last attempt,
-- `fetched` when `prs` and `reviewing` (and their ages) came in. Keyed by repo so the module can sit in
-- several repos' bars without showing one repo's PRs in another's.
local cache = {}

-- The id `render` gives its first line when no row has one (an error or an
-- empty list): wsx only runs a key with a row selected, so without it `r`
-- couldn't refresh.
local REFRESH = "refresh"

local function selectable(lines)
  for _, l in ipairs(lines) do
    if type(l) == "table" and l.id then return lines end
  end
  if type(lines[1]) == "string" then lines[1] = { { lines[1] } } end
  if lines[1] then lines[1].id = REFRESH end
  return lines
end

local function slug(num) return "pr-" .. num end

-- The workspace that has PR `num`: the one whose branch it's from, else the
-- one Enter created for it.
local function workspace_for(ctx, num)
  local named
  for _, w in ipairs(ctx.workspaces or {}) do
    if w.pr and tostring(w.pr.number) == num then return w.name end
    if w.name == slug(num) then named = w.name end
  end
  return named
end

local function fetch()
  local ok, r = pcall(wsx.exec, {
    "gh", "api", "graphql",
    "-F", "q=repo:{owner}/{repo} is:pr is:open " .. SEARCH,
    "-F", "mine=repo:{owner}/{repo} is:pr is:open " .. MINE,
    "-F", "labelled=repo:{owner}/{repo} is:pr is:open " .. LABELLED,
    "-F", "n=" .. FETCHED,
    "-f", "query=" .. QUERY,
    "--jq", ROWS,
  }, { timeout = 20 })
  if not ok then return nil, "couldn't run gh (is it installed?)" end
  if r.timed_out then return nil, "gh didn't answer in time" end
  if r.code ~= 0 then return nil, (r.stderr:match("[^\n]+") or "gh failed") end
  local prs, reviewing = {}, {}
  for line in r.stdout:gmatch("[^\n]+") do
    local kind, num, title, author, age, files, adds, dels = line:match(
      "^(%a+)\t(%d+)\t([^\t]*)\t([^\t]*)\t(%-?%d+)\t(%d+)\t(%d+)\t(%d+)$")
    local list = kind == "reviewing" and reviewing or prs
    if num and #list < SHOWN then
      list[#list + 1] = {
        num = num, title = title, author = author, age = tonumber(age), files = files,
        adds = adds, dels = dels,
      }
    end
  end
  return prs, nil, reviewing
end

local function len(text) return utf8.len(text) or #text end

-- Pads `text` with spaces to `n` columns, on the left when `right`.
local function pad(text, n, right)
  local gap = string.rep(" ", math.max(n - len(text), 0))
  return right and gap .. text or text .. gap
end

local function fit(text, room)
  if room < 1 then return "" end
  if len(text) <= room then return text end
  if room == 1 then return "…" end
  return text:sub(1, (utf8.offset(text, room) or room) - 1) .. "…"
end

-- A compact age: "45s", "12m", "3h", "9d", "5w".
local function ago(secs)
  secs = math.max(0, secs)
  if secs < 60 then return secs .. "s" end
  if secs < 3600 then return secs // 60 .. "m" end
  if secs < 86400 then return secs // 3600 .. "h" end
  if secs < 86400 * 28 then return secs // 86400 .. "d" end
  return secs // (86400 * 7) .. "w"
end

-- Ready over a day ago reads as waiting, over a week as overdue.
local function age_style(secs)
  if secs >= 86400 * 7 then return "err" end
  if secs >= 86400 then return "warn" end
  return "dim"
end

return {
  title = "UNREVIEWED PRS",
  description = "Open pull requests you're reviewing or nobody has reviewed; Enter opens or starts a workspace",
  scope = "both",
  interval = EVERY,

  render = function(ctx, width)
    local key = ctx.repo and ctx.repo.path or ""
    local c = cache[key]
    if not c or os.time() - c.at >= EVERY then
      local now = os.time()
      local prs, err, reviewing = fetch()
      -- On a failed fetch, keep showing the last list under the error.
      c = {
        at = now,
        fetched = prs and now or (c and c.fetched) or now,
        prs = prs or (c and c.prs) or {},
        reviewing = reviewing or (c and c.reviewing) or {},
        err = err,
      }
      cache[key] = c
    end

    local lines = {}
    if c.err then lines[#lines + 1] = { { fit(c.err, width), "err" } } end
    -- Ages count from the fetch, so add the time since then.
    local since = os.time() - c.fetched
    -- Lay rows out as a table: every column is as wide as its widest cell,
    -- and the title takes what's left.
    -- Both sections share the column widths so they line up.
    local w = { num = 0, who = 0, files = 0, adds = 0, dels = 0, when = 0 }
    local function rows_of(prs)
      local rows = {}
      for _, pr in ipairs(prs) do
        local age = pr.age + since
        local r = {
          pr = pr, age = age, num = "#" .. pr.num, who = fit(pr.author, AUTHOR),
          files = pr.files .. "f", adds = "+" .. pr.adds, dels = "−" .. pr.dels,
          when = ago(age),
        }
        for k in pairs(w) do w[k] = math.max(w[k], len(r[k])) end
        rows[#rows + 1] = r
      end
      return rows
    end
    local mine, rows = rows_of(c.reviewing), rows_of(c.prs)
    -- { column, style, right-aligned }; the age's style varies by row.
    local cols = {
      { "who", "path" }, { "files", "dim", true }, { "adds", "ok", true },
      { "dels", "err", true }, { "when", nil, true },
    }
    local function room()
      local r = width - w.num - 1
      for _, col in ipairs(cols) do r = r - 2 - w[col[1]] end
      return r
    end
    -- Too narrow for every column: drop the author, then the line diff,
    -- before squeezing the title.
    if room() < 8 then table.remove(cols, 1) end
    if room() < 8 and cols[1][1] == "files" then
      table.remove(cols, 3)
      table.remove(cols, 2)
    end
    local left = math.max(room(), 0)
    local function add(list)
      for _, r in ipairs(list) do
        local line = { id = r.pr.num, { pad(r.num, w.num) .. " ", "code" },
          pad(fit(r.pr.title, left), left) }
        for _, col in ipairs(cols) do
          local k = col[1]
          line[#line + 1] = { "  " .. pad(r[k], w[k], col[3]), col[2] or age_style(r.age) }
        end
        lines[#lines + 1] = line
      end
    end
    if #mine > 0 then
      lines[#lines + 1] = { { fit("Reviewing (" .. #mine .. ")", width), "header" } }
      add(mine)
      lines[#lines + 1] = ""
      lines[#lines + 1] = { { fit("Unreviewed (" .. #rows .. ")", width), "header" } }
    end
    add(rows)
    if #c.prs == 0 and not c.err then
      lines[#lines + 1] = { { fit("no unreviewed pull requests", width), "ok" } }
    end
    return selectable(lines)
  end,

  actions = {
    enter = {
      label = "workspace",
      run = function(ctx, id)
        if id == REFRESH then error("nothing to open here; r refreshes") end
        local existing = workspace_for(ctx, id)
        if existing then
          wsx.open_workspace({ name = existing })
          return
        end
        local r = wsx.exec({ "gh", "pr", "view", id, "--json",
          "number,title,author,url,body,headRefName,baseRefName,files,additions,deletions",
          "--jq", PROMPT }, { timeout = 20 })
        local prompt = r.code == 0 and not r.timed_out and r.stdout or nil
        if not prompt or prompt == "" then
          -- Fall back to what the list knows.
          local pr
          local c = cache[ctx.repo and ctx.repo.path or ""]
          for _, list in ipairs({ c and c.prs or {}, c and c.reviewing or {} }) do
            for _, p in ipairs(list) do
              if p.num == id then pr = p end
            end
          end
          prompt = "Context for GitHub pull request #" .. id
            .. (pr and (": " .. pr.title .. " (by " .. pr.author .. ")") or "")
            .. ".\n\n(Its details couldn't be fetched: "
            .. (r.stderr:match("[^\n]+") or "gh failed")
            .. ". `gh pr view " .. id .. "` and `gh pr diff " .. id .. "` show them.)"
        end
        prompt = HOLD .. "\n\n" .. prompt
        wsx.create_workspace({ name = slug(id), tags = { "review" }, prompt = prompt })
      end,
    },
    o = {
      label = "open",
      run = function(ctx, id)
        if id == REFRESH then error("nothing to open here; r refreshes") end
        local r = wsx.exec({ "gh", "pr", "view", id, "--web" }, { timeout = 15 })
        if r.code ~= 0 or r.timed_out then
          error(r.stderr:match("[^\n]+") or "gh couldn't open #" .. id)
        end
      end,
    },
    -- Stale now, so the render that follows fetches; the list stays if
    -- that fails. Not within SOONEST of the last fetch, so holding `r`
    -- can't run through gh's rate limit.
    r = {
      label = "refresh",
      run = function(ctx)
        local c = cache[ctx.repo and ctx.repo.path or ""]
        if not c then return end
        local since = os.time() - c.at
        if since < SOONEST then error("fetched " .. since .. "s ago; try again in a few seconds") end
        c.at = 0
      end,
    },
  },
}
