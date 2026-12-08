# OfficeCrew 02 · Data Model and State Machines

Dec 7, 2026 · @rijo george

## Modeling principles

Postgres is the single source of truth: conversations, work state, restrictions and money are separate records, and no AI component keeps state of its own.

- **Every row belongs to one shop.** `shop_id` on every table; row-level security enforces it.
- **Conversation is the spine.** One open conversation per customer per shop; messages from every channel attach to it. A conversation can exist with no estimate, request or job.
- **Turns are the AI's unit of work.** Each turn records the inbound messages it covered, context used, tool calls, draft, verifier result and outcome.
- **Restrictions and consents are their own tables** and apply across every matching conversation and channel.
- **Append, don't overwrite.** Estimate revisions, policy versions, consents, financial entries and audit events are insert-only; a change is a new row. Approvals are ordinary state-machine rows whose every change is audited.
- **External IDs are unique keys**, so replays are harmless.
- **Actions are reserved before they run.** Every send, booking and external write is an `action` row with a unique key.
- **Times are UTC instants**, displayed in the shop's named timezone.

Similarity search over knowledge items and approved examples uses the `pgvector` extension inside the same Postgres, so embeddings sit under the same row-level security as everything else and no separate vector database is needed.

The embedding model is chosen before the first migration, because its output size fixes the `vector(n)` column. Each embedded row also stores the model's name, so content can be re-embedded when the model changes.

## Entities

| Entity | Key fields | Belongs to | Notes |
| --- | --- | --- | --- |
| shop | name, timezone, status (active, paused), contact hours, settings version | — | Tenant root |
| staff\_user | name, roles, duty hours, backup\_id | shop | Individual sign-in |
| channel\_config | channel, status, autonomy level (draft, assisted, full), policy\_version | shop | One per channel |
| customer | display name, verified status, provisional flag | shop | A household or decision-maker |
| contact\_point | type (sms, email, phone, web\_session, thumbtack, angi), value, verified\_at | customer (a provisional customer until identity is verified) | Never merge customers on a shared phone alone |
| site | address, in\_service\_area | customer |  |
| consent | contact\_point, purpose, channel, source (form, chat, verbal, import), wording version, evidence (time, IP, page), kind (grant or revoke), revokes (the grant row) | shop | Insert-only |
| restriction | scope (sales, all), channel (sms, web\_chat, email, voice, thumbtack, angi, all), reason, source message, detected by (rules, model, provider, staff), state | shop + contact\_point or customer | Never deleted; release needs a new consent and review |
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
| bookable\_service | service key, version, arrival window minutes, name, price, duration, terms | shop | W02 |
| booking | service, technician, promised arrival window (start, end), planned start, planned minutes, price, reschedule count, overlap override reason, job\_system\_ref (set for Jobber shops), origin (officecrew, job\_system), state | service\_request | W13 |
| knowledge\_item | item key, version, topic, text, effective dates, reviewer | shop | Approved facts |
| policy\_version | kind, content, approved\_by, active window | shop | Insert-only |
| draft | conversation or decision, content, sources, policy version | shop | Revisions are new rows |
| approval | draft, approver, bound-facts hash, expires\_at, state | draft | Single use |
| action | kind (send, booking\_write, request\_write, platform\_reply), idempotency key, state, provider ref | shop | Reserved before execution |
| task | type, question, owner, backup, due\_at, original\_due\_at, state | shop + linked record | W14 |
| review\_request | job, platform, sent action, clicked\_at | job\_record | W16 |
| job\_record | milestones and dates | decision or service\_request | Outcomes |
| financial\_entry | type (receipt, refund, cost, lead\_fee, lead\_refund), amount, external ID | job\_record or marketplace\_lead | Insert-only |
| audit\_event | actor, time, entity, before, after, reason | shop | Every decision and change |

**Infrastructure and control tables**

| Entity | Key fields | Belongs to | Notes |
| --- | --- | --- | --- |
| inbound\_event | source, external ID, payload (masked at ingest), received\_at, shop (empty until routed), status (new, processed, quarantined) | shop, once routed | Record of every webhook, chat message and form post; unique on source and external ID |
| channel\_endpoint | provider, address or key (phone number, form key, widget key, platform account) | shop | Routes an inbound event to its shop before any tenant data is read |
| job | kind, payload, shop (may be empty), run\_at, attempts, state (queued, running, done, dead) | — | Work queue, claimed with SKIP LOCKED |
| action\_proposal | turn, tool\_call, kind, payload, state (proposed, approved, rejected, expired, dispatched), expires\_at, approval | conversation | Holds a non-message proposal (callback, channel move, booking) between the tool call and the dispatcher; message proposals are `draft` rows |
| system\_template | kind, language, text, version, approved\_by, active | shop | The fixed notices in BR54 |

