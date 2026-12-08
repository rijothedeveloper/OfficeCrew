# OfficeCrew 02 · Data Model and State Machines

Dec 7, 2026 · @rijo george

## Modeling principles

Postgres is the single source of truth: conversations, work state, restrictions and money are separate records, and no AI component keeps state of its own.

- **Every row belongs to one shop.** `shop_id` on every table; row-level security enforces it.
- **Conversation is the spine.** One open conversation per customer per shop; messages from every channel attach to it. A conversation can exist with no estimate, request or job.
- **Turns are the AI's unit of work.** Each turn records the inbound messages it covered, context used, tool calls, draft, verifier result and outcome.
- **Restrictions and consents are their own tables** and apply across every matching conversation and channel.
- **Append, don't overwrite.** Estimate revisions, approvals, policy versions, consents, financial entries and audit events are insert-only.
- **External IDs are unique keys**, so replays are harmless.
- **Actions are reserved before they run.** Every send, booking and external write is an `action` row with a unique key.
- **Times are UTC instants**, displayed in the shop's named timezone.

Similarity search over knowledge items and approved examples uses the `pgvector` extension inside the same Postgres, so embeddings sit under the same row-level security as everything else and no separate vector database is needed.

## Entities

| Entity | Key fields | Belongs to | Notes |
| --- | --- | --- | --- |
| shop | name, timezone, status (active, paused), contact hours, settings version | — | Tenant root |
| staff\_user | name, roles, duty hours, backup\_id | shop | Individual sign-in |
| channel\_config | channel, status, autonomy level (draft, assisted, full), policy\_version | shop | One per channel |
| customer | display name, verified status | shop | A household or decision-maker |
| contact\_point | type (sms, email, phone, web\_session, thumbtack, angi), value, verified\_at | customer (nullable until matched) | Never merge customers on a shared phone alone |
| site | address, in\_service\_area | customer |  |
| consent | contact\_point, purpose, channel, source (form, chat, verbal, import), wording version, evidence (time, IP, page), revoked\_at | shop | Insert-only |
| restriction | scope, channel, reason, source message | shop + contact\_point or customer | Never deleted; release needs a new consent and review |
| conversation | customer, state, current channel, identity verified, staff takeover by, last activity | shop | Spine for all channels |
| message | conversation, channel, direction, body, provider\_message\_id, sent or received at, delivery state | conversation | Original text kept once |
| turn | conversation, inbound message IDs, context snapshot ref, model and prompt version, draft, verifier result, outcome | conversation | One per AI step |
| tool\_call | turn, tool, arguments, result, latency | turn | Read tools and action proposals |
| chat\_session | conversation, browser token hash, started, last seen, bot-check result | conversation | W05 |
| form\_submission | fields, consent ref, page URL, spam score | conversation | W06 |
| marketplace\_lead | platform, platform\_lead\_id, type, cost, refund state | conversation | W08 |
| call | original\_call\_id, legs, disposition, recording ref | shop + contact\_point | W09, W11 |
| decision | job\_ref, state, hold reason, cohort | customer + site | Estimate follow-up (W10) |
| estimate\_revision | source row ID, amount, terms, valid\_until, delivered\_at | decision | Insert-only |
| quote\_link | token hash, estimate\_revision, recipient, expires\_at, revoked\_at | decision | W15 |
| service\_request | symptom, urgency, intake fields, job\_system\_ref, state | customer + site | W12 |
| photo | storage key, message, extracted model and serial, risk flags | service\_request | Private Cloud Storage |
| bookable\_service | name, price, duration, terms, active | shop | W02 |
| booking | service, slot, price, job\_system\_ref, state | service\_request | W13 |
| knowledge\_item | topic, text, effective dates, reviewer, version | shop | Approved facts |
| policy\_version | kind, content, approved\_by, active window | shop | Insert-only |
| draft | conversation or decision, content, sources, policy version | shop | Revisions are new rows |
| approval | draft, approver, bound-facts hash, expires\_at, state | draft | Single use |
| action | kind (send, booking\_write, request\_write, platform\_reply), idempotency key, state, provider ref | shop | Reserved before execution |
| task | type, question, owner, backup, due\_at, original\_due\_at, state | shop + linked record | W14 |
| review\_request | job, platform, sent action, clicked\_at | job\_record | W16 |
| job\_record | milestones and dates | decision or service\_request | Outcomes |
| financial\_entry | type (receipt, refund, cost, lead\_fee, lead\_refund), amount, external ID | job\_record or marketplace\_lead | Insert-only |
| audit\_event | actor, time, entity, before, after, reason | shop | Every decision and change |

