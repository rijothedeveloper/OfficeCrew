# PLAN.md — OfficeCrew build plan

Working plan for Claude Code. Read this at the start of every task. Work on the first unchecked
item in the current milestone unless told otherwise. When an item is done, tick it, add a one-line
note under **Progress log**, and stop for review. Specs live in `docs/` (called doc 00 to doc 05
here; file names are in `CLAUDE.md`); rules live in `CLAUDE.md`.

**Status:** Milestone 1 · in progress (two Milestone 0 items wait on the owner: SMS provider, API keys)
**Target:** pilot-ready on staging with fictional shops, then one live shop in Draft autonomy

**Pilot scope:** W01–W06, W10–W15, W17–W21, W25–W30. Booking, reschedule and cancel, visit
reminders, the shop calendar, route planning, the customer portal and two-way Jobber sync are
in the pilot. Each
shop uses the built-in calendar or Jobber. Housecall Pro and ServiceTitan are phase 2. No payments.

---

## Definition of done (every item)

- Code, migrations and tests merged on a branch with a PR
- `make test` passes; `make eval` passes if prompts, tools, verifier, retrieval or models changed
  (from Milestone 5 this is the smoke set, from Milestone 8 the full suite)
- Related rehearsal tests (R-IDs) added or updated and passing
- No secrets, message text, phone numbers or emails in logs
- Docs updated if behavior differs from the spec (ask first)

---

## Milestone 0 · Repo and local environment

- [x] Python 3.12 project with `uv` (or Poetry), ruff, mypy (strict for `app/core`), pytest
- [x] Folder layout from `CLAUDE.md`
- [x] `docker-compose.yml` with Postgres 16 and the `pgvector` extension
- [x] dbmate wired up; `make dev`, `make test`, `make migrate` working
- [x] FastAPI `api` app and `worker` entrypoint that both start and pass `/healthz`
- [x] Next.js app in `web/` (App Router, TypeScript strict, ESLint), with a TypeScript client
      generated from the API's OpenAPI schema; `make dev` starts it with the API
- [x] GitHub Actions: lint, type-check, test on pull request, for both Python and `web/`
- [ ] Choose the SMS provider (default Twilio; Telnyx is the alternative) and start 10DLC
      registration now; signatures differ, so Milestone 4 depends on this
- [ ] Anthropic API key and embedding API access as local and CI secrets, with a monthly
      spending cap for CI (needed from Milestone 5)
- [x] Decide the embedding model and record its output size (it fixes `vector(n)` in Milestone 1);
      confirm whether the chat-model provider offers embeddings and transcription

**Exit:** a fresh clone runs `make dev` and `make test` green; embedding size logged in Decisions.

## Milestone 1 · Core data model

Spec: doc 02

- [x] Core tables: shop, staff_user, channel_config, channel_endpoint, customer (with provisional
      flag), contact_point, site, consent (grant and revoke rows), restriction (scope, channel,
      state), conversation (with `language`), message, turn, tool_call, draft, approval,
      action_proposal, action, task, policy_version, system_template, audit_event
- [x] Infrastructure tables: inbound_event, job
- [x] Knowledge tables: knowledge_item and bookable_service (versioned rows, `embedding` on
      knowledge_item), style_profile
- [x] Pilot workflow tables: chat_session, form_submission, call, decision, estimate_revision,
      quote_link, job_record, financial_entry, brief_subscription, daily_brief
- [x] Learning tables: knowledge_import, knowledge_draft, approved_example (with `embedding`),
      knowledge_gap, copilot_suggestion
- [x] Database roles from doc 02: app_tenant, ingest_writer, queue_runner, operator_ro, retention,
      migrator; row-level security on every tenant table
- [ ] Tests that try cross-shop access (including vector search) and that prove each narrow role
      can't read tenant content
- [ ] Unique constraints, HNSW indexes, insert-only grants, example-retirement trigger
- [ ] Seed script with two fictional shops (Valley Air and one other), test customers and the
      BR54 system templates in English and Spanish

- [ ] Scheduling and portal tables: service_request, booking, technician, technician_service,
      working_hours,
      time_block, slot_hold, visit_change, route_plan, travel_time, portal_link, portal_session,
      visit_reminder, job_system_connection, external_ref, sync_run; calendar source on shop;
      latitude and longitude on site; exclusion constraint against overlapping bookings and holds

- [ ] Supporting tables from doc 02 "More pilot tables": photo, conversation_session,
      one_time_code, service_area, shop_holiday, coverage_contact, alert, estimate_line_item,
      retirement, embedding, calendar_reservation, operator, operator_grant
- [x] Enums from doc 02 (channel, contact_point kind, consent purpose, action kind,
      action_proposal kind); approval points at a draft or an action_proposal
- [ ] One login per service with `SET LOCAL ROLE` per transaction and forced row-level security;
      operator pause function

Phase 2 tables (marketplace_lead, review_request, waitlist tables, estimate_option,
visit_summary) are added with their features.

**Exit:** constraint, role and RLS tests pass; seeds load.

## Milestone 2 · Policy engine and state machines

Spec: doc 01 BR22–BR24, BR35, BR54–BR56; doc 02 state tables

- [ ] First: write the full transition tables for turn, task, action_proposal, slot_hold,
      route_plan, service_request and booking, consistent with doc 02, and log them in Decisions
      for review
- [ ] Pure-function policy engine: restriction scopes, permissions and consent, contact hours in
      the shop's timezone, limits, pause rules with the system-notice exceptions, autonomy
      decision (send / approve / hand off)
- [ ] State machine transitions for conversation, turn, action, approval, action_proposal, task,
      restriction, estimate decision, booking, slot_hold, route_plan (reject invalid moves)
- [ ] Property-based tests (hypothesis) for limits and restriction precedence

**Exit:** 100% branch coverage on `app/core`.

## Milestone 3 · Queue and dispatcher (send-once)

