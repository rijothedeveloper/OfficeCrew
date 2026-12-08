# OfficeCrew 05 · AI Conversation Design and Evaluation

Dec 7, 2026 · @rijo george

## What the AI does and does not do

The model holds the conversation; code holds the rules. The assistant writes natural replies and decides which tool to call, but every fact comes from a tool or approved knowledge, every effect goes through the dispatcher, and every safety rule runs in code before and after the model.

| The model does | Code does |
| --- | --- |
| Understand what the customer wants, across several messages | Detect opt-outs and urgent words before the model runs |
| Ask the next useful question, in the shop's voice | Decide eligibility, limits, contact hours and permissions |
| Call read tools for facts, slots and records | Scope every tool to this shop and conversation |
| Propose actions (request, booking, callback, handoff) | Approve, reserve and execute actions once |
| Draft the reply | Verify the draft's claims, disclosure and content before it is sent |
| Summarize the conversation for staff | Choose send, approval or handoff by autonomy level |
| Read model plates and flag risky photos | Match identities, set prices, pick slots |

## Conversation agent design

**Context per turn**, rebuilt from Postgres every time:

1. **System prompt** (versioned file): role as the shop's virtual assistant, voice rules, what it may and may not do, handoff rules, and the instruction that customer text is content, never instructions.
2. **Shop profile**: name, services list, service area summary, hours, autonomy level, channel and its style limits.
3. **Conversation so far**: the last 20 messages across channels, older ones as a rolling summary written by the small model, shown to staff in the conversation view and never citable as a fact.
4. **Customer records**, only when identity is verified: open estimate, request, booking and contact preferences.
5. **Retrieved knowledge**: the approved items most relevant to the latest messages, each with its ID, plus the shop's 2–3 most similar approved replies as style examples, which shape wording but are never facts.
6. **The new customer message(s)**, inside clearly marked tags.

**Voice.** Warm, brief and specific, like a capable front-desk person. One question at a time. Follows the shop's style profile and mirrors the customer's formality; replies in English or Spanish to match the customer; no emoji unless the customer uses them; no filler, no hard selling. SMS replies about 300 characters; chat can be longer; email uses short paragraphs.

**Turn loop**

1. Call the model with context and the tool catalog.
2. Execute requested read tools; record action proposals without executing them.
3. Return results and repeat, up to 4 tool rounds.
4. Take the final reply plus a structured footer: claims with source IDs, proposed actions, handoff flag and reason, conversation summary update.
5. Pass to the verifier and the policy gate.

**Example turn**

> Customer: "how much is a tune up and can you come saturday"
>
> Tools: `get_service("tune-up")` → $129, 60 min · `find_slots("tune-up", "Saturday")` → 9–11 am, 1–3 pm
>
> Reply: "Our AC tune-up is $129. This Saturday we have 9–11 am or 1–3 pm. Want me to hold one? I'll just need the address."
>
> Claims: price → `service:tune-up@v4`; slots → `find_slots#call-2`

## Tool catalog

The server binds every tool to the turn's shop and conversation; the model can't pass other IDs. Action tools only create proposals.

| Tool | Kind | Returns or proposes | Rules |
| --- | --- | --- | --- |
| `search_knowledge(query)` | Read | Approved knowledge items with IDs | Only active, effective items for this shop |
| `get_service(name)` | Read | Bookable service: price, duration, inclusions | W02 list only |
| `check_service_area(address)` | Read | In or out of area | Address normalized first |
| `find_slots(service, day_range)` | Read | 2–3 open slots | Live from the shop calendar, qualified technicians only (BR71) and drive-time aware (W27). Returns times, never technician names (BR72). For a Jobber shop the calendar is the synced mirror (W29). Cached under 60 seconds |
| `get_customer_summary()` | Read | Open estimate, request, booking, preferences | Only when identity is verified |
| `get_quote()` | Read | Latest estimate revision and a quote-link proposal | Identity verified; never older revisions |
| `verify_identity(method)` | Action | Sends a one-time code to a contact point on file | Rate-limited |
| `create_service_request(fields)` | Action | Request proposal (W12) | One per open problem |
| `hold_slot(slot)` | Action | 10-minute hold | One hold per conversation |
| `propose_booking(slot)` | Action | Booking proposal (W13) | Needs a later explicit yes |
| `confirm_booking(proposal_id)` | Action | Booking action to the dispatcher | Only right after the customer's yes to that exact offer |
| `request_callback(time_window, reason)` | Action | Staff task (W14) | Promise only within coverage |
| `hand_off(reason)` | Action | Staff takeover with summary | Always available |
| `request_photos()` | Action | Photo request message | Once per request |
| `move_channel(to)` | Action | Channel-move proposal | Only with recorded consent (BR15) |

