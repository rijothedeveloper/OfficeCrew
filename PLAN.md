# PLAN.md — OfficeCrew build plan

Working plan for Claude Code. Read this at the start of every task. Work on the first unchecked
item in the current milestone unless told otherwise. When an item is done, tick it, add a one-line
note under **Progress log**, and stop for review. Specs live in `docs/`; rules live in `CLAUDE.md`.

**Status:** Milestone 0 · in progress
**Target:** pilot-ready on staging with fictional shops, then one live shop in Draft autonomy

---

## Definition of done (every item)

- Code, migrations and tests merged on a branch with a PR
- `make test` passes; `make eval` passes if prompts, tools, verifier, retrieval or models changed
- Related rehearsal tests (R-IDs) added or updated and passing
- No secrets, message text, phone numbers or emails in logs
- Docs updated if behavior differs from the spec (ask first)

---

## Milestone 0 · Repo and local environment

- [x] Python 3.12 project with `uv` (or Poetry), ruff, mypy (strict for `app/core`), pytest
- [ ] Folder layout from `CLAUDE.md`
- [ ] `docker-compose.yml` with Postgres 16 and the `pgvector` extension
- [ ] dbmate wired up; `make dev`, `make test`, `make migrate` working
- [ ] FastAPI `api` app and `worker` entrypoint that both start and pass `/healthz`
- [ ] GitHub Actions: lint, type-check, test on pull request

**Exit:** a fresh clone runs `make dev` and `make test` green.

## Milestone 1 · Core data model

Spec: `docs/02-data-model.md`

- [ ] Migrations: shop, staff_user, channel_config, customer, contact_point, site, consent,
      restriction, conversation (with `language`), message, turn, tool_call, action, job, task,
      policy_version, knowledge_item (with `embedding vector`), style_profile, audit_event
- [ ] Learning tables: knowledge_import, knowledge_draft, approved_example (with `embedding`),
      knowledge_gap, copilot_suggestion
- [ ] Row-level security on `shop_id` for every table, with a test that tries cross-shop access
      (including vector search)
- [ ] Unique constraints, HNSW indexes, insert-only grants, example-retirement trigger
- [ ] Seed script with two fictional shops (Valley Air and one other) and test customers

**Exit:** constraint and RLS tests pass; seeds load.

## Milestone 2 · Policy engine and state machines

Spec: `docs/01-requirements-and-workflows.md` BR22–BR24, BR35; data model state tables

- [ ] Pure-function policy engine: restrictions, permissions/consent, contact hours, limits,
      autonomy decision (send / approve / hand off)
- [ ] State machine transitions for conversation, action, approval, task (reject invalid moves)
- [ ] Property-based tests (hypothesis) for limits and restriction precedence

**Exit:** 100% branch coverage on `app/core`.

## Milestone 3 · Queue and dispatcher (send-once)

Spec: `docs/03-system-architecture.md` turn pipeline and send-once; W17, BR35–BR37

- [ ] Postgres job queue with SKIP LOCKED, run_at, attempts, dead letter; LISTEN/NOTIFY wake-up
- [ ] Dispatcher: reserve action, final check, call connector, record outcome, `uncertain` path
- [ ] Fake SMS connector with configurable success, failure, timeout
- [ ] Reconciliation job for uncertain actions
- [ ] Tests: R21 (timeout), double-submit, parallel workers, stop-before-send (BR37)

**Exit:** concurrency tests prove exactly one send under retries and parallel workers.

## Milestone 4 · SMS ingest and safety gate

Spec: W04, W03 steps 1–4, BR14; `docs/04-integration-specs.md` SMS

- [ ] Webhook endpoint with signature verification (fake provider signatures in tests)
- [ ] `inbound_event` store and normalizer: message, contact point, conversation linking
- [ ] Safety gate: opt-out patterns (English, Spanish), urgent patterns, automated-message skip
- [ ] Restriction creation, opt-out confirmation in the customer's language, urgent task creation
- [ ] Debounce: one turn per burst
- [ ] Tests: R01, R02, R07, R27

**Exit:** opt-outs and urgent alerts work with the AI disabled, in English and Spanish.

## Milestone 5 · Conversation engine (Draft autonomy)

Spec: `docs/05-ai-conversation-design.md`; W03, BR05–BR13, BR44

- [ ] `LlmClient` over the provider SDK with prompt caching and structured outputs; versioned prompts
- [ ] Model routing: main model for turns, small model for checks and summaries
- [ ] Embeddings + `pgvector` retrieval for knowledge items
- [ ] Context builder: conversation, verified records, knowledge, style profile, language,
      approved examples (empty at first)
