-- Stripe payments, failures first. "Needs attention" lists open disputes
-- (soonest evidence deadline first, highlighted under 72 hours) and charges
-- that failed in the last 7 days with the decline reason. "Recent payments"
-- lists the latest 15 charges with amount, payment type and status
-- (succeeded, failed, pending, refunded, partially refunded, disputed).
--
-- Copy to ~/.config/wsx/modules/stripe.lua and add "stripe" to a container
-- (a workspace's bar or a repo header's bar). Create a restricted key
-- (Stripe Dashboard > Developers > API keys > Create restricted key) with
-- Charges: Read, Disputes: Read and Customers: Read, and put it in a header
-- file only you can read, so it never shows up in `ps`:
--
--   (umask 077; printf 'Authorization: Bearer <key>\n' > ~/.config/wsx/stripe-header)
--
-- Needs `curl` and `jq`. Checks up to 500 recent disputes and up to 100
-- failed charges from the last week (Charges Search, merged with the latest
-- 100 charges since Search trails new charges). Where Search isn't offered
-- (e.g. India), a note says failures come from the latest 100 charges only.
-- A note also says when either limit was hit.
-- Tab to the module, pick a row with j/k: `o` opens it in the Stripe
-- dashboard, Enter starts a workspace tagged "stripe" with its details as
-- the agent's first prompt. `r` fetches again now rather than waiting out
-- the 2 minutes between fetches (at most every 10 seconds).

local API = "https://api.stripe.com/v1"
local HEADER = (os.getenv("HOME") or "") .. "/.config/wsx/stripe-header"
local EVERY = 120 -- seconds between fetches
local SOONEST = 10 -- seconds after a fetch before `r` fetches again
local FAILED_WINDOW = 7 * 86400 -- failures younger than this need attention
local RECENT = 15 -- rows under "Recent payments"
local URGENT = 72 * 3600 -- evidence deadlines closer than this are highlighted
local DISPUTE_PAGES = 5 -- pages of 100 disputes checked for open ones
local VERSION = "2024-06-20" -- Search needs 2020-08-27 or later; pin it over the account default