**Onboarding, language and learning**

| Entity | Key fields | Belongs to | Notes |
| --- | --- | --- | --- |
| knowledge\_import | site URL, started, pages read, status | shop | One per website read (BR41) |
| knowledge\_draft | source URL, fetched at, proposed kind (fact, service, FAQ), content, state (draft, approved, edited, discarded), reviewer | knowledge\_import | Becomes a knowledge\_item or bookable\_service only on approval |
| knowledge\_item (added fields) | embedding `vector`, source draft | shop | Embedding refreshed when the text changes |
| style\_profile | formality, emoji on or off, sign-off, phrases to use, phrases to avoid, languages | shop | Versioned with W02 policies |
| approved\_example | topic, channel, language, redacted text, embedding `vector`, source message, depends-on item versions, retired\_at | shop | BR44 |
| knowledge\_gap | week, topic label, count, conversation IDs, state (open, resolved, dismissed), resolving item | shop | Weekly report (W19) |
| copilot\_suggestion | conversation, kind (summary, reply, next step, dictation), text, accepted, override reason | conversation | BR43 overrides are recorded here and in audit\_event |

`conversation` gains a `language` field (en, es), set on the first customer message and updated if the customer switches.

**Brief, waitlist, explainer and summaries**

| Entity | Key fields | Belongs to | Notes |
| --- | --- | --- | --- |
| brief\_subscription | staff\_user, channel (sms, email), send time, consent ref, active | shop | W21, BR53 |
| daily\_brief | date, metrics snapshot, highlighted items, sent actions | shop | Stored for audit; no customer details in the text (BR52) |
| waitlist\_entry | service\_request, service, preferred windows, flexibility, priority flag, joined\_at, expires\_at, state | customer | W22 |
| slot\_opening | job\_system\_ref, service, slot, source (cancellation, reschedule, poll), detected\_at, state | shop | One per opened slot |
| waitlist\_offer | slot\_opening, waitlist\_entry, sent action, expires\_at, outcome | slot\_opening | One active offer per opening (BR46) |
| estimate\_option | estimate\_revision, label (good, better, best), equipment, line items, warranty text, estimator notes | estimate\_revision | Structured input for W23 |
| visit\_summary | job\_record, source notes and photos, draft, approver, approved\_at, sent action | job\_record | W24; approval required |

## Estimate decision state machine

&#91;embedded content: estimate decision states · 9 states, overlays for stop and pause\]

An estimate decision (W10) has one work state at a time. Once the customer replies, the decision waits in "In conversation" while W03 handles the exchange; restrictions and pauses sit on top and always win.

## Other state machines

Each record moves only through the transitions listed; the service layer rejects and logs anything else.