Spec: doc 03 turn pipeline and send-once; W17, BR35–BR37

- [ ] Postgres job queue with SKIP LOCKED, run_at, attempts, dead letter; LISTEN/NOTIFY wake-up;
      poller runs as `queue_runner`, handlers as `app_tenant`
- [ ] Dispatcher: reserve action with the BR35 checks, re-run the stop checks in the transaction
      that marks it submitted, call connector, record accepted, failed or uncertain; sweep rows
      stuck in submitted to uncertain; chained actions under one approval
- [ ] Fake SMS connector with configurable success, failure, timeout
- [ ] Reconciliation job for uncertain actions
- [ ] Tests: R21 (timeout), double-submit, parallel workers, stop-before-send (BR37)

**Exit:** concurrency tests prove exactly one send under retries and parallel workers.

## Milestone 4 · SMS ingest and safety gate

Spec: W04, W03 steps 1–4, BR14, BR54–BR55; doc 04 SMS

- [ ] Webhook endpoint with signature verification (fake provider signatures in tests), running
      as `ingest_writer`; route by `channel_endpoint`; quarantine unroutable events
- [ ] Card and ID-number masking at ingest with the exact patterns in doc 01 ("What is masked");
      model and serial numbers never masked
- [ ] Normalizer: message, contact point, provisional customer, conversation linking and reopening
- [ ] Safety gate in code: opt-out patterns (English, Spanish), urgent patterns, automated-message skip
- [ ] Restriction creation with scopes (BR55); provider STOP events recorded; staff task when a
      customer texts after opting out
- [ ] System notices through the dispatcher: opt-out confirmation, urgent safety notice, holding
      notice; one combined text when a message is both urgent and an opt-out; urgent notice to
      an opted-out contact at most once in 24 hours; language rule without the model
- [ ] Urgent task creation; staff alerts by text with an acknowledge link, escalating to backup
      and fallback after 5 minutes each
- [ ] Debounce: one turn per burst
- [ ] Tests: R01, R02, R07, R27, R41, R63, R64

**Exit:** opt-outs and urgent alerts work with the AI disabled, in English and Spanish.

## Milestone 5 · Conversation engine (Draft autonomy)

Spec: doc 05; W03, BR05–BR13, BR44, BR56

- [ ] `LlmClient` over the provider SDK with prompt caching and structured outputs; versioned prompts
- [ ] Model routing: main model for turns, small model for checks and summaries
- [ ] Embeddings + `pgvector` retrieval for knowledge items
- [ ] Context builder: conversation, rolling summary, verified records, knowledge, style profile,
      language, approved examples (empty at first)
- [ ] Read tools: search_knowledge, get_service, check_service_area, get_customer_summary, get_coverage
- [ ] Action tools: verify_identity, request_callback (also carries scheduling requests), hand_off;
      proposals stored as action_proposal rows
- [ ] Agent loop with max 4 tool rounds and structured footer
- [ ] Verifier, all five checks: claim, support, blocked content, disclosure and format, consistency
- [ ] Task handoff vs full handoff (BR10); draft approval is not a takeover (BR11)
- [ ] Model second check for opt-outs with pending_review restrictions (BR56); model-raised
      urgency alerts staff and sends the notice at once (BR75)
- [ ] Automatic-template registry matching the BR54 list; one handoff template with optional
      name and time blanks; holding notice at most once per waiting period
- [ ] Gate to approval queue (Draft); turn states blocked and failed; holding notice on failure
- [ ] Eval smoke set: about 20 scripted conversations with code checks for release-blocking
      failures; `make eval` target wired into CI
- [ ] Turn tracing with OpenTelemetry (context size, tools, checker, cost, latency)
- [ ] Tests: R03, R04, R05, R06, R08, R22, R24, R40

**Exit:** fictional English and Spanish conversations produce grounded drafts in the approval
queue, and `make eval` runs the smoke set.

## Milestone 6 · Staff app and copilot

Spec: W14, W18, BR43

- [ ] Notification email service wired up (needed for sign-in links)
- [ ] Staff app pages in `web/` (Next.js) backed by JSON endpoints in `api`; PWA install and
      push notifications; live updates over WebSocket or SSE
- [ ] Staff sign-in (passkeys or magic link) through the API with an http-only session cookie,
      roles per shop
- [ ] Approval queue with one-tap approve; edit, reject, defer, reassign
- [ ] Conversation view with two-line summary, "what changed", takeover and release
- [ ] Voice dictation → checked reply preview; override reason recorded (choose transcription service)
- [ ] Suggested next step on tasks (never auto-sent)
- [ ] Tasks: owner, backup, due time, overdue alerts, urgent alerts with fallback
- [ ] Shop and channel pause switches; owner-only release (BR38)
- [ ] Minimal operator view: pause switches, feed health, uncertain actions, dead-letter jobs
- [ ] Mobile performance: queue loads in under 3 seconds on a phone connection
- [ ] Tests: R23, R42

**Exit:** a staff member can run a full conversation from a phone, including by voice.

## Milestone 7 · Website chat and contact forms

Spec: W05, W06, BR15–BR18, BR42, BR54; doc 04 chat widget and forms

- [ ] Chat widget (`widget/`, TypeScript + esbuild, Shadow DOM): disclosure header, typing
      indicator, whole verified replies, consent checkbox, language labels
- [ ] Quick-reply buttons (yes/no, choices, person), photo upload, address autocomplete with
      server-side area check. Slot buttons arrive with Milestone 7A
- [ ] Chat gateway: sessions (idle at 30 minutes, closed at 24 hours), WebSocket with SSE
      fallback, Turnstile bot check, rate limits, CORS
- [ ] `move_channel` tool with recorded consent (BR15)
- [ ] Card-number masking in browser and server
- [ ] Form endpoint with consent evidence, spam checks, duplicate merge
- [ ] Form first text from the owner-approved template within 2 minutes in contact hours; one
      notification email when there is no SMS consent; two follow-ups max
