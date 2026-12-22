local H = dofile("tests/harness.lua")
local test, find = H.test, H.find

local CTX = {
  repo = { name = "my repo", path = "/src/my repo" },
  workspace = { name = "weekly-report", branch = "b/weekly-report", path = "/wt/my repo/merry-birch" },
}

local function read(path)
  local f = assert(io.open(path, "rb"))
  local s = f:read("a"); f:close()
  return s
end

-- A fresh config directory, holding `body` as the workspace's prompt file.
local function setup(body)
  H.reset()
  local dir = os.tmpname()
  os.remove(dir)
  H.env.XDG_CONFIG_HOME = dir
  H.env.WSX_CALLS, H.env.WSX_SENT = os.tmpname(), os.tmpname()
  local path = dir .. "/wsx/prompts/my repo/merry-birch"
  if body then
    assert(os.execute(("mkdir -p '%s/wsx/prompts/my repo'"):format(dir)))
    local f = assert(io.open(path, "wb")); f:write(body); f:close()
  end
  return H.load("workspace_prompts.lua"), path
end

test("lists_labels_and_bare_prompts", function()
  local mod = setup("# a comment\n\nRefresh = refresh the report\r\n  check links  \n#42 is fixed\nset X=1 and rerun\n")
  local got = table.concat(H.texts(mod.render(CTX, 80)), "|")
  assert(got == "Refresh  refresh the report|check links|#42 is fixed|set X=1 and rerun", got)
end)