| Record | States | Allowed transitions |
| --- | --- | --- |
| conversation | open\_assistant, open\_staff, waiting\_customer, closed | open\_assistant ↔ waiting\_customer on each turn; any open state → open\_staff on handoff or staff reply; open\_staff → open\_assistant only on explicit staff release; any → closed after 30 days idle or staff close; a new message reopens it |
| turn | received, checked, drafting, verifying, awaiting\_approval, sent, handed\_off, discarded | discarded when a newer message or staff activity arrives before send (BR09) |
| chat\_session | active, idle, closed | idle after 30 minutes; closed after 24 hours idle |
| action | reserved, submitted, accepted, delivered, failed, canceled, uncertain | reserved → submitted or canceled; submitted → accepted, failed or uncertain; uncertain → accepted, failed or canceled only after reconciliation |
| approval | active, used, expired, invalidated | used by exactly one action; invalidated by any bound-fact change |
| task | open, acknowledged, overdue, transferred, resolved | `original_due_at` never changes |
| service\_request | intake, unscheduled, slot\_held, booked, with\_staff, closed | slot\_held → booked, or back to unscheduled when the hold expires |
| booking | proposed, awaiting\_approval, writing, booked, write\_failed, canceled\_by\_staff | booked → canceled\_by\_staff only |
| call | ringing, final\_pending, answered, missed, ambiguous, excluded | final disposition after all legs; a connected staff leg wins |
| marketplace\_lead | received, responded, engaged, booked, no\_response, lost | no\_response after two follow-ups |
| restriction | active, released | released only with a new consent and shop review |

| Record | States | Allowed transitions |
| --- | --- | --- |
| waitlist\_entry | waiting, offered, booked, declined, expired, removed | waiting → offered; offered → booked, or back to waiting on no reply or decline; any → removed on restriction; waiting → expired after 14 days |
| slot\_opening | open, offering, filled, lapsed | lapsed when the slot is less than 2 hours away unfilled |
| waitlist\_offer | sent, accepted, declined, expired | at most one `sent` offer per slot\_opening |
| visit\_summary | drafting, awaiting\_approval, approved, sent, discarded | sent only from approved |

## Invariants and database constraints

**Invariants**

1. No action reaches `submitted` while a matching active restriction exists at the final check.
2. An approval is used by at most one action, and only while its bound-facts hash matches the current draft, recipient, revision, consent and policy versions.
3. At most two app-started reminders per decision or lead across all revisions, counting uncertain sends.
4. At most one missed-call text per shop and number per rolling 24 hours.
5. A paused shop or channel submits nothing.
6. A conversation in `open_staff` gets no automatic reply.
7. Private customer data appears in a turn's context only when the conversation's identity is verified.
8. Financial entries, consents and audit events are never updated.

**Constraints**

| Constraint | Purpose |
| --- | --- |
| `unique (shop_id, channel, provider_message_id)` on message | Replays are harmless |
| `unique (shop_id, original_call_id)` on call | One evaluation per call |
| `unique (shop_id, platform, platform_lead_id)` on marketplace\_lead | One conversation per lead |
| `unique (shop_id, idempotency_key)` on action | One effect per reserved action |
| `unique (approval_id) where state = 'used'` on action | One action per approval |
| `unique (shop_id, customer_id) where state <> 'closed'` on conversation | One open conversation per customer |
| `unique (token_hash)` on quote\_link | Tokens can't collide |
| `unique (job_record_id)` on review\_request | One request per job |
| Row-level security on `shop_id` for every table | Cross-shop isolation |
| Insert-only grants on consent, estimate\_revision, policy\_version, financial\_entry, audit\_event | Append-only history |

Limits (reminder caps, 24-hour text limit, chat turn caps) are checked inside the transaction that reserves the action, with a row lock on the conversation or contact point, so parallel workers can't both pass.

**Constraints for the learning tables**

| Constraint | Purpose |
| --- | --- |
| `unique (shop_id, source_message_id)` on approved\_example | One example per approved reply |
| HNSW index on each `embedding` column, queried with `shop_id` filter and row-level security | Fast search that can't cross shops |
| Trigger retiring approved examples when an item in `depends-on` gets a new version | No stale prices or policies in examples |
| No foreign key from knowledge\_draft to replies or turns | Drafts can never be used before approval |

Also: `unique (slot_opening_id) where state = 'sent'` on waitlist\_offer, `unique (job_record_id)` on visit\_summary, and `unique (shop_id, date)` on daily\_brief.
