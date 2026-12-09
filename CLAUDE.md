# OfficeCrew (Logic Shades)

AI conversation assistant for small trade contractors (HVAC first). It holds natural
conversations with customers by SMS, website chat, contact-form follow-up, email and
marketplace messages (voice later), answers from approved facts, collects job details and
photos, books standard visits, follows up on estimates and leads, and hands anything
sensitive to a named person at the shop.

## Source of truth

The specs live in `docs/`, exported from claude.ai under their doc titles. Read the one that
matches the task before writing code. Don't change behavior the specs define without asking.
`PLAN.md` and this file call them "doc 00" to "doc 05".

| Short name | File in `docs/` | What it covers |
| --- | --- | --- |
| doc 00 | `OfficeCrew 00 · Product Overview.md` | What the product does, channels, guardrails, rollout tiers |
| doc 01 | `OfficeCrew 01 · Requirements and Workflows.md` | Workflows W01–W30, business rules BR01–BR78, rehearsals R01–R66 |
| doc 02 | `OfficeCrew 02 · Data Model and State Machines.md` | Entities, state machines, invariants, constraints, database roles, retention |
| doc 03 | `OfficeCrew 03 · System Architecture.md` | Components, turn pipeline, send-once, Google Cloud, Terraform, CI/CD, costs |
| doc 04 | `OfficeCrew 04 · Integration Specs.md` | SMS/voice, chat widget, forms, website import, email, marketplaces, job systems |
| doc 05 | `OfficeCrew 05 · AI Conversation Design and Evaluation.md` | Model choice, context, tools, verifier, autonomy, personalization, evals, releases |

The two diagrams (doc 02 estimate states, doc 03 components) don't export; each is also
written out in text right below its placeholder.

Refer to workflow, rule and rehearsal IDs (W03, BR35, R14) in code comments, tests and commits.

## Pilot scope in one paragraph

Pilot = W01–W06, W10–W15, W17–W21, W25–W30. That includes job intake (W12), booking (W13),
reschedule and cancel (W25), the drag-and-drop shop calendar (W26), route planning (W27), the
customer portal (W28), two-way Jobber sync (W29) and day-before visit reminders (W30). Each shop has one calendar source: the
built-in calendar, or Jobber. Housecall Pro and ServiceTitan connectors, W07, W08, W16 and
W22–W24 are phase 2. Payments are not in scope. Rehearsals are tagged by phase in doc 01.

## Non-negotiable rules

1. **Safety gate before the model.** Rules-based opt-out and urgent detection run in code before
   any AI call and keep working when the model is down. A model second check may add a
   restriction (marked for staff review, BR56) but never removes one. Otherwise a restriction
   ends only with new consent plus shop review. Scopes are defined in BR55.
2. **Tools propose, the dispatcher acts.** The model has no tool that sends, discounts, cancels
   or reads another customer. Action tools create proposals (`action_proposal` or `draft` rows);
   only the dispatcher executes them.
3. **Send once.** Every outside effect is an `action` row reserved in a transaction before the
   external call: reserved → submitted → accepted → delivered, with failed, canceled and
   uncertain as in doc 02. Retries reuse the row. Unclear results become `uncertain`; never
   retry blindly.
4. **Final check twice.** Run the BR35 checks when the action is reserved, and re-run the stop
   checks in the short transaction that marks it submitted. A failed check cancels the action.
   Calendar writes use the BR78 checks. A booking, move or cancel is two chained actions (write,
   then confirmation) under one approval.
5. **Grounded replies.** Every fact in a reply must come from a tool result or approved knowledge
   cited in the turn footer; the verifier blocks anything else. Customers never see unverified
   text. Web chat shows a typing indicator and then the whole verified reply; no token streaming.
6. **Honest identity.** The assistant always says it is a virtual assistant and never claims to
   be human.
