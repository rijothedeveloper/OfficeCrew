# OfficeCrew 00 · Product Overview

Dec 7, 2026 · @rijo george

## What OfficeCrew is

OfficeCrew is an AI assistant for small trade contractors, starting with HVAC shops, that holds natural conversations with customers by text, website chat, email and marketplace messages, and later by phone. It answers questions, collects job details and photos, books standard visits, follows up on open estimates and leads, and hands anything sensitive to a named person at the shop.

It talks like a helpful front-desk person, but it never pretends to be one, never invents a fact, and never commits the shop to a price, discount, diagnosis or appointment without the shop's rules or a person's approval. Logic Shades runs the service; each shop owns its policies, prices and customer relationships.

## What customers experience

One conversation follows the customer across channels, so they never have to repeat themselves once their identity is confirmed. Customers can write in English or Spanish, and the assistant replies in the same language.

| Channel | How it starts | What the customer gets |
| --- | --- | --- |
| Text (SMS) | Customer texts the shop's number, replies to a follow-up, or replies after a missed call | Short, natural replies within about a minute; answers, job intake, photos, booking |
| Website chat | Customer opens the chat bubble on the shop's site | Instant replies with tap-to-pick time slots, photo upload and address autocomplete; can continue by text with explicit consent |
| Contact form | Customer submits the shop's web form with SMS consent | A personal text within 1–2 minutes that picks up from what they wrote; email if no SMS consent |
| Email | Customer emails the shop's mailbox | A reply in the same thread |
| Thumbtack | New lead or message on Thumbtack | A reply inside the Thumbtack thread within minutes |
| Angi | New lead arrives | A staff call or a reviewed first text, since Angi has no reply API |
| Phone (later) | Customer calls the shop | A natural voice conversation with AI and recording disclosure, and live transfer to a person |

**Example, contact form to text**

> Form: "AC stopped cooling, house is 85 degrees. Tracy."
>
> Text, 1 minute later: "Hi Sam, this is Valley Air's virtual assistant. Sorry about the heat! Is the AC running but blowing warm air, or not turning on at all?"
>
> Sam: "Running but warm. Can someone come tomorrow?"
>
> Assistant: "We have tomorrow 8–10 am or 1–3 pm for a diagnostic visit, $89. Want one of those? If you can, send a photo of the outdoor unit and its label too."

Each booking needs one-tap staff approval until the owner releases automatic booking. In Draft mode the first text after a form is an owner-approved template; personal openers like this one start at the Assisted level.

## What the shop gets

**Conversations**

- Natural replies on every channel, grounded in facts the owner approved (hours, service area, services, prices, financing, rebates).
- Job intake: problem, address, equipment, photos and urgency, written into the shop's job system as a service request.
- Booking of standard services (diagnostic visit, tune-up) from live calendar slots, with the customer's explicit yes.
- Warm handoff to a named person for prices, complaints, diagnosis, or whenever the customer asks.

**Follow-up the app starts**

- Estimate follow-up (the Quote Rescue feature): up to two reminders per open estimate, each approved by the shop.
- Missed-call text: one text after a confirmed missed call, where permission allows.
- Contact-form and marketplace follow-up: a fast first reply, then at most two follow-ups if the customer goes quiet.
- Secure quote links: a private page showing the customer's current quote, with buttons to ask, call or go ahead.
- Review requests: one neutral request after every completed job, on Thumbtack for Thumbtack jobs and Google for the rest.

**For the team**

- Phone-friendly queue of approvals, callbacks and handoffs, with owners, deadlines and backups.
- Urgent alerts (gas, smoke, no cooling for a vulnerable person) to primary and backup at once, any hour.
- A pause switch per shop and per channel.
- Weekly report: replies, bookings, callbacks on time, opt-outs, and revenue and cost per lead source.

**Scheduling and self-service**

