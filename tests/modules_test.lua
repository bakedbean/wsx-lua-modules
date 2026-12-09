-- Loads every module the way wsx does: in an environment holding only what
-- wsx's sandbox provides (workspacex src/ui/detail_modules/lua/runtime.rs,
-- `sandbox` and `read_module`), then checks the returned table against what
-- wsx accepts. Also checks each module is listed in the README.
local H = dofile("tests/harness.lua")
local test = H.test

local MAX_SOURCE = 1 << 20
local RESERVED = { j = true, k = true, g = true, G = true }
local SCOPES = { workspace = true, repo = true, both = true }

local function sandbox()
  local env = {}
  for _, k in ipairs({
    "_VERSION", "assert", "collectgarbage", "error", "getmetatable", "ipairs",
    "next", "pairs", "pcall", "rawequal", "rawget", "rawlen", "rawset", "select",
    "setmetatable", "tonumber", "tostring", "type", "xpcall",
    "string", "table", "math", "utf8", "coroutine",
  }) do env[k] = _G[k] end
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

local function modules()
  local out = {}
  local p = assert(io.popen("ls *.lua"))
  for f in p:lines() do out[#out + 1] = f end
  p:close()
  assert(#out > 0, "no modules found")
  return out
end

local function opt_string(t, key, where)
  local v = t[key]
  assert(v == nil or type(v) == "string", ("%s`%s` must be a string, got %s"):format(where or "", key, type(v)))
end

local function check(path)
  local f = assert(io.open(path, "rb"))
  local size = f:seek("end")
  f:close()
  assert(size <= MAX_SOURCE, ("%s is %d bytes, over wsx's 1 MiB limit"):format(path, size))

  local chunk = assert(loadfile(path, "t", sandbox()))
  local ok, mod = pcall(chunk)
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
    assert(key == "enter" or utf8.len(key) == 1, ("action key `%s` must be `enter` or a single character"):format(key))
    assert(not RESERVED[key], ("action key `%s` is reserved for moving through the list"):format(key))
    assert(key == "enter" or not key:match("^[%c%s]$"), ("action key `%s` must be printable"):format(key))
    if type(action) == "table" then
      assert(type(action.run) == "function", ("action `%s` needs a `run` function"):format(key))
      opt_string(action, "label", ("action `%s`: "):format(key))
    else
      assert(type(action) == "function", ("action `%s` must be a function or a table, got %s"):format(key, type(action)))
    end
  end
end

local readme = assert(io.open("README.md")):read("a")

for _, path in ipairs(modules()) do
  local name = path:gsub("%.lua$", "")
  test(name .. "_loads_in_the_sandbox", function() check(path) end)
  test(name .. "_is_in_the_readme", function()
    assert(readme:find(("[`%s`](%s)"):format(name, path), 1, true), path .. " has no row in the README's module table")
  end)
end

-- The checks themselves: a module using io must fail.
test("sandbox_rejects_io", function()
  local chunk = assert(load("return io.open('x')", "probe", "t", sandbox()))
  assert(not pcall(chunk), "io was reachable")
end)

H.done()
