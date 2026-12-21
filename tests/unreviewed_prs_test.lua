local H = dofile("tests/harness.lua")
local test, find = H.test, H.find

-- `gh` is stubbed here rather than on PATH: each test sets what it answers.
-- With `gh.json`, the module's own `--jq` filter runs on that response.
local real_exec = wsx.exec
local gh = { calls = 0 }
wsx.exec = function(argv)
  gh.calls = gh.calls + 1
  gh.argv = argv
  if gh.fail then return { code = 1, stdout = "", stderr = gh.fail, timed_out = false } end
  if gh.json then
    local filter
    for i, a in ipairs(argv) do if a == "--jq" then filter = argv[i + 1] end end
    local path = os.tmpname()
    local f = io.open(path, "w"); f:write(gh.json); f:close()
    local r = real_exec({ "sh", "-c", 'jq -r "$1" <"$2"', "sh", filter, path })
    os.remove(path)
    return r
  end
  return { code = 0, stdout = gh.out or "", stderr = "", timed_out = false }
end

local function setup(out, json)
  H.reset()
  gh.calls, gh.fail, gh.out, gh.json = 0, nil, out, json
  return H.load("unreviewed_prs.lua")
end

local function ids(lines)
  local out = {}
  for _, l in ipairs(lines) do
    if type(l) == "table" and l.id then out[#out + 1] = l.id end
  end
  return out
end

local A, B = { repo = { path = "/a" } }, { repo = { path = "/b" } }

test("empty_list_is_selectable_for_r", function()
  local mod = setup("")
  local lines = mod.render(A, 80)
  assert(find(lines, "no unreviewed pull requests"))
  local got = ids(lines)
  assert(#got == 1 and got[1] == "refresh", table.concat(got, ","))
  local ok, e = pcall(mod.actions.enter.run, A, "refresh")
  assert(not ok and tostring(e):find("r refreshes", 1, true), tostring(e))
  ok, e = pcall(mod.actions.o.run, A, "refresh")
  assert(not ok and tostring(e):find("r refreshes", 1, true), tostring(e))
end)

test("r_refetches_before_the_interval", function()
  local mod = setup("")
  mod.render(A, 80)
  H.now = H.now + 10
  mod.render(A, 80)
  assert(gh.calls == 1, "fetched before the interval")
  mod.actions.r.run(A, "refresh")
  mod.render(A, 80)
  assert(gh.calls == 2, "r didn't refetch")
end)

test("r_too_soon_after_a_fetch_says_so", function()
  local mod = setup("")
  mod.render(A, 80)
  H.now = H.now + 3
  local ok, e = pcall(mod.actions.r.run, A, "refresh")
  assert(not ok and tostring(e):find("3s ago", 1, true), tostring(e))
  mod.render(A, 80)
  assert(gh.calls == 1, "fetched anyway")
end)

test("r_refreshes_only_its_own_repo", function()
  local mod = setup("")
  mod.render(A, 80)
  mod.render(B, 80)
  H.now = H.now + 10
  mod.actions.r.run(A, "refresh")
  mod.render(B, 80)
  assert(gh.calls == 2, "refetched the other repo")
  mod.render(A, 80)
  assert(gh.calls == 3, "didn't refetch this repo")
end)

test("r_recovers_from_an_error", function()
  local mod = setup("")
  gh.fail = "gh: not logged in"
  local lines = mod.render(A, 80)
  assert(find(lines, "not logged in") and lines[1].id == "refresh", "error line isn't selectable")
  gh.fail = nil
  H.now = H.now + 10
  mod.actions.r.run(A, "refresh")
  lines = mod.render(A, 80)
  assert(not find(lines, "not logged in"), "error stayed")
  assert(find(lines, "no unreviewed pull requests"))
end)

test("r_before_any_render_does_nothing", function()
  local mod = setup("")
  mod.actions.r.run(A, "refresh")
  assert(gh.calls == 0)
end)

-- A GraphQL search node; each reviewer is { login, __typename, submittedAt?, state? }.
-- A login of false makes a deleted (null) author.
local function pr(num, author, reviewers, decision)
  local reviews = {}
  for _, r in ipairs(reviewers or {}) do
    local reviewer = r[1] and ('{"login":"%s","__typename":"%s"}'):format(r[1], r[2]) or "null"
    local at = r[3] == false and "null" or ('"' .. (r[3] or "2026-12-01T00:00:00Z") .. '"')
    reviews[#reviews + 1] = ('{"author":%s,"state":"%s","submittedAt":%s}')
      :format(reviewer, r[4] or "COMMENTED", at)
  end
  return ('{"number":%d,"title":"PR %d","createdAt":"2026-12-0%dT00:00:00Z",'
    .. '"changedFiles":1,"additions":1,"deletions":0,"author":%s,'
    .. '"reviewDecision":%s,"latestReviews":{"nodes":[%s]},"timelineItems":{"nodes":[]}}')
    :format(num, num, num, author and ('{"login":"%s"}'):format(author) or "null", decision and ('"' .. decision .. '"') or "null",
      table.concat(reviews, ","))
end

-- `node` with labels on it now and { label, actor, createdAt? } add events, oldest first.
local function labelled(node, on, events)
  local names, adds = {}, {}
  for _, name in ipairs(on) do names[#names + 1] = ('{"name":"%s"}'):format(name) end
  for _, e in ipairs(events) do
    adds[#adds + 1] = ('{"createdAt":"%s","actor":%s,"label":{"name":"%s"}}')
      :format(e[3] or "2026-12-02T00:00:00Z", e[2] and ('{"login":"%s"}'):format(e[2]) or "null", e[1])
  end
  return node:sub(1, -2) .. ',"labels":{"nodes":[' .. table.concat(names, ",")
    .. ']},"labelEvents":{"nodes":[' .. table.concat(adds, ",") .. "]}}"
end

local function response(unreviewed, reviewing, marked)
  return '{"data":{"viewer":{"login":"me"},"search":{"nodes":['
    .. table.concat(unreviewed, ",") .. ']},"reviewing":{"nodes":['
    .. table.concat(reviewing or {}, ",") .. ']},"labelled":{"nodes":['
    .. table.concat(marked or {}, ",") .. ']}}}'
end

-- GitHub's `review:none` still returns PRs whose only reviews are comments.
test("comment_reviews_from_others_drop_the_pr", function()
  local json = response({
    pr(1, "ann"),
    pr(2, "ann", { { "bob", "User" } }),
    pr(3, "ann", { { "ann", "User" } }),
    pr(4, "ann", { { "copilot-pull-request-reviewer", "Bot" } }),
    pr(5, "ann", { { "bob", "User", false, "PENDING" } }),
    pr(6, "ann", { { false } }),
    pr(7, false, { { false } }),
    "{}",
  })
  local lines = setup(nil, json).render(A, 80)
  local got = table.concat(ids(lines), ",")
  assert(got == "1,3,4,5", got)
  assert(not find(lines, "Reviewing"), "empty Reviewing section shown")
end)

test("reviewing_lists_my_unapproved_prs_above", function()
  local json = response({ pr(1, "ann") }, {
    pr(5, "bob", { { "me", "User" } }, "REVIEW_REQUIRED"),
    pr(6, "bob", { { "me", "User" }, { "cat", "User" } }, "APPROVED"),
    pr(7, "bob", { { "me", "User" } }, "CHANGES_REQUESTED"),
  })
  local lines = setup(nil, json).render(A, 80)
  assert(table.concat(ids(lines), ",") == "5,7,1", table.concat(ids(lines), ","))
  local mine = H.section(lines, "Reviewing (2)")
  assert(#mine == 2, "Reviewing has " .. #mine .. " rows")
  assert(find(lines, "Unreviewed (1)"), "no Unreviewed header")
end)

-- e.g. when only a pending review of mine is listed.
test("reviewing_without_my_review_falls_back_to_created", function()
  local json = response({ pr(1, "ann") }, { pr(5, "bob", { { "me", "User", false, "PENDING" } }) })
  local lines = setup(nil, json).render(A, 80)
  assert(not find(lines, "Cannot index"), "jq failed")
  assert(table.concat(ids(lines), ",") == "5,1", table.concat(ids(lines), ","))
end)

test("reviewing_ages_from_my_latest_review", function()
  -- jq ages from the real clock, not H.now.
  local real = os.time(os.date("*t"))
  local function ago(h) return os.date("!%Y-%m-%dT%H:%M:%SZ", real - h * 3600) end
  local json = response({}, {
    pr(5, "bob", { { "me", "User", ago(120) }, { "me", "User", ago(3) }, { "cat", "User", ago(1) } }),
  })
  local lines = setup(nil, json).render(A, 80)
  local row = find(lines, "#5")
  assert(row and H.text(row):find("3h$"), row and H.text(row))
end)

test("reviewing_lists_prs_i_labelled", function()
  local on = { "Under Review" }
  local json = response({}, {}, {
    labelled(pr(1, "ann"), on, { { "Under Review", "me" } }),
    labelled(pr(2, "ann"), on, { { "Under Review", "bob" } }),
    -- Whoever added it last is the one reviewing.
    labelled(pr(3, "ann"), on, { { "Under Review", "me" }, { "Under Review", "bob" } }),
    labelled(pr(4, "ann"), on, { { "Under Review", "bob" }, { "Under Review", "me" } }),
    labelled(pr(5, "ann"), on, { { "Under Review", "bob" }, { "bug", "me" } }),
    labelled(pr(6, "ann"), on, { { "Under Review", false } }),
    labelled(pr(7, "ann", nil, "APPROVED"), on, { { "Under Review", "me" } }),
    labelled(pr(8, "ann"), { "bug" }, { { "Under Review", "me" } }),
    "{}",
  })
  local lines = setup(nil, json).render(A, 80)
  local got = table.concat(ids(lines), ",")
  assert(got == "1,4", got)
  assert(find(lines, "Reviewing (2)"), "no Reviewing header")
end)

test("reviewing_lists_a_pr_i_labelled_and_reviewed_once", function()
  local real = os.time(os.date("*t"))
  local function ago(h) return os.date("!%Y-%m-%dT%H:%M:%SZ", real - h * 3600) end
  local both = pr(5, "bob", { { "me", "User", ago(3) } })
  local json = response({}, { both }, {
    labelled(both, { "under review" }, { { "under review", "me", ago(9) } }),
    labelled(pr(6, "bob"), { "under review" }, { { "under review", "me", ago(5) } }),
  })
  local lines = setup(nil, json).render(A, 80)
  assert(table.concat(ids(lines), ",") == "6,5", table.concat(ids(lines), ","))
  local reviewed, marked = find(lines, "#5"), find(lines, "#6")
  assert(H.text(reviewed):find("3h$"), "not aged from my review: " .. H.text(reviewed))
  assert(H.text(marked):find("5h$"), "not aged from my label: " .. H.text(marked))
end)

local function fields()
  local f = {}
  for i, a in ipairs(gh.argv) do
    if a == "-F" then
      local k, v = gh.argv[i + 1]:match("^(%w+)=(.*)$")
      if k then f[k] = v end
    end
  end
  return f
end

test("only_reviewing_leaves_out_my_prs", function()
  setup("").render(A, 80)
  local f = fields()
  assert(f.mine and f.mine:find(" -author:@me ", 1, true), f.mine)
  assert(f.q and not f.q:find("-author:@me", 1, true), f.q)
end)

-- A reviewer labels a PR "under review" before leaving any review.
test("only_unreviewed_leaves_out_skipped_labels", function()
  setup("").render(A, 80)
  local f = fields()
  assert(f.q and f.q:find(' -label:"under review"', 1, true), f.q)
  assert(f.mine and not f.mine:find("-label:", 1, true), f.mine)
  assert(f.labelled and f.labelled:find(' label:"under review"', 1, true), f.labelled)
  assert(f.labelled:find(" -author:@me ", 1, true), f.labelled)
end)

H.done()
