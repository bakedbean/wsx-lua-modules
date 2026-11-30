-- Coding-agent spend from ccusage (https://github.com/ryoppippi/ccusage):
-- today's cost by model, the active 5-hour billing block, and the month so far.
-- Copy to ~/.config/wsx/modules/ccusage.lua and add "ccusage" to a container,
-- in a workspace's bar or a repo header's bar (it doesn't read `ctx`).
--
-- Uses `ccusage` if it's installed, and falls back to `bunx ccusage` and then
-- `npx -y ccusage`. The figures are the same for every workspace, so they're
-- fetched at most once a minute and shared between renders.

local REFRESH_SECS = 60

-- A minimal JSON decoder: enough for ccusage's output.
local json = {}
do
  local escapes = { b = "\b", f = "\f", n = "\n", r = "\r", t = "\t" }
  local value

  local function skip(s, i)
    return s:find("[^ \t\r\n]", i) or #s + 1
  end

  local function str(s, i)
    local out, j = {}, i + 1
    while true do
      local c = s:sub(j, j)
      if c == "" then error("unterminated string") end
      if c == '"' then return table.concat(out), j + 1 end
      if c == "\\" then
        local e = s:sub(j + 1, j + 1)
        if e == "u" then
          out[#out + 1] = utf8.char(tonumber(s:sub(j + 2, j + 5), 16) or 63)
          j = j + 6
        else
          out[#out + 1] = escapes[e] or e
          j = j + 2
        end
      else
        local k = s:find('["\\]', j) or #s + 1
        out[#out + 1] = s:sub(j, k - 1)
        j = k
      end
    end
  end

  function value(s, i)
    i = skip(s, i)
    local c = s:sub(i, i)
    if c == "{" then
      local obj = {}
      i = skip(s, i + 1)
      if s:sub(i, i) == "}" then return obj, i + 1 end
      while true do
        local k
        k, i = str(s, skip(s, i))
        i = skip(s, i)
        if s:sub(i, i) ~= ":" then error("expected ':' at " .. i) end
        obj[k], i = value(s, i + 1)
        i = skip(s, i)
        local d = s:sub(i, i)
        if d == "}" then return obj, i + 1 end
        if d ~= "," then error("expected ',' or '}' at " .. i) end
        i = i + 1
      end
    elseif c == "[" then
      local arr = {}
      i = skip(s, i + 1)
      if s:sub(i, i) == "]" then return arr, i + 1 end
      while true do
        arr[#arr + 1], i = value(s, i)
        i = skip(s, i)
        local d = s:sub(i, i)
        if d == "]" then return arr, i + 1 end
        if d ~= "," then error("expected ',' or ']' at " .. i) end
        i = i + 1
      end
    elseif c == '"' then
      return str(s, i)
    elseif s:sub(i, i + 3) == "true" then
      return true, i + 4
    elseif s:sub(i, i + 4) == "false" then
      return false, i + 5
    elseif s:sub(i, i + 3) == "null" then
      return nil, i + 4
    end
    local num = s:match("^-?%d+%.?%d*[eE]?[-+]?%d*", i)
    if not num or num == "" then error("unexpected character at " .. i) end
    return tonumber(num), i + #num
  end

  function json.decode(s)
    -- Skip anything a package runner prints before the JSON.
    local start = s:find("[{[]")
    if not start then error("no JSON in output") end
    return (value(s, start))
  end
end

-- Runs ccusage with `args`, trying each way of starting it until one works.
local runners = {
  { "ccusage" },
  { "bunx", "ccusage" },
  { "npx", "-y", "ccusage" },
}
local runner -- the first runner that started, once found

local function ccusage(args)
  local candidates = runner and { runner } or runners
  for _, r in ipairs(candidates) do
    local argv = {}
    for _, a in ipairs(r) do argv[#argv + 1] = a end
    for _, a in ipairs(args) do argv[#argv + 1] = a end
    local ok, res = pcall(wsx.exec, argv, { timeout = 30 })
    if ok then
      runner = r
      if res.timed_out then return nil, "ccusage timed out" end
      if res.code ~= 0 then
        return nil, res.stderr:match("[^\n]+") or ("ccusage exited " .. tostring(res.code))
      end
      local decoded, parsed = pcall(json.decode, res.stdout)
      if not decoded then return nil, "can't read ccusage output: " .. tostring(parsed) end
      return parsed
    end
  end
  return nil, "ccusage not found (tried ccusage, bunx, npx)"
end

local cache = { at = nil, data = nil, err = nil }

local function fetch()
  local now = os.time()
  local month_start = os.date("%Y%m01", now)
  local today = os.date("%Y-%m-%d", now)

  local daily, err = ccusage({ "daily", "--json", "--offline", "--since", month_start })
  if not daily then return nil, err end
  local blocks = ccusage({ "blocks", "--active", "--json", "--offline" })

  local data = { month = daily.totals and daily.totals.totalCost or 0 }
  for _, day in ipairs(daily.daily or {}) do
    if day.period == today then data.today = day end
  end
  if blocks and blocks.blocks then
    for _, b in ipairs(blocks.blocks) do
      if b.isActive then data.block = b end
    end
  end
  return data
end

local function money(n)
  if not n then return "$0.00" end
  if n >= 1000 then return string.format("$%.0f", n) end
  return string.format("$%.2f", n)
end

local function duration(mins)
  mins = math.floor(mins or 0)
  if mins >= 60 then return string.format("%dh%02dm", mins // 60, mins % 60) end
  return mins .. "m"
end

-- Cuts `s` to `n` characters, ending with "…" when it was longer.
local function fit(s, n)
  if n <= 0 then return "" end
  if utf8.len(s) <= n then return s end
  if n == 1 then return "…" end
  return s:sub(1, utf8.offset(s, n) - 1) .. "…"
end

local LABEL = 8 -- width of the "today   " column

return {
  title = "USAGE",
  description = "Agent spend from ccusage: today by model, active block, month",
  scope = "both",
  interval = REFRESH_SECS,

  render = function(ctx, width)
    local now = os.time()
    if not cache.at or now - cache.at >= REFRESH_SECS then
      local data, err = fetch()
      cache.at = now
      if data then cache.data, cache.err = data, nil else cache.err = err end
    end

    local d = cache.data
    if not d then
      return { { { fit(cache.err or "no data", width), "err" } } }
    end

    local lines = {}

    -- Today, with a line per model, most expensive first.
    local today = d.today
    lines[#lines + 1] = { { "today   ", "dim" }, { money(today and today.totalCost), "ok bold" } }
    if today and today.modelBreakdowns then
      local models = {}
      for _, m in ipairs(today.modelBreakdowns) do models[#models + 1] = m end
      table.sort(models, function(a, b) return (a.cost or 0) > (b.cost or 0) end)
      for _, m in ipairs(models) do
        local cost = money(m.cost)
        local name = (m.modelName or "?"):gsub("^claude%-", "")
        local room = width - LABEL - #cost - 1
        name = fit(name, room)
        local pad = math.max(room - utf8.len(name), 0)
        lines[#lines + 1] = {
          string.rep(" ", LABEL),
          { name, "path" },
          string.rep(" ", pad + 1),
          { cost, "dim" },
        }
      end
    end

    -- The active 5-hour billing block.
    local b = d.block
    if b then
      local line = { { "block   ", "dim" }, { money(b.costUSD), "warn" } }
      if b.projection and b.projection.remainingMinutes then
        local left = "  " .. duration(b.projection.remainingMinutes) .. " left"
        if LABEL + #money(b.costUSD) + #left <= width then
          line[#line + 1] = { left, "dim" }
        end
      end
      lines[#lines + 1] = line
      local rate = b.burnRate and b.burnRate.costPerHour
      if rate then
        local detail = money(rate) .. "/h"
        if b.projection and b.projection.totalCost then
          detail = detail .. " → " .. money(b.projection.totalCost)
        end
        lines[#lines + 1] = { string.rep(" ", LABEL), { fit(detail, width - LABEL), "dim" } }
      end
    else
      lines[#lines + 1] = { { "block   ", "dim" }, { "none active", "dim" } }
    end

    lines[#lines + 1] = { { "month   ", "dim" }, { money(d.month), "header" } }

    if cache.err then
      lines[#lines + 1] = { { fit("stale: " .. cache.err, width), "err" } }
    end
    return lines
  end,
}
