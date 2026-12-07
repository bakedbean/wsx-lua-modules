local H = dofile("tests/harness.lua")
local test, find, texts = H.test, H.find, H.texts

-- ccusage is stubbed here rather than on PATH: each test sets its days.
local cc = { calls = 0, argv = {} }
wsx.exec = function(argv)
  cc.calls = cc.calls + 1
  cc.argv[#cc.argv + 1] = argv
  if cc.missing and argv[1] == cc.missing then error("No such file or directory") end
  if cc.raw then return { code = 0, stdout = cc.raw, stderr = "", timed_out = false } end
  if cc.fail then return { code = 1, stdout = "", stderr = cc.fail, timed_out = false } end
  local rows = {}
  for period, n in pairs(cc.days or {}) do
    -- n split across the counted kinds, plus cache reads that must be left out.
    local input = n // 3
    local output = n // 3
    local create = n - input - output
    rows[#rows + 1] = ('{"period":"%s","inputTokens":%d,"outputTokens":%d,"cacheCreationTokens":%d,"cacheReadTokens":%d,"totalTokens":%d,"totalCost":1.5}')
      :format(period, input, output, create, n * 50, n * 51)
  end
  table.sort(rows)
  return { code = 0, stdout = '{"daily":[' .. table.concat(rows, ",") .. '],"totals":{}}', stderr = "", timed_out = false }
end

-- "YYYY-MM-DD" for `n` days from the fake now.
local function key(n)
  local t = os.date("*t", H.now)
  return os.date("%Y-%m-%d", os.time({ year = t.year, month = t.month, day = t.day + n, hour = 12 }))
end

local function setup(days)
  H.reset()
  cc.calls, cc.argv, cc.fail, cc.missing, cc.raw, cc.days = 0, {}, nil, nil, nil, days or {}
  return H.load("token_heatmap.lua")
end

-- The seven weekday rows: lines 3-9.
local function rows(lines)
  local out = {}
  for i = 3, 9 do out[#out + 1] = lines[i] end
  return out
end

-- Tile spans of a weekday row: days after today have none.
local function cells(row)
  local out = {}
  for i = 2, #row do
    if type(row[i]) == "table" then out[#out + 1] = row[i] end
  end
  return out
end

-- The hex color a tile's style ends with.
local function hex(sp) return sp[2]:match("#%x+") end

-- The cell for `n` days from now (n <= 0): its weekday row, counting
-- columns back from this week.
local function cell(lines, n)
  local wday = os.date("*t", os.time() + n * 86400).wday
  local today_wday = os.date("*t", os.time()).wday
  local weeks_back = (7 - today_wday - n) // 7
  local cs = cells(rows(lines)[wday])
  return cs[#cs - weeks_back]
end

test("a_year_fits_at_full_width", function()
  local mod = setup({ [key(0)] = 10 })
  local lines = mod.render({}, 200)
  assert(#lines == 10, #lines)
  assert(H.text(lines[1]) == "10 tokens in the last year", H.text(lines[1]))
  local wday = os.date("*t", os.time()).wday
  for d, r in ipairs(rows(lines)) do
    assert(#cells(r) == (d <= wday and 53 or 52), d .. ": " .. #cells(r))
    for _, c in ipairs(cells(r)) do assert(c[1] == "▀", c[1]) end
  end
  assert(H.text(lines[4]):sub(1, 4) == "Mon ")
  assert(H.text(lines[6]):sub(1, 4) == "Wed ")
  assert(H.text(lines[8]):sub(1, 4) == "Fri ")
end)

test("cache_reads_are_left_out", function()
  local mod = setup({ [key(0)] = 900 })
  local lines = mod.render({}, 200)
  assert(H.text(lines[1]) == "900 tokens in the last year", H.text(lines[1]))
  assert(find(lines, "today 900"))
end)

test("fetches_from_the_first_shown_sunday", function()
  local mod = setup()
  mod.render({}, 200)
  local argv = cc.argv[1]
  assert(argv[#argv - 1] == "--since", table.concat(argv, " "))
  local t = os.date("*t", os.time())
  local first = os.time({ year = t.year, month = t.month, day = t.day - (t.wday - 1) - 52 * 7, hour = 12 })
  assert(argv[#argv] == os.date("%Y%m%d", first), argv[#argv])
  assert(os.date("*t", first).wday == 1)
end)

test("quartiles_set_the_shade", function()
  local mod = setup({ [key(-1)] = 100, [key(-2)] = 200, [key(-3)] = 300, [key(-4)] = 4000 })
  local lines = mod.render({}, 200)
  assert(hex(cell(lines, -1)) == "#0e4429", cell(lines, -1)[2])
  assert(hex(cell(lines, -2)) == "#006d32", cell(lines, -2)[2])
  assert(hex(cell(lines, -3)) == "#26a641", cell(lines, -3)[2])
  assert(hex(cell(lines, -4)) == "#39d353", cell(lines, -4)[2])
  assert(cell(lines, -5)[2] == "dim #2d333b", cell(lines, -5)[2])
end)

test("theme_colors_come_before_hex_for_older_hosts", function()
  local mod = setup({ [key(-1)] = 100, [key(-2)] = 200, [key(-3)] = 300, [key(-4)] = 4000 })
  local lines = mod.render({}, 200)
  -- Older hosts ignore the hex word and keep the theme color before it.
  assert(cell(lines, -1)[2]:match("^ok #"), cell(lines, -1)[2])
  assert(cell(lines, -4)[2]:match("^ok bold #"), cell(lines, -4)[2])
  assert(cell(lines, -5)[2]:match("^dim #"), cell(lines, -5)[2])
end)

test("today_is_underlined_and_later_days_are_blank", function()
  local mod = setup({ [key(0)] = 5 })
  local lines = mod.render({}, 200)
  local today = cell(lines, 0)
  assert(today[2]:find("underline", 1, true), today[2])
  local cs = cells(rows(lines)[os.date("*t", os.time()).wday])
  assert(cs[#cs] == today, "today isn't the last tile in its row")
  assert(find(lines, "today 5"))
end)

test("months_label_the_week_they_start", function()
  local mod = setup()
  local lines = mod.render({}, 200)
  local months = H.text(lines[2])
  local count = 0
  for _ in months:gmatch("%a%a%a") do count = count + 1 end
  assert(count >= 12, months)
  assert(not months:find("%a%a%a%a"), "labels run together: " .. months)
end)

test("narrow_widths_show_fewer_weeks", function()
  local mod = setup({ [key(0)] = 1500000 })
  local lines = mod.render({}, 30)
  assert(#cells(rows(lines)[1]) == 13, #cells(rows(lines)[1]))
  for _, l in ipairs(texts(lines)) do assert(utf8.len(l) <= 30, l) end
  assert(H.text(lines[1]) == "1.5M tokens in the last 13 we…" or H.text(lines[1]) == "1.5M tokens, 13w", H.text(lines[1]))

  lines = mod.render({}, 12)
  assert(#cells(rows(lines)[1]) == 8, #cells(rows(lines)[1]))
  for _, l in ipairs(texts(lines)) do assert(utf8.len(l) <= 12, l) end
end)

test("caches_between_renders", function()
  local mod = setup()
  mod.render({}, 200)
  H.now = H.now + 60
  mod.render({}, 200)
  assert(cc.calls == 1, "refetched within the interval")
  H.now = H.now + 300
  mod.render({}, 200)
  assert(cc.calls == 2, "didn't refetch after the interval")
end)

test("errors_show_then_go_stale", function()
  local mod = setup()
  cc.fail = "boom"
  local lines = mod.render({}, 80)
  assert(#lines == 1 and H.text(lines[1]) == "boom" and lines[1][1][2] == "err")
  cc.fail = nil
  H.now = H.now + 300
  mod.render({}, 80)
  cc.fail = "boom again"
  H.now = H.now + 300
  lines = mod.render({}, 80)
  assert(#lines == 11 and H.text(lines[11]) == "stale: boom again", H.text(lines[#lines]))
end)

test("falls_back_to_bunx", function()
  local mod = setup()
  cc.missing = "ccusage"
  local lines = mod.render({}, 80)
  assert(#lines == 10, H.text(lines[1]))
  assert(cc.argv[2][1] == "bunx" and cc.argv[2][2] == "ccusage")
end)

test("malformed_output_is_an_error_and_keeps_good_data", function()
  local mod = setup({ [key(0)] = 7 })
  mod.render({}, 80)
  for _, raw in ipairs({
    '{"daily":[{"period":"2026-01-01","outputTokens":"oops"}]}',
    '{"daily":42}',
    '{"totals":{}}',
    '[1,2]',
  }) do
    cc.raw = raw
    H.now = H.now + 300
    local lines = mod.render({}, 80)
    assert(find(lines, "today 7"), "lost good data on " .. raw)
    assert(H.text(lines[#lines]):find("^stale: unexpected ccusage output"), raw .. ": " .. H.text(lines[#lines]))
  end
  cc.raw = "not json"
  H.now = H.now + 300
  local lines = mod.render({}, 80)
  assert(H.text(lines[#lines]):find("^stale: can't read ccusage output"), H.text(lines[#lines]))
end)

test("a_runner_that_disappears_falls_back", function()
  local mod = setup()
  mod.render({}, 80)
  assert(cc.argv[1][1] == "ccusage")
  cc.missing = "ccusage"
  H.now = H.now + 300
  local lines = mod.render({}, 80)
  assert(#lines == 10, H.text(lines[#lines]))
  assert(cc.argv[#cc.argv][1] == "bunx", cc.argv[#cc.argv][1])
end)

test("large_totals_fit_tiny_widths", function()
  for w = 1, 8 do
    local mod = setup({ [key(0)] = 123456789 })
    for _, l in ipairs(texts(mod.render({}, w))) do assert(utf8.len(l) <= w, w .. ": " .. l) end
  end
end)

test("fifty_two_weeks_isnt_called_a_year", function()
  local mod = setup({ [key(0)] = 10 })
  local lines = mod.render({}, 4 + 52 * 2 - 1)
  assert(H.text(lines[1]) == "10 tokens in the last 52 weeks", H.text(lines[1]))
end)

H.done()
