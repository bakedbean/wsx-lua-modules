-- Stripe payments, failures first. "Needs attention" lists open disputes
-- (soonest evidence deadline first, highlighted under 72 hours) and charges
-- that failed in the last 7 days with the decline reason. "Recent payments"
-- lists the latest 15 charges with amount, payment type and status
-- (succeeded, failed, pending, refunded, partially refunded, disputed).
--
-- Copy to ~/.config/wsx/modules/stripe.lua and add "stripe" to a container
-- (a workspace's bar or a repo header's bar). Create a restricted key
-- (Stripe Dashboard > Developers > API keys > Create restricted key) with
-- Charges: Read and Disputes: Read, and put it in a header file only you
-- can read, so it never shows up in `ps`:
--
--   (umask 077; printf 'Authorization: Bearer <key>\n' > ~/.config/wsx/stripe-header)
--
-- Needs `curl` and `jq`. Looks at the latest 100 disputes, up to 100 failed
-- charges from the last week, and the latest 100 charges.
-- Tab to the module, pick a row with j/k: `o` opens it in the Stripe
-- dashboard, Enter starts a workspace tagged "stripe" with its details as
-- the agent's first prompt.

local API = "https://api.stripe.com/v1"
local HEADER = (os.getenv("HOME") or "") .. "/.config/wsx/stripe-header"
local EVERY = 120 -- seconds between fetches
local FAILED_WINDOW = 7 * 86400 -- failures younger than this need attention
local RECENT = 15 -- rows under "Recent payments"
local URGENT = 72 * 3600 -- evidence deadlines closer than this are highlighted

local OPEN_DISPUTES = [[
  .data[]
  | select(.status == "needs_response" or .status == "warning_needs_response")
  | (if (.charge | type) == "object" then .charge else {} end) as $c
  | [.id, (if .livemode then "1" else "" end), .amount, .currency, (.reason // ""),
     (.evidence_details.due_by // ""),
     ($c.billing_details.name // $c.billing_details.email // $c.receipt_email // ""),
     (.payment_intent // $c.payment_intent // "")]
  | @tsv
]]
-- Status precedence: a dispute or refund matters more than the charge
-- having once succeeded.
local CHARGES = [[
  def kind: .payment_method_details as $p
    | if $p == null then ""
      elif $p.type == "card" and $p.card then "\($p.card.brand) ••\($p.card.last4)"
      else $p.type end;
  def state: if .disputed then "disputed" elif .refunded then "refunded"
    elif (.amount_refunded // 0) > 0 then "partially refunded" else .status end;
  .data[]
  | [.id, (.payment_intent // ""), (if .livemode then "1" else "" end), .amount, .currency,
     kind, state, (.billing_details.name // .billing_details.email // .receipt_email // ""),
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

local attention, recent, by_id, fetched_at, err = {}, {}, {}, 0, nil
local pending, loaded = false, false

-- GET `path` and run `filter` over it; returns jq's output or nil and an
-- error. Not `curl | jq`: without pipefail a failed curl would look like
-- an empty result.
local function get(path, filter)
  local script = '[ -r "$1" ] || { echo "no Stripe key at $1 (see stripe.lua)" >&2; exit 1; }; '
    .. 'out=$(curl -sSf -H @"$1" "$2") || exit $?; printf "%s" "$out" | jq -r "$3"'
  local r = wsx.exec({ "sh", "-c", script, "sh", HEADER, API .. path, filter }, { timeout = 15 })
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

local function fetch()
  local dout, e = get("/disputes?limit=100&expand%5B%5D=data.charge", OPEN_DISPUTES)
  if not dout then return nil, e end
  local cout
  cout, e = get("/charges?limit=100", CHARGES)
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
  -- Failures come from Search so a busy account's week of failures isn't
  -- limited to the latest 100 charges. Search lags writes by about a minute.
  local query = ("status:'failed' AND created>%d"):format(now - FAILED_WINDOW)
  local fout
  fout, e = get("/charges/search?limit=100&query=" .. query:gsub("[^%w]", function(ch)
    return ("%%%02X"):format(ch:byte())
  end), CHARGES)
  if not fout then return nil, e end

  for _, c in ipairs(parse_charges(fout)) do
    if c.status == "failed" and now - c.created < FAILED_WINDOW then
      failures[#failures + 1] = c
      -- Its own id: a charge listed in both sections would otherwise
      -- share an id across rows, and the cursor follows ids.
      index["failed:" .. c.id] = c
    end
  end
  for _, c in ipairs(parse_charges(cout)) do
    if #latest >= RECENT then break end
    latest[#latest + 1] = c
    index[c.id] = c
  end

  local att = {}
  for _, d in ipairs(disputes) do att[#att + 1] = d end
  for _, c in ipairs(failures) do att[#att + 1] = c end
  return att, latest, index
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
      local att, latest, index = fetch()
      loaded = true
      if att then
        attention, recent, by_id, err = att, latest, index, nil
      else
        err = latest
      end
    elseif os.time() - fetched_at >= EVERY then
      pending = true
    end

    if pending and not loaded then
      return { clip({ { "⟳ loading payments…", "dim" } }, width) }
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
    if #attention == 0 and loaded and not err then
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
    return lines
  end,

  actions = {
    enter = {
      label = "start workspace",
      run = function(ctx, id)
        local it = item(id)
        wsx.create_workspace({
          name = it.id:lower():gsub("[^%w%-]", "-"), tags = { "stripe" }, prompt = prompt(it),
        })
      end,
    },
    o = {
      label = "open",
      run = function(ctx, id)
        local url = link(item(id))
        if opener == nil then
          local r = wsx.exec({ "uname", "-s" })
          opener = r.stdout:match("^Darwin") and "open" or "xdg-open"
        end
        local r = wsx.exec({ opener, url })
        if r.code and r.code ~= 0 then error(opener .. " couldn't open " .. url) end
      end,
    },
  },
}