- [ ] Tests: R09, R10, R11, R12, R13

**Exit:** a test website hosts the widget and form, and both flow into one conversation.

## Milestone 7A · Scheduling core

Spec: W12, W13, W25, BR28–BR31, BR57–BR59; doc 02 scheduling tables; doc 05 tool catalog

- [ ] `app/scheduling`: pure rules for slot search (qualified technicians only, working hours,
      blocks, service duration, fixed travel buffer for now), holds with expiry, booking,
      reschedule and cancel with cutoff
- [ ] Technician skills: per-technician list of bookable services (BR71); assignment rule that
      picks among qualified technicians by least added driving, then lighter day (BR72)
- [ ] Dispatcher actions for booking, move and cancel; a move is one transaction (BR57)
- [ ] Job intake (W12): safety screen, details, photos onto the service request; tools
      create_service_request and request_photos
- [ ] Booking tools: find_slots, hold_slot, propose_booking, confirm_booking; one-tap staff
      approval of each booking until the owner releases automatic booking
- [ ] Scheduling messages as code-filled templates sent at once, slots re-checked at dispatch
      (BR76); reservation notice and reservation expiry while approval is pending (BR77)
- [ ] Promised arrival window plus planned start and duration; `calendar_reservation` writes
- [ ] Photo hazard check by the model, alerting staff (BR28)
- [ ] Reschedule and cancel tools: list_visits, propose_reschedule, propose_cancel, confirm_change
- [ ] Confirmation, change and cancellation notices as owner-approved templates
- [ ] Visit reminders (W30): one per booked window, 24 hours ahead inside contact hours, by text
      or one email; rescheduled on a move, canceled on a cancel; final check at send time;
      skipped reminders on the morning list
- [ ] Slot quick-reply buttons in web chat (BR42)
- [ ] Smoke-set scenarios for booking, reschedule and cancel
- [ ] Tests: R18, R19, R20, R28, R43, R44, R45, R56, R58, R59, R60, R61, R65. R58 uses seeded
      coordinates and a fake travel-time source until Milestone 7B

**Exit:** a fictional customer books, moves and cancels a tune-up by SMS and web chat, with no
double booking under parallel requests.

## Milestone 7B · Shop calendar and route planning

Spec: W26, W27, BR60–BR64; doc 03 scheduling components; doc 04 maps and routing

- [ ] Choose the calendar library after a licence check for per-technician lanes; log the decision
- [ ] Technician setup: working hours, time off, blocks, services each can perform
- [ ] Calendar page in `web/` (React): day and week views, technician lanes, unscheduled list, drag to schedule,
      move, reassign and resize; phone "Move" flow
- [ ] Server-side drop validation with warnings and override reason; staff drop releases a hold (BR61)
- [ ] Customer notice or "already told" note on any change to a confirmed window (BR62)
- [ ] Maps connector: geocode sites on save; cached drive times (Routes API route matrix)
- [ ] Travel-aware slots replace the fixed buffer; fallback to the buffer when maps is down
- [ ] Optimize a day: suggested order per technician, before and after drive time, one-tap apply,
      confirmed windows never moved (BR63); nightly suggestion job
- [ ] Technician day view with ordered stops and map links
- [ ] Copilot slot-conflict warning in the conversation view
- [ ] Tests: R29, R46, R47, R48, R49, R57, R66

**Exit:** staff run a two-technician day on the calendar from a phone and a laptop, and the
assistant's offers match what the calendar shows.

## Milestone 7C · Customer portal

Spec: W28, BR65–BR67; W15 for the quote section

- [ ] Portal pages in `web/`; portal link (hashed token carried in the URL fragment, expiry, revoke) and one-time code
      session per device; portal bookings follow the staff-approval rule (BR77)
- [ ] Upcoming visits, requests in progress, past visits; quotes section links to the W15 page
      once Milestone 11 builds it
- [ ] Book, reschedule and cancel through the scheduling service; photo upload; ask a question
      (continues the conversation); contact preferences and opt-out (BR55)
- [ ] Public-page hardening: noindex, rate limits, Turnstile on the code request, no tokens in logs
- [ ] Tests: R50, R51

**Exit:** a customer with only a link and their phone can see, move and cancel a visit, and
every change appears on the calendar and in the audit trail.

## Milestone 7D · Jobber connector

Spec: W29, BR60, BR68–BR70; doc 04 "Jobber in the pilot"; doc 02 job-system sync tables

- [ ] Before any code: in Jobber's GraphiQL explorer with a test account, confirm reads (team
      members, visits, clients, properties) and writes (create, move, cancel a visit); log the
      result in Decisions. Anything unsupported becomes a staff task (BR70)
- [ ] Ask Jobber whether a private app is enough for pilot shops or the app needs review
- [ ] Create the Jobber test account now (it expires after 90 days) and use a tunnel to the
      local `api` for webhooks until staging exists
- [ ] OAuth connect flow in onboarding; tokens in Secret Manager; pinned API version header
- [ ] GraphQL client with query-cost backoff and paging
- [ ] Import: team members to technicians, upcoming visits to the mirror, client matching by
      verified phone or email
- [ ] Webhook endpoint with signature check into `inbound_event`; mirror updates; disconnect handling
- [ ] Reconcile job for the next 14 days every 15 minutes; `sync_run` records
- [ ] Write-through dispatcher actions for booking, move and cancel with `uncertain` reconciliation
- [ ] Quotes read for estimate import and requests for job intake, where the schema allows;
      unlisted-service visits mirrored as busy time
- [ ] Live re-read of the technician's day before each confirmation
- [ ] Per-shop setting for who sends confirmations and reminders (Jobber or OfficeCrew); R62
- [ ] Outage path: pause booking, fall back to scheduling tasks, alert owner and operator
- [ ] Calendar page and route suggestions work unchanged on a Jobber shop
- [ ] Tests: R52, R53, R54, R55

