-- Loads a wsx module with a stub `wsx` global whose exec runs real
-- commands (with tests/bin first on PATH, via run.sh) and a fake clock.
local H = { now = 1800000000, env = {}, opened = {}, created = {}, opened_ws = {} }

local real_time, real_getenv = os.time, os.getenv
os.time = function(t) if t then return real_time(t) end return H.now end
os.getenv = function(k) if H.env[k] ~= nil then return H.env[k] end return real_getenv(k) end

local function q(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end
local function slurp(path)
  local f = io.open(path, "rb"); local s = f:read("a"); f:close(); os.remove(path); return s
end

wsx = {
  exec = function(argv, opts)
    local parts = { "env" }
    for k, v in pairs(H.env) do parts[#parts + 1] = q(k .. "=" .. v) end
    for _, a in ipairs(argv) do parts[#parts + 1] = q(a) end
    local out, err = os.tmpname(), os.tmpname()
    local _, _, code = os.execute(table.concat(parts, " ") .. " >" .. out .. " 2>" .. err)
    return { code = code, stdout = slurp(out), stderr = slurp(err), timed_out = false }
  end,
  create_workspace = function(opts) H.created[#H.created + 1] = opts end,
  log = function() end,
  open_workspace = function(opts) H.opened_ws[#H.opened_ws + 1] = opts end,
  read_file = function(path)
    local f, e = io.open(path, "rb")
    if not f then return nil, e end
    local s = f:read("a"); f:close(); return s
  end,
}

function H.reset(fixtures)
  H.now = 1800000000
  H.env = { HOME = "tests/fixtures/home", STRIPE_FIXTURES = "tests/fixtures/" .. (fixtures or "busy") }
  H.created = {}
  H.opened_ws = {}
  H.env.STRIPE_OPENED = os.tmpname()
  H.env.STRIPE_REQUESTS = os.tmpname()
end

-- Argument lists the fake curl was called with, one string per call.
function H.requests()
  local f = io.open(H.env.STRIPE_REQUESTS, "r")
  local out = {}
  for l in f:lines() do out[#out + 1] = l end
  f:close()
  return out
end

-- URLs the fake `open`/`xdg-open` were called with.
function H.opened()
  local f = io.open(H.env.STRIPE_OPENED, "r")
  local out = {}
  for l in f:lines() do out[#out + 1] = l end
  f:close()
  return out
end

function H.load(path) return assert(loadfile(path))() end

local function spans(line)
  if type(line) == "string" then return { { line } } end
  local out = {}
  for _, sp in ipairs(line) do
    out[#out + 1] = type(sp) == "string" and { sp } or sp
  end
  return out
end

function H.text(line)
  local s = {}
  for _, sp in ipairs(spans(line)) do s[#s + 1] = sp[1] end
  return table.concat(s)
end

-- Render twice: wsx shows the "refreshing" line on one tick and fetches on the next.
function H.refresh(mod, width)
  mod.render({}, width or 200)
  return mod.render({}, width or 200)
end

function H.texts(lines)
  local out = {}
  for i, l in ipairs(lines) do out[i] = H.text(l) end
  return out
end

-- The style of the first span in `line` whose text contains `needle`.
function H.style_of(line, needle)
  for _, sp in ipairs(spans(line)) do
    if sp[1]:find(needle, 1, true) then return sp[2] end
  end
end

-- Lines under the header starting with `title`, up to the next blank line.
function H.section(lines, title)
  local out, inside = {}, false
  for _, l in ipairs(lines) do
    local t = H.text(l)
    if inside then
      if t == "" then break end
      out[#out + 1] = l
    elseif t:find(title, 1, true) == 1 then
      inside = true
    end
  end
  return out
end

local failures, count = 0, 0
function H.test(name, fn)
  count = count + 1
  local ok, err = pcall(fn)
  if ok then print("PASS " .. name) else failures = failures + 1; print("FAIL " .. name .. ": " .. tostring(err)) end
end
function H.done()
  print(("%d/%d passed"):format(count - failures, count))
  os.exit(failures == 0 and 0 or 1)
end

function H.find(lines, needle)
  for i, l in ipairs(lines) do
    if H.text(l):find(needle, 1, true) then return l, i end
  end
end

return H
