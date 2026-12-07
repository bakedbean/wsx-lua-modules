-- Daily coding-agent token usage from ccusage (https://github.com/ryoppippi/ccusage),
-- drawn as a contribution graph like the one on a GitHub profile: one column
-- per week, one row per weekday, newest week on the right. Each day is a
-- square tile (▀, with gaps on every side) in one of GitHub's five greens:
-- the days with any usage split into quarters, brighter for more tokens. As
-- many weeks are shown as fit, up to a year.
--
-- Press Tab to focus it, then h/l to move a week back or forward, K/J a day
-- back or forward (j and k belong to wsx), and t to go back to today. The
-- line under the graph shows the selected day: its tokens, how they split
-- into input, output and cache writes, and what it cost. The selected tile
-- is bracketed, [▀], and today is underlined.
--
-- The greens are hex colors, which need a wsx whose module styles accept
-- `#rrggbb`. Older ones ignore them and fall back to the theme: dim for no
-- usage and the theme's green for the rest. Edit SHADES to recolor.
-- Copy to ~/.config/wsx/modules/token_heatmap.lua and add "token_heatmap" to a
-- container, in a workspace's bar or a repo header's bar (it doesn't read `ctx`).
--
-- Uses `ccusage` if it's installed, and falls back to `bunx ccusage` and then
-- `npx -y ccusage`. The figures are the same for every workspace, so they're
-- fetched at most every REFRESH_SECS and shared between renders.

local REFRESH_SECS = 300
local MAX_WEEKS = 53
-- Cache reads are the agent rereading its context on every step: usually
-- over 90% of all tokens, so counting them mostly measures how long sessions
-- ran. Off counts input, output and cache creation; on adds cache reads.
local COUNT_CACHE_READS = false
local COUNTED = { "inputTokens", "outputTokens", "cacheCreationTokens" }
if COUNT_CACHE_READS then COUNTED[#COUNTED + 1] = "cacheReadTokens" end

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
  -- The runner that worked last time goes first, then the rest, so one that
  -- has since gone missing falls back instead of failing for good.
  local candidates = {}
  if runner then candidates[1] = runner end
  for _, r in ipairs(runners) do
    if r ~= runner then candidates[#candidates + 1] = r end
  end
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

-- Local midday `n` days after the date in `t`: midday keeps DST changes
-- from pushing a step onto the wrong day.
local function day(t, n)
  return os.time({ year = t.year, month = t.month, day = t.day + (n or 0), hour = 12 })
end

-- The Sunday that starts the earliest week the graph can show.
local function first_sunday(now)
  local t = os.date("*t", now)
  return day(t, -(t.wday - 1) - (MAX_WEEKS - 1) * 7)
end

-- The "YYYY-MM-DD" key `n` days after `key`.
local function shift(key, n)
  local y, m, d = key:match("^(%d+)-(%d+)-(%d+)$")
  return os.date("%Y-%m-%d", day({ year = tonumber(y), month = tonumber(m), day = tonumber(d) }, n))
end

-- The selected day, and the range the last render showed, which moves stay
-- inside. A nil key follows today, past midnight too.
local cursor = { key = nil, first = nil, today = nil }

local cache = { at = nil, days = nil, err = nil }

-- Each local day with usage, keyed "YYYY-MM-DD", for the last MAX_WEEKS
-- weeks: { n = counted tokens, input, output, write, read, cost }.
local function fetch(now)
  local since = os.date("%Y%m%d", first_sunday(now))
  local daily, err = ccusage({ "daily", "--json", "--offline", "--since", since })
  if not daily then return nil, err end
  -- Anything unexpected is an error, so it can't replace good data with zeros.
  if type(daily) ~= "table" or type(daily.daily) ~= "table" then
    return nil, "unexpected ccusage output: no daily list"
  end
  local days = {}
  for _, d in ipairs(daily.daily) do
    if type(d) ~= "table" or type(d.period) ~= "string" then
      return nil, "unexpected ccusage output: bad daily entry"
    end
    for _, field in ipairs({ "inputTokens", "outputTokens", "cacheCreationTokens", "cacheReadTokens", "totalCost" }) do
      if type(d[field] or 0) ~= "number" then return nil, "unexpected ccusage output: bad " .. field end
    end
    local n = 0
    for _, field in ipairs(COUNTED) do n = n + (d[field] or 0) end
    local day = days[d.period] or { n = 0, input = 0, output = 0, write = 0, read = 0, cost = 0 }
    day.n = day.n + n
    day.input = day.input + (d.inputTokens or 0)
    day.output = day.output + (d.outputTokens or 0)
    day.write = day.write + (d.cacheCreationTokens or 0)
    day.read = day.read + (d.cacheReadTokens or 0)
    day.cost = day.cost + (d.totalCost or 0)
    days[d.period] = day
  end
  return days
end

-- 1234 → "1.2K", 5600000 → "5.6M".
local function short(n)
  for _, u in ipairs({ { 1e12, "T" }, { 1e9, "B" }, { 1e6, "M" }, { 1e3, "K" } }) do
    if n >= u[1] then
      local v = n / u[1]
      return (v >= 100 and string.format("%.0f", v) or string.format("%.1f", v)) .. u[2]
    end
  end
  return tostring(math.floor(n))
end

-- Cuts `s` to `n` characters, ending with "…" when it was longer.
local function fit(s, n)
  if n <= 0 then return "" end
  if utf8.len(s) <= n then return s end
  if n == 1 then return "…" end
  return s:sub(1, utf8.offset(s, n) - 1) .. "…"
end

local TILE = "▀" -- the top half of a cell: about square, with a gap below
-- Style per level, 0 (no usage) to 4: a theme color for hosts without hex
-- support, then the hex color, which wins where it's understood.
local SHADES = {
  [0] = "dim #2d333b",
  "ok #0e4429",
  "ok #006d32",
  "ok #26a641",
  "ok bold #39d353",
}
local LABEL = 4 -- width of the "Mon " column
local DAY_LABELS = { [2] = "Mon", [4] = "Wed", [6] = "Fri" } -- by os.date wday

-- Upper bounds of levels 1-3: the quartiles of the days with any usage, as
-- GitHub does, so one huge day doesn't wash out the rest.
local function thresholds(values)
  table.sort(values)
  local function at(q) return values[math.max(1, math.ceil(#values * q))] or 0 end
  return { at(0.25), at(0.5), at(0.75) }
end

local function level(n, th)
  if not n or n <= 0 then return 0 end
  for i, t in ipairs(th) do
    if n <= t then return i end
  end
  return 4
end

-- "Thu Dec 3  213K  in 41K · out 45K · write 123K · $3.00", cut down to
-- what fits in `width`. Returns the spans and how wide they are.
local function day_line(d, key, width)
  local ts = day({ year = tonumber(key:sub(1, 4)), month = tonumber(key:sub(6, 7)), day = tonumber(key:sub(9, 10)) })
  local date = os.date("%a %b ", ts) .. tonumber(os.date("%d", ts))
  -- Drop the weekday before the total.
  if d and d.n > 0 and #date + 2 + #short(d.n) > width then date = date:sub(5) end
  local spans = { { fit(date, width), "header" } }
  local used = utf8.len(spans[1][1])
  local function add(text, style)
    if used + utf8.len(text) > width then return false end
    spans[#spans + 1] = { text, style }
    used = used + utf8.len(text)
    return true
  end
  if not d or d.n <= 0 then
    add("  no usage", "dim")
    return spans, used
  end
  if not add("  " .. short(d.n), "ok bold") then return spans, used end
  local parts = { "in " .. short(d.input), "out " .. short(d.output), "write " .. short(d.write) }
  if COUNT_CACHE_READS then parts[#parts + 1] = "read " .. short(d.read) end
  parts[#parts + 1] = string.format("$%.2f", d.cost)
  for i, p in ipairs(parts) do
    if not add((i == 1 and "  " or " · ") .. p, "dim") then break end
  end
  return spans, used
end

-- The graph for the weeks that fit in `width`, ending with this week.
local function graph(days, now, width)
  -- Cells are a glyph and a gap; when even a few weeks won't fit that way,
  -- drop the gap.
  local cell = 2
  local weeks = math.min(MAX_WEEKS, (width - LABEL + 1) // cell)
  if weeks < 8 then
    cell = 1
    weeks = math.min(MAX_WEEKS, width - LABEL)
  end
  if weeks < 1 then return { { { fit("too narrow", width), "dim" } } } end

  local today = os.date("*t", now)
  local today_key = os.date("%Y-%m-%d", now)
  local start = day(today, -(today.wday - 1) - (weeks - 1) * 7)
  local start_t = os.date("*t", start)
  local first_key = os.date("%Y-%m-%d", start)
  cursor.first, cursor.today = first_key, today_key
  local sel = cursor.key or today_key
  if sel < first_key then sel = first_key end
  if sel > today_key then sel = today_key end

  -- Every shown day, by column then row; nil past today.
  local cols, total, used = {}, 0, {}
  for w = 1, weeks do
    local col = {}
    for d = 1, 7 do
      local ts = day(start_t, (w - 1) * 7 + d - 1)
      local key = os.date("%Y-%m-%d", ts)
      if key > today_key then break end
      local n = days[key] and days[key].n or 0
      col[d] = { key = key, n = n, ts = ts }
      total = total + n
      if n > 0 then used[#used + 1] = n end
    end
    cols[w] = col
  end
  local th = thresholds(used)

  local lines = {}
  -- 53 weeks always cover a year; 52 can fall a few days short.
  local amount = fit(short(total), width)
  local caption = " tokens in " .. (weeks == MAX_WEEKS and "the last year" or ("the last " .. weeks .. " weeks"))
  if #amount + #caption > width then caption = " tokens, " .. weeks .. "w" end
  lines[#lines + 1] = {
    { amount, "ok bold" },
    { fit(caption, width - utf8.len(amount)), "dim" },
  }

  -- Month names over the first week that starts in each month, skipped where
  -- they'd run into the previous one.
  local months, free = { string.rep(" ", LABEL) }, LABEL
  local pos = LABEL
  local last_month
  for w = 1, weeks do
    local m = os.date("*t", cols[w][1].ts).month
    if m ~= last_month then
      local name = os.date("%b", cols[w][1].ts)
      local x = LABEL + (w - 1) * cell
      if x >= free and x + #name <= width then
        months[#months + 1] = string.rep(" ", x - pos)
        months[#months + 1] = { name, "dim" }
        pos = x + #name
        free = pos + 1
      end
      last_month = m
    end
  end
  lines[#lines + 1] = months

  for d = 1, 7 do
    local line = { { string.format("%-" .. LABEL .. "s", DAY_LABELS[d] or ""), "dim" } }
    for w = 1, weeks do
      local c = cols[w][d]
      local gap = (cell == 2 and w < weeks) and " " or ""
      if not c then
        line[#line + 1] = " " .. gap
      else
        local lv = level(c.n, th)
        local style = SHADES[lv]
        local selected = c.key == sel
        if cell == 1 then
          -- No gaps to put brackets in: underline the selection instead.
          if selected then style = style .. " underline" end
        elseif c.key == today_key then
          style = style .. " underline"
        end
        if selected and cell == 2 then
          -- The gap before the tile (or the label's last column) opens the bracket.
          if w == 1 then
            line[1][1] = line[1][1]:sub(1, LABEL - 1)
          else
            line[#line] = nil
          end
          line[#line + 1] = { "[", "header" }
        end
        line[#line + 1] = { TILE, style }
        if selected and cell == 2 then
          if gap ~= "" or LABEL + weeks * cell <= width then line[#line + 1] = { "]", "header" } end
        elseif gap ~= "" then
          line[#line + 1] = gap
        end
      end
    end
    lines[#lines + 1] = line
  end

  -- The selected day on the left, the key on the right when there's room.
  local footer, footer_width = day_line(days[sel], sel, width)
  footer.id = "day"
  local key = { { "Less ", "dim" } }
  for lv = 0, 4 do
    key[#key + 1] = { TILE, SHADES[lv] }
    key[#key + 1] = " "
  end
  key[#key + 1] = { "More", "dim" }
  local key_width = 5 + 5 * 2 + 4
  local used_width = LABEL + weeks * cell - (cell == 2 and 1 or 0)
  local room = math.min(width, used_width) - footer_width - key_width
  if room >= 1 then
    footer[#footer + 1] = string.rep(" ", room)
    for _, s in ipairs(key) do footer[#footer + 1] = s end
  end
  lines[#lines + 1] = footer
  return lines
end

-- Moves the selection `n` days, staying within what the graph last showed:
-- forward stops at today, back past the first week does nothing.
local function move(n)
  local today = cursor.today or os.date("%Y-%m-%d", os.time())
  local to = shift(cursor.key or today, n)
  if to > today then to = today end
  if cursor.first and to < cursor.first then return end
  cursor.key = to ~= today and to or nil
end

return {
  title = "TOKENS",
  description = "Daily agent token usage from ccusage, as a contribution graph",
  scope = "both",
  interval = REFRESH_SECS,

  render = function(ctx, width)
    local now = os.time()
    if not cache.at or now - cache.at >= REFRESH_SECS then
      local days, err = fetch(now)
      cache.at = now
      if days then cache.days, cache.err = days, nil else cache.err = err end
    end

    if not cache.days then
      return { { { fit(cache.err or "no data", width), "err" } } }
    end
    local lines = graph(cache.days, now, width)
    if cache.err then
      lines[#lines + 1] = { { fit("stale: " .. cache.err, width), "err" } }
    end
    return lines
  end,

  actions = {
    h = { label = "-wk", run = function() move(-7) end },
    l = { label = "+wk", run = function() move(7) end },
    K = { label = "-day", run = function() move(-1) end },
    J = { label = "+day", run = function() move(1) end },
    t = { label = "today", run = function() cursor.key = nil end },
  },
}