**Exit:** on a Jobber test account, a visit booked by text appears in Jobber, a visit moved in
Jobber moves in OfficeCrew, and neither side ever shows a visit the other lacks for more than
15 minutes.

## Milestone 8 · Evaluation harness and model choice

Spec: doc 05 "Evaluation", "Release process", "Model choice"

- [ ] Simulated-customer runner against a fictional shop with fixed knowledge and records
- [ ] Code checks for release-blocking failures; rubric judge for quality scores
- [ ] First 100 scenarios across pilot categories incl. 30 Spanish; grow toward the full set as
      phase 2 features arrive
- [ ] Bake-off on fictional data: Claude Sonnet 5.5 vs GPT-5.3 for turns; record failures,
      scores, cost per turn; confirm prices on the official pricing pages
- [ ] `make eval` in CI runs the full suite for prompt, tool, verifier, retrieval and model changes
- [ ] Daily online scoring job design (runs in production from Milestone 12)

**Exit:** main model chosen and logged in Decisions; zero release-blocking failures.

## Milestone 9 · Onboarding and learning loop

Spec: W02 website import, BR41, BR44, BR45; doc 04 website import; doc 05 personalization

- [ ] Website importer (robots rules, rate limit, source URLs) → knowledge drafts
- [ ] Owner review screen: approve, edit, discard; prices and areas flagged
- [ ] Style profile settings screen
- [ ] Approved-example pipeline: candidate → placeholder redaction → promotion rules → retrieval;
      retirement on fact change and 180-day expiry
- [ ] Weekly knowledge-gap report with "add a knowledge item" → owner approval
- [ ] Tests: R26, R30, R31

**Exit:** a new fictional shop goes from website URL to approved knowledge in under 30 minutes.

## Milestone 10 · Google Cloud staging

Spec: doc 03 "Google Cloud stack" and "Deployment with Terraform and GitHub Actions"

- [ ] `infra/bootstrap`: state bucket, CI service account, Workload Identity Federation
- [ ] `infra/modules/app`: Cloud Run api/worker/web/migrate, Cloud SQL with pgvector and the database
      roles, secrets, buckets, alerts (region us-west1, project `officecrew-staging`)
- [ ] `envs/staging` applied from CI
- [ ] `deploy.yml`: build, migrate, deploy, smoke test, short conversation simulation
- [ ] Real SMS provider in staging with a test number

**Exit:** merge to `main` deploys to staging automatically; every rehearsal built so far passes there.

## Milestone 11 · Pilot workflows

Spec: W10, W11, W15, W19, W20, W21

- [ ] Estimate import from the fixed CSV layout (doc 01, W10), matching, eligibility, enrollment cap, reminders on day 2 and 7 (W10),
      using the estimate decision states in doc 02
- [ ] Secure quote link page (W15) and the `get_quote` tool
- [ ] Missed-call detection and one text per 24 hours (W11)
- [ ] Morning list and weekly report incl. learning and gap sections (W19)
- [ ] Owner daily brief: subscriptions, metrics snapshot by code, highlight phrasing, detail filter,
      send from the Logic Shades notification number (W21)
- [ ] Retention job with the doc 02 schedule
- [ ] Operator dashboard: queue depth, turn latency, handoff and block rates, model spend
- [ ] Closeout checklist (W20)
- [ ] Tests: R16, R17, R32, R33

**Exit:** a full pilot rehearsal runs end to end on staging; all pilot rehearsals pass.

## Milestone 12 · Production and first shop

- [ ] `envs/prod` (`officecrew-prod`) with approval gate; `api` min 1 instance; production 10DLC
      registration complete
- [ ] First shop setup (W01, W02) with website import and sending off
- [ ] Draft autonomy on SMS and web chat; review every reply
- [ ] Daily online scoring and per-shop spend alerts live
- [ ] Weekly review of edits, handoffs and gaps; add misses to the eval set

**Exit:** owner releases the first channel.

## Phase 2 (after pilot results)

- [ ] Housecall Pro and ServiceTitan connectors on the same sync design as Jobber (W29)
- [ ] Waitlist and cancellation fill: slot watcher, ranking, one-at-a-time offers (W22); R34, R35
- [ ] Quote explainer: estimate options import, glossary, stricter verifier profile (W23); R36, R37
- [ ] Post-visit summary: completion trigger, notes and photos, approval, separate from reviews (W24); R38, R39
- [ ] Email conversations (W07)
- [ ] Thumbtack and Angi (W08); R14, R15
- [ ] Review requests (W16); R25
- [ ] Assisted, then Full autonomy per channel

## Later

- [ ] Voice calls with real-time speech models (W09)
- [ ] Season-aware tune-up reminders (marketing consent only); invoice and deposit links;
      payments in the portal
- [ ] Assigning jobs across the whole team at once (Google Route Optimization API)
- [ ] RCS rich messaging; WhatsApp
- [ ] Fine-tuned opt-out/urgency classifier; distilled small model for routine turns
- [ ] Rust edge service (ingest, chat gateway, quote page) only if the signals in doc 03
      "Future: Rust edge service" appear

---

## Decisions log

Record decisions that change or clarify the specs. Newest first.

