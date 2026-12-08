local H = dofile("tests/harness.lua")
local test, find = H.test, H.find

-- `gh` is stubbed here rather than on PATH: each test sets what it answers.
-- With `gh.json`, the module's own `--jq` filter runs on that response.
local real_exec = wsx.exec
local gh = { calls = 0 }
wsx.exec = function(argv)
  gh.calls = gh.calls + 1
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

-- GitHub's `review:none` still returns PRs whose only reviews are comments.
test("comment_reviews_from_others_drop_the_pr", function()
  local function pr(num, author, reviewers)
    local reviews = {}
    for _, r in ipairs(reviewers) do
      reviews[#reviews + 1] = ('{"author":{"login":"%s","__typename":"%s"}}'):format(r[1], r[2])
    end
    return ('{"number":%d,"title":"PR %d","createdAt":"2026-12-0%dT00:00:00Z",'
      .. '"changedFiles":1,"additions":1,"deletions":0,"author":{"login":"%s"},'
      .. '"reviews":{"nodes":[%s]},"timelineItems":{"nodes":[]}}')
      :format(num, num, num, author, table.concat(reviews, ","))
  end
  local json = '{"data":{"search":{"nodes":[' .. table.concat({
    pr(1, "ann", {}),
    pr(2, "ann", { { "bob", "User" } }),
    pr(3, "ann", { { "ann", "User" } }),
    pr(4, "ann", { { "copilot-pull-request-reviewer", "Bot" } }),
    "{}",
  }, ",") .. ']}}}'
  local lines = setup(nil, json).render(A, 80)
  local got = table.concat(ids(lines), ",")
  assert(got == "1,3,4", got)
end)

H.done()