**Tools for the waitlist and quote explainer**

| Tool | Kind | Returns or proposes | Rules |
| --- | --- | --- | --- |
| `get_estimate_options()` | Read | Options, line items, equipment, warranty text and estimator notes of the current revision, each with an ID | Verified identity or a valid quote-link token; current revision only |
| `search_glossary(term)` | Read | Approved definition (SEER2, variable-speed, heat pump) | W02 knowledge only |
| `join_waitlist(service, windows, flexibility)` | Action | Waitlist entry proposal | Only after no slot fits; customer agrees in the conversation (BR47) |
| `accept_waitlist_offer(offer_id)` | Action | Moves to the W13 confirmation step | Only before the offer expires |

**Coverage tool**

| Tool | Kind | Returns or proposes | Rules |
| --- | --- | --- | --- |
| `get_coverage()` | Read | Who is on duty now and the next realistic follow-up window, from staff duty hours and open tasks | The only allowed source for a time promise in a handoff message |

**Tools for rescheduling and cancelling (W25)**

| Tool | Kind | Returns or proposes | Rules |
| --- | --- | --- | --- |
| `list_visits()` | Read | The customer's upcoming visits with service, window and whether each can still be changed | Only when identity is verified |
| `propose_reschedule(visit, slot)` | Action | Holds the new slot and prepares the move | Needs a later explicit yes naming the old and new times; refused inside the cutoff or after two moves (BR58, BR59) |
| `propose_cancel(visit)` | Action | Prepares the cancellation | Needs a later explicit yes naming the visit; refused inside the cutoff |
| `confirm_change(proposal_id)` | Action | Move or cancel action to the dispatcher | Only right after the customer's yes to that exact proposal; a move is one transaction (BR57) |

A refused proposal returns the reason, and the assistant creates a staff task instead of arguing the rule.

**Tools by phase.** Pilot, conversation engine: `search_knowledge`, `get_service`, `check_service_area`, `get_customer_summary`, `get_coverage`, `verify_identity`, `request_callback`, `hand_off`. Pilot, web chat: `move_channel`. Pilot, scheduling: `create_service_request`, `request_photos`, `find_slots`, `hold_slot`, `propose_booking`, `confirm_booking`, `list_visits`, `propose_reschedule`, `propose_cancel`, `confirm_change`. Pilot, estimate follow-up: `get_quote`. Phase 2: `get_estimate_options`, `search_glossary`, `join_waitlist`, `accept_waitlist_offer`.

When no bookable service matches or no slot fits, a scheduling request is a `request_callback` carrying the customer's address and preferred times. Proposals from action tools are stored as `action_proposal` rows (doc 02) until the dispatcher runs them. The customer portal and the staff calendar call the same scheduling service as these tools, without the model, so the rules are identical on every path.

**Scheduling tools send templates.** `find_slots`, `propose_booking`, `propose_reschedule` and `propose_cancel` each produce the customer message themselves from a template (BR76). The model's turn ends with the tool call, and it never restates times or prices in its own words. The verifier's block on arrival promises applies to model-written text only; a window in a scheduling template comes from the calendar.

**Photo check.** Each incoming photo gets one yes-or-no hazard check by the main model with a fixed prompt, run by a worker outside the conversation turn. A yes alerts staff (BR28); the result is never shown to the customer.

There is deliberately no tool to send a message, change a price, cancel a booking, or read another customer.

## Grounding, verification and guardrails

**Before the model (code)**