-- The payer: the Customer record's name (expanded by the requests), then
-- the card's billing details. Many charges have no billing details.
local PAYER = [[
  def payer: (if (.customer | type) == "object" then .customer else {} end) as $cu
    | $cu.name // .billing_details.name // $cu.email // .billing_details.email
      // .receipt_email // "";
]]
local OPEN_DISPUTES = PAYER .. [[
  .data[]
  | select(.status == "needs_response" or .status == "warning_needs_response")
  | (if (.charge | type) == "object" then .charge else {} end) as $c
  | [.id, (if .livemode then "1" else "" end), .amount, .currency, (.reason // ""),
     (.evidence_details.due_by // ""),
     ($c | payer),
     (.payment_intent // $c.payment_intent // "")]
  | @tsv
]]
-- Status precedence: a dispute or refund matters more than the charge
-- having once succeeded.
local CHARGES = PAYER .. [[
  def kind: .payment_method_details as $p
    | if $p == null then ""
      elif $p.type == "card" and $p.card then "\($p.card.brand) ••\($p.card.last4)"
      else $p.type end;
  def state: if .disputed then "disputed" elif .refunded then "refunded"
    elif (.amount_refunded // 0) > 0 then "partially refunded" else .status end;
  .data[]
  | [.id, (.payment_intent // ""), (if .livemode then "1" else "" end), .amount, .currency,
     kind, state, payer,
     (.outcome.reason // .failure_code // ""), .created]
  | @tsv
]]

local ZERO_DECIMAL = {}
for c in ("bif clp djf gnf jpy kmf krw mga pyg rwf ugx vnd vuv xaf xof xpf"):gmatch("%a+") do
  ZERO_DECIMAL[c] = true
end
local SYMBOLS = { usd = "$", eur = "€", gbp = "£", jpy = "¥" }
local STATUS_STYLE = {
  succeeded = "ok", failed = "err", pending = "dim", disputed = "attention",
  refunded = "warn", ["partially refunded"] = "warn",
}

local attention, recent, by_id, notes, fetched_at, err = {}, {}, {}, {}, 0, nil
local pending, loaded = false, false

-- GET `path` and run `filter` over it; returns jq's output or nil and an
-- error. Not `curl | jq`: without pipefail a failed curl would look like
-- an empty result.
-- Output ends with a "#more\t<last id>" line when Stripe has more pages.
local function get(path, filter)
  local script = '[ -r "$1" ] || { echo "no Stripe key at $1 (see stripe.lua)" >&2; exit 1; }; '
    .. 'out=$(curl -sSf -H @"$1" -H "Stripe-Version: $4" "$2") || exit $?; printf "%s" "$out" | jq -r "$3"'
  filter = "(" .. filter .. [[), (if .has_more then "#more\t\(.data[-1].id // "")" else empty end)]]
  local r = wsx.exec({ "sh", "-c", script, "sh", HEADER, API .. path, filter, VERSION }, { timeout = 15 })
  if r.timed_out then return nil, "Stripe didn't answer in time" end
  if r.code ~= 0 then return nil, (r.stderr:match("[^\n]+") or "Stripe fetch failed") end
  return r.stdout
end

-- Undo jq's @tsv escaping in one field.
local TSV_ESCAPES = { ["\\"] = "\\", t = " ", n = " ", r = " " }
local function unescape(field)
  return (field:gsub("\\(.)", function(c) return TSV_ESCAPES[c] or "\\" .. c end))
end

local function fields(line, n)
  local out = {}
  for f in (line .. "\t"):gmatch("([^\t]*)\t") do out[#out + 1] = unescape(f) end
  if #out < n then return nil end
  return table.unpack(out, 1, n)
end

local function commas(n)
  return (tostring(n):reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", ""))
end

-- Stripe amounts are in the currency's smallest unit; zero-decimal
-- currencies (JPY etc.) have no minor unit.
local function money(amount, currency)
  local cur = currency:lower()
  local body = ZERO_DECIMAL[cur] and commas(amount)
    or commas(amount // 100) .. "." .. ("%02d"):format(amount % 100)
  local sym = SYMBOLS[cur]
  return sym and sym .. body or body .. " " .. cur:upper()
end

local function span(secs)
  if secs < 3600 then return math.max(1, secs // 60) .. "m" end
  if secs < 86400 then return secs // 3600 .. "h" end
  return secs // 86400 .. "d"
end

local function int(s) return math.tointeger(tonumber(s)) end

-- The id to page after, if `out` (from get) says more pages exist.
local function more(out)
  local after = out:match("#more\t([^\n]*)")
  if after == nil then return nil end
  return after ~= "" and after or false
end

-- Charges from CHARGES output, newest first.
local function parse_charges(out)
  local charges = {}
  for line in out:gmatch("[^\n]+") do
    local id, pi, live, amount, cur, kind, status, customer, reason, created = fields(line, 10)
    if id and int(amount) then
      charges[#charges + 1] = {
        kind = "charge", id = id, payment_intent = pi, live = live ~= "", amount = int(amount),
        currency = cur, type = kind, status = status, customer = customer, reason = reason,
        created = int(created) or 0,
      }
    end
  end
  table.sort(charges, function(a, b) return a.created > b.created end)
  return charges
end

-- Returns the attention list, recent list, id index and notes (warnings
-- that the attention list may be incomplete), or nil and an error.
local function fetch()
  local notes = {}
  local dout, after, pages = "", nil, 0
  repeat
    local out, e = get("/disputes?limit=100&expand%5B%5D=data.charge.customer"
      .. (after and "&starting_after=" .. after or ""), OPEN_DISPUTES)
    if not out then return nil, e end
    dout, pages, after = dout .. out, pages + 1, more(out)
  until not after or pages >= DISPUTE_PAGES
  if after ~= nil then
    notes[#notes + 1] = "only the latest " .. DISPUTE_PAGES * 100 .. " disputes checked"
  end
  local cout, e = get("/charges?limit=100&expand%5B%5D=data.customer", CHARGES)
  if not cout then return nil, e end

  local disputes, failures, latest, index = {}, {}, {}, {}
  for line in dout:gmatch("[^\n]+") do
    local id, live, amount, cur, reason, due, customer, pi = fields(line, 8)
    if id and int(amount) then
      local d = {
        kind = "dispute", id = id, live = live ~= "", amount = int(amount), currency = cur,
        reason = reason, due = int(due), customer = customer, payment_intent = pi,
      }
      disputes[#disputes + 1] = d
      index[id] = d
    end
  end
  -- Disputes without a deadline sort after every dated one.
  table.sort(disputes, function(a, b)
    if (a.due == nil) ~= (b.due == nil) then return b.due == nil end
    if a.due == nil then return a.id < b.id end
    return a.due < b.due
  end)

  local now = os.time()
  local recent_charges = parse_charges(cout)
  -- Search reaches past the latest 100 charges but trails writes (up to an
  -- hour in outages) and isn't offered everywhere, so the list's failures
  -- are merged in and a Search error only adds a note.
  local query = ("status:'failed' AND created>%d"):format(now - FAILED_WINDOW)
  local fout, ferr = get("/charges/search?limit=100&expand%5B%5D=data.customer&query=" .. query:gsub("[^%w]", function(ch)
    return ("%%%02X"):format(ch:byte())
  end), CHARGES)
  local candidates = {}
  if fout then
    candidates = parse_charges(fout)
    if more(fout) ~= nil then notes[#notes + 1] = "over 100 failures this week; newest 100 shown" end
  else
    notes[#notes + 1] = "failures from the latest 100 charges only; search failed: " .. ferr
  end
  for _, c in ipairs(recent_charges) do candidates[#candidates + 1] = c end
  table.sort(candidates, function(a, b) return a.created > b.created end)
  for _, c in ipairs(candidates) do
    local key = "failed:" .. c.id
    if c.status == "failed" and now - c.created < FAILED_WINDOW and not index[key] then
      failures[#failures + 1] = c
      -- Its own id: a charge listed in both sections would otherwise
      -- share an id across rows, and the cursor follows ids.
      index[key] = c
    end
  end
  for _, c in ipairs(recent_charges) do
    if #latest >= RECENT then break end
    latest[#latest + 1] = c
    index[c.id] = c
  end

  local att = {}
  for _, d in ipairs(disputes) do att[#att + 1] = d end
  for _, c in ipairs(failures) do att[#att + 1] = c end
  return att, latest, index, notes
end

local function len(text) return utf8.len(text) or #text end

-- Rows lead with what to act on (deadline, decline reason) so a narrow
-- bar clips the customer, not the urgency.
-- Cut a row of { text, style } spans to `width` columns, ending in "…".
local function clip(spans, width)
  local out, used = {}, 0
  for _, sp in ipairs(spans) do
    local n = len(sp[1])
    if used + n > width then
      local room = width - used - 1
      if room > 0 then
        out[#out + 1] = { sp[1]:sub(1, (utf8.offset(sp[1], room + 1) or #sp[1] + 1) - 1) .. "…", sp[2] }
      elseif width > used then
        out[#out + 1] = "…"
      end
      break
    end
    out[#out + 1] = sp[2] and sp or sp[1]
    used = used + n
  end
  return out
end

local function who(item) return item.customer ~= "" and item.customer or "—" end

-- A dispute's evidence deadline as a { text, style } span.
local function deadline(d, now)
  if not d.due then return { "no deadline", "dim" } end
  if d.due <= now then return { "evidence overdue", "attention" } end
  local left = d.due - now
  return { "evidence due in " .. span(left), left < URGENT and "attention" or "warn" }
end

local function dispute_row(d, now)
  return {
    { "⚠ ", "attention" }, { money(d.amount, d.currency) .. " ", "header" }, deadline(d, now),
    { " · " .. (d.reason ~= "" and d.reason or "dispute") .. " · " .. who(d) },
  }
end

local function failure_row(c, now)
  local row = { { "✗ ", "err" }, { money(c.amount, c.currency) .. " ", "header" },
    { c.reason ~= "" and c.reason or "failed", "warn" },
    { " · " .. span(math.max(0, now - c.created)) .. " ago", "dim" },
    { " · " .. (c.type ~= "" and c.type or "?") .. " · " .. who(c) } }
  return row
end

local function recent_row(c, now)
  return {
    { money(c.amount, c.currency), "header" },
    { " " .. c.status, STATUS_STYLE[c.status] or "dim" },
    { " · " .. (c.type ~= "" and c.type or "?") .. " · " .. who(c) },
    { " · " .. span(math.max(0, now - c.created)) .. " ago", "dim" },
  }
end

local opener -- "open" on macOS, "xdg-open" elsewhere; set on first use

-- The id `render` gives its first line when no row has one (an error or an
-- empty list): wsx only runs a key with a row selected, so without it `r`
-- couldn't refresh.
local REFRESH = "refresh"

local function selectable(lines)
  for _, l in ipairs(lines) do
    if type(l) == "table" and l.id then return lines end
  end
  if type(lines[1]) == "string" then lines[1] = { { lines[1] } } end
  if lines[1] then lines[1].id = REFRESH end
  return lines
end

local function item(id)
  local it = by_id[id]
  if not it then error(id .. " is gone; wait for the next refresh") end
  return it
end

-- The Stripe dashboard page for a dispute or charge; test-mode objects
-- live under /test/.
local function link(it)
  local base = "https://dashboard.stripe.com/" .. (it.live and "" or "test/")
  if it.kind == "dispute" then return base .. "disputes/" .. it.id end
  return base .. "payments/" .. (it.payment_intent ~= "" and it.payment_intent or it.id)
end

local function prompt(it)
  local now = os.time()
  local text
  if it.kind == "dispute" then
    local when = deadline(it, now)[1]
    if it.due then when = when .. " (" .. os.date("%Y-%m-%d %H:%M", it.due) .. ")" end
    text = ("Investigate Stripe dispute %s: %s, reason %s, customer %s, %s."):format(
      it.id, money(it.amount, it.currency), it.reason ~= "" and it.reason or "unknown", who(it), when)
  else
    text = ("Investigate Stripe charge %s: %s %s, %s, customer %s, %s ago."):format(
      it.id, money(it.amount, it.currency), it.status, it.type ~= "" and it.type or "unknown type",
      who(it), span(math.max(0, now - it.created)))
    if it.reason ~= "" then text = text .. " Decline reason: " .. it.reason .. "." end
  end
  return text .. "\n\nDashboard: " .. link(it)
end

return {
  title = "STRIPE",
  description = "Open disputes and failed payments first, then recent payments",
  scope = "both",
  -- wsx keeps a module's last output on screen while it renders, so a due
  -- fetch first renders the "refreshing" line and runs on the next tick.
  interval = 1,

  render = function(ctx, width)
    if pending then
      pending = false
      fetched_at = os.time()
      local att, latest, index, warnings = fetch()
      loaded = true
      if att then
        attention, recent, by_id, notes, err = att, latest, index, warnings, nil
      else
        err = latest
      end
    elseif os.time() - fetched_at >= EVERY then
      pending = true
    end

    if pending and not loaded then
      return selectable({ clip({ { "⟳ loading payments…", "dim" } }, width) })
    end
    local lines = {}
    if pending then lines[#lines + 1] = clip({ { "⟳ refreshing…", "dim" } }, width) end
    if err then lines[#lines + 1] = clip({ { err, "err" } }, width) end

    local now = os.time()
    local function add(spans, id)
      local row = clip(spans, width)
      row.id = id
      lines[#lines + 1] = row
    end

    lines[#lines + 1] = clip({ { "Needs attention (" .. #attention .. ")", "header" } }, width)
    for _, n in ipairs(notes) do add({ { n, "warn" } }) end
    if #attention == 0 and #notes == 0 and loaded and not err then
      add({ { "Nothing needs attention", "ok" } })
    end
    for _, item in ipairs(attention) do
      if item.kind == "dispute" then
        add(dispute_row(item, now), item.id)
      else
        add(failure_row(item, now), "failed:" .. item.id)
      end
    end

    lines[#lines + 1] = ""
    lines[#lines + 1] = clip({ { "Recent payments (" .. #recent .. ")", "header" } }, width)
    for _, c in ipairs(recent) do add(recent_row(c, now), c.id) end
    return selectable(lines)
  end,

  actions = {
    enter = {
      label = "start workspace",
      run = function(ctx, id)
        if id == REFRESH then error("nothing to open here; r refreshes") end
        local it = item(id)
        wsx.create_workspace({
          name = it.id:lower():gsub("[^%w%-]", "-"), tags = { "stripe" }, prompt = prompt(it),
        })
      end,
    },
    o = {
      label = "open",
      run = function(ctx, id)
        if id == REFRESH then error("nothing to open here; r refreshes") end
        local url = link(item(id))
        if opener == nil then
          local r = wsx.exec({ "uname", "-s" })
          opener = r.stdout:match("^Darwin") and "open" or "xdg-open"
        end
        local r = wsx.exec({ opener, url })
        if r.code and r.code ~= 0 then error(opener .. " couldn't open " .. url) end
      end,
    },
    -- Due now: the render that follows shows "refreshing" and the next
    -- tick fetches. Not within SOONEST of the last one, so holding `r`
    -- can't run through the API's rate limit.
    r = {
      label = "refresh",
      run = function()
        local since = os.time() - fetched_at
        if since < SOONEST then error("fetched " .. since .. "s ago; try again in a few seconds") end
        fetched_at = 0
      end,
    },
  },
}