**Versions are new rows.** `knowledge_item` and `bookable_service` rows are never edited. A change inserts a new row with the same key and the next version number. The current version of a key is its highest version, unless a later retirement row withdraws the key. Citations use `key@version`.

**Provisional customers.** Every new contact point creates a provisional customer, so a conversation always has a customer. Verifying identity merges the provisional customer into the real one and re-points its conversation, and the merge is audited. A phone number found on several customer records stays provisional until verified.

**Photos in the pilot** belong to a message and, once a request exists, to its service request (W12).

**Scheduling and portal tables (pilot)**

| Entity | Key fields | Belongs to | Notes |
| --- | --- | --- | --- |
| technician | staff user, display name, home base location, active | shop | One calendar lane each (W26) |
| working\_hours | technician, weekday, start, end | technician | Slots are offered only inside these |
| time\_block | technician, start, end, reason (time off, lunch, parts run, training) | technician | Never offered |
| slot\_hold | technician, start, end, conversation or portal session, expires\_at, state (active, converted, released, expired) | shop | One per conversation; a staff drop releases it (BR61) |
| visit\_change | booking, kind (reschedule, cancel, staff\_move, reassign), old and new technician and window, actor (customer, assistant, staff), reason, action, customer told (notice or staff note) | booking | Insert-only history of every change (W25, BR62) |
| route\_plan | technician, date, ordered bookings, drive minutes before and after, state (suggested, applied, dismissed), applied\_by | shop | W27 |
| travel\_time | from site, to site, minutes, fetched\_at | shop | Cache of drive times |
| portal\_link | customer, token hash, expires\_at, revoked\_at | customer | W28; the token itself is never stored |
| portal\_session | portal link, device hash, verified\_at, expires\_at | customer | Created by the one-time code |

**Technician skills.** `technician_service` links a technician to each bookable service key they can perform (technician, service key, added\_by, added\_at). Slot search joins through it, so a technician with no rows is never offered (BR71). `booking` also records who assigned the technician: the assignment rule (BR72) or a named staff member.

**Visit reminders.** `visit_reminder` holds one row per booking and window: booking, window start it was scheduled for, channel, due\_at, state (scheduled, sent, skipped, canceled), skip reason, action. It is unique on booking and window start, so a moved visit gets a new row and the old one is canceled (W30, BR73).

**More pilot tables**

| Entity | Key fields | Belongs to | Notes |
| --- | --- | --- | --- |
| conversation\_session | conversation, channel, started\_at, ended\_at, disclosure sent, identity verified at | conversation | Every channel; `chat_session` adds the browser details for web chat |
| one\_time\_code | purpose (identity, portal), contact point, code hash, expires\_at (10 minutes), attempts (at most 5), consumed\_at | customer | Rate-limited per contact point |
| service\_area | kind (zip\_list in the pilot), values | shop | Behind `check_service_area`; radius or polygon later |
| shop\_holiday | date, name | shop | Used by contact hours (BR22) |
| coverage\_contact | role (primary, backup, fallback), staff user | shop | Who gets urgent alerts (BR32) |
| alert | task, staff user, channel (sms, push), sent\_at, acknowledged\_at | task | Evidence for escalation |
| estimate\_line\_item | estimate revision, position, description, quantity, unit price, amount | estimate\_revision | Shown on the quote page (W15) |
| retirement | entity kind, key, version, retired\_by, retired\_at | shop | Withdraws a knowledge item or service without editing it |
| embedding | owner kind, owner id, model name, vector | shop | Side table for knowledge items and approved examples; rows can be rebuilt |
| calendar\_reservation | technician, time range, kind (hold, booking, block), source row, override reason | shop | One exclusion constraint for all three |
| operator | Logic Shades staff user, active | — | Not tenant data |
| operator\_grant | operator, shop, reason, expires\_at | shop | Time-limited access to a shop's content, audited |

`photo` is a pilot table. `staff_user` also stores a phone number and an alert opt-in. `shop.status` is not\_released, active or paused, and each channel has its own released flag (BR01). The embedding fields shown on knowledge\_item and approved\_example live in the `embedding` side table, so the versioned rows are truly insert-only.

**Enums**

| Enum | Values |
| --- | --- |
| channel | sms, web\_chat, email, voice, thumbtack, angi, portal |
| contact\_point kind | phone, email, web\_session, platform\_id |
| consent purpose | sms\_service, sms\_followup, sms\_marketing (later), email\_service, call\_recording |
| action kind | send, booking\_write, booking\_move, booking\_cancel, request\_write, job\_system\_write, platform\_reply |
| action\_proposal kind | callback, channel\_move, service\_request, booking, move, cancel |

Service consent covers replies, automatic templates about the customer's own request or visit, and visit reminders. Follow-up consent covers estimate and lead follow-ups. The missed-call and form texts follow BR14, BR18 and BR27. An `approval` points at exactly one of a draft or an action\_proposal.