- **Booking in the conversation.** Standard services are booked, moved or cancelled by text, chat or the portal, with an explicit yes each time. Each technician has a list of services they can do, and only qualified technicians' times are offered.
- **Shop calendar.** Day and week views with a lane per technician; staff drag and drop visits, and every change is checked for overlaps and drive time. For a shop on Jobber, the calendar stays in step with Jobber in both directions.
- **Route suggestions.** Slots allow for drive time, and the app suggests a shorter visit order for each technician's day without moving a promised arrival window.
- **Customer portal.** A private link where customers see upcoming visits and quotes, book, reschedule, cancel, add photos and ask questions. No password and no payments in the pilot.

**Gets smarter every week**

- **Set up in minutes.** Paste the shop's website address; the assistant drafts the knowledge base (services, area, hours, brands, financing, FAQs) and the owner approves each item.
- **Learns the shop's voice.** Every reply staff approve or edit becomes an example the assistant draws on next time, so it sounds more like the shop each week, without retraining any model.
- **Spots missing answers.** A weekly list of questions the assistant had to hand off, grouped by topic ("heat pump rebates, asked 14 times"), so the owner can add one fact and close the gap.
- **Staff copilot.** One-tap approval, a two-line summary on every conversation, "what changed since you last looked", and voice dictation that turns a quick spoken note into a checked reply.

**Busy-season and after-the-visit features**

- **Owner daily brief.** A 7 am text to the owner: yesterday's conversations, visit requests, handoffs and urgent alerts, plus the one or two things that need them today, with a link to the queue. Pilot.
- **Waitlist and cancellation fill.** When the calendar is full, customers can join a waitlist; when a slot opens, the assistant offers it to one waitlisted customer at a time until it is filled. Phase 2.
- **Quote explainer.** On the quote page or in chat, the assistant explains the options in the customer's own estimate in plain language, using only what the estimator wrote, and hands "which should I choose?" to the estimator. Phase 2.
- **Post-visit summary.** After a job, the customer gets what the tech did, what they found in the tech's own words, photos and recommendations, approved by the tech or staff before it goes out. Phase 2.

## Guardrails

- **Honest about being AI.** Every conversation opens with the shop's name and "virtual assistant", and the assistant says so again whenever asked. It never claims to be a person.
- **Facts only from approved sources.** Hours, prices, availability and quote details come from the shop's knowledge and systems; anything else goes to a person.
- **No commitments without rules.** No discounts, diagnosis or promises. Bookings happen only for listed services, from live slots, after the customer says yes.
- **Stop means stop.** Any opt-out wording ends sales contact across every channel for that shop.
- **Urgent first.** Safety signals reach a person immediately, even if the customer has opted out.
- **One send per decision.** Nothing is sent or booked twice, and uncertain results are investigated, never retried blindly.
- **People in control.** Each shop chooses how much the assistant does on its own, and can pause it instantly.

## Rollout tiers

| Tier | Features | Purpose |
| --- | --- | --- |
| 1 · Pilot (30 days, up to 40 estimate households per shop) | SMS and website-chat conversations in English and Spanish, contact-form follow-up, estimate follow-up with secure quote links, missed-call text, job intake with photos, booking of standard services with reschedule and cancel, a drag-and-drop shop calendar with two-way Jobber sync, route suggestions, a customer portal, staff handoff and copilot, website-drafted onboarding, learning from edits, gap alerts, owner daily brief, reporting | Prove natural conversations convert inquiries and stale quotes into booked work |
| 2 · Growth | Housecall Pro and ServiceTitan connections, waitlist and cancellation fill, the quote explainer, post-visit summaries, review requests, Thumbtack and Angi follow-up, email conversations | Cover first contact through completed job |
| 3 · Retention | Season-aware tune-up and furnace-check reminders (with marketing consent), appointment reminders, post-job check-in, invoice reminders, deposit and payment links, rebate answers | Repeat work and cash collection |
| 4 · Front desk | Live AI call answering with natural turn-taking, rich messaging (RCS) with buttons, WhatsApp, lost-quote insights, lower-cost models trained on approved replies | Answer every channel in real time at lower cost |

Detail for each feature lives in OfficeCrew 01 · Requirements and Workflows; model choice and costs in 03 and 05.