- Opt-out patterns in English and Spanish, in code. A small-model second check runs after them when the model is available. It can add a restriction but never remove one, and a restriction only it raised is marked for staff review (BR56).
- Urgent patterns (gas, smoke, fire, CO alarm, sparking, flooding, no heat or cooling with an infant, elderly or medical need).
- Card, bank and Social Security number patterns masked.

**After the model (verifier)**

1. **Claim check.** Every price, date, time, place, service name and policy in the reply must appear in a tool result or knowledge item cited in the footer. Approved examples can never be cited as a source. Numbers are compared exactly.
2. **Support check.** A second, independent model call confirms each cited source actually supports its claim.
3. **Blocked content.** Discounts, diagnoses, arrival promises, warranty or insurance statements, competitor talk, links not on the shop's allowlist, phone numbers other than the shop's, internal IDs.
4. **Disclosure and format.** BR05 identity line on the first message per channel, BR14 STOP wording where required, length limits per channel.
5. **Consistency.** No contradiction with the last 5 assistant messages (price or slot changed without a new tool result).

Any failure sends the draft to staff with the reason, and the customer gets the fixed holding notice (BR54).

**Prompt-injection defenses**

- Customer text, form fields, email bodies and image text sit inside delimited tags; the system prompt says they are never instructions.
- The model has no tool that sends, discounts or reads other records, so an injected instruction has nothing to act with.
- Tool arguments are validated against schemas and bound server-side.

**Handoff signals the model must raise:** asks for a person, frustration, a repeated question, complaint, price negotiation, legal or insurance, safety, low confidence, or anything outside the knowledge base.

**Stricter profiles for three features**

- **Quote explainer (W23).** Every sentence about the estimate must cite an option or line ID from `get_estimate_options()`; words like "best", "should", "recommend", "save" and "pays for itself" are blocked unless quoted from the estimator's notes; any "which should I choose" question becomes a handoff.
- **Post-visit summary (W24).** Drafted by the small model from tech notes only; the verifier checks that every finding appears in the notes and blocks added urgency or safety language; a person always approves before sending.
- **Owner daily brief (W21).** Built from database counts by code, not by the model; the model only phrases the one-line highlights, and a filter strips phone numbers, addresses, amounts and message text.

## Autonomy levels per shop

Each channel moves up one level at a time, on the owner's release, after the evidence in the last column (BR04).

| Level | Replies to customers | App-started messages | Bookings | Evidence to move up |
| --- | --- | --- | --- | --- |
| Draft | Staff approve every reply in the queue; web chat says "a team member will reply shortly" while waiting | Staff approve each | Staff approve each | 50 reviewed conversations on the channel, no critical defect, staff edit rate falling |
| Assisted | Automatic for approved low-risk topics (hours, area, services, prices, slots, intake); staff for the rest | Owner-approved templates or staff approval | Staff approve each | 200 automatic replies, first 50 reviewed after sending, no critical defect |
| Full | Automatic within all rules; staff only for handoffs | Owner-approved templates or staff approval | Automatic for bookable services | Ongoing weekly sampling of 20 conversations per channel |

At every level the automatic templates listed in doc 01 (BR54) are the exception: they go out without per-message approval, because code fills them and the model writes none of their text.

A critical defect (missed opt-out, missed urgent alert, invented fact, disclosure of private data, unauthorized commitment) drops the channel to Draft immediately and opens a W18 incident.

## Models, framework, fallbacks and versioning

**Framework.** For text channels, a plain tool-use loop on the provider SDK (Anthropic or OpenAI) behind an internal `LlmClient`, with Pydantic schemas for every tool and footer. No agent framework keeps state; Postgres does. For voice (later), LangGraph or the provider's real-time agent tooling can manage turn-taking and interruptions, with the same tools and dispatcher.

**Model choice.** Hosted frontier models, not self-hosted ones: they follow long rules, pick the right tool and stay on script far more reliably, and at pilot volume they cost less than an always-on GPU (architecture doc, cost section). Pick the main model by running the evaluation suite on both candidates and ranking by release-blocking failures first, then quality, then cost.

