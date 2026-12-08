# OfficeCrew 03 · System Architecture

Dec 7, 2026 · @rijo george

## Architecture principles

OfficeCrew is a Python modular monolith on Google Cloud: FastAPI services on Cloud Run, Cloud SQL for PostgreSQL as the single source of truth and work queue, and a conversation engine that calls the model with tools. At pilot scale this is simpler and safer than microservices, and every guarantee in the rules is enforced inside one database transaction.

- **Ingest fast, think later.** Webhooks, chat messages and form posts are verified, stored and acknowledged at once; conversation turns run in workers.
- **The engine is stateless.** Each turn rebuilds its context from Postgres; no agent framework keeps its own memory.
- **Tools propose, the dispatcher acts.** The model's action tools only create proposals; the dispatcher reserves, rechecks and executes them.
- **Rules before the model.** Opt-out and urgent detection run in code before any AI call, so they keep working when the model is down.
- **Fail closed.** Missing data, stale feeds or an unhealthy dependency hold work.
- **One kill switch per shop and per channel**, checked on every dispatch.

**Future: Rust edge service.** v1 is Python only. If pilot metrics justify it, the public edge (webhook ingest, web chat gateway and quote page) can move to a small Rust service (axum and tokio) while everything else stays in Python.

- **Why the edge:** it holds many mostly idle chat WebSockets, must acknowledge webhooks fast and scale to zero safely, and is the only internet-facing code, where strict types and memory safety help most.
- **Why the swap is clean:** the edge only verifies requests, stores raw `inbound_event` rows, records page actions, and relays verified chat replies; Postgres is the contract, so the Python workers don't change.
- **Signals to act on:** concurrent chat connections per `api` instance approaching its limit, cold starts slowing webhook acknowledgments, or the always-on `api` instance becoming a meaningful share of hosting cost.
- **Never in Rust:** the conversation engine, tools, retrieval, copilot, policy engine or dispatcher.

## Components

&#91;embedded content: components · 6 services, 1 database, 6 channels and outside systems\]

Every channel enters through the ingest API and chat gateway, every effect leaves through the dispatcher, and the components in between coordinate only through Postgres. The conversation engine calls the model provider but holds no keys to the outside world.

## Component responsibilities

| Component | Runs as | Responsibility |
| --- | --- | --- |
| Ingest API | Cloud Run `api` | Webhooks from SMS, calls, Gmail push, Thumbtack, Angi, job systems; contact-form posts. Verify, store raw `inbound_event`, enqueue, return 200 |
| Chat gateway | Cloud Run `api` | Serves the chat widget script; WebSocket or server-sent events per chat session; bot checks and rate limits; writes chat messages as inbound events and streams replies back |
| Quote page | Cloud Run `api` | Public, `noindex` quote page by token; page buttons become inbound events |
| Staff app | Cloud Run `api` | Phone-friendly web app: approval queue, tasks, conversations with takeover and release, owner settings, pause |
| Normalizer | Cloud Run `worker` | Turns raw events into messages, calls, leads and form submissions; de-duplicates; links contacts and conversations |
| Safety gate | Cloud Run `worker` | Rules-based opt-out, urgent and automated-mail detection before any AI; writes restrictions and urgent tasks |
| Conversation engine | Cloud Run `worker` | Runs a W03 turn: builds context, calls the model with tools, verifies the draft, applies the autonomy gate |
| Policy engine | Library | Pure functions: eligibility, permissions, limits, booking rules, autonomy decisions. No I/O |
| Dispatcher | Cloud Run `worker` | Reserves actions, runs final checks, calls providers, reconciles uncertain results |
| Scheduler | Cloud Run `worker` loop | Fires reminders, follow-ups, task deadlines, slot-hold expiries, refund polls from the `job` table |
| Connectors | Library | One module per outside system behind an interface; only the normalizer and dispatcher call them |
| Voice bridge (later) | Separate Cloud Run service | Bridges phone audio streams to a real-time speech model; uses the same tools and dispatcher |

