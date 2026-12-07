local H = dofile("tests/harness.lua")
local test, find, texts = H.test, H.find, H.texts

-- ccusage is stubbed here rather than on PATH: each test sets its days.
local cc = { calls = 0, argv = {} }
wsx.exec = function(argv)
  cc.calls = cc.calls + 1
  cc.argv[#cc.argv + 1] = argv
  if cc.missing and argv[1] == cc.missing then error("No such file or directory") end
  if cc.fail then return { code = 1, stdout = "", stderr = cc.fail, timed_out = false } end
  local rows = {}
  for period, n in pairs(cc.days or {}) do
    rows[#rows + 1] = ('{"period":"%s","totalTokens":%d,"totalCost":1.5}'):format(period, n)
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
  cc.calls, cc.argv, cc.fail, cc.missing, cc.days = 0, {}, nil, nil, days or {}
  return H.load("token_heatmap.lua")
end

-- The seven weekday rows: lines 3-9.
local function rows(lines)
  local out = {}
  for i = 3, 9 do out[#out + 1] = lines[i] end
  return out
end

-- Cell spans of a weekday row, without the label.
local function cells(row)
  local out = {}
  for i = 2, #row do out[#out + 1] = row[i] end
  return out
end

local function glyph(sp) return (type(sp) == "table" and sp[1] or sp):gsub(" ", "") end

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
  for _, r in ipairs(rows(lines)) do assert(#cells(r) == 53, #cells(r)) end
  assert(H.text(lines[4]):sub(1, 4) == "Mon ")
  assert(H.text(lines[6]):sub(1, 4) == "Wed ")
  assert(H.text(lines[8]):sub(1, 4) == "Fri ")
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
  assert(glyph(cell(lines, -1)) == "░", glyph(cell(lines, -1)))
  assert(glyph(cell(lines, -2)) == "▒", glyph(cell(lines, -2)))
  assert(glyph(cell(lines, -3)) == "▓", glyph(cell(lines, -3)))
  assert(glyph(cell(lines, -4)) == "█", glyph(cell(lines, -4)))
  assert(cell(lines, -4)[2] == "ok bold", cell(lines, -4)[2])
  local empty = cell(lines, -5)
  assert(glyph(empty) == "·" and empty[2] == "dim", glyph(empty))
end)

test("today_is_underlined_and_later_days_are_blank", function()
  local mod = setup({ [key(0)] = 5 })
  local lines = mod.render({}, 200)
  local today = cell(lines, 0)
  assert(today[2]:find("underline", 1, true), today[2])
  local wday = os.date("*t", os.time()).wday
  for d = wday + 1, 7 do
    local cs = cells(rows(lines)[d])
    assert(glyph(cs[#cs]) == "", "day after today drawn: " .. d)
  end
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
  for _, r in ipairs(rows(lines)) do assert(#cells(r) == 13, #cells(r)) end
  for _, l in ipairs(texts(lines)) do assert(utf8.len(l) <= 30, l) end
  assert(H.text(lines[1]) == "1.5M tokens in the last 13 we…" or H.text(lines[1]) == "1.5M tokens, 13w", H.text(lines[1]))

  lines = mod.render({}, 12)
  for _, r in ipairs(rows(lines)) do assert(#cells(r) == 8, #cells(r)) end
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

H.done()