7. **Stateless engine.** Each turn rebuilds context from Postgres. No agent framework memory.
8. **Tenant isolation.** `shop_id` on every tenant table with row-level security always on;
   tools bound server-side to the turn's shop and conversation. Cross-shop work uses the narrow
   database roles in doc 02 (`ingest_writer`, `queue_runner`, `operator_ro`, `retention`).
9. **Insert-only history** for consents, estimate revisions, policy versions, knowledge and
   service versions, financial entries and audit events. A change is a new row; there are no
   `active` flags (a `retirement` row withdraws a version) and embeddings live in a side table. Approvals are
   ordinary state-machine rows with audited changes. The retention job's redaction is the only
   sanctioned update to insert-only tables.
10. **Owner approves all knowledge.** Website-imported drafts and gap fixes are never used in a
    reply until the owner approves them. Approved examples carry phrasing only (facts replaced
    by placeholders) and are never cited as facts.
11. **No per-shop fine-tuning.** Shop behavior comes from knowledge, style profile and approved
    examples, not from separate models.
12. **Automatic templates are the only unapproved sends in Draft mode.** The complete list is
    in doc 01 under BR54. Code fills every blank; the model writes none of their text. That
    includes slot offers, confirmation questions and booking confirmations (BR76). During a
    pause only the opt-out confirmation, urgent safety notice, holding notice and one-time
    code are sent.
13. **One calendar, one scheduling path.** Each shop has exactly one source of availability,
    the built-in calendar or Jobber (BR60). For a Jobber shop, Jobber wins on any difference
    (BR68) and a visit exists locally only after Jobber accepts the write (BR69). Slots come
    only from technicians qualified for the service (BR71); customers are offered times, not
    technician names (BR72). The assistant's tools, the customer portal and the staff calendar all
    call the same scheduling service, and every booking, move and cancel goes through the
    dispatcher. A reschedule is one transaction (BR57). Route optimization never changes a
    confirmed arrival window (BR63).
14. **Mask at ingest.** Card and ID-number patterns are masked before anything is stored
    (including `inbound_event` payloads and email MIME) and again before any model call.

## Stack

- Python 3.12, FastAPI, Pydantic v2
- PostgreSQL 16 (Cloud SQL), dbmate migrations in plain SQL. One IAM login per service;
  `SET LOCAL ROLE` per transaction; forced row-level security on tenant tables
- Work queue: Postgres `job` table with `SELECT ... FOR UPDATE SKIP LOCKED`; `LISTEN/NOTIFY` for web chat
- LLM: provider SDK tool-use loop behind `LlmClient` (no agent framework for text channels);
  main model Claude Sonnet 5.5 or GPT-5.3 (chosen by eval), the same provider's small model
  for checks and summaries during the pilot; prompt caching; structured outputs. Until the
  Milestone 8 bake-off, use Claude Sonnet 5.5 and Claude Haiku 5.5
- Retrieval: `pgvector` in the same Postgres. Embedding model chosen in Milestone 0 (default
  candidate: a Vertex AI embedding model); its output size fixes the `vector(n)` column
- Languages: English and Spanish
- Web front end: Next.js (App Router, TypeScript, React) in `web/`, installable PWA. It serves
  the staff app (incl. calendar), customer portal, quote page and operator dashboard
- FastAPI is a JSON API with an OpenAPI schema; `web` uses a TypeScript client generated from
  it. No business logic, database access or provider keys in Next.js. Session cookie set by
  the API; live updates over the API's WebSocket or SSE
