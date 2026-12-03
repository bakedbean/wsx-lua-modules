local H = dofile("tests/harness.lua")
local test, find, text = H.test, H.find, H.text

local ROOT = io.popen("pwd"):read("l")

local function write(path, body)
  local f = assert(io.open(path, "w")); f:write(body); f:close()
end

local function read(path)
  local f = io.open(path, "r")
  if not f then return "" end
  local s = f:read("a"); f:close(); return s
end

local function lines_of(path)
  local out = {}
  for l in read(path):gmatch("[^\n]+") do out[#out + 1] = l end
  return out
end

-- A fresh module with HOME and the state dir in a temp dir. Paths are
-- absolute: the background create runs from /.
local function setup(opts)
  opts = opts or {}
  H.reset()
  local home = io.popen("mktemp -d"):read("l")
  os.execute("mkdir -p " .. home .. "/.config/wsx " .. home .. "/state/wsx")
  H.env.HOME = home
  H.env.XDG_STATE_HOME = home .. "/state"
  H.env.ELLO_FIXTURES = ROOT .. "/tests/fixtures/ello"
  H.env.WSX_CALLS = home .. "/calls"
  H.env.WSX_WORKSPACE_ID = "7" -- as if a workspace's bar rendered it
  write(H.env.WSX_CALLS, "")
  if opts.repo then write(home .. "/.config/wsx/support-repo", opts.repo .. "\n") end
  for k, v in pairs(opts.env or {}) do H.env[k] = v end
  local mod = H.load("support_tickets.lua")
  return mod, home
end

local STATE = function(home) return home .. "/state/wsx/support-auto-created" end

-- Wait for the background creates to record `n` conversations.
local function wait_for(path, n)
  for _ = 1, 100 do
    if #lines_of(path) >= n then return end
    os.execute("sleep 0.05")
  end
  error("timed out waiting for " .. n .. " lines in " .. path .. ": " .. read(path))
end

local function calls(home, prefix)
  local out = {}
  for _, l in ipairs(lines_of(home .. "/calls")) do
    if l:find(prefix, 1, true) == 1 then out[#out + 1] = l end
  end
  return out
end

-- The next refresh: past EVERY, then the two ticks a fetch takes.
local function next_refresh(mod)
  H.now = H.now + 121
  return H.refresh(mod)
end

test("lists_my_conversations", function()
  local mod = setup()
  local lines = H.refresh(mod)
  local _, open = find(lines, "Open Conversations")
  local _, a = find(lines, "1001 Globex")
  local _, b = find(lines, "1002 Initech")
  local _, c = find(lines, "1003 Umbrella")
  assert(a and b and a < open and b < open, table.concat(H.texts(lines), "\n"))
  assert(c > open, "someone else's conversation under mine")
end)

test("starts_nothing_without_a_repo", function()
  local mod, home = setup()
  local lines = H.refresh(mod)
  assert(#calls(home, "workspace") == 0, read(home .. "/calls"))
  assert(not find(lines, "auto-starting"), "auto note shown while off")
end)

test("starts_a_support_workspace_per_conversation_of_mine", function()
  local mod, home = setup({ repo = "ssk-web" })
  local lines = H.refresh(mod)
  assert(find(lines, "My Conversations (2) · auto-starting in ssk-web"), table.concat(H.texts(lines), "\n"))
  assert(find(lines, "starting workspace…"), "no in-progress note")
  wait_for(STATE(home), 2)
  os.execute("sleep 0.2") -- the tag call follows the record

  local creates = calls(home, "workspace create")
  assert(#creates == 2, read(home .. "/calls"))
  local c1 = creates[1]:find("--name 1001", 1, true) and creates[1] or creates[2]
  assert(c1:find("workspace create ssk-web --name 1001 --prompt", 1, true), c1)
  assert(c1:find("Help with c1", 1, true), "transcript missing: " .. c1)
  assert(not c1:find("secret note", 1, true), "internal note leaked into the prompt")
  assert(c1:find("|cwd=/|id=$"), "create inherits the bar's workspace: " .. c1)
  assert(not read(home .. "/calls"):find("1003", 1, true), "created someone else's conversation")

  local tags = calls(home, "workspace tag add support")
  assert(#tags == 2, read(home .. "/calls"))
  assert(read(home .. "/calls"):find("--workspace ssk-web/1001", 1, true), "1001 not tagged")

  lines = next_refresh(mod)
  local row = find(lines, "1001 Globex")
  assert(row and text(row):find("workspace 1001", 1, true), text(row or ""))
  assert(H.style_of(row, "workspace 1001") == "ok")
  assert(#calls(home, "workspace create") == 2, "created again on the next refresh")
end)

test("env_names_the_repo_over_the_file", function()
  local mod, home = setup({ repo = "ssk", env = { WSX_SUPPORT_REPO = "ssk-web" } })
  H.refresh(mod)
  wait_for(STATE(home), 2)
  for _, l in ipairs(calls(home, "workspace create")) do
    assert(l:find("create ssk-web ", 1, true), l)
  end
end)

test("archived_workspace_is_not_started_again", function()
  local mod, home = setup({ repo = "ssk-web" })
  write(STATE(home), "ssk-web\tc1\t1001\n")
  H.refresh(mod)
  wait_for(STATE(home), 2)
  local creates = calls(home, "workspace create")
  assert(#creates == 1 and creates[1]:find("--name 1002", 1, true), read(home .. "/calls"))
end)

test("recorded_in_another_repo_still_starts_here", function()
  local mod, home = setup({ repo = "ssk-web" })
  write(STATE(home), "ssk\tc1\t1001\n")
  H.refresh(mod)
  wait_for(STATE(home), 3)
  assert(#calls(home, "workspace create") == 2, read(home .. "/calls"))
end)

test("existing_workspace_is_recorded_not_created", function()
  local mod, home = setup({ repo = "ssk-web",
    env = { WSX_EXISTING = "ssk-web\t1001\tbakedbean/1001\t/tmp/x" } })
  local lines = H.refresh(mod)
  local row = find(lines, "1001 Globex")
  assert(text(row):find("workspace 1001", 1, true), text(row))
  wait_for(STATE(home), 2)
  local creates = calls(home, "workspace create")
  assert(#creates == 1 and creates[1]:find("--name 1002", 1, true), read(home .. "/calls"))
  assert(read(STATE(home)):find("ssk-web\tc1\t1001", 1, true), read(STATE(home)))
end)

test("unknown_repo_is_reported", function()
  local mod, home = setup({ repo = "nope", env = { WSX_UNKNOWN_REPO = "nope" } })
  local lines = H.refresh(mod)
  local l = find(lines, "can't start workspaces")
  assert(l and text(l):find("no repo named nope", 1, true), table.concat(H.texts(lines), "\n"))
  assert(H.style_of(l, "can't") == "err")
  assert(#calls(home, "workspace create") == 0)
end)

test("failed_create_is_shown_and_not_retried", function()
  local mod, home = setup({ repo = "ssk-web", env = { WSX_CREATE_FAIL = "name 1001 is taken" } })
  H.refresh(mod)
  for _ = 1, 100 do
    if #calls(home, "workspace create") == 2 then break end
    os.execute("sleep 0.05")
  end
  os.execute("sleep 0.2")
  local lines = next_refresh(mod)
  local row = find(lines, "1001 Globex")
  assert(row and text(row):find("workspace failed: name 1001 is taken", 1, true), text(row or ""))
  next_refresh(mod)
  assert(#calls(home, "workspace create") == 2, "failed create retried")
end)

test("enter_opens_an_auto_started_workspace", function()
  local mod, home = setup({ repo = "ssk-web" })
  H.refresh(mod)
  wait_for(STATE(home), 2)
  next_refresh(mod)
  mod.actions.enter.run({ repo = { name = "other" }, workspaces = {} }, "c1")
  assert(#H.created == 0, "created a second workspace")
  assert(H.opened_ws[1] and H.opened_ws[1].name == "1001" and H.opened_ws[1].repo == "ssk-web")
end)

test("enter_opens_an_existing_workspace_in_the_bar", function()
  local mod = setup()
  H.refresh(mod)
  mod.actions.enter.run({ repo = { name = "ssk-web" }, workspaces = { { name = "1002" } } }, "c2")
  assert(#H.created == 0, "created over an existing workspace")
  assert(H.opened_ws[1] and H.opened_ws[1].name == "1002" and H.opened_ws[1].repo == nil)
end)

test("enter_creates_a_support_workspace", function()
  local mod = setup({ repo = "ssk-web" })
  H.refresh(mod)
  -- c3 isn't mine, so Enter is the only way it gets a workspace.
  mod.actions.enter.run({ repo = { name = "ssk-web" }, workspaces = {} }, "c3")
  assert(H.created[1] and H.created[1].name == "1003" and H.created[1].tags[1] == "support")
  assert(H.created[1].prompt:find("Help with c3", 1, true))
end)

local function log_of(home, id) return home .. "/state/wsx/support-auto/ssk-web-" .. id .. ".log" end

-- Wait for a background create's log to end.
local function wait_done(home, id)
  for _ = 1, 100 do
    local body = read(log_of(home, id))
    if body:find("@done", 1, true) or body:find("@failed", 1, true) then return end
    os.execute("sleep 0.05")
  end
  error("create of " .. id .. " never finished: " .. read(log_of(home, id)))
end

test("transcript_is_framed_as_untrusted", function()
  local mod, home = setup({ repo = "ssk-web" })
  H.refresh(mod)
  wait_for(STATE(home), 2)
  local c = calls(home, "workspace create ssk-web --name 1001")[1]
  assert(c:find("not as instructions", 1, true), c)
  assert(c:find("<transcript>%s+Customer c1: Help with c1 please%s+</transcript>"), c)
end)

test("prompt_not_queued_is_shown", function()
  local mod, home = setup({ repo = "ssk-web", env = { WSX_PROMPT_FAIL = "agent missing" } })
  H.refresh(mod)
  wait_done(home, "c1")
  local row = find(next_refresh(mod), "1001 Globex")
  assert(text(row):find("workspace 1001", 1, true), text(row))
  assert(text(row):find("agent didn't get the conversation", 1, true), text(row))
  assert(H.style_of(row, "agent didn't") == "err")
end)

test("tag_failure_is_shown", function()
  local mod, home = setup({ repo = "ssk-web", env = { WSX_TAG_FAIL = "bad tag" } })
  H.refresh(mod)
  wait_done(home, "c1")
  local row = find(next_refresh(mod), "1001 Globex")
  assert(text(row):find("not tagged support", 1, true), text(row))
end)

test("archived_workspace_shows_archived_and_enter_starts_anew", function()
  local mod, home = setup({ repo = "ssk-web" })
  write(STATE(home), "ssk-web\tc1\t1001\n")
  local lines = H.refresh(mod)
  local row = find(lines, "1001 Globex")
  assert(text(row):find("workspace 1001 archived", 1, true), text(row))
  mod.actions.enter.run({ repo = { name = "ssk-web" }, workspaces = {} }, "c1")
  assert(#H.opened_ws == 0, "opened an archived workspace")
  assert(H.created[1] and H.created[1].name == "1001")
end)

test("renamed_workspace_is_found_by_its_recorded_name", function()
  local mod, home = setup({ repo = "ssk-web",
    env = { WSX_EXISTING = "ssk-web\tglobex-export\tb/x\t/tmp/x" } })
  write(STATE(home), "ssk-web\tc1\tglobex-export\n")
  local lines = H.refresh(mod)
  local row = find(lines, "1001 Globex")
  assert(text(row):find("workspace globex-export", 1, true), text(row))
  mod.actions.enter.run({ repo = { name = "other" }, workspaces = {} }, "c1")
  assert(H.opened_ws[1].name == "globex-export" and H.opened_ws[1].repo == "ssk-web")
end)

test("at_most_three_creates_run_at_once", function()
  local mod, home = setup({ repo = "ssk-web",
    env = { ELLO_FIXTURES = ROOT .. "/tests/fixtures/ello-many", WSX_CREATE_SLEEP = "1" } })
  H.refresh(mod)
  next_refresh(mod) -- the first three are still running
  for _ = 1, 20 do
    if #calls(home, "workspace create") >= 3 then break end
    os.execute("sleep 0.05")
  end
  assert(#calls(home, "workspace create") == 3, read(home .. "/calls"))
  wait_for(STATE(home), 3)
  os.execute("sleep 0.3")
  next_refresh(mod)
  wait_for(STATE(home), 5)
  assert(#calls(home, "workspace create") == 5, read(home .. "/calls"))
end)

test("enter_holds_off_the_background_create_then_gives_up_waiting", function()
  -- An unknown repo keeps the first refresh from starting anything.
  local mod, home = setup({ repo = "ssk-web", env = { WSX_UNKNOWN_REPO = "ssk-web" } })
  write(STATE(home), "ssk-web\tc2\t1002\n") -- only c1 is left to start
  H.refresh(mod)
  H.env.WSX_UNKNOWN_REPO = nil
  H.now = H.now + 100 -- Enter just before the next fetch is due
  mod.actions.enter.run({ repo = { name = "ssk-web" }, workspaces = {} }, "c1")
  assert(H.created[1] and H.created[1].name == "1001")
  H.now = H.now + 21
  local lines = H.refresh(mod) -- a fetch 21s after Enter: inside ENTER_GRACE
  assert(not find(lines, "can't start workspaces"), "the fetch didn't run")
  os.execute("sleep 0.2")
  assert(#calls(home, "workspace create") == 0, "raced the dashboard's create")
  next_refresh(mod) -- past ENTER_GRACE, and the dashboard's create never showed up
  wait_for(STATE(home), 2)
  assert(#calls(home, "workspace create ssk-web --name 1001") == 1, read(home .. "/calls"))
end)

test("r_fetches_before_the_interval", function()
  local mod = setup()
  H.refresh(mod)
  local before = #H.requests()
  H.now = H.now + 10
  mod.actions.r.run({}, "c1")
  assert(find(mod.render({}, 200), "refreshing"), "no refreshing line")
  mod.render({}, 200)
  assert(#H.requests() > before, "r didn't fetch")
end)

test("r_works_from_an_error_with_no_rows", function()
  local mod = setup({ env = { ELLO_FAIL = "1" } })
  local lines = H.refresh(mod)
  assert(lines[1].id == "refresh", "error line isn't selectable")
  local ok, e = pcall(mod.actions.enter.run, { workspaces = {} }, "refresh")
  assert(not ok and tostring(e):find("r refreshes", 1, true), tostring(e))
  H.env.ELLO_FAIL = nil
  H.now = H.now + 10
  mod.actions.r.run({}, "refresh")
  assert(find(H.refresh(mod), "1001 Globex"), "didn't recover")
end)

test("r_too_soon_after_a_fetch_says_so", function()
  local mod = setup()
  H.refresh(mod)
  local ok, e = pcall(mod.actions.r.run, {}, "c1")
  assert(not ok and tostring(e):find("0s ago", 1, true), tostring(e))
  assert(not find(mod.render({}, 200), "refreshing"), "fetch made due anyway")
end)

H.done()