**Bookings exist only once booked.** Everything before that (proposed, awaiting approval, writing, failed) is the state of the `action_proposal` and its `action` rows. A booking row is inserted when the calendar write is accepted, which for a Jobber shop is when Jobber accepts (BR69).

**Conversations and merges.** One conversation row per shop and customer, enforced by a unique index. Closing and reopening change its state and add a session. A merge re-points the provisional conversation's messages, turns and sessions to the surviving conversation and marks the provisional one merged.

**Transition tables.** The state table above lists states and the key rules. Before Milestone 2, the full transition tables for turn, task, action\_proposal, slot\_hold, route\_plan, service\_request and booking are written out, consistent with those rules, and recorded in the decisions log for review.

**Audit values.** `audit_event` stores field names, ids and hashes of before and after values, never message text or contact details, so audit rows don't outlive the content retention periods.

`site` also stores latitude, longitude and geocoded\_at. `service_request` and `booking` are pilot tables, and the booking row is itself the calendar entry: the record for a built-in shop, the mirror for a Jobber shop.

**Scheduling constraints.** Holds, bookings and time blocks each write a row to one calendar\_reservation table, whose exclusion constraint stops overlaps on one technician; a row with a staff override reason is exempt. The time range is the planned start plus duration, not the promised window. A reschedule updates the booking's window, inserts the `visit_change` row and releases the old time in one transaction. A confirmed booking's window can't change without a `visit_change` row that records how the customer was told.

**Job-system sync tables (pilot, Jobber)**

| Entity | Key fields | Belongs to | Notes |
| --- | --- | --- | --- |
| job\_system\_connection | system (jobber), account id, granted scopes, token secret reference, state (connected, paused, disconnected), connected\_by | shop | Tokens live in Secret Manager, never in the row |
| external\_ref | entity type (customer, site, technician, service\_request, booking), local id, system, external id, last seen update time | shop | Unique on system and external id; how a Jobber record maps to an OfficeCrew row |
| sync\_run | connection, kind (webhook, reconcile), window, records read, differences fixed, finished\_at | shop | Evidence that the mirror is current (W29) |

`shop` stores its calendar source (built\_in or jobber). A visit created in Jobber appears as a booking with origin job\_system and may have no conversation. For a Jobber shop a booking row is inserted or changed only after Jobber accepts the write (BR69).

**Onboarding, language and learning**

| Entity | Key fields | Belongs to | Notes |
| --- | --- | --- | --- |
| knowledge\_import | site URL, started, pages read, status | shop | One per website read (BR41) |
| knowledge\_draft | source URL, fetched at, proposed kind (fact, service, FAQ), content, state (draft, approved, edited, discarded), reviewer | knowledge\_import | Becomes a knowledge\_item or bookable\_service only on approval |
| knowledge\_item (added fields) | embedding `vector`, source draft | shop | A new version gets a new embedding row; old versions keep theirs |
| style\_profile | formality, emoji on or off, sign-off, phrases to use, phrases to avoid, languages | shop | Versioned with W02 policies |
| approved\_example | topic, channel, language, redacted text, embedding `vector`, source message, depends-on item versions, state (candidate, active, retired), expires\_at | shop | BR44 |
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

The same state machine in text, for readers without the diagram:

| State | Moves to | When |
| --- | --- | --- |
| (new import) | needs\_review | An open estimate is imported and matched |
| needs\_review | awaiting\_approval | Eligibility checks pass and a reminder is drafted |
| needs\_review | held | A check fails or data is missing |
| held | needs\_review | The hold is cleared |
| awaiting\_approval | ready | A person approves the reminder |
| awaiting\_approval | deferred | The reviewer defers to a date |
| ready | awaiting\_reply | The dispatcher submits the reminder |
| ready | needs\_review | The approval expires or a bound fact changes |
| deferred | needs\_review | The due date arrives |
| awaiting\_reply | in\_conversation | The customer replies |
| awaiting\_reply | needs\_review | The second reminder comes due and fewer than two have been sent |
| awaiting\_reply | closed | Silence after the reminder limit |
| in\_conversation | with\_staff | The reply needs a person, including any acceptance (BR26) |
| in\_conversation | deferred | The customer asks to be contacted later |
| in\_conversation | closed | The customer declines |
| with\_staff | needs\_review | Staff release it back |
| with\_staff | closed | Staff record acceptance, decline or another outcome |

## Other state machines

Each record moves only through the transitions listed; the service layer rejects and logs anything else.