| Date | Decision | Why |
| --- | --- | --- |
| 2026-12-11 | Row-level security is enabled and forced on every table, including `shop`, `inbound_event` and `job`. One policy, `tenant_isolation`, lets `app_tenant` use only rows whose `shop_id` equals `current_shop_id()`, which reads the transaction setting `app.shop_id`. With no shop named a transaction sees no rows; a malformed value is an error. A later migration protects a new table with one call, `protect_tenant_table('name')`, and tests fail if one is missed. The six roles are NOLOGIN and created only if missing, because roles belong to the server and the dev and test databases share one | Doc 02 and CLAUDE.md rule 8; a missing step must fail closed |
| 2026-12-11 | `app_tenant` gets SELECT, INSERT and UPDATE on ordinary tables and no DELETE except on `embedding`. Ten tables are insert-only for it (no UPDATE): `audit_event`, `bookable_service`, `consent`, `estimate_revision`, `financial_entry`, `knowledge_item`, `policy_version`, `retirement`, `style_profile`, `system_template`. This covers the "insert-only grants" part of a later item. `app_tenant` can read and update its own `shop` row but cannot create a shop | Doc 02 lists five insert-only tables; CLAUDE.md rule 9 adds the versioned ones. Rows are kept, so deleting is the exception |
| 2026-12-11 | Narrow roles. `ingest_writer`: read `channel_endpoint`, insert `inbound_event` and `job`, and read back only an event's id, source, external id and status. `queue_runner`: read and update `job`. `operator_ro`: read `job`, and `inbound_event` without its payload; its cross-shop views come with the dashboard. `retention`: read ids and dates and blank the content column on `message`, `form_submission`, `turn`, `tool_call` and `inbound_event`, read `conversation` dates, insert `audit_event`; rights for customer deletion requests come with the retention job. `migrator`: create objects in the schema, no data | Each role can do its job and read no tenant content; the retention role can remove text it cannot read |
| 2026-12-11 | Not decided here: which role owns the tables. They are owned by whoever runs the migrations (a superuser locally). Ownership and the `migrator` login are settled with the item "One login per service" | FORCE already makes the owner subject to the policies, so the choice affects deployment, not isolation |
| 2026-12-10 | `approved_example.depends_on_ids` is an array of the row ids of the knowledge item, service and policy versions a reply relied on, with a GIN index. The example-retirement trigger (a later item) will use it. `redacted_text` may be empty while an example is a candidate, and an example can't be active without it. `embedding` now belongs to exactly one knowledge item or one approved example | BR44 retires an example when a price, service or policy it relied on changes, so one list has to cover all three kinds; doc 05 redacts in a nightly job after the candidate is created |
| 2026-12-10 | `knowledge_draft` has foreign keys only to `shop`, `knowledge_import` and `staff_user`, and only `knowledge_item` and `bookable_service` point at it (`source_draft_id`). A test checks both directions. `knowledge_draft.target_key` marks a re-read that proposes a change to an existing fact. `knowledge_import.status` is running, completed or failed. The current-version views do not expose `source_draft_id` | Doc 02: no path from a reply to a draft, so unapproved text can't be cited (BR41) |
| 2026-12-10 | `brief_subscription` stores the opt-in on the row (`opted_in_at`, `opt_in_evidence`, `opted_out_at`) instead of doc 02's "consent ref" and `active` flag. Opting out fills `opted_out_at`; opting in again is a new row | `consent` rows hang off a customer's contact point, and staff have none; timestamps record when someone was subscribed, which a flag can't |
| 2026-12-10 | `decision` enforces what each state needs: `held` has a `hold_reason`, `deferred` has `deferred_until`, `closed` has a `close_outcome` (accepted, declined, no_response, other). It is unique on `(shop_id, job_ref)`, and `estimate_revision` on `(decision_id, source_row_id)`. `draft` now belongs to exactly one of a conversation or a decision. `job_record` and `financial_entry` point at a decision only until `service_request` exists; the marketplace lead is phase 2 | A replayed import changes nothing (W10); a state can't be entered without the data its rule needs |
| 2026-12-10 | Left open in the pilot workflow tables: the values of `decision.cohort` and `chat_session.bot_check_result`, and the keys of `job_record.milestones`. `form_submission.conversation_id` and `call.contact_point_id` may be empty (spam; withheld caller number) | The specs give no lists; spam never becomes a conversation |
| 2026-12-10 | `retirement` and `embedding` (listed under "Supporting tables") were built with the knowledge tables, including the HNSW index on `embedding.vector`. `retirement` points at the retired row with a real foreign key (`knowledge_item_id` or `bookable_service_id`, exactly one) instead of doc 02's entity kind, key and version. `embedding` points at `knowledge_item_id`; the column for approved examples arrives with that table | The knowledge tables can't be used or tested without them; a foreign key stops a retirement or embedding from naming a row that doesn't exist |
| 2026-12-10 | The views `current_knowledge_item` and `current_bookable_service` define "current" once: the highest version of a key, unless that version is retired. `current_knowledge_item.in_effect` says whether today is inside the effective window. Every view must be `security_invoker`, and a test enforces it | One definition for every reader; a view without `security_invoker` runs with its owner's rights and would bypass row-level security |
| 2026-12-10 | `knowledge_item` has no language column: a fact is stored once and the multilingual embedding model lets a Spanish question find it. Prices are whole cents (`price_cents`). `bookable_service` splits doc 02's "terms" into `included`, `eligible_equipment` and `cancellation_terms`, the W02 list | Doc 02 lists no language on knowledge items; integer cents avoid rounding errors |
| 2026-12-09 | `inbound_event` and `job` are the only tables whose `shop_id` may be empty, and a test pins that list. `inbound_event` is unique on `(source, external_id)` across all shops, because an event arrives before it is routed. A processed event must have a shop; a quarantined one must have none, plus a reason. `job` adds `claimed_at`, `finished_at` and `last_error` to doc 02's fields, and has partial indexes for due, running and dead jobs. How many attempts before a job is dead is left to the queue code in Milestone 2 | An event with no shop is visible to the operator only (doc 02); `claimed_at` is the only way to find a job a crashed worker left in `running` |
| 2026-12-09 | Schema conventions: `uuid` ids generated by the database; `shop_id` plus `unique (shop_id, id)` on every tenant table; every foreign key except the one to `shop` is two-column, `(shop_id, parent_id)`. Fixed value lists are CHECK constraints, with a domain for each list several tables share (doc 02 Enums), not Postgres ENUM types. Tests check these rules for every table, present and future | The database refuses a row that points into another shop even if application code is wrong (CLAUDE.md rule 8); a CHECK list changes in one ordinary migration |
| 2026-12-09 | Four doc 02 inconsistencies resolved in the core tables. (1) `conversation` is unique on `(shop_id, customer_id)` outright, not only while open: the text says one conversation per customer for good, the constraint table says `where state <> 'closed'`. (2) `action` has no `unique (approval_id) where state = 'used'`: `used` is an approval state, and a booking is two chained actions under one approval. Instead `previous_action_id` links a chain and one root action per approval is unique. (3) `system_template` has no `active` column: versions are rows and the highest version is current, as CLAUDE.md rule 9 says. (4) `contact_point.kind` follows the Enums table (phone, email, web_session, platform_id) with a `platform` column, not the longer list in the entity table | Each pair of statements can't both hold; the stricter or later statement was chosen, and loosening later is easier than tightening |
| 2026-12-09 | Columns added beyond doc 02's key fields: `staff_user.email` (sign-in), `shop.default_language`, `channel_config.released_at` and `released_by` (the per-channel release of BR01), `message.sender` and `staff_user_id`, consent source `sms` (a texted START, BR55), `draft.turn_id`, `revises_id` and `written_by`, `customer.merged_into_id` and `conversation.merged_into_id` | Each is needed by a rule the specs already state |
| 2026-12-09 | Left open in the core tables until their features define them: the value lists for `task.type`, `message.delivery_state`, `system_template.kind` and `policy_version.kind`; the shape of `staff_user.duty_hours`; `draft.decision_id`, which arrives with the `decision` table. Tables carry doc 02's key fields; later milestones add columns by migration as features need them | Avoids guessing lists the specs do not give |
| 2026-12-09 | Embedding model is `gemini-embedding-2` on Vertex AI with the output size set to 768, so the column is `vector(768)`. Queries and documents are marked with the model's prompt prefixes; it has no `task_type` field | Owner decision. Same Google Cloud account as the rest of the stack, so no second vendor or data agreement; newest generally available model, multilingual, 8,192-token inputs, reduced vectors come back normalized. pgvector 0.8.5 cannot build an HNSW index above 2000 dimensions (tested), which rules out the 3072 default; Google's benchmark gives 67.99 at 768 against 68.17 at 1536, for half the storage |
| 2026-12-09 | Anthropic offers no embedding model and no transcription endpoint (its docs point to Voyage AI for embeddings). Embeddings come from Vertex AI; the transcription service is still chosen in Milestone 6. `text-embedding-005` and `text-multilingual-embedding-002` were ruled out because they retire on 2027-04-01 | Confirms doc 03's note that the chat-model provider may not offer them |
| 2026-12-09 | CI is one job on every pull request that runs the same make targets as a developer: `make lint`, `make client` followed by a no-diff check, `make test`, then a web build. uv and dbmate are pinned to the versions used locally, dbmate by checksum | A green run locally means a green run in CI; the no-diff check catches generated types that were not refreshed; the build catches errors lint and `tsc` cannot |
| 2026-12-09 | `web/` uses npm, Node.js 24.15 or later (`.nvmrc` says 24) and Vitest for unit tests. No Tailwind or other styling library yet; that is chosen with the first real screens in Milestone 6 | npm ships with Node; Vitest 5 sets the Node floor; the specs name no styling approach and adding one later is one command |
| 2026-12-09 | The TypeScript client is `openapi-fetch` typed by `openapi-typescript`. `make client` exports the schema from the FastAPI app (no server needed) to `web/lib/api/openapi.json` and generates `schema.d.ts`; both are committed. A Python test fails when the committed schema no longer matches the API | The `web` image can build without Python; a stale schema is caught by `make test`; one small generated file instead of a generated SDK |
| 2026-12-09 | `make test` runs the Python tests and then the web tests; `make lint` covers both sides. The Makefile turns off Next.js telemetry | One command per check for the CI item; no usage data leaves the machine by default |
| 2026-12-09 | The `worker` is an ASGI app served by uvicorn, like the `api`: `app.workers.main:app` and `app.api.main:app`. Its queue loops join it in Milestone 2. It publishes no OpenAPI schema or docs pages | Cloud Run runs the worker as a service, which must listen on a port and answer a health check |
| 2026-12-09 | `/healthz` reports that the process is serving and checks no dependency | A platform that restarts instances on a failed check must not restart all of them when the database is briefly away. A readiness check that includes the database can be added with the connection pool |
| 2026-12-08 | Postgres driver is psycopg 3 (`psycopg[binary]`), with SQL written as plain text | One driver with both sync and async APIs, `LISTEN/NOTIFY` and a pgvector adapter; the specs name no driver |
| 2026-12-08 | dbmate runs with schema dumping off and strict ordering on; there is no `db/schema.sql`. The first migration enables pgvector; on Cloud SQL the migrator login needs `cloudsqlsuperuser` for it (Milestone 10) | The dump needs a host `pg_dump` matching the server and omits grants, which the database roles depend on. The migrations stay the only description of the schema |
| 2026-12-08 | Integration tests use their own database, `officecrew_test`, dropped and rebuilt from the migrations by every `make test`. They fail instead of skipping when it is missing, and refuse any database not named `*_test` | Every run proves the migrations apply from zero; tests can never touch dev data; a skipped test would look like a pass |
| 2026-12-08 | Local Postgres is the `pgvector/pgvector:0.8.5-pg16` image: pgvector is pinned to 0.8.5, the version Cloud SQL lists for PostgreSQL 16. The image only makes the extension available; a migration runs `CREATE EXTENSION vector`. The container listens on `127.0.0.1:5432` (`OFFICECREW_DB_PORT` changes the port) | Local, staging and production get the same pgvector and the same setup path; a newer local version could accept SQL that Cloud SQL rejects |
| 2026-12-08 | Tests are split into `tests/unit`, `tests/integration` and `tests/rehearsals`. Folders with no code yet hold a `.gitkeep`, removed by the item that fills them | Git does not track empty folders; matches the `tests/` line in the `CLAUDE.md` layout |
| 2026-12-08 | Package manager is `uv` with a committed `uv.lock`; the app runs from source with no build step. mypy is strict for `app/core` only; every other module still needs full annotations | `uv` supplies Python 3.12 itself; matches the Milestone 0 item |
| 2026-12-08 | Spec review fixes (44 items from the first Claude Code read-through) applied to docs 00–05 | Remove contradictions before Milestone 0 |
| 2026-12-08 | Moved into the pilot: job intake (W12), booking (W13), reschedule and cancel (W25), drag-and-drop shop calendar (W26), route planning (W27), customer portal (W28). Supersedes the earlier same-day choice to keep booking out of the pilot | Owner decision; Jobber's AI Receptionist already books, moves and cancels visits |
| 2026-12-08 | Second spec review (C1–C12, G1–G13, U1–U9, P1–P5) resolved in docs 01–05 | Remove contradictions before Milestone 1 |
| 2026-12-08 | Scheduling messages are code-filled templates sent at once, even in Draft; a chosen slot stays reserved while staff approval is pending (BR76, BR77) | Draft approval would otherwise make every slot offer stale |
| 2026-12-08 | A booking row exists only once booked; proposals live in action_proposal. A booking, move or cancel is two chained actions under one approval | Fits "no local-only visits" and send-once |
| 2026-12-08 | START narrows an SMS `all` restriction to `sales`; urgent notice is sent even to an opted-out contact, at most once in 24 hours; model-raised urgency acts at once (BR75) | One rule to code; adviser review pending |
| 2026-12-08 | Versioned rows are insert-only with `retirement` rows and an `embedding` side table; one `calendar_reservation` table carries the overlap constraint | Postgres can't constrain across tables; no active flags |
| 2026-12-08 | Promised arrival window (default 2 hours) is separate from planned start and duration | Needed for overlap checks and BR63 |
| 2026-12-08 | Default models until the bake-off: Claude Sonnet 5.5 and Claude Haiku 5.5. Default SMS provider: Twilio. Pub/Sub removed from pilot infrastructure | Unblocks Milestones 4–7 |
| 2026-12-08 | Visit reminders in the pilot (W30): one owner-approved reminder per booked window, 24 hours ahead, sent as a BR54 system notice; blocked by any opt-out; Jobber shops pick one sender | Owner decision; fewer no-shows |
| 2026-12-08 | Technician skills in the pilot: each technician lists the services they can perform, slots come only from qualified technicians (BR71), and the assistant offers times and assigns by least added driving (BR72) | Without skills the assistant could book a job onto a tech who can't do it |
| 2026-12-08 | Jobber connector moved into the pilot (W29, Milestone 7D). Each shop has one calendar source: built-in, or Jobber with write-through and a synced mirror. Housecall Pro and ServiceTitan stay in phase 2 | Owner decision; lets Jobber shops join the pilot without double entry |
| 2026-12-08 | The built-in shop calendar is the schedule of record for shops without a job system | Lets shops book without Jobber; never two calendars that can disagree |
| 2026-12-08 | Route planning in the pilot = travel-aware slots plus a suggested visit order per technician, applied by staff; confirmed windows never move | Keeps promises to customers; team-wide assignment is later |
| 2026-12-08 | Portal access = private link plus one-time code; no password, no payments | Smallest safe self-service surface |
| 2026-12-08 | New milestones are numbered 7A, 7B, 7C so Milestones 8–12 keep the numbers the docs refer to | Avoid renumbering references |
| 2026-12-08 | W15 quote link moved into the pilot | W10 reminders need the link |
| 2026-12-08 | Action states: reserved → submitted → accepted → delivered, plus failed, canceled, uncertain | One definition across docs 01–03 |
| 2026-12-08 | System notices (BR54) are the only unapproved sends in Draft mode; form first text is a template in Draft | Resolves Draft approval vs 2-minute first text |
| 2026-12-08 | Restriction scopes `sales` and `all` (BR55); model-only opt-out flags are reviewed and can be dismissed (BR56) | Defines STOP across channels and false alarms |
| 2026-12-08 | One model provider during the pilot; support check uses the small model with its own prompt | One account and one data agreement |
| 2026-12-08 | No token streaming in web chat; whole verified replies only | Customers never see unverified text |
| 2026-12-08 | Front end is Next.js (App Router, TypeScript) in `web/` as its own Cloud Run service; FastAPI is a JSON API and holds every rule. Replaces the earlier same-day Jinja + HTMX choice. Widget stays TypeScript + esbuild; bot check Turnstile | Owner decision; better fit for the drag-and-drop calendar |
| 2026-12-08 | Region us-west1; `api` min 1 instance once a live shop is connected; pilot hosting about $150/month | Webhook and chat responsiveness |
| 2026-12-08 | Masking at ingest; narrow database roles for cross-shop work; retention schedule in doc 02 | Close gaps on raw storage, RLS and deletion |
| 2026-12-08 | Contact hours use the shop's timezone | Customers are in the service area |
| 2026-12-08 | Product renamed OfficeCrew; "Quote Rescue" kept as the name of the estimate follow-up feature (W10). Google Cloud projects `officecrew-staging` and `officecrew-prod` | Product now covers the whole front desk; trademark and domain checks still to do |
| 2026-12-07 | Added W21 owner daily brief (pilot) and W22 waitlist fill, W23 quote explainer, W24 post-visit summary (phase 2) | Owner engagement; busy-season revenue; higher estimate acceptance; trust after visits |
| 2026-12-07 | Hosted models (Sonnet 5.5 or GPT-5.3, picked by eval) + small model for checks | Reliability; cheaper than an always-on GPU at pilot volume |
| 2026-12-07 | No per-shop fine-tuning; knowledge + style profile + approved examples instead | Citable facts, instant changes, clean deletion |
| 2026-12-07 | pgvector inside Postgres for retrieval | One database, same row-level security |
| 2026-12-07 | English and Spanish at launch | Central Valley customer base |
| 2026-12-07 | Python only; no Rust in v1 | Pilot scale; revisit the public edge later if metrics justify it |
| 2026-12-07 | Plain tool-use loop, no LangGraph for text channels | Postgres is the only state; LangGraph considered for voice |
| 2026-12-07 | Google Cloud, Terraform, GitHub Actions | Gmail Pub/Sub, Cloud Run, owner preference |

