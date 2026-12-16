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

test("no_prompts_offers_edit_which_creates_the_file", function()
  local mod, path = setup()
  local lines = mod.render(CTX, 80)
  assert(#lines == 1 and lines[1].id and find(lines, "no prompts yet"))
  mod.actions.e.run(CTX, lines[1].id)
  assert(read(path):find("^# Prompts"), read(path))
  local opened = H.opened()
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

test("rows_fit_the_width", function()
  local mod = setup("Réfresh = " .. ("é"):rep(200) .. "\n" .. ("x"):rep(200) .. "\n")
  for _, w in ipairs({ 1, 5, 9, 10, 40 }) do
    for _, l in ipairs(mod.render(CTX, w)) do
      assert(utf8.len(H.text(l)) <= w, ("%d wide: %s"):format(w, H.text(l)))
    end
  end
end)

H.done()
