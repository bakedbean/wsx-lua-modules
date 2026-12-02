# Stripe Payments Module Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A `stripe.lua` wsx detail-bar module that surfaces open disputes and recent failed charges first, then recent payments with amount, type and status.

**Architecture:** One self-contained module file following `support_tickets.lua` (curl + jq via `wsx.exec`, header file for auth, pending/refresh render loop). A Lua 5.4 test harness stubs the `wsx` global, runs the real `sh`/`jq` pipeline, and swaps `curl` for a fixture-serving script on `PATH`.

**Tech Stack:** Lua 5.4 (wsx embeds mlua lua54), jq, curl, Stripe REST API v1.

**Spec:** `docs/superpowers/specs/2026-12-02-stripe-payments-design.md`

## Global Constraints

- Lua 5.4 sandbox: only string/table/math/utf8/coroutine and `os.time/date/clock/getenv/difftime`; no `io`, `load`, `print` in the module.
- Header file: `~/.config/wsx/stripe-header` (from `HOME`); key never on argv.
- Never `curl | jq` directly; capture curl output so failures surface (as `support_tickets.get`).
- Refresh every 120s; failure window 7 days; 15 recent rows.
- Disputes shown: status `needs_response` or `warning_needs_response`, soonest `evidence_details.due_by` first; highlight under 72h.
- Zero-decimal currencies: bif clp djf gnf jpy kmf krw mga pyg rwf ugx vnd vuv xaf xof xpf.
- Dashboard links: `https://dashboard.stripe.com/[test/]payments/<payment_intent or charge id>`, `.../disputes/<dp id>`; `test/` when the object's `livemode` is false.
- Dev dependency: `brew install lua` (tests only).

## Review Focus

1. Header file missing or unreadable → one error line naming the path, not a Lua error.
2. JPY (zero-decimal) charge → `¥1,500` not `¥15.00`; USD 123456 → `$1,234.56`.
3. Dispute with `due_by` null or already past → still listed, shows "evidence overdue"/no deadline, never crashes the sort.
4. Charge with no billing name and no email → shows `—` as customer.
5. Fetch fails after a good load → previous rows stay, error line on top.

---

### Task 1: Test harness, fetch and render

**Files:**
- Create: `stripe.lua`
- Create: `tests/harness.lua` (stub `wsx`, load a module file, render to plain text)
- Create: `tests/bin/curl` (executable; serves `$STRIPE_FIXTURES/<endpoint>.json` where endpoint is `disputes` or `charges` from the URL; exits 22 with stderr `curl: (22) ... 401` when `$STRIPE_FAIL` is set)
- Create: `tests/fixtures/disputes.json`, `tests/fixtures/charges.json` (Stripe list shape `{ "data": [...] }`)
- Create: `tests/stripe_test.lua`, `tests/run.sh` (`PATH=tests/bin:$PATH lua tests/stripe_test.lua`)

**Interfaces:**
- Produces (harness): `harness.load(path) -> module`; `harness.render(module, width) -> {string}` (spans joined, styles dropped); `harness.styles(module, width) -> {{text, style}}` for highlight assertions. `wsx.exec(argv, opts)` implemented with `os.execute` + temp files returning `{code, stdout, stderr, timed_out=false}`. Render is called twice per assertion (first sets pending, second fetches), with `os.time` overridable via `harness.now`.
- Produces (module internals used by Task 2): `by_id[id] = { kind = "dispute"|"charge", id, live, amount, type, status, customer, reason, created, due }`.

- [ ] **Step 1: Write fixtures** — disputes: one `needs_response` due in 2 days (USD 5000, reason `fraudulent`), one `warning_needs_response` due in 9 days, one `won` (must not show), one with `due_by: null`. Charges: a failed USD card charge 1 day old (`visa`, last4 `4242`, `outcome.reason: insufficient_funds`), a failed charge 10 days old (must not show in attention), a succeeded JPY charge amount 1500, a refunded charge, a partially refunded charge, a disputed charge, a pending `us_bank_account` charge, one with no name/email; 20 total so the 15 cap is exercised.