## Open questions

Tick when answered and log the answer above.

- [ ] Which role creates a shop? `app_tenant` cannot, by design, and operator tooling is not built
      yet. Until then shops are created by the seed script and by tests
- [ ] Does a bookable service need a Spanish name? Code-filled templates such as the slot offer
      print the service name, and `bookable_service` holds one name
- [ ] Cloud Run reserves "some paths ending with `z`" and its docs advise avoiding all of them, so
      `/healthz` may not be reachable from outside once deployed. Rename it (for example `/health`)
      before Milestone 10?
- [ ] SMS provider: Twilio is assumed; say so before Milestone 4 if you prefer Telnyx
- [x] Embedding model and output size (Milestone 0): `gemini-embedding-2` at 768
- [ ] Transcription service (Milestone 6). Anthropic offers none, which leaves Google Cloud
      Speech-to-Text from doc 03's two candidates
- [ ] Confirm `gemini-embedding-2` is served in us-west1 (otherwise use the global endpoint) and
      its price; neither could be read from Google's pages. Check when API access is set up
- [ ] Transactional email service and sending domain
- [ ] Calendar library and its licence for technician lanes (Milestone 7B)
- [ ] Google Maps Platform monthly cost at the pilot shop's visit volume
- [ ] Can Jobber's API create, move and cancel a visit? (check in GraphiQL, Milestone 7D)
- [ ] Does Jobber require app review before pilot shops can connect?
- [ ] For Jobber shops: who sends confirmations and reminders, and how OfficeCrew sits beside
      Jobber's own AI Receptionist if the shop has it