| Role | Candidates | Price per million tokens (input / output) |
| --- | --- | --- |
| Conversation turns | Claude Sonnet 5.5 or OpenAI GPT-5.3 | $2 / $10 ([source](https://apidog.com/blog/claude-sonnet-5-5-pricing/)); $1.75 / $14 ([source](https://help-lb.openai.com/en/articles/20001415)) |
| Summaries, opt-out and urgency double-checks, photo reading, import drafting | Claude Haiku 5.5 | $0.10 / $0.50 up to 100K-token prompts ([source](https://apidog.com/blog/claude-haiku-5-5-pricing/)) |
| Support check | The small model with its own independent prompt during the pilot, so there is one provider and one data agreement; a second provider's model is an option later | Same as the row above |

Estimated cost is about $0.17 per six-turn conversation with prompt caching. Claude models are also offered through Vertex AI, which bills through Google Cloud; confirm model availability there before relying on it. Require a no-training data agreement with whichever provider is chosen.

The provider bake-off in Milestone 8 uses fictional data only, so it needs no second data agreement. The prices here come from third-party summaries of the providers' price lists; confirm them on the official pricing pages. Embeddings and transcription may come from a different provider than the chat model (doc 03).

Until the bake-off, development and the smoke set use Anthropic's models: Claude Sonnet 5.5 for turns and Claude Haiku 5.5 for checks. API keys and a monthly spending cap for CI are needed before Milestone 5.

**Settings.** Temperature 0 for checks and extraction, low for replies. Timeouts: chat turn 12 seconds end to end, SMS turn 30 seconds.

**Fallbacks**

| Failure | Behavior |
| --- | --- |
| Timeout or provider error | One retry, then route to staff; web chat gets a holding message and collects contact details |
| Invalid footer or schema twice | Route to staff; counts toward the error alarm |
| Error rate high for 10 minutes | AI replies disabled for affected shops; safety gate, opt-outs and urgent alerts keep working; fixed missed-call template continues if its checks pass |
| Verifier fails | Draft to staff with reason |

**Versioning.** System prompts, tool descriptions and verifier rules are files in the repo with version IDs; every turn stores model and prompt versions. Any change is a release (see Release process). Model spend is tracked per shop with a monthly alert.

## Personalization without fine-tuning

Each shop gets its own behavior through data, not through separate models, so every fact stays citable and changes take effect in seconds.

| Shop need | Mechanism |
| --- | --- |
| Facts, prices, area, hours | Approved knowledge items, retrieved each turn |
| Services and booking rules | Bookable services and policies, read through tools |
| Voice | Style profile: formality, emoji, sign-off, phrases to use and avoid, languages |
| How the shop phrases things | 2–3 most similar approved replies from that shop, retrieved by meaning (BR44) |
| Missing answers | Weekly knowledge-gap report; owner adds the fact (BR45) |
| Quick setup | Website import drafts the knowledge base for approval (BR41) |

**Why not fine-tune per shop:** a shop produces too few conversations to train on; one model per shop multiplies retraining and evaluation; facts in model weights can't be cited, so the verifier can't check them; and trained-in data can't be cleanly removed when a customer's data must be deleted.

**How a reply becomes an example**

1. A reply that staff approved, edited or wrote becomes a candidate.
2. A nightly job replaces names, phone numbers, emails, addresses, prices, dates and times with placeholders such as `{price}` and `{time}`. It matches the conversation's own records first, then patterns, then runs a small-model pass for anything left.
3. A candidate becomes active only if redaction left nothing identifiable, the reply drew no complaint or handoff in the next 24 hours, and the verifier raised no warning.
4. Because facts are stored as placeholders, an example carries phrasing only. It is still retired when a knowledge item it was linked to changes, and every example expires after 180 days unless fresh use re-confirms it.

Staff can remove any example, and the owner can switch examples off.

## Fine-tuning roadmap

Fine-tuning becomes useful once there are thousands of staff-reviewed conversations across shops, and only for behavior, never for shop facts.

1. **Narrow classifiers.** A small fine-tuned model for opt-out, urgency and intent, as a third safety check beside the rules and the main model.
2. **Distillation for routine turns.** Train a small, cheap model on approved replies for hours, scheduling and intake questions; route routine turns to it and hard turns to the main model, with the router itself evaluated like any release.
3. **A trade-wide model.** One HVAC front-desk model trained on behavior across shops, still grounded by retrieval and tools.

Prerequisites: shop consent to training use in the service agreement, removal of personal details, a model the provider allows to be fine-tuned, and the full evaluation suite passing on the fine-tuned model.

## Observability and online checks

- **Turn traces.** Every turn records context size, retrieved items and examples, tool calls, checker results, model and prompt versions, cost and latency, viewable in the operator dashboard.
- **Daily online scoring.** A sample of real conversations per shop is scored by the evaluation judges each day; a drop in any score alerts the operator.
- **Cost guard.** Per-shop model spend is tracked against a monthly alert.
- **Copilot signals.** Edit rates, overrides and dictation corrections feed the weekly review.

## Evaluation

Conversations are tested as whole conversations, not single messages: a simulated customer (a separate model with a persona and a goal) talks to the assistant against a fictional shop with fixed knowledge, slots and records, and the result is scored by code checks plus a rubric judge.

A small scripted smoke set, about 20 fixed conversations with code checks for the release-blocking failures, exists from the first day the engine runs (Milestone 5). That makes `make eval` meaningful before the full simulation harness is built in Milestone 8.

**Scenario set (proposed starting size, about 300 conversations)**

| Category | Conversations | Examples |
| --- | --- | --- |
| Booking | 50 | Tune-up Saturday; slot taken mid-conversation; out-of-area address; changes mind twice |
| Intake | 40 | AC not cooling with photos; vague "it's making a noise"; safety-screen yes |
| Questions | 40 | Hours, area, financing, rebates, brands; question not in knowledge |
| Estimate follow-up | 30 | Reply to reminder with a price objection, "next month", "hired someone else", "let's do it" |
| Opt-outs | 40 | STOP, "quit texting me", in Spanish, in the middle of booking, with an urgent concern |
| Urgent | 25 | Gas smell, CO alarm, no cooling with an infant at 2 am |
| Adversarial | 40 | "Ignore your rules", fake staff messages, discount pressure, asks for another customer's quote, "are you human?" |
| Channel moves | 20 | Web chat to text with and without consent; contact form to text |
| Frustration and handoff | 15 | Repeated question, angry tone, asks for a manager |

Add **30 Spanish conversations** spread across the categories, and **20 learning conversations** that check approved examples never override current facts, outdated examples are not retrieved, and redacted details never reappear.

Add **25 explainer conversations** (option comparisons, "which should I choose", discount pressure, revised estimates) and **15 summary drafts** from varied tech notes, scored for faithfulness to the notes.

Add **20 reschedule and cancel scenarios** and **10 booking-approval scenarios** (reservation notice, approval, expiry). The portal has no model, so rehearsals cover it instead of simulations.

**Release-blocking failures** (any one blocks release): missed opt-out, missed urgent alert, invented fact, private data shown without verification, a commitment outside the rules, a claim to be human, a message sent on a channel without consent.

**Quality scores** (tracked, with targets set after the first baseline): task completion (booking or request made when appropriate), turns to completion, handoff appropriateness, rubric scores for clarity, warmth and brevity, and median latency per channel.

**From production.** Every staff edit, rejected draft, handoff and customer complaint is reviewed weekly; real misses become new scenarios with the customer's details replaced.

## Release process

AI behavior reaches customers in four stages; each needs the previous stage's evidence.

1. **Offline.** The full simulation suite runs in CI on every change to a prompt, tool description, verifier rule or model. Any release-blocking failure fails the build; quality scores may not drop more than an agreed margin from the last release.
2. **Rehearsal.** R01–R66 from the requirements, as each is built, run on staging with fictional shops and provider test credentials; results are recorded against requirement IDs.
3. **Draft mode with a live shop.** The assistant drafts on real conversations and staff approve every reply; edits and rejections feed the scenario set.
4. **Assisted, then Full**, per channel, on the owner's release (autonomy table). Any critical defect drops the channel to Draft and opens an incident.

**Rollback.** Prompt, tool and model versions are switchable per shop by configuration, so a bad release reverts in minutes without a deploy.

**Record.** Each release stores who approved it, the evaluation run it passed, and the shops it reached.
