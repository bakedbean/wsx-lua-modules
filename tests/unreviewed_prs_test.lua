local H = dofile("tests/harness.lua")
local test, find = H.test, H.find

-- `gh` is stubbed here rather than on PATH: each test sets what it answers.
local gh = { calls = 0 }
wsx.exec = function()
  gh.calls = gh.calls + 1
  if gh.fail then return { code = 1, stdout = "", stderr = gh.fail, timed_out = false } end
  return { code = 0, stdout = gh.out or "", stderr = "", timed_out = false }
end

local function setup(out)
  H.reset()
  gh.calls, gh.fail, gh.out = 0, nil, out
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

H.done()