test("enter_sends_the_prompt_to_this_workspace", function()
  local prompt = [[--file it's "$HOME" `x` \n = 100%]]
  local mod = setup("Odd = " .. prompt .. "\n")
  local row = mod.render(CTX, 80)[1]
  mod.actions.enter.run(CTX, row.id)
  assert(read(H.env.WSX_SENT) == prompt, read(H.env.WSX_SENT))
  local call = read(H.env.WSX_CALLS)
  assert(call:find("agent send --workspace my repo/weekly-report primary -|", 1, true), call)
  assert(H.text(mod.render(CTX, 80)[1]):find("^✓ "), "no sent mark")
end)

test("repeat_presses_send_once", function()
  local mod = setup("refresh\n")
  local id = mod.render(CTX, 80)[1].id
  mod.actions.enter.run(CTX, id)
  local ok, e = pcall(mod.actions.enter.run, CTX, id)
  assert(not ok and tostring(e):find("already sent", 1, true), tostring(e))
  H.now = H.now + 5
  mod.actions.enter.run(CTX, id)
  local _, n = read(H.env.WSX_CALLS):gsub("agent send", "")
  assert(n == 2, n .. " sends")
end)

test("a_failed_send_is_reported_and_not_marked", function()
  local mod = setup("refresh\n")
  H.env.WSX_SEND_FAIL = "claude isn't installed"
  local id = mod.render(CTX, 80)[1].id
  local ok, e = pcall(mod.actions.enter.run, CTX, id)
  assert(not ok and tostring(e):find("claude isn't installed", 1, true), tostring(e))
  assert(H.text(mod.render(CTX, 80)[1]) == "refresh", "marked as sent")
end)

test("a_prompt_edited_after_render_is_not_sent", function()
  local mod, path = setup("first\nsecond\n")
  local id = mod.render(CTX, 80)[1].id
  local f = assert(io.open(path, "w")); f:write("second\n"); f:close()
  local ok, e = pcall(mod.actions.enter.run, CTX, id)
  assert(not ok and tostring(e):find("no longer", 1, true), tostring(e))
  assert(read(H.env.WSX_CALLS) == "", "sent something")
end)

-- These two had the same id when ids were a 32-bit hash of the text.
test("similar_prompts_are_never_confused", function()
  local mod, path = setup("check Ab\ncheck BA\n")
  local lines = mod.render(CTX, 80)
  assert(#lines == 2 and lines[1].id ~= lines[2].id, #lines .. " rows")
  local f = assert(io.open(path, "w")); f:write("check BA\n"); f:close()
  local ok = pcall(mod.actions.enter.run, CTX, lines[1].id)
  assert(not ok and read(H.env.WSX_CALLS) == "", "sent the other prompt")
  assert(mod.render(CTX, 80)[1].id == lines[2].id, "id changed when the list did")
end)

test("long_prompts_get_short_ids", function()
  local mod = setup(("x"):rep(5000) .. "\n")
  assert(#mod.render(CTX, 80)[1].id <= 1024)
end)

test("an_unreadable_file_says_why", function()
  local mod = setup("refresh\n")
  local id = mod.render(CTX, 80)[1].id
  local real = wsx.read_file
  wsx.read_file = function() return nil, "Permission denied" end
  local lines = mod.render(CTX, 80)
  local ok, e = pcall(mod.actions.enter.run, CTX, id)
  wsx.read_file = real
  assert(find(lines, "Permission denied"))
  assert(not ok and tostring(e):find("Permission denied", 1, true), tostring(e))
end)

-- Reads the command's output to EOF, as wsx does: an editor still holding the
-- pipes would keep this waiting (and wsx would kill it).
test("edit_on_linux_leaves_the_editor_running", function()
  local mod, path = setup("refresh\n")
  local bin = H.env.XDG_CONFIG_HOME .. "/bin"
  local log = os.tmpname()
  assert(os.execute(("mkdir -p '%s'"):format(bin)))
  for name, body in pairs({ uname = "echo Linux", ["xdg-open"] = ('echo "open $1" >>%s; sleep 2; echo closed >>%s'):format(log, log) }) do
    local f = assert(io.open(bin .. "/" .. name, "w")); f:write("#!/bin/sh\n" .. body .. "\n"); f:close()
    assert(os.execute(("chmod +x '%s/%s'"):format(bin, name)))
  end
  local real = wsx.exec
  wsx.exec = function(argv)
    local parts = { ("PATH='%s':\"$PATH\""):format(bin) }
    for _, a in ipairs(argv) do parts[#parts + 1] = "'" .. a:gsub("'", "'\\''") .. "'" end
    local p = assert(io.popen("{ " .. table.concat(parts, " ") .. "; } 2>&1"))
    local out = p:read("a")
    local _, _, code = p:close()
    return { code = code or 0, stdout = "", stderr = out, timed_out = false }
  end
  local ok, e = pcall(mod.actions.e.run, CTX, "x")
  wsx.exec = real
  assert(ok, e)
  assert(not read(log):find("closed"), "waited for the editor to close")
  os.execute("sleep 3")
  assert(read(log) == "open " .. path .. "\nclosed\n", read(log))
end)

test("a_failed_edit_is_reported", function()
  setup()
  H.env.XDG_CONFIG_HOME = "/dev/null"
  local mod = H.load("workspace_prompts.lua")
  local ok, e = pcall(mod.actions.e.run, CTX, "edit")
  assert(not ok and tostring(e):find("open /dev/null/wsx/prompts/my repo/merry-birch: ", 1, true), tostring(e))
  assert(tostring(e):lower():find("not a directory", 1, true), tostring(e))
end)

test("no_prompts_offers_edit_which_creates_the_file", function()
  local mod, path = setup()
  local lines = mod.render(CTX, 80)
  assert(#lines == 1 and lines[1].id and find(lines, "no prompts yet"))
  mod.actions.e.run(CTX, lines[1].id)
  assert(read(path):find("^# Prompts"), read(path))
  local opened = H.opened()
  for _ = 1, 20 do -- on Linux the opener runs in the background
    if #opened > 0 then break end
    os.execute("sleep 0.1")
    opened = H.opened()
  end
  assert(opened[#opened] == path, table.concat(opened, " "))
  assert(find(mod.render(CTX, 80), "no prompts yet"), "template shows as prompts")
end)

test("edit_keeps_an_existing_file", function()
  local mod, path = setup("refresh\n")
  mod.actions.e.run(CTX, mod.render(CTX, 80)[1].id)
  assert(read(path) == "refresh\n", read(path))
end)

test("other_workspaces_have_their_own_list", function()
  local mod = setup("refresh\n")
  local other = { repo = CTX.repo, workspace = { name = "x", path = "/wt/my repo/other" } }
  assert(find(mod.render(other, 80), "no prompts yet"))
end)

-- Writes the repo's prompt file into the config directory setup() made.
local function repo_file(body)
  local dir = H.env.XDG_CONFIG_HOME .. "/wsx/repo-prompts"
  assert(os.execute(("mkdir -p '%s'"):format(dir)))
  local f = assert(io.open(dir .. "/my repo", "wb")); f:write(body); f:close()
end

test("repo_prompts_follow_the_workspaces_own", function()
  local mod = setup("refresh\n")
  repo_file("Review = review the diff\n")
  local lines = mod.render(CTX, 80)
  local got = table.concat(H.texts(lines), "|")
  assert(got == "refresh|every workspace in my repo|Review  review the diff", got)
  assert(not lines[2].id and lines[3].id, "heading selectable, or prompt not")
end)

test("repo_prompts_show_in_every_workspace_of_the_repo_only", function()
  local mod = setup()
  repo_file("review\n")
  local other = { repo = CTX.repo, workspace = { name = "x", path = "/wt/my repo/other" } }
  for _, ctx in ipairs({ CTX, other }) do
    local got = table.concat(H.texts(mod.render(ctx, 80)), "|")
    assert(got == "every workspace in my repo|review", got)
  end
  local elsewhere = { repo = { name = "r2" }, workspace = { name = "x", path = "/wt/r2/other" } }
  assert(not find(mod.render(elsewhere, 80), "review"))
end)

test("a_repo_prompt_goes_to_the_selected_workspace_and_is_marked_there", function()
  local mod = setup()
  repo_file("review\n")
  local other = { repo = CTX.repo, workspace = { name = "x", path = "/wt/my repo/other" } }
  mod.actions.enter.run(CTX, mod.render(CTX, 80)[2].id)
  assert(read(H.env.WSX_SENT) == "review", read(H.env.WSX_SENT))
  local call = read(H.env.WSX_CALLS)
  assert(call:find("--workspace my repo/weekly-report primary", 1, true), call)
  assert(H.text(mod.render(CTX, 80)[2]):find("^✓ "), "no sent mark")
  assert(H.text(mod.render(other, 80)[2]) == "review", "marked in another workspace")
  mod.actions.enter.run(other, mod.render(other, 80)[2].id)
  assert(read(H.env.WSX_CALLS):find("my repo/x primary", 1, true), "not sent to the other workspace")
end)

test("a_prompt_in_both_lists_shows_once", function()
  local mod = setup("Mine = review\n")
  repo_file("Theirs = review\n")
  local got = table.concat(H.texts(mod.render(CTX, 80)), "|")
  assert(got == "Mine  review", got)
end)

test("one_unreadable_list_leaves_the_other_working", function()
  for _, bad in ipairs({ "/prompts/", "/repo-prompts/" }) do
    local mod = setup("mine\n")
    repo_file("shared\n")
    local real = wsx.read_file
    wsx.read_file = function(path)
      if path:find(bad, 1, true) then return nil, "Permission denied" end
      return real(path)
    end
    local lines = mod.render(CTX, 80)
    local good = find(lines, bad == "/prompts/" and "shared" or "mine")
    local ok, e = pcall(function() mod.actions.enter.run(CTX, good.id) end)
    wsx.read_file = real
    assert(find(lines, "Permission denied"), bad .. ": no error shown")
    assert(ok, tostring(e))
  end
end)

test("shift_e_creates_and_opens_the_repos_file", function()
  local mod = setup("refresh\n")
  mod.actions.E.run(CTX, mod.render(CTX, 80)[1].id)
  local path = H.env.XDG_CONFIG_HOME .. "/wsx/repo-prompts/my repo"
  assert(read(path):find("every workspace in this repo", 1, true), read(path))
  local opened = H.opened()
  for _ = 1, 20 do -- on Linux the opener runs in the background
    if #opened > 0 then break end
    os.execute("sleep 0.1")
    opened = H.opened()
  end
  assert(opened[#opened] == path, table.concat(opened, " "))
  assert(#mod.render(CTX, 80) == 1, "template shows as prompts")
end)

test("rows_fit_the_width", function()
  local mod = setup("Réfresh = " .. ("é"):rep(200) .. "\n" .. ("x"):rep(200) .. "\n")
  repo_file(("y"):rep(200) .. "\n")
  for _, w in ipairs({ 1, 5, 9, 10, 40 }) do
    for _, l in ipairs(mod.render(CTX, w)) do
      assert(utf8.len(H.text(l)) <= w, ("%d wide: %s"):format(w, H.text(l)))
    end
  end
end)

H.done()