**Supporting components**

| Component | Runs as | Responsibility |
| --- | --- | --- |
| Website importer | `worker` job | Reads the shop's public site (robots rules respected), splits pages, asks the model to draft knowledge items, services and FAQs with source URLs, stores drafts for owner review (BR41) |
| Retrieval | Library over Postgres `pgvector` | Embeds knowledge items and approved examples; returns the most relevant items and the 2–3 most similar approved replies for a turn, filtered by shop and language |
| Learning jobs | `worker` jobs, nightly and weekly | Redact and store approved examples, retire stale ones, cluster handoffs into the knowledge-gap report |
| Staff copilot | `api` + `worker` | Conversation summaries, "what changed", reply suggestions, dictation (speech-to-text, then a draft in the conversation's language), slot-conflict checks |
| Tracing and online checks | OpenTelemetry + daily `worker` job | Records every turn's context size, tool calls, checker result, cost and latency; scores a daily sample of real conversations with the evaluation judges and alerts on drops |

| Component | Runs as | Responsibility |
| --- | --- | --- |
| Daily brief job | `worker` scheduler | At each shop's brief time, snapshots yesterday's metrics, picks the top items, sends through the dispatcher from the Logic Shades notification number (W21) |
| Slot watcher | `worker` | Turns job-system cancellation events (or a 10-minute poll) into `slot_opening` rows and runs the one-at-a-time offer loop with expiries (W22) |
| Quote explainer | Conversation engine + quote page | Same engine with the estimate options tool and a stricter verifier profile: every claim must cite an option or line of the current revision (W23) |
| Visit summary job | `worker` | On job completion, pulls tech notes and photos, drafts the summary with the small model, queues it for tech or staff approval (W24) |

## Conversation turn pipeline and send-once design

**Turn pipeline**

1. **Ingest.** Verify, insert `inbound_event` (unique on source and external ID), enqueue `normalize`, return 200. Web chat targets under 300 ms to acknowledge.
2. **Normalize.** Create the message, link contact and conversation, enqueue `safety`.
3. **Safety gate (no AI).** Opt-out patterns create restrictions and cancel pending actions; urgent patterns create urgent tasks; staff takeover or automated mail ends the turn.
4. **Debounce.** The `turn` job runs 15 seconds after the last message from that sender (2 seconds for web chat), so bursts become one turn.
5. **Context build.** Load recent messages, verified customer records, open estimate, request or booking, relevant knowledge items, the 2–3 most similar approved replies, the style profile, the conversation's language, channel policy and autonomy level.
6. **Agent loop.** Call the model with the system prompt, context and tools; execute read tools; record action proposals; repeat up to 4 tool rounds; get the draft reply.
7. **Verify.** Claim checks against tool results and knowledge, blocked-content filters, disclosure and length rules.
8. **Gate.** Policy engine decides: send automatically, queue for approval, or hand off.
9. **Dispatch.** The dispatcher reserves and sends; web chat shows a typing indicator during the turn and receives the reply only after verification, so unverified text never reaches the customer.

**Send-once**

1. In one transaction: lock the conversation and contact point, run the BR35 final checks and limits, insert `action (idempotency_key, reserved)`.
2. Commit, then call the provider with the idempotency key where supported.
3. Accepted → `submitted`; clear rejection → `failed`; timeout or unclear → `uncertain`, frozen, and reconciled by searching the provider. Never a blind retry.
4. Delivery callbacks move the action to `delivered` or `failed`.

**Work queue.** Jobs live in a Postgres `job` table picked with `SELECT … FOR UPDATE SKIP LOCKED`, so enqueueing commits with the data change. Each job has `run_at`, attempts and a dead-letter state that alerts the operator. Web chat uses Postgres `LISTEN/NOTIFY` to wake the worker immediately instead of polling.

## Security and data handling

- **Isolation.** `shop_id` on every row with Postgres row-level security; automated tests try cross-shop access on every endpoint and every tool.
- **Tool scoping.** Every tool runs with the turn's shop and conversation bound by the server; the model can't pass another shop's or customer's IDs.
- **Sign-in.** Individual staff accounts with passkeys or magic links, a second factor for owners, per-shop roles, immediate revocation.
- **Secrets.** Provider and OAuth tokens in Secret Manager with Cloud KMS; never in logs, the database or Terraform state.
- **Service identities.** Each Cloud Run service has its own service account with least privilege; Cloud SQL uses IAM database authentication.
- **Public surfaces.** Chat widget, form endpoint and quote page get bot checks, per-IP and per-token rate limits, strict CORS to the shop's registered domains, and input size limits.
- **Personal data.** Logs carry IDs only. Card numbers and similar patterns are masked before storage and before any model call. Photos sit in a private bucket behind short-lived signed URLs.
- **AI data.** Only fields needed for the turn go to the model provider, under a no-training agreement with short retention.
- **Recordings (later).** Call recordings are stored privately with the same retention schedule and access logging.
- **Audit.** Every decision, approval, takeover, policy change, pause and release writes an `audit_event`; Cloud Audit Logs cover infrastructure.
- **Retention.** Per-shop schedule applied nightly; restrictions and consent records are kept as long as needed to honor them.

## Google Cloud stack

| Layer | Choice | Why |
| --- | --- | --- |
| Region | us-west1 (Oregon) or us-west2 (Los Angeles) | Close to California pilot shops |
| Services | One Python 3.12 container image run as Cloud Run `api` and `worker`, plus the Cloud Run Job `migrate` | One codebase and typed models everywhere |
| `api` | Request-based billing; min 1 instance in production for web chat and webhooks, 0 in staging; session affinity for chat connections | Fast responses where customers wait |
| `worker` | Instance-based billing (CPU always allocated), min 1; runs normalizer, safety gate, conversation engine, dispatcher and scheduler loops | Continuous queue polling |
| Database | Cloud SQL for PostgreSQL 16, Enterprise edition, high availability in production, point-in-time recovery | Source of truth and queue |
| DB access | Cloud SQL Python Connector with IAM database authentication | No passwords, no VPC connector |
| Migrations | dbmate, plain SQL | Constraints and row-level security stay readable |
| AI | Model provider API (Anthropic or OpenAI) behind an internal `LlmClient`; Vertex AI as an alternative route | Swap providers without code changes |
| Files | Cloud Storage private buckets for photos, imports and recordings | Signed URLs, lifecycle rules |
| Secrets | Secret Manager and Cloud KMS | Per-shop tokens |
| Gmail push | Pub/Sub topic and push subscription to `api` | Required by Gmail watch |
| Chat widget | Static script served by `api` with a long cache lifetime and a version in its URL | One line for shops to paste |
| Domains | Cloud Run custom domains; a global HTTPS load balancer with Cloud Armor if abuse appears | Start simple |
| Observability | Cloud Logging, Cloud Monitoring alerts, Cloud Trace via OpenTelemetry | Dead letters, stale feeds, uncertain actions, turn latency |
| Environments | Separate projects `quote-rescue-staging` and `quote-rescue-prod` | Isolation and cost visibility |

**Additional choices for retrieval, language and copilot**

| Layer | Choice | Why |
| --- | --- | --- |
| Vector search | `pgvector` extension on Cloud SQL with HNSW indexes | One database, same row-level security |
| Embeddings | Provider embedding API behind `LlmClient`, one model for English and Spanish | Swap without schema changes; re-embed on model change |
| Model routing | Main model for conversation turns; small model for summaries, opt-out and urgency double-checks, photo reading, drafting imports | Lower cost and latency |
| Structured outputs | Provider JSON-schema or tool-call mode for every tool call and reply footer | Fewer malformed responses |
| Prompt caching | System prompt, tool definitions and shop profile as a cached prefix | Cached input costs a fraction of normal input |
| Speech-to-text | Provider transcription API for staff dictation (and voice later) | No audio stored beyond the retention schedule |
| Address autocomplete | Places autocomplete in the chat widget, checked server-side against the service area | Fewer address mistakes |
| LLM tracing | OpenTelemetry spans in Cloud Trace, with a turn viewer in the operator dashboard | Debug any reply end to end |

## Deployment with Terraform and GitHub Actions

Terraform owns the infrastructure and changes rarely; GitHub Actions owns the application and deploys on every merge.

**Repository layout**

```
infra/
  bootstrap/          # one-time: state bucket, CI service account, Workload Identity Federation
  modules/app/        # Cloud Run, Cloud SQL, IAM, secrets, buckets, Pub/Sub, alerts
  envs/staging/       # backend "gcs" { prefix = "staging" }, staging.tfvars
  envs/prod/          # backend "gcs" { prefix = "prod" },  prod.tfvars
.github/workflows/
  infra.yml           # terraform plan on PR, apply on merge (staging) or approval (prod)
  deploy.yml          # test, eval, build, migrate, deploy
```

**Terraform creates** the enabled APIs, Artifact Registry, Cloud SQL with IAM users, Cloud Run `api` and `worker`, the `migrate` job, one service account per service, empty Secret Manager secrets (values added with `gcloud secrets versions add`), buckets with lifecycle rules, the Gmail Pub/Sub topic, monitoring alerts, and a Workload Identity Federation pool trusted only for this repository.

**State** lives in a versioned Cloud Storage bucket with one prefix per environment; the GCS backend locks during applies. OpenTofu can replace Terraform without changes.

**Image ownership.** Cloud Run resources ignore the image, so `terraform apply` never rolls back a deploy:

```
lifecycle {
  ignore_changes = [template[0].containers[0].image]
}
```

**Application pipeline**

1. Pull request: lint, type-check, unit and integration tests, the AI evaluation suite when prompts, tools or models change, and `terraform plan` when `infra/` changes.
2. Merge to `main`: build once, tag with the commit SHA, push to Artifact Registry.
3. Run `migrate` (backward-compatible migrations only), deploy `api` and `worker` to staging, run smoke tests and a short conversation simulation.
4. Release tag: a GitHub Environment with required approval promotes the same image digest to production, migrates, deploys.
5. Rollback: move traffic to the previous Cloud Run revision.

**First-time setup:** create both projects with billing, run `infra/bootstrap` once locally, add the Workload Identity provider and project IDs as GitHub variables, merge to `main`, then add secret values and connect a test shop.

## Monthly cost estimate

Hosting is roughly $105 a month for a lean pilot and $210–230 for production; model usage and SMS scale with conversation volume and must be measured in the pilot. List prices checked 2026-12-07.

| Item | Staging | Pilot (lean) | Production |
| --- | --- | --- | --- |
| Cloud Run `api` | Scales to zero, \~$0 | Scales to zero, \~$0–5 | 1 vCPU / 1 GiB always on, \~$50 |
| Cloud Run `worker` | Only during tests, \~$0–5 | 1 vCPU / 512 MiB always on, \~$45 | 1 vCPU / 1 GiB always on, \~$50 |
| Cloud SQL | Shared-core test instance, \~$9 | 1 vCPU / 3.75 GB single zone, \~$49 + storage \~$4 | Same with high availability, \~$99 + storage \~$8 |
| Storage, secrets, Pub/Sub, logging, registry | \~$1 | \~$5 | \~$5 |
| Load balancer (optional) | — | — | \~$18 |
| **Hosting total** | **\~$10–15** | **\~$105** | **\~$210–230** |

**Usage-based costs, not included above**

- **Model usage, estimated:** about $0.03 per turn and $0.17 per six-turn conversation with Claude Sonnet 5.5 or GPT-5.3 for turns and Haiku-class models for checks, assuming about 3 model calls per turn, a 4,000-token cached prefix, 3,500 new input tokens per call and 500 output tokens per turn. A shop with 500 conversations a month is about $85; Opus-class turns would roughly double it. Measure real token counts in staging, since history length and tool results vary.
- **Embeddings, summaries, transcription:** a few dollars per shop per month at pilot volume.
- **Self-hosting an open model instead:** one always-on NVIDIA L4 GPU on Cloud Run is about $490 a month before redundancy and operations, more than API usage until roughly 2,800 conversations a month, and with weaker instruction-following. Not recommended for the pilot.
- **SMS and MMS** = messages × provider and carrier fees, plus 10DLC registration and campaign fees.
- **Marketplace lead fees** are the shop's cost, tracked in reporting.

Model prices used, per million tokens: Sonnet 5.5 $2 input, $10 output ([source](https://apidog.com/blog/claude-sonnet-5-5-pricing/)), cached reads $0.10 ([Anthropic pricing](https://platform.claude.com/docs/en/about-claude/pricing?)); Haiku 5.5 $0.10 input, $0.50 output for prompts up to 100K tokens ([source](https://apidog.com/blog/claude-haiku-5-5-pricing/)); GPT-5.3 $1.75 input, $0.175 cached, $14 output ([OpenAI rate card](https://help-lb.openai.com/en/articles/20001415)). L4 GPU $0.0001867 per second without zonal redundancy ([Cloud Run pricing](https://cloud.google.com/run/pricing/?authuser=2)).

Prices used: Cloud Run instance-based $0.000018 per vCPU-second and $0.000002 per GiB-second after a free tier of 240,000 vCPU-seconds and 450,000 GiB-seconds per month ([Cloud Run pricing](https://cloud.google.com/run/pricing/?authuser=2)); Cloud SQL Enterprise $0.0413 per vCPU-hour and $0.007 per GiB-hour, doubled for high availability ([Cloud SQL pricing](https://cloud.google.com/sql/pricing?hl=zh-tw)); test instance example $9.37 per month ([Cloud SQL pricing examples](https://cloud.google.com/sql/docs/postgres/pricing-examples?hl=en)). New Google Cloud customers receive $300 in credits ([Cloud SQL pricing](https://cloud.google.com/sql/pricing?authuser=0&hl=tr)).

## Failure handling and operations

| Failure | Detection | Automatic response | Recovery |
| --- | --- | --- | --- |
| Model provider down or slow | Error rate, timeouts, schema failures | Safety gate keeps running; turns queue for staff; web chat says a person will follow up and collects contact details; fixed missed-call template continues if its checks pass | Re-run the evaluation suite before re-enabling automatic replies |
| Verifier blocks rise | Block rate per shop | Alert operator; shop drops to Draft autonomy for affected topics | Review blocked turns, fix knowledge or prompts |
| Channel feed goes quiet | Heartbeat per source per shop | Block app-started messages on that channel; alert operator | Reconcile missed events in order, owner release |
| Provider timeout on send | Dispatcher | Action uncertain; follow-ups frozen | Reconcile by provider reference |
| Job-system write fails | Connector error | Booking or request held; staff task | Staff complete manually; record reference |
| Chat abuse or spam | Rate limits, bot-check failures | Throttle or block the session or IP | Review; add Cloud Armor rules if needed |
| Urgent alert unacknowledged | Task timer | Fallback contact after 5 minutes | Repair the route; suspend outreach if coverage can't be kept |
| Dead-letter job | Queue monitor | Operator alert | Fix and requeue explicitly |

The operator dashboard shows per shop and channel: feed health, queue depth, turn latency, handoff and block rates, uncertain actions, overdue tasks, model spend and the pause switches. Backups are restored to staging monthly as a test.