| Record | States | Allowed transitions |
| --- | --- | --- |
| conversation | open\_assistant, open\_staff, waiting\_customer, closed | open\_assistant ↔ waiting\_customer on each turn; any open state → open\_staff on a full handoff or staff takeover (a task handoff or a draft approval doesn't change the state); open\_staff → open\_assistant only on explicit staff release; any → closed after 30 days idle or staff close; a new message reopens it as a new session |
| turn | received, checked, drafting, verifying, blocked, awaiting\_approval, sent, handed\_off, failed, discarded | discarded when a newer message or staff activity arrives before send (BR09); blocked when the verifier rejects a draft, which then goes to staff; failed on a model or tool error, which sends the holding notice and creates a staff task |
| chat\_session | active, idle, closed | idle after 30 minutes; closed after 24 hours idle |
| action | reserved, submitted, accepted, delivered, failed, canceled, uncertain | reserved → submitted or canceled; submitted → accepted, failed or uncertain; uncertain → accepted, failed or canceled only after reconciliation; accepted → delivered or failed; a row stuck in submitted becomes uncertain |
| approval | active, used, expired, invalidated | used by exactly one proposal, which may run as a chain of actions (calendar write, then confirmation); invalidated by any bound-fact change |
| task | open, acknowledged, overdue, transferred, resolved | `original_due_at` never changes |
| service\_request | intake, unscheduled, slot\_held, booked, with\_staff, closed | slot\_held → booked, or back to unscheduled when the hold expires |
| booking | booked, completed, canceled\_by\_customer, canceled\_by\_staff | booked → completed, canceled\_by\_customer or canceled\_by\_staff; a reschedule keeps the booking booked and adds a visit\_change row (BR57) |
| call | ringing, final\_pending, answered, missed, ambiguous, excluded | final disposition after all legs; a connected staff leg wins |
| marketplace\_lead | received, responded, engaged, booked, no\_response, lost | no\_response after two follow-ups |
| restriction | pending\_review, active, released, dismissed | pending\_review (model-flagged, already in force) → active or dismissed by staff with a reason; active → released by a new consent row: the customer's START releases an SMS all restriction and inserts a sales one with no review; releasing a sales restriction needs new consent plus shop review |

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
5. A paused shop or channel submits nothing except the three pause-time system notices in BR54.
6. A conversation in `open_staff` gets no automatic reply.
7. Private customer data appears in a turn's context only when the conversation's identity is verified.
8. Financial entries, consents and audit events are never updated, except field redaction by the retention process.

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

## Database roles and row-level security

Row-level security is always on for tenant data. The few jobs that must work across shops use narrow roles that can't read customer content.

| Role | Used by | Can do |
| --- | --- | --- |
| `app_tenant` | API requests, and job handlers after a job is claimed | Everything inside one shop. Each transaction sets `app.shop_id`, and row-level security filters every table by it |
| `ingest_writer` | Webhook, chat and form endpoints | Look up `channel_endpoint` and insert `inbound_event` and `job` rows. Cannot read tenant tables |
| `queue_runner` | Worker poller | Claim rows in `job` across shops and nothing else. The handler then switches to `app_tenant` with the job's shop |
| `operator_ro` | Operator dashboard | Read cross-shop operational views (feed health, queue depth, action states, counts) that hold no message text or contact details. Opening a shop's content needs a logged, time-limited grant |
| `retention` | Nightly retention job | Redact or delete expired content as defined below. Every run is audited |
| `migrator` | dbmate job | Schema changes only |

An event that can't be routed to a shop stays in `inbound_event` with no shop and status `quarantined`, visible only to the operator. Insert-only tables grant `app_tenant` INSERT and SELECT, never UPDATE or DELETE.

**Role switching.** Each service signs in to Postgres as one user through IAM and holds no table rights itself. Every transaction starts with `SET LOCAL ROLE` to the role it needs, and tenant tables force row-level security, so a missing role switch reads nothing.

**Operator pause.** A pause is set through one database function that the operator role may call. It flips the pause flag and writes an audit event; the role can update nothing else.

## Retention and deletion

The periods below are rehearsal settings for an adviser to review with each shop.

| Data | Kept for | Then |
| --- | --- | --- |
| Message text, photos, form submissions | 24 months after the conversation's last activity | Text and files removed; the row, IDs and timestamps stay |
| `inbound_event` payloads | 90 days | Payload removed |
| Turn context snapshots and tool-call results | 90 days | Removed; the outcome and versions stay |
| Call recordings (later) | 90 days | Deleted |
| Approved examples | 180 days unless re-confirmed | Retired |
| Consents, restrictions, audit events, financial entries | While the shop is a customer, plus the period its adviser sets | Reviewed at offboarding |

**Customer deletion requests.** The retention process redacts the customer's personal fields and message content in place and keeps the row skeletons, so counts, audit history and send-once guarantees stay intact. A hashed copy of each contact point stays in `restriction`, so an opted-out number remains opted out after deletion. This redaction is the one sanctioned change to insert-only tables, and it writes an audit event.
