-- Loads every module the way wsx does: in a fresh environment holding only
-- what wsx's sandbox provides, under its load-time and memory budgets
-- (workspacex src/ui/detail_modules/lua/runtime.rs: `sandbox`, `Runtime::load`,
-- `read_module`, `ActionKey::parse`), then checks the returned table against
-- what wsx accepts. Also checks each module is listed in the README.
local H = dofile("tests/harness.lua")
local test = H.test

local MAX_SOURCE = 1 << 20      -- MAX_SOURCE
local LOAD_BUDGET = 0.5         -- seconds, LOAD_BUDGET
local MEMORY_LIMIT = 64 * 1024  -- KiB, MEMORY_LIMIT
local RESERVED = { j = true, k = true, g = true, G = true }
local SCOPES = { workspace = true, repo = true, both = true }

local function copy(t)
  local c = {}
  for k, v in pairs(t) do c[k] = v end
  return c
end

-- A fresh environment per module, like wsx's VM per module: library tables
-- are copies, so one module changing `string` or `math` can't leak into the
-- next. (The string metatable is still shared; modules don't touch it.)
local function sandbox()
  local env = {}
  for _, k in ipairs({
    "_VERSION", "assert", "collectgarbage", "error", "getmetatable", "ipairs",
    "next", "pairs", "pcall", "rawequal", "rawget", "rawlen", "rawset", "select",
    "setmetatable", "tonumber", "tostring", "type", "xpcall",
  }) do env[k] = _G[k] end
  for _, k in ipairs({ "string", "table", "math", "utf8", "coroutine" }) do env[k] = copy(_G[k]) end
  env._G = env
  env.os = {}
  for _, k in ipairs({ "time", "date", "clock", "getenv", "difftime" }) do env.os[k] = os[k] end
  local function outside(name)
    return function() error("wsx." .. name .. " is only available inside render or an action", 2) end
  end
  env.wsx = {
    api_version = 1,
    log = function() end,
    exec = outside("exec"),
    create_workspace = outside("create_workspace"),
    open_workspace = outside("open_workspace"),
    read_file = outside("read_file"),
  }
  env.print = env.wsx.log
  return env
end

-- Rust's char::is_control (category Cc) and char::is_whitespace (White_Space).
local function control_or_space(cp)
  return cp <= 0x20 or (cp >= 0x7F and cp <= 0xA0) or cp == 0x1680
    or (cp >= 0x2000 and cp <= 0x200A) or cp == 0x2028 or cp == 0x2029
    or cp == 0x202F or cp == 0x205F or cp == 0x3000
end

local function opt_string(t, key, where)
  local v = t[key]
  assert(v == nil or type(v) == "string", ("%s`%s` must be a string, got %s"):format(where or "", key, type(v)))
end

-- Runs fn under wsx's load budget and memory limit.
local function budgeted(fn)
  collectgarbage()
  local start, base = os.clock(), collectgarbage("count")
  local function over()
    if os.clock() - start > LOAD_BUDGET then error("loading took over wsx's 0.5s budget", 0) end
    if collectgarbage("count") - base > MEMORY_LIMIT then error("loading used over wsx's 64 MiB memory limit", 0) end
  end
  debug.sethook(over, "", 10000)
  local ok, res = pcall(fn)
  debug.sethook()
  if ok then
    local ok2, err = pcall(over)
    if not ok2 then return false, err end
  end
  return ok, res
end

local function check(name, source)
  assert(#source <= MAX_SOURCE, ("%s is %d bytes, over wsx's 1 MiB limit"):format(name, #source))
  local chunk = assert(load(source, "@" .. name, "t", sandbox()))
  local ok, mod = budgeted(function()
    local m = chunk()
    -- wsx reads the table under the budget too: __index can run Lua.
    if type(m) == "table" then
      for _, k in ipairs({ "render", "title", "description", "scope", "interval", "actions" }) do local _ = m[k] end
    end
    return m
  end)
  assert(ok, "loading in the sandbox failed: " .. tostring(mod))
  assert(type(mod) == "table", "the file must return a table, got " .. type(mod))
  assert(type(mod.render) == "function", "`render` must be a function, got " .. type(mod.render))
  opt_string(mod, "title")
  opt_string(mod, "description")
  assert(mod.scope == nil or SCOPES[mod.scope], ("`scope` must be workspace, repo or both, got %s"):format(tostring(mod.scope)))
  local iv = mod.interval
  assert(iv == nil or (type(iv) == "number" and iv == iv and iv ~= math.huge and iv ~= -math.huge),
    "`interval` must be a number of seconds, got " .. tostring(iv))

  if mod.actions == nil then return end
  assert(type(mod.actions) == "table", "`actions` must be a table, got " .. type(mod.actions))
  for key, action in pairs(mod.actions) do
    assert(type(key) == "string", "`actions` keys must be key names, got " .. type(key))
    if key ~= "enter" then
      assert(utf8.len(key) == 1, ("action key `%s` must be `enter` or a single character"):format(key))
      assert(not RESERVED[key], ("action key `%s` is reserved for moving through the list"):format(key))
      assert(not control_or_space(utf8.codepoint(key)), ("action key `%s` must not be a control or space character"):format(key))
    end
    if type(action) == "table" then
      assert(type(action.run) == "function", ("action `%s` needs a `run` function"):format(key))
      opt_string(action, "label", ("action `%s`: "):format(key))
    else
      assert(type(action) == "function", ("action `%s` must be a function or a table, got %s"):format(key, type(action)))
    end
  end
end

local function modules()
  local out = {}
  local p = assert(io.popen("ls *.lua"))
  for f in p:lines() do out[#out + 1] = f end
  p:close()
  assert(#out > 0, "no modules found")
  return out
end

local readme = assert(io.open("README.md")):read("a")

for _, path in ipairs(modules()) do
  local name = path:gsub("%.lua$", "")
  test(name .. "_loads_in_the_sandbox", function()
    local f = assert(io.open(path, "rb"))
    local source = f:read("a")
    f:close()
    check(path, source)
  end)
  test(name .. "_is_in_the_readme", function()
    assert(readme:find(("[`%s`](%s)"):format(name, path), 1, true), path .. " has no row in the README's module table")
  end)
end

-- The checks themselves: modules wsx accepts pass, ones it rejects fail.
local function accepts(source) check("probe.lua", source) end
local function rejects(source, why)
  local ok, err = pcall(check, "probe.lua", source)
  assert(not ok, "accepted: " .. source)
  assert(tostring(err):find(why, 1, true), ("wrong reason for %s: %s"):format(source, tostring(err)))
end
local R = "render = function() end"

test("accepts_a_full_module", function()
  accepts("return { " .. R .. [[, title = "t", description = "d", scope = "both", interval = 30,
    actions = { enter = { label = "open", run = function() end }, o = function() end, ["é"] = function() end } }]])
end)
test("accepts_a_bare_module", function() accepts("return { " .. R .. " }") end)
test("rejects_sandbox_escapes", function()
  rejects("io.open('x') return { " .. R .. " }", "global 'io'")
  rejects("require('x') return { " .. R .. " }", "global 'require'")
  rejects("os.execute('true') return { " .. R .. " }", "field 'execute'")
  rejects("load('') return { " .. R .. " }", "global 'load'")
  rejects("debug.traceback() return { " .. R .. " }", "global 'debug'")
end)
test("rejects_a_bad_shape", function()
  rejects("return 1", "must return a table")
  rejects("return {}", "`render` must be a function")
  rejects("return { " .. R .. ", scope = 'global' }", "`scope` must be")
  rejects("return { " .. R .. ", title = 1 }", "`title` must be a string")
  rejects("return { " .. R .. ", interval = '5' }", "`interval` must be a number")
  rejects("return { " .. R .. ", interval = 0/0 }", "`interval` must be a number")
  rejects("return { " .. R .. ", actions = 1 }", "`actions` must be a table")
  rejects("return { " .. R .. ", actions = { o = {} } }", "needs a `run` function")
  rejects("return { " .. R .. ", actions = { o = { run = function() end, label = 1 } } }", "`label` must be a string")
end)
test("rejects_bad_action_keys", function()
  rejects("return { " .. R .. ", actions = { [1] = function() end } }", "must be key names")
  rejects("return { " .. R .. ", actions = { ab = function() end } }", "single character")
  rejects("return { " .. R .. ", actions = { j = function() end } }", "reserved")
  rejects("return { " .. R .. ", actions = { G = function() end } }", "reserved")
  rejects("return { " .. R .. ", actions = { [' '] = function() end } }", "control or space")
  rejects("return { " .. R .. ", actions = { ['\\t'] = function() end } }", "control or space")
  rejects("return { " .. R .. ", actions = { ['\\u{A0}'] = function() end } }", "control or space")
  rejects("return { " .. R .. ", actions = { ['\\u{85}'] = function() end } }", "control or space")
  rejects("return { " .. R .. ", actions = { ['\\u{3000}'] = function() end } }", "control or space")
end)
test("rejects_runaway_loads", function()
  rejects("while true do end", "0.5s budget")
  rejects("local t = {} for i = 1, 1e9 do t[i] = ('x'):rep(4096) .. i end", "64 MiB")
end)
test("isolates_modules_from_each_other", function()
  accepts("string.leak = true math.pi = 3 return { " .. R .. " }")
  accepts("assert(string.leak == nil and math.pi > 3.14) return { " .. R .. " }")
end)
test("rejects_oversized_sources", function()
  rejects("return { " .. R .. " }" .. ("-"):rep(MAX_SOURCE), "1 MiB limit")
end)

H.done()
