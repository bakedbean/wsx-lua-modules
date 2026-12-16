-- Prompts saved for one workspace, such as "refresh the report": pick one and
-- press Enter to send it to the workspace's primary agent. wsx's pinned
-- commands do this for every workspace, or every workspace in a repo; this
-- list belongs to the selected workspace alone.
--
-- Tab to the module, pick a prompt with j/k and press Enter to send it. `e`
-- opens the workspace's prompt file in your text editor, creating it first if
-- there is none. Edits show up within a few seconds.
--
-- The file has one prompt per line. `Label = prompt` (with a space on each
-- side of the =) shows a label; a line without one is shown as it is. Blank
-- lines and lines starting with "# " are skipped:
--   Refresh = Refresh the report and summarize what changed since last time
--   check the report for broken links
--
-- Files are kept outside the worktree, so git never sees them, in
-- $XDG_CONFIG_HOME/wsx/prompts/<repo>/<worktree directory> (~/.config by
-- default). The worktree directory keeps its name when a workspace is renamed,
-- so its prompts stay with it, but may then differ from the workspace's name.
--
-- Prompts go through `wsx agent send`, so the agent sees a "[message #12]"
-- line above the text. Plain prompts read fine that way, but a slash command
-- arrives as text: the agent may act on a skill's name, but built-ins like
-- /compact don't run. Use pinned commands for those.
--
-- Copy to ~/.config/wsx/modules/workspace_prompts.lua and add
-- "workspace_prompts" to a container in a workspace's bar.

local AGAIN = 5 -- seconds before the same prompt can be sent again
local EDIT = "edit" -- id of the line shown when there are no prompts

local ROOT = (os.getenv("XDG_CONFIG_HOME") or ((os.getenv("HOME") or "") .. "/.config")) .. "/wsx/prompts/"

local TEMPLATE = [[
# Prompts for this workspace, one per line. An optional label goes first:
# Refresh = Refresh the report and summarize what changed
]]

-- Creates the file with the template ($2) if it's missing, then opens it.
-- xdg-open can stay running until the editor closes, and wsx kills whatever
-- still runs or holds the output pipes at exec's timeout, so it's detached.
local OPEN = [[
umask 077
mkdir -p "${1%/*}" || exit 1
[ -e "$1" ] || printf %s "$2" > "$1" || exit 1
if [ "$(uname)" = Darwin ]; then open -t "$1"; exit; fi
command -v xdg-open >/dev/null || { echo "xdg-open not found" >&2; exit 1; }
xdg-open "$1" </dev/null >/dev/null 2>&1 &
]]

-- On stdin, so a prompt that looks like an option is still sent as text.
local SEND = [[printf %s "$2" | wsx agent send --workspace "$1" primary -]]

local sent = {} -- when each prompt was last sent, by file and id

local function file_for(ctx)
  local repo, dir = ctx.workspace.path:match("([^/]+)/([^/]+)/*$")
  return ROOT .. repo .. "/" .. dir
end

-- An id stands for one exact prompt text, so editing the file can't make Enter
-- send a different prompt from the one selected. The load time keeps an id from
-- before this module was reloaded from matching a new one. (The text itself
-- can't be the id: wsx caps ids at 1,024 bytes.)
local LOADED = os.time()
local ids, issued = {}, 0

local function id_for(prompt)
  if not ids[prompt] then
    issued = issued + 1
    ids[prompt] = ("p%d-%d"):format(LOADED, issued)
  end
  return ids[prompt]
end

-- The file's prompts as { id, label, prompt }, or nil and why it can't be read.
local function load_prompts(path)
  local body, err = wsx.read_file(path)
  if not body then
    err = tostring(err)
    if err:find("No such file", 1, true) then return {} end
    return nil, err
  end
  local list, seen = {}, {}
  for line in body:gmatch("[^\r\n]+") do
    line = line:match("^%s*(.-)%s*$")
    if line ~= "" and line ~= "#" and not line:find("^#%s") then
      local label, prompt = line:match("^(.-)%s+=%s+(.+)$")
      if not label or label == "" then label, prompt = nil, line end
      local id = id_for(prompt)
      if not seen[id] then
        seen[id] = true
        list[#list + 1] = { id = id, label = label, prompt = prompt }
      end
    end
  end
  return list
end

local function len(text) return utf8.len(text) or #text end

-- Cut `spans` to `width` columns, ending in "…" when something was dropped.
local function clip(spans, width)
  local out, room = {}, width
  for _, sp in ipairs(spans) do
    local n = len(sp[1])
    if n > room then
      if room > 0 then
        out[#out + 1] = { sp[1]:sub(1, (utf8.offset(sp[1], room) or room) - 1) .. "…", sp[2] }
      end
      break
    end
    out[#out + 1] = sp
    room = room - n
  end
  return out
end

local function first_line(r, fallback)
  if r.timed_out then return "timed out" end
  return r.stderr:match("[^\n]+") or fallback
end

local function edit(ctx)
  local r = wsx.exec({ "sh", "-c", OPEN, "sh", file_for(ctx), TEMPLATE }, { timeout = 10 })
  if r.code ~= 0 or r.timed_out then error("couldn't open " .. file_for(ctx) .. ": " .. first_line(r, "no reason given"), 0) end
end

return {
  title = "PROMPTS",
  description = "Prompts saved for this workspace, sent to its agent with Enter",
  interval = 3,

  render = function(ctx, width)
    local path = file_for(ctx)
    local list, err = load_prompts(path)
    if not list then
      local line = clip({ { err, "err" } }, width)
      line.id = EDIT
      return { line }
    end
    if #list == 0 then
      local line = clip({ { "no prompts yet; e adds some", "dim" } }, width)
      line.id = EDIT
      return { line }
    end
    local lines = {}
    for _, p in ipairs(list) do
      local spans = {}
      local at = sent[path .. "\n" .. p.id]
      -- First, so a long prompt doesn't push it off the row.
      if at then spans[1] = { "✓ " .. os.date("%b %d %H:%M", at) .. "  ", "ok" } end
      if p.label then spans[#spans + 1] = { p.label .. "  ", "code" } end
      spans[#spans + 1] = { p.prompt, p.label and "dim" or "" }
      local line = clip(spans, width)
      line.id = p.id
      lines[#lines + 1] = line
    end
    return lines
  end,

  actions = {
    enter = {
      label = "send",
      run = function(ctx, id)
        if id == EDIT then return edit(ctx) end
        local path = file_for(ctx)
        local list, err = load_prompts(path)
        if not list then error(err, 0) end
        local chosen
        for _, p in ipairs(list) do
          if p.id == id then chosen = p end
        end
        if not chosen then error("that prompt is no longer in the file", 0) end
        local key = path .. "\n" .. id
        -- So holding Enter down doesn't queue the prompt over and over.
        if sent[key] and os.time() - sent[key] < AGAIN then
          error("already sent; try again in a few seconds", 0)
        end
        local r = wsx.exec({ "sh", "-c", SEND, "sh", ctx.repo.name .. "/" .. ctx.workspace.name, chosen.prompt },
          { timeout = 10 })
        if r.code ~= 0 or r.timed_out then error(first_line(r, "wsx agent send failed"), 0) end
        sent[key] = os.time()
      end,
    },
    e = { label = "edit", run = edit },
  },
}