- [ ] Read tools: search_knowledge, get_service, check_service_area, get_customer_summary
- [ ] Action-proposal tools: request_callback, hand_off (others in Phase 2)
- [ ] Agent loop with max 4 tool rounds and structured footer
- [ ] Verifier: claim check (examples never citable), support check, blocked content, disclosure, format
- [ ] Gate to approval queue (Draft); fallbacks for model errors
- [ ] Turn tracing with OpenTelemetry (context size, tools, checker, cost, latency)
- [ ] Tests: R03, R04, R05, R06, R08, R22, R24

**Exit:** fictional English and Spanish conversations produce grounded drafts in the approval queue.

## Milestone 6 · Staff app and copilot

Spec: W14, W18, BR43

- [ ] Staff sign-in (passkeys or magic link), roles per shop
- [ ] Approval queue with one-tap approve; edit, reject, defer, reassign
- [ ] Conversation view with two-line summary, "what changed", takeover and release
- [ ] Voice dictation → checked reply preview; slot-conflict warning; override reason recorded
- [ ] Suggested next step on tasks (never auto-sent)
- [ ] Tasks: owner, backup, due time, overdue alerts, urgent alerts with fallback
- [ ] Shop and channel pause switches; owner-only release (BR38)
- [ ] Mobile performance: queue loads in under 3 seconds on a phone connection
- [ ] Tests: R23, R29

**Exit:** a staff member can run a full conversation from a phone, including by voice.

## Milestone 7 · Website chat and contact forms

Spec: W05, W06, BR15–BR18, BR42; integration specs chat widget and forms

- [ ] Chat widget (`widget/`): disclosure header, typing indicator, consent checkbox, language labels
- [ ] Quick-reply buttons, photo upload, address autocomplete with server-side area check
- [ ] Chat gateway: sessions, WebSocket with SSE fallback, bot check, rate limits, CORS
- [ ] Card-number masking in browser and server
- [ ] Form endpoint with consent evidence, spam checks, duplicate merge
- [ ] First text within 2 minutes in contact hours; email fallback without consent; two follow-ups max
- [ ] Tests: R09, R10, R11, R12, R13, R28

**Exit:** a test website hosts the widget and form, and both flow into one conversation.

## Milestone 8 · Evaluation harness and model choice

Spec: AI design "Evaluation", "Release process", "Model choice"

- [ ] Simulated-customer runner against a fictional shop with fixed knowledge, slots and records
- [ ] Code checks for release-blocking failures; rubric judge for quality scores
- [ ] First 100 scenarios across all categories incl. 30 Spanish; grow to about 300 + 20 learning
- [ ] Bake-off: Claude Sonnet 5.5 vs GPT-5.3 for turns; record failures, scores, cost per turn
- [ ] `make eval` in CI for prompt, tool, verifier, retrieval and model changes
- [ ] Daily online scoring job design (runs in production from Milestone 11)

**Exit:** main model chosen and logged in Decisions; zero release-blocking failures.

## Milestone 9 · Onboarding and learning loop

Spec: W02 website import, BR41, BR44, BR45; integration specs website import

- [ ] Website importer (robots rules, rate limit, source URLs) → knowledge drafts
- [ ] Owner review screen: approve, edit, discard; prices and areas flagged
- [ ] Style profile settings screen
- [ ] Approved-example pipeline: redact, embed, tag, retrieve, retire on fact change
- [ ] Weekly knowledge-gap report with "add a knowledge item" → owner approval
- [ ] Tests: R26, R30, R31

**Exit:** a new fictional shop goes from website URL to approved knowledge in under 30 minutes.

## Milestone 10 · Google Cloud staging

Spec: architecture "Google Cloud stack" and "Deployment with Terraform and GitHub Actions"

- [ ] `infra/bootstrap`: state bucket, CI service account, Workload Identity Federation
- [ ] `infra/modules/app`: Cloud Run api/worker/migrate, Cloud SQL with pgvector, secrets, buckets,
      Pub/Sub, alerts
- [ ] `envs/staging` applied from CI
- [ ] `deploy.yml`: build, migrate, deploy, smoke test, short conversation simulation
- [ ] Real SMS provider in staging with a test number

**Exit:** merge to `main` deploys to staging automatically; all rehearsals pass there.

## Milestone 11 · Pilot workflows

Spec: W10, W11, W15, W19, W20