- [ ] **Step 2: Write failing tests** in `tests/stripe_test.lua`:
  - `attention_lists_open_disputes_by_deadline`: first attention row contains `$50.00`, `fraudulent`, `evidence due in 2d`; won dispute absent; null-deadline dispute present after dated ones.
  - `deadline_under_72h_is_highlighted`: the 2-day dispute's deadline span has style `attention`; the 9-day one does not.
  - `attention_lists_failures_from_last_7_days`: row with `visa ••4242` and `insufficient_funds`; 10-day-old failure absent from attention.
  - `recent_shows_15_rows_with_status`: exactly 15 rows under "Recent payments"; statuses `refunded`, `partially refunded`, `disputed`, `pending`, `failed`, `succeeded` each appear.
  - `zero_decimal_currency`: `¥1,500` present; `$1,234.56` for USD 123456.
  - `missing_customer_shows_dash`.
  - `empty_attention_is_calm`: with empty disputes and no recent failures, "Nothing needs attention" in style `ok`.
  - `missing_header_is_one_error_line`: HOME without header → a line in style `err` containing `stripe-header`.
  - `failed_refresh_keeps_rows`: good load, then `STRIPE_FAIL=1` and `harness.now += 120` → error line plus previous rows.

- [ ] **Step 3: Run** `brew install lua` (if `lua -v` isn't 5.4), then `sh tests/run.sh`. Expected: FAIL (module returns nothing).

- [ ] **Step 4: Implement `stripe.lua`** — header comment (behavior + setup, like `support_tickets.lua`), constants from Global Constraints, `get(path, filter)` checking `[ -r "$1" ]` before curl, two jq filters emitting `@tsv` rows (dispute: id, livemode, amount, currency, reason, due_by, charge customer; charge: id, payment_intent, livemode, amount, currency, type label, derived status, customer, failure reason, created). Derived status precedence: `disputed` > `refunded` > `partially refunded` > `status`. Type label: `brand ••last4` for cards, else `payment_method_details.type`. `money(amount, currency)` with thousands separators and symbols for usd/eur/gbp/jpy, else uppercase code suffix. Reuse `fields`/`unescape`/`fit`/`ago` from `support_tickets.lua` (copied; modules are self-contained). Render: "Needs attention (n)" then "Recent payments (15)" headers in style `header`; rows carry `id`.

- [ ] **Step 5: Run** `sh tests/run.sh`. Expected: all PASS.

- [ ] **Step 6: Commit** `feat(stripe): show open disputes, recent failures and payments`.

### Task 2: Actions and docs

**Files:**
- Modify: `stripe.lua` (actions)
- Modify: `tests/harness.lua` (record `wsx.create_workspace` calls; `uname`/`open` served by fake bins in `tests/bin`)
- Modify: `tests/stripe_test.lua`, `README.md` (Modules table row + Module-specific setup bullet)

**Interfaces:**
- Consumes: `by_id` from Task 1.
- Produces: `actions.o.run(ctx, id)`, `actions.enter.run(ctx, id)`; `link(item) -> url`.

- [ ] **Step 1: Write failing tests:**
  - `o_opens_live_payment`: live charge with payment_intent `pi_1` → opener called with `https://dashboard.stripe.com/payments/pi_1`.
  - `o_opens_test_dispute`: test dispute `dp_1` → `https://dashboard.stripe.com/test/disputes/dp_1`.
  - `enter_creates_stripe_workspace`: on the 2-day dispute → one create with `tags = {"stripe"}`, name `dp-...` slug, prompt containing amount, reason, deadline and the dashboard URL.
  - `action_on_vanished_id_errors`: error mentions waiting for the next refresh.
- [ ] **Step 2: Run** `sh tests/run.sh` → new tests FAIL.
- [ ] **Step 3: Implement** actions mirroring `support_tickets.lua` (`uname -s` → `open`/`xdg-open`). Add README row and setup bullet: create a restricted key with Charges: Read and Disputes: Read, then `(umask 077; printf 'Authorization: Bearer <key>\n' > ~/.config/wsx/stripe-header)`; mention `sh tests/run.sh`.
- [ ] **Step 4: Run** `sh tests/run.sh` → all PASS.
- [ ] **Step 5: Commit** `feat(stripe): open payments in the dashboard and start workspaces`.
