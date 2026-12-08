# OfficeCrew (Logic Shades)

AI conversation assistant for small trade contractors (HVAC first). It holds natural
conversations with customers by SMS, website chat, contact-form follow-up, email and
marketplace messages (voice later), answers from approved facts, collects job details and
photos, books standard visits, follows up on estimates and leads, and hands anything
sensitive to a named person at the shop.

## Source of truth

The specs live in `docs/`. Read the one that matches the task before writing code.
Don't change behavior the specs define without asking.

| File (exported from the claude.ai doc of the same number) | What it covers |
| --- | --- |
| `docs/00-product-overview.md` | What the product does, channels, guardrails, rollout tiers |
| `docs/01-requirements-and-workflows.md` | Workflows W01–W24, business rules BR01–BR53, rehearsals R01–R39 |
| `docs/02-data-model.md` | Entities incl. learning tables, state machines, invariants, constraints |
| `docs/03-system-architecture.md` | Components, turn pipeline, send-once, Google Cloud, Terraform, CI/CD, costs |
| `docs/04-integration-specs.md` | SMS/voice, chat widget, forms, website import, email, marketplaces, job systems |
| `docs/05-ai-conversation-design.md` | Model choice, context, tools, verifier, autonomy, personalization, evals, releases |

Refer to workflow, rule and rehearsal IDs (W03, BR35, R14) in code comments, tests and commits.

## Non-negotiable rules

1. **Safety gate before the model.** Opt-out and urgent detection run in code before any AI
   call and keep working when the model is down. Restrictions apply across every channel and
   are never cleared except by a new consent plus shop review.
2. **Tools propose, the dispatcher acts.** The model has no tool that sends, discounts, cancels
   or reads another customer. Action tools create proposals; only the dispatcher executes them.
3. **Send once.** Every outside effect is an `action` row reserved in a transaction before the
   external call. Retries reuse it. Unclear results become `uncertain`; never retry blindly.
4. **Final check at dispatch.** Re-run BR35 checks in the same transaction that submits.
5. **Grounded replies.** Every fact in a reply must come from a tool result or approved knowledge
   cited in the turn footer; the verifier blocks anything else. Customers never see unverified text
   (web chat shows a typing indicator, not streamed tokens).
6. **Honest identity.** The assistant always says it is a virtual assistant and never claims to be
   human.
7. **Stateless engine.** Each turn rebuilds context from Postgres. No agent framework memory.
8. **Tenant isolation.** `shop_id` on every table, row-level security always on, tools bound
   server-side to the turn's shop and conversation.
9. **Append-only history** for consents, estimate revisions, approvals, policies, money and audit.
10. **Owner approves all knowledge.** Website-imported drafts and gap fixes are never used in a
    reply until the owner approves them. Approved examples shape wording only and are never cited
    as facts; they are redacted before reuse and retired when an underlying fact changes.
11. **No per-shop fine-tuning.** Shop behavior comes from knowledge, style profile and approved
    examples, not from separate models.

## Stack

- Python 3.12, FastAPI, Pydantic v2
- PostgreSQL 16 (Cloud SQL), dbmate migrations in plain SQL
- Work queue: Postgres `job` table with `SELECT ... FOR UPDATE SKIP LOCKED`; `LISTEN/NOTIFY` for web chat
- LLM: provider SDK tool-use loop behind `LlmClient` (no agent framework for text channels);
  main model Claude Sonnet 5.5 or GPT-5.3 (chosen by eval), Haiku-class model for checks and
  summaries; prompt caching; structured outputs
- Retrieval: `pgvector` in the same Postgres (knowledge items, approved examples)
- Languages: English and Spanish
- Tracing: OpenTelemetry spans per turn; daily online scoring job
- Google Cloud: Cloud Run (`api`, `worker`, `migrate` job), Cloud SQL, Secret Manager, Cloud Storage, Pub/Sub
- Terraform with a GCS backend; GitHub Actions with Workload Identity Federation

## Repository layout (target)

```
app/
  api/            # webhooks, chat gateway + widget, form endpoint, quote page, staff app
  core/           # policy engine (pure functions), state machines
  engine/         # conversation turn: context builder, agent loop, verifier, gate
  tools/          # tool implementations with schemas (read tools and action proposals)
  retrieval/      # embeddings, pgvector search, approved examples, website importer
  copilot/        # summaries, what-changed, reply suggestions, dictation
  learning/       # example redaction and retirement, knowledge-gap clustering
  workers/        # normalizer, safety gate, dispatcher, scheduler loop
  connectors/     # SMS, voice, email, Thumbtack, Angi, job systems
  llm/            # LlmClient, prompts (versioned files)
  db/             # SQL access
db/migrations/    # dbmate SQL files
widget/           # chat widget source
tests/            # unit, integration (real Postgres), rehearsals R01–R39
evals/            # simulated multi-turn conversations, scenarios, judges, runner
infra/            # Terraform: bootstrap/, modules/app/, envs/staging/, envs/prod/
.github/workflows/
docs/
```

## Conventions

- Type hints everywhere; Pydantic models for every external payload, tool input/output and turn footer.
- The policy engine has no I/O: pass a snapshot, get a decision. Unit-test it heavily.
- Integration tests use a real Postgres (Docker) for anything touching actions, restrictions,
  conversations or the job queue.
- Every rehearsal R01–R39 is an automated test with its ID in the name.
- Prompt, tool-description or verifier changes must pass `make eval` before merge.
- Logs carry IDs only: no message text, phone numbers or emails. Mask card-like numbers before
  storage and before any model call.
- No secret values in Terraform; Cloud Run resources ignore the container image (CI owns deploys).

## Commands

Fill these in as the project takes shape:

```
make dev        # api + worker locally against docker Postgres
make test       # unit + integration tests
make eval       # conversation simulation suite
make migrate    # dbmate up
```

## Plan and progress

`PLAN.md` holds the milestones, task checklist, decisions log and progress log.

- Read `PLAN.md` at the start of every task; work on the first unchecked item in the current
  milestone unless told otherwise.
- When an item is done, tick it, add a line to the progress log, and stop for review.
- Record any decision that changes or clarifies the specs in the decisions log.
- Don't start the next milestone until the current one's exit criteria are met.