- [ ] Estimate import, matching, eligibility, enrollment cap, reminders on day 2 and 7 (W10)
- [ ] Missed-call detection and one text per 24 hours (W11); R17
- [ ] Secure quote link page (W15)
- [ ] Morning list and weekly report incl. learning and gap sections (W19)
- [ ] Owner daily brief: subscriptions, metrics snapshot by code, highlight phrasing, detail filter,
      send from the Logic Shades notification number (W21); R32, R33
- [ ] Closeout checklist (W20)
- [ ] Tests: R16, R18 (intake basics), R25 as applicable

**Exit:** a full pilot rehearsal runs end to end on staging.

## Milestone 12 · Production and first shop

- [ ] `envs/prod` with approval gate; production 10DLC registration complete
- [ ] First shop setup (W01, W02) with website import and sending off
- [ ] Draft autonomy on SMS and web chat; review every reply
- [ ] Daily online scoring and per-shop spend alerts live
- [ ] Weekly review of edits, handoffs and gaps; add misses to the eval set

**Exit:** owner releases the first channel.

## Phase 2 (after pilot results)

- [ ] Job intake with photos (W12) and job-system connector for the first shop's system
- [ ] Booking standard services (W13); R19, R20
- [ ] Waitlist and cancellation fill: slot watcher, ranking, one-at-a-time offers (W22); R34, R35
- [ ] Quote explainer: estimate options import, glossary, stricter verifier profile (W23); R36, R37
- [ ] Post-visit summary: completion trigger, notes and photos, approval, separate from reviews (W24); R38, R39
- [ ] Email conversations (W07)
- [ ] Thumbtack and Angi (W08); R14, R15
- [ ] Review requests (W16)
- [ ] Assisted, then Full autonomy per channel

## Later

- [ ] Voice calls with real-time speech models (W09)
- [ ] Season-aware and appointment reminders (marketing consent only); invoice and deposit links
- [ ] RCS rich messaging; WhatsApp
- [ ] Fine-tuned opt-out/urgency classifier; distilled small model for routine turns
- [ ] Rust edge service (ingest, chat gateway, quote page) only if the signals in
      `docs/03-system-architecture.md` "Future: Rust edge service" appear

---

## Decisions log

Record decisions that change or clarify the specs. Newest first.

| Date | Decision | Why |
| --- | --- | --- |
| 2026-12-08 | Package manager is `uv` with a committed `uv.lock`; the app runs from source with no build step. mypy is strict for `app/core` only; every other module still needs full annotations | `uv` supplies Python 3.12 itself; matches the Milestone 0 item |
| 2026-12-07 | Added W21 owner daily brief (pilot) and W22 waitlist fill, W23 quote explainer, W24 post-visit summary (phase 2) | Owner engagement; busy-season revenue; higher estimate acceptance; trust after visits |
| 2026-12-08 | Product renamed OfficeCrew; "Quote Rescue" kept as the name of the estimate follow-up feature (W10). Repo folder and Google Cloud project IDs still use `quote-rescue` until decided | Product now covers the whole front desk; trademark and domain checks still to do |
| 2026-12-07 | Docs numbered 00–05; repo files `docs/00-…` to `docs/05-…` | One naming scheme across claude.ai and the repo |
| 2026-12-07 | Hosted models (Sonnet 5.5 or GPT-5.3, picked by eval) + Haiku-class for checks | Reliability; cheaper than an always-on GPU at pilot volume |
| 2026-12-07 | No per-shop fine-tuning; knowledge + style profile + approved examples instead | Citable facts, instant changes, clean deletion |
| 2026-12-07 | pgvector inside Postgres for retrieval | One database, same row-level security |
| 2026-12-07 | English and Spanish at launch | Central Valley customer base |
| 2026-12-07 | Python only; no Rust in v1 | Pilot scale; revisit the public edge later if metrics justify it |
| 2026-12-07 | Plain tool-use loop, no LangGraph for text channels | Postgres is the only state; LangGraph considered for voice |
| 2026-12-07 | Google Cloud, Terraform, GitHub Actions | Gmail Pub/Sub, Cloud Run, owner preference |

## Open questions

Mirror of the requirements doc; tick when answered and log the answer above.

- [ ] First pilot shops' job systems and website builders
- [ ] Bookable services and prices for the first shop
- [ ] Adviser review of SMS consent wording (forms, chat, missed-call texts, marketplace leads)
- [ ] Thumbtack API terms on AI-written replies
- [ ] Languages beyond English and Spanish needed later

## Progress log

One line per completed item, newest first: date, milestone, item, PR link.

- 2026-12-08 · Milestone 0 · Python 3.12 project with `uv`, ruff, mypy (strict for `app/core`) and pytest · https://github.com/rijothedeveloper/OfficeCrew/pull/1
