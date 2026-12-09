-- luacheck config. Modules run in wsx's sandboxed Lua 5.4 VM
-- (workspacex src/ui/detail_modules/lua/runtime.rs, `sandbox`), so they get
-- the globals below and nothing else: no io, require, package, debug,
-- load/loadfile/dofile, and only five os functions. Tests run in plain Lua.

local function fields(list)
  local t = {}
  for _, k in ipairs(list) do t[k] = {} end
  return t
end

stds.wsx_sandbox = {
  read_globals = {
    -- base library, minus load/loadfile/dofile (print is routed to wsx.log)
    "_G", "_VERSION", "assert", "collectgarbage", "error", "getmetatable",
    "ipairs", "next", "pairs", "pcall", "print", "rawequal", "rawget", "rawlen",
    "rawset", "select", "setmetatable", "tonumber", "tostring", "type", "xpcall",
    string = { fields = fields {
      "byte", "char", "dump", "find", "format", "gmatch", "gsub", "len", "lower",
      "match", "pack", "packsize", "rep", "reverse", "sub", "unpack", "upper",
    } },
    table = { fields = fields {
      "concat", "insert", "move", "pack", "remove", "sort", "unpack",
    } },
    math = { fields = fields {
      "abs", "ceil", "cos", "deg", "exp", "floor", "fmod", "huge", "log", "max",
      "maxinteger", "min", "mininteger", "modf", "pi", "rad", "random",
      "randomseed", "sin", "sqrt", "tan", "tointeger", "type", "ult", "acos",
      "asin", "atan",
    } },
    utf8 = { fields = fields {
      "char", "charpattern", "codepoint", "codes", "len", "offset",
    } },
    coroutine = { fields = fields {
      "close", "create", "isyieldable", "resume", "running", "status", "wrap",
      "yield",
    } },
    os = { fields = fields { "clock", "date", "difftime", "getenv", "time" } },
    wsx = { fields = fields {
      "api_version", "create_workspace", "exec", "log", "open_workspace",
      "read_file",
    } },
  },
}

std = "wsx_sandbox"
max_line_length = false
-- Module callbacks keep the wsx signature (render(ctx), action(ctx)) even
-- when they don't read every argument.
unused_args = false
-- Reusing a short name like `item` or `day` in an inner scope is house style.
ignore = { "421", "431", "432" }

files["tests/"] = {
  std = "lua54",
  -- The harness defines the `wsx` stub and swaps in a fake clock and env.
  globals = { "wsx", os = { fields = { time = {}, getenv = {} } } },
}