- Chat widget: small TypeScript bundle built with esbuild, no framework, Shadow DOM
- Calendar page: a drag-and-drop calendar library with per-technician lanes, chosen in
  Milestone 7B after a licence check (react-big-calendar or FullCalendar's React component)
- Maps: Google Maps Platform (Places Autocomplete, Geocoding, Routes API) behind a connector
- Bot check: Cloudflare Turnstile. Notification email: a transactional email service
- Tracing: OpenTelemetry spans per turn; daily online scoring job
- Google Cloud, region us-west1: Cloud Run (`api`, `worker`, `web`, `migrate` job), Cloud SQL,
  Secret Manager, Cloud Storage (Pub/Sub only in phase 2, for Gmail). Projects `officecrew-staging`, `officecrew-prod`
- Terraform with a GCS backend; GitHub Actions with Workload Identity Federation

## Repository layout (target)

```
app/
  api/            # JSON API: webhooks, chat gateway, form endpoint, and the endpoints behind
                  # the staff app, calendar, portal, quote page and operator views
  core/           # policy engine (pure functions), state machines
  engine/         # conversation turn: context builder, agent loop, verifier, gate
  scheduling/     # slot search, holds, booking, reschedule/cancel, route suggestions (no I/O in rules)
  tools/          # tool implementations with schemas (read tools and action proposals)
  retrieval/      # embeddings, pgvector search, approved examples, website importer
  copilot/        # summaries, what-changed, reply suggestions, dictation
  learning/       # example redaction and retirement, knowledge-gap clustering
  workers/        # normalizer, safety gate, dispatcher, scheduler loop, retention job
  connectors/     # SMS, voice, email, maps, jobber, Thumbtack, Angi, other job systems
  llm/            # LlmClient, prompts (versioned files)
  db/             # SQL access
db/migrations/    # dbmate SQL files
web/              # Next.js app: staff app, calendar, customer portal, quote page, operator dashboard
widget/           # chat widget source (embedded on shops' sites; not part of Next.js)
tests/            # unit, integration (real Postgres), rehearsals R01–R66
evals/            # smoke set (Milestone 5), then simulated conversations, judges, runner
infra/            # Terraform: bootstrap/, modules/app/, envs/staging/, envs/prod/
.github/workflows/
docs/
```

## Conventions

- Front end: TypeScript strict mode; API types come from the generated client, never hand-written.
  Every rule is enforced by the API; the browser only displays and submits.
- Type hints everywhere; Pydantic models for every external payload, tool input/output and turn footer.
- The policy engine has no I/O: pass a snapshot, get a decision. Unit-test it heavily.
- Integration tests use a real Postgres (Docker) for anything touching actions, restrictions,
  conversations or the job queue.
- Every rehearsal R01–R66 is an automated test with its ID in the name, built with its feature.
- Prompt, tool-description, verifier or retrieval changes must pass `make eval` before merge.
  From Milestone 5 that means the smoke set; from Milestone 8 the full simulation suite.
- Scheduling rules are pure functions like the policy engine; calendar drops are validated on
  the server, never only in the browser.
- Logs carry IDs only: no message text, phone numbers or emails.
- No secret values in Terraform; Cloud Run resources ignore the container image (CI owns deploys).

## Commands

Fill these in as the project takes shape:

```
make dev        # Postgres in Docker with migrations applied, then api (port 8000), worker (8001)
                # and web (3000) with reload
make test       # rebuild the test database from the migrations, then unit + integration tests,
                # then the web tests
make lint       # ruff, mypy, ESLint and the TypeScript type-check
make client     # regenerate web's API schema and types; run after any API change
make eval       # smoke set, later the conversation simulation suite (not built yet)
make migrate    # dbmate up on the dev database
make db         # start Postgres only
make api        # run one service only; also `make worker` and `make web`
```

They need Docker, `uv`, `dbmate` and Node.js 24.15 or later on the PATH. `OFFICECREW_DB_PORT` moves
Postgres off port 5432; `API_PORT`, `WORKER_PORT` and `WEB_PORT` move the three services.

## Plan and progress

`PLAN.md` holds the milestones, task checklist, decisions log and progress log.

- Read `PLAN.md` at the start of every task; work on the first unchecked item in the current
  milestone unless told otherwise.
- When an item is done, tick it, add a line to the progress log, and stop for review.
- Record any decision that changes or clarifies the specs in the decisions log.
- Don't start the next milestone until the current one's exit criteria are met.