- [ ] A pilot shop on Housecall Pro or ServiceTitan would have to schedule on the built-in
      calendar until its connector exists
- [ ] Each shop's cancellation cutoff and policy wording
- [ ] Same-technician preference and two-person jobs (not in the pilot; staff handle both)
- [ ] First pilot shops' job systems and website builders
- [ ] Bookable services and prices for the first shop
- [ ] Adviser review: SMS consent wording, urgent safety notice sent after an opt-out, missed-call
      texts, visit reminders as service messages, marketplace leads, retention periods
- [ ] Thumbtack API terms on AI-written replies
- [ ] OfficeCrew trademark and domain checks
- [ ] Languages beyond English and Spanish needed later

## Progress log

One line per completed item, newest first: date, milestone, item, PR link.

- 2026-12-11 · Milestone 1 · Database roles and row-level security on every table, with insert-only grants and 28 tests · https://github.com/rijothedeveloper/OfficeCrew/pull/14
- 2026-12-10 · Milestone 1 · Learning tables: website import and drafts, approved examples, knowledge gaps and copilot suggestions (5 tables), with 14 tests · https://github.com/rijothedeveloper/OfficeCrew/pull/13
- 2026-12-10 · Milestone 1 · Pilot workflow tables: chat sessions, forms, calls, estimate follow-up, outcomes and the daily brief (10 tables), with 19 tests · https://github.com/rijothedeveloper/OfficeCrew/pull/12
- 2026-12-10 · Milestone 1 · Knowledge tables: `knowledge_item`, `bookable_service`, `style_profile`, plus `retirement`, `embedding` and two current-version views, with 13 tests · https://github.com/rijothedeveloper/OfficeCrew/pull/11
- 2026-12-09 · Milestone 1 · Infrastructure tables: `inbound_event` and `job`, with 9 tests · https://github.com/rijothedeveloper/OfficeCrew/pull/10
- 2026-12-09 · Milestone 1 · Core tables (21) and the doc 02 enums, in five migrations, with 24 constraint tests · https://github.com/rijothedeveloper/OfficeCrew/pull/9
- 2026-12-09 · Milestone 0 · Embedding model decided: `gemini-embedding-2` at 768 dimensions; Anthropic offers no embeddings or transcription · https://github.com/rijothedeveloper/OfficeCrew/pull/8
- 2026-12-09 · Milestone 0 · GitHub Actions: lint, type-check, test on pull request, for both Python and `web/` · https://github.com/rijothedeveloper/OfficeCrew/pull/7
- 2026-12-09 · Milestone 0 · Next.js app in `web/` with a TypeScript client generated from the API's OpenAPI schema; `make dev` starts it with the API · https://github.com/rijothedeveloper/OfficeCrew/pull/6
- 2026-12-09 · Milestone 0 · FastAPI `api` app and `worker` entrypoint that both start and pass `/healthz` · https://github.com/rijothedeveloper/OfficeCrew/pull/5
- 2026-12-08 · Milestone 0 · dbmate wired up; `make dev`, `make test`, `make migrate` working · https://github.com/rijothedeveloper/OfficeCrew/pull/4
- 2026-12-08 · Milestone 0 · `docker-compose.yml` with Postgres 16 and the `pgvector` extension · https://github.com/rijothedeveloper/OfficeCrew/pull/3
- 2026-12-08 · Milestone 0 · Folder layout from `CLAUDE.md` · https://github.com/rijothedeveloper/OfficeCrew/pull/2
- 2026-12-08 · Milestone 0 · Python 3.12 project with `uv`, ruff, mypy (strict for `app/core`) and pytest · https://github.com/rijothedeveloper/OfficeCrew/pull/1
