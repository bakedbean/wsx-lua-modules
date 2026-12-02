local H = dofile("tests/harness.lua")
local test, find, text, section = H.test, H.find, H.text, H.section

local function load(fixtures)
  H.reset(fixtures)
  local mod = H.load("stripe.lua")
  return mod, H.refresh(mod)
end

test("attention_lists_open_disputes_by_deadline", function()
  local _, lines = load()
  local att = section(lines, "Needs attention")
  local first = text(att[1])
  assert(first:find("$50.00", 1, true) and first:find("fraudulent", 1, true)
    and first:find("evidence due in 2d", 1, true), first)
  assert(not find(att, "Won Case"), "won dispute listed")
  local _, nodl = find(att, "No Deadline")
  local _, dated = find(att, "Alan Turing")
  assert(nodl and dated and nodl > dated, "null deadline should follow dated disputes")
end)

test("deadline_under_72h_is_highlighted", function()
  local _, lines = load()
  assert(H.style_of(find(lines, "Ada Lovelace"), "evidence due") == "attention")
  assert(H.style_of(find(lines, "Alan Turing"), "evidence due") ~= "attention")
end)

test("deadline_and_reason_survive_narrow_width", function()
  H.reset()
  local lines = H.refresh(H.load("stripe.lua"), 40)
  assert(find(lines, "evidence due in 2d"), "deadline clipped")
  assert(find(lines, "insufficient_funds"), "decline reason clipped")
end)

test("attention_lists_failures_from_last_7_days", function()
  local _, lines = load()
  local att = section(lines, "Needs attention")
  local row = find(att, "visa ••4242")
  assert(row and text(row):find("insufficient_funds", 1, true), "recent failure missing")
  assert(not find(att, "Old Failure"), "10-day-old failure listed")
end)

test("recent_shows_15_rows_with_status", function()
  local _, lines = load()
  local recent = section(lines, "Recent payments")
  assert(#recent == 15, "got " .. #recent)
  for _, s in ipairs({ "partially refunded", "refunded", "disputed", "pending", "failed", "succeeded" }) do
    assert(find(recent, s), "no " .. s .. " row")
  end
  assert(text(find(recent, "Part Refund")):find("partially refunded", 1, true))
  assert(text(find(recent, "Grace Hopper")):find("failed", 1, true))
end)

test("zero_decimal_currency", function()
  local _, lines = load()
  assert(find(lines, "¥1,500"), "JPY amount")
  assert(find(lines, "$1,234.56"), "USD thousands")
end)

test("missing_customer_shows_dash", function()
  local _, lines = load()
  local row = find(section(lines, "Recent payments"), "$3.00")
  assert(row and text(row):find("—", 1, true), row and text(row))
end)

test("empty_attention_is_calm", function()
  local _, lines = load("calm")
  local att = section(lines, "Needs attention")
  assert(#att == 1 and H.style_of(att[1], "Nothing needs attention") == "ok", text(att[1] or ""))
end)

test("missing_header_is_one_error_line", function()
  H.reset()
  H.env.HOME = "tests/fixtures/nohome"
  local mod = H.load("stripe.lua")
  local lines = H.refresh(mod)
  local row = find(lines, "stripe-header")
  assert(row and H.style_of(row, "stripe-header") == "err", table.concat(H.texts(lines), "\n"))
end)

test("failed_refresh_keeps_rows", function()
  local mod = load()
  H.env.STRIPE_FAIL = "1"
  H.now = H.now + 120
  local lines = H.refresh(mod)
  local row = find(lines, "401")
  assert(row and H.style_of(row, "401") == "err", "no error line")
  assert(find(lines, "Ada Lovelace"), "previous rows dropped")
end)

H.done()
