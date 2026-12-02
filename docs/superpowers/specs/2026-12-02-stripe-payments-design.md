# Stripe payments module — design

## Intent
A `stripe` detail-bar module for spotting payment failures and disputes quickly.
Disputes lead because missing the evidence deadline loses them by default;
recent successful payments are context so a failure reads as one-off or pattern.

## Goals / non-goals
- Goal: at a glance, "is anything wrong with payments right now?"
- Goal: show each payment's amount, type and status.
- Non-goal: revenue reporting, reconciliation, totals over time.
- Non-goal: acting on Stripe (refunds, submitting evidence) from wsx.
- Anti-goal: an open dispute scrolling out of view or sorting below routine rows.

## Approaches
1. **Two sections, Needs attention + Recent payments** — picked. Matches the
   `support_tickets` pattern; deadline sort keeps disputes on top; recent rows
   give failure-rate context.
2. Attention-only with a summary line — quieter, but loses volume context.
3. Event feed from `/v1/events` — catches state transitions, but harder to
   scan, ordered by event not urgency, 30-day retention.

## Design
- Single file `stripe.lua`, `scope = "both"`, same fetch/refresh loop as
  `support_tickets.lua` (`curl -sSf -H @header` + `jq`, no `curl | jq`).
- Auth: restricted key (read Charges, read Disputes) in
  `~/.config/wsx/stripe-header`, written with `umask 077`.
- **Needs attention**
  - Open disputes from `/v1/disputes` with status `needs_response` or
    `warning_needs_response`, soonest `evidence_details.due_by` first; row shows
    amount, reason, customer, "evidence due in 3d" (highlighted under 72h).
  - Failed charges from the last 7 days (from `/v1/charges/search`, so they are
    not limited to the latest 100 charges; filtered
    again by date), newest first; row shows amount, type, customer, decline reason
    (`outcome.reason` / `failure_code`), age.
  - Empty section reads "Nothing needs attention" in a calm style.
- **Recent payments**: latest 15 charges, any status. Status derived as
  disputed > refunded / partially refunded > succeeded / failed / pending.
- Payment type: `payment_method_details.type`, with card brand + last4 for
  cards (`visa ••4242`).
- Amounts formatted per currency, respecting zero-decimal currencies (JPY etc.).
- Keys: `j`/`k` select; `o` opens the dispute or payment in the Stripe
  dashboard (`/test/` prefix when the key is a test key).

## Calls made by Claude (correct if wrong)
- Refresh every 120s; failure window 7 days; 15 recent rows.
- Enter starts a workspace tagged `stripe` with the dispute/charge details as
  the agent's prompt, mirroring the other modules.
- Customer shown as `billing_details.name`, falling back to email.

## Left to the builder
Exact styles per status, row wrapping, error wording.
