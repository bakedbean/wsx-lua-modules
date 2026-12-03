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

test("failure_beyond_latest_100_charges_is_flagged", function()
  local _, lines = load()
  assert(find(section(lines, "Needs attention"), "Deep Failure"), "failure outside the charges page missing")
end)

test("failure_missing_from_search_is_still_flagged", function()
  local _, lines = load("lagged")
  local att = section(lines, "Needs attention")
  assert(find(att, "Grace Hopper"), "list-API failure not merged while Search lags")
  assert(not find(att, "Nothing needs attention"), "calm message beside a known failure")
end)

test("search_failure_keeps_other_sections", function()
  H.reset()
  H.env.STRIPE_FAIL_ENDPOINT = "charges_search"
  local lines = H.refresh(H.load("stripe.lua"))
  local att = section(lines, "Needs attention")
  assert(find(att, "Ada Lovelace"), "disputes dropped")
  assert(find(att, "Grace Hopper"), "list failures not used as fallback")
  assert(#section(lines, "Recent payments") == 15, "recent dropped")
  local note = find(lines, "search")
  assert(note and H.style_of(note, "search") == "warn", table.concat(H.texts(lines), "\n"))
end)

test("open_dispute_on_second_page_is_listed", function()
  local _, lines = load("paged")
  assert(find(section(lines, "Needs attention"), "Late Page"), "second page not fetched")
end)

test("requests_follow_stripe_contract", function()
  load()
  local reqs = H.requests()
  local search, disputes = nil, nil
  for _, r in ipairs(reqs) do
    assert(r:find("Stripe-Version: 2024-06-20", 1, true), "no pinned version: " .. r)
    if r:find("/charges/search", 1, true) then search = r end
    if r:find("/disputes", 1, true) then disputes = r end
  end
  assert(disputes and disputes:find("expand%5B%5D=data.charge.customer", 1, true), "disputes not expanded")
  for _, r in ipairs(reqs) do
    if r:find("/charges", 1, true) then
      assert(r:find("expand%5B%5D=data.customer", 1, true), "charges without customer: " .. r)
    end
  end
  local q = search and search:match("[?&]query=([^&%s]+)")
  q = q and q:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end)
  local want = "status:'failed' AND created>" .. (H.now - 7 * 86400)
  assert(q == want, "query: " .. tostring(q))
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

test("payer_from_customer_record", function()
  local _, lines = load()
  assert(find(section(lines, "Recent payments"), "Acme Corp"), "charge payer not taken from customer")
  assert(find(section(lines, "Needs attention"), "Alan Turing"), "dispute payer not taken from customer")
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

test("o_opens_live_payment", function()
  local mod = load()
  mod.actions.o.run({}, "ch_jpy")
  assert(H.opened()[1] == "https://dashboard.stripe.com/payments/pi_ch_jpy", tostring(H.opened()[1]))
end)

test("o_opens_test_dispute", function()
  local mod = load()
  mod.actions.o.run({}, "dp_b")
  assert(H.opened()[1] == "https://dashboard.stripe.com/test/disputes/dp_b", tostring(H.opened()[1]))
end)

test("o_on_attention_failure_row", function()
  local mod = load()
  mod.actions.o.run({}, "failed:ch_fail1")
  assert(H.opened()[1] == "https://dashboard.stripe.com/payments/pi_ch_fail1", tostring(H.opened()[1]))
end)

test("enter_creates_stripe_workspace", function()
  local mod = load()
  mod.actions.enter.run({}, "dp_a")
  local c = H.created[1]
  assert(#H.created == 1 and c.tags[1] == "stripe" and #c.tags == 1, "tags")
  assert(c.name == "dp-a", c.name)
  for _, want in ipairs({ "$50.00", "fraudulent", "Ada Lovelace", "due in 2d",
                          "https://dashboard.stripe.com/disputes/dp_a" }) do
    assert(c.prompt:find(want, 1, true), "prompt lacks " .. want .. ":\n" .. c.prompt)
  end
end)

test("enter_on_failed_charge", function()
  local mod = load()
  mod.actions.enter.run({}, "failed:ch_fail1")
  local c = H.created[1]
  assert(c.name == "ch-fail1", c.name)
  assert(c.prompt:find("insufficient_funds", 1, true) and c.prompt:find("Grace Hopper", 1, true), c.prompt)
end)

test("action_on_vanished_id_errors", function()
  local mod = load()
  local ok, e = pcall(mod.actions.o.run, {}, "ch_gone")
  assert(not ok and tostring(e):find("next refresh", 1, true), tostring(e))
end)

test("r_fetches_before_the_interval", function()
  local mod = load()
  local before = #H.requests()
  H.now = H.now + 10
  mod.actions.r.run({}, "ch_jpy")
  local first = mod.render({}, 200)
  assert(find(first, "refreshing"), "no refreshing line")
  mod.render({}, 200)
  assert(#H.requests() > before, "r didn't fetch")
end)

test("r_works_with_no_rows_and_open_says_why", function()
  H.reset()
  H.env.STRIPE_FAIL = "1"
  local mod = H.load("stripe.lua")
  local lines = H.refresh(mod)
  local ids = {}
  for _, l in ipairs(lines) do if type(l) == "table" and l.id then ids[#ids + 1] = l.id end end
  assert(#ids == 1, "want one selectable line, got " .. #ids)
  local ok, e = pcall(mod.actions.o.run, {}, ids[1])
  assert(not ok and tostring(e):find("r refreshes", 1, true), tostring(e))
  H.env.STRIPE_FAIL = nil
  H.now = H.now + 10
  mod.actions.r.run({}, ids[1])
  lines = H.refresh(mod)
  assert(find(lines, "Ada Lovelace"), "didn't recover")
end)

test("r_too_soon_after_a_fetch_says_so", function()
  local mod = load()
  local before = #H.requests()
  H.now = H.now + 9
  local ok, e = pcall(mod.actions.r.run, {}, "ch_jpy")
  assert(not ok and tostring(e):find("9s ago", 1, true), tostring(e))
  mod.render({}, 200)
  mod.render({}, 200)
  assert(#H.requests() == before, "fetched anyway")
end)

H.done()
