# OfficeCrew 04 · Integration Specs

Dec 7, 2026 · @rijo george

## Summary

SMS registration gates the pilot; Jobber API access is needed before a Jobber shop can join the pilot, and Thumbtack partner approval gates phase 2. Start all three now. Website chat and contact forms are ours, so they need no outside approval.

**Decide before Milestone 4.** Pick the SMS provider, because webhook signatures differ between providers. Twilio is the default and Telnyx the alternative. Start 10DLC registration now; vetting takes weeks and nothing can be sent to real customers without it.

| System | Purpose | Direction | Mechanism | Access needed | Phase |
| --- | --- | --- | --- | --- | --- |
| SMS provider (Twilio or Telnyx) | Text conversations, delivery status, STOP | Both | REST send, signed webhooks | A2P 10DLC brand and campaign | Pilot |
| Call events | Missed calls | In | Provider voice webhooks or the shop's phone system | Call routing or phone-system API | Pilot |
| Voice streaming | Live AI calls | Both | Provider media streams to a real-time speech model | Same provider; recording consent | Later |
| Website chat widget | Chat conversations | Both | Our script, WebSocket or SSE to `api` | Shop pastes one script tag | Pilot |
| Contact forms | Inquiries with SMS consent | In | Form post or webhook to our endpoint | Shop updates its form | Pilot |
| Gmail / Microsoft 365 | Email conversations | Both | Gmail API with Pub/Sub push; Microsoft Graph subscriptions | Admin consent per mailbox | Phase 2 |
| Thumbtack | Leads and in-thread replies | Both | Partner webhooks and REST | Partner approval | Phase 2 |
| Angi | Leads | In only | Fixed JSON webhook | Setup request per shop | Phase 2 |
| Jobber / Housecall Pro / ServiceTitan | Customers, requests, slots, bookings, estimates | Both | GraphQL or REST | App approval or plan requirements | Jobber in the pilot (W29); Housecall Pro and ServiceTitan in phase 2 |
| Google Business Profile | Review link | Out | Link from the profile | Shop copies its link | Phase 2 |
| Model provider | Conversation turns | Out | HTTPS API | No-training data agreement | Pilot |

**Supporting services**

| System | Purpose | Direction | Mechanism | Access needed | Phase |
| --- | --- | --- | --- | --- | --- |
| Shop website | Drafting the knowledge base (BR41) | In | HTTPS fetch of public pages, robots rules respected | Owner's permission at setup | Pilot |
| Places autocomplete | Address entry in web chat | Both | Maps platform API key restricted to the widget's domains | Billing-enabled key | Pilot |
| Embeddings and transcription | Retrieval, staff dictation | Out | Vertex AI and Google Cloud Speech-to-Text by default, or the model provider's APIs | Google Cloud terms, or the model provider's no-training terms | Pilot |
| RCS Business Messaging | Rich texts with buttons and cards | Both | Through the SMS provider | Brand verification | Later |
| WhatsApp Business Platform | Conversations for customers who prefer it | Both | Through the SMS provider or Meta directly | Business verification | Later |

**Notification email (pilot).** A transactional email service (Postmark, SendGrid or Amazon SES) with a verified sending domain sends staff sign-in links, daily briefs by email, and the single form reply to customers who gave no SMS consent, with the shop's address as reply-to. Customer email conversations with the assistant start in phase 2 with the mailbox connection.

**Embeddings and transcription.** The chat-model provider may not offer these, so confirm before Milestone 0. The default candidates are a Vertex AI embedding model and Google Cloud Speech-to-Text, both under the existing Google Cloud account. The embedding model's output size must be fixed before the first migration.

**Bot check.** Cloudflare Turnstile on chat start and form posts; reCAPTCHA is the alternative.

**Calendar source.** Each shop has one: the built-in shop calendar, or Jobber. A shop without a job system books on the built-in calendar with no connection needed. For a Jobber shop, availability comes from a mirror of Jobber's schedule, visits are written to Jobber first, and changes made in Jobber sync back (W29). Housecall Pro and ServiceTitan follow in phase 2.

**Maps and routing (pilot).** Google Maps Platform, with server-side keys in Secret Manager and each key restricted to its API.

| Use | API | Notes |
| --- | --- | --- |
| Address entry in chat, forms and the portal | Places Autocomplete | Browser key restricted to the shop's domains |
| Site location | Geocoding | Run once when an address is saved; latitude and longitude stored on the site |
| Drive time between visits | Routes API, route matrix | Cached per pair of sites; used for travel-aware slots and calendar drop checks |
| Visit order for a technician's day | Routes API, Compute Routes with `optimizeWaypointOrder` | Stops must not be marked `via`, and the routing preference can't be `TRAFFIC_AWARE_OPTIMAL` ([Google: optimize the order of stops](https://developers.google.com/maps/documentation/routes/opt-way)) |

A technician's day is a handful of stops, so one request covers it. When a maps call fails or times out, slot checks use the fixed travel buffer and the optimize button is hidden (BR64). Assigning jobs across several technicians at once would need Google's separate Route Optimization API and is not in the pilot.

## SMS, calls and voice

**Provider.** Twilio or Telnyx behind an `SmsConnector` and `VoiceConnector` interface.

**Registration (A2P 10DLC).** Each shop's sending number needs a registered brand and campaign; US carriers now block unregistered traffic outright rather than throttling it ([source](https://dev.to/alfredo_romero_fc4afdcb68/a2p-10dlc-survival-guide-for-voice-agencies-2026-carrier-filtering-is-now-real-time-29mp)). Brand registration is usually quick, but carrier vetting can take 5–30 business days ([source](https://support.aircall.io/en-gb/articles/10375354780957)). As a platform sending for many shops, register through the provider's ISV flow ([Twilio guide](https://www.twilio.com/docs/messaging/compliance/a2p-10dlc.md)). Campaign description: customer care conversations that customers start, plus estimate and appointment follow-up, with sample messages that include the virtual-assistant disclosure and STOP wording.

**Messaging**

- Outbound: send with the shop's number, a status callback URL, and our action ID in metadata; store the provider message ID on the action at once.
- Inbound and status webhooks: verify the signature; unique key on provider message ID.
- Turn on the provider's built-in STOP handling and record its opt-out events as restrictions, alongside our own plain-language detection. The provider's automatic reply is the only confirmation for a keyword STOP. For a plain-language opt-out the app sends one confirmation, then registers the opt-out through the provider's opt-out API where one exists (BR55).
- MMS photos are copied to our Cloud Storage bucket within minutes; provider media URLs are not kept as the record.

**Staff notifications.** The owner daily brief and staff alerts are sent from a separate Logic Shades notification number under its own account-notification campaign, only to staff who opted in, so internal traffic never mixes with a shop's customer number or limits.

**Missed calls.** Either the shop forwards its main number to a provider number that rings staff phones (we see every leg and the final disposition), or the shop's phone system sends call events through its API. W11 waits for the final disposition of the original call.

**Voice (later).** The provider streams call audio over a WebSocket to the voice bridge, which connects to a real-time speech model or a speech-to-text, model, text-to-speech chain. The bridge plays the AI and recording disclosure first, uses the same tools and dispatcher, and transfers live to the on-duty staff number on request or urgency.

## Website chat widget and contact forms

Both are ours, so the contract is defined here rather than by a vendor.

**Chat widget**

- **Install.** The shop pastes one tag: `<script src="https://chat.<domain>/v1/widget.js" data-shop="<public-shop-key>" async></script>`. The public key identifies the shop only; it grants no access.
- **Session.** On open, the widget passes a bot check, then calls `POST /chat/sessions` and gets a session token stored in the browser; the token is kept hashed on our side.
- **Transport.** WebSocket, or server-sent events with `POST` for messages as a fallback. Events: `message`, `typing`, `reply`, `handoff`, `closed`.
- **Security.** Allowed origins limited to the shop's registered domains; per-IP and per-session rate limits; message size limit; card-number patterns masked in the browser and again on the server.
- **Consent to continue by text.** A checkbox in the widget with the shop's approved wording; ticking it posts a consent record (wording version, time, page URL, IP) before any text is sent.
- **Accessibility.** Keyboard navigation, screen-reader labels, and a visible "virtual assistant" label in the header.

**Widget interactions**

- **Quick replies.** A `reply` event may carry up to 4 buttons (`slot`, `choice`, `yes_no`, `person`); a tap sends the button's value as the customer's next message, so the conversation record stays plain text.
- **Photos.** `POST /chat/{session}/photos` with a short-lived upload URL to Cloud Storage; size and type limits; the photo joins the conversation as an MMS photo would.
- **Address autocomplete.** Places suggestions in the browser; the chosen address is re-checked server-side against the service area before any tool uses it.
- **Language.** The widget follows the browser language for its labels and switches when the customer writes in Spanish.

**Contact forms**

- **Endpoint.** `POST /forms/{shop_form_key}` accepting form-encoded or JSON fields: name, phone, email, message, address (optional), `sms_consent` (true or false) and `consent_text_version`.
- **Ways to connect.** The shop's form posts directly to the endpoint, its website builder sends a webhook, or the shop embeds our hosted form. Confirm per shop which builder it uses.
- **Spam.** Honeypot field, bot check token, rate limits and duplicate detection.
- **Consent evidence.** Stored exactly as shown on the form at submission time; a form without our consent field is treated as no SMS consent.

## Email

- **Connection.** OAuth to the shop's business mailbox with the narrowest scopes that allow reading, labeling and sending; tokens in Secret Manager.
- **Gmail.** `users.watch` publishes changes to a Pub/Sub topic; our push endpoint calls `history.list` from the last stored history ID; renew the watch daily.
- **Microsoft 365.** A Graph change-notification subscription on the inbox, renewed before expiry.
- **Safety net.** A nightly sweep compares recent mail with what we stored.
- **Filtering.** Skip and record our own sent mail, duplicates, `Auto-Submitted` other than `no`, `Precedence: bulk` or `list`, out-of-office replies and bounces; still apply any opt-out wording found in them.
- **Parsing.** Keep the MIME source, with card and ID numbers masked at ingest; use the newest human-written part; hold for staff when quoted text can't be separated.
- **Replies.** One-to-one in the same thread with `In-Reply-To`, `References` and the original subject (plus `threadId` for Gmail); never reply-all or add recipients.

## Thumbtack and Angi

**Thumbtack.** Its pro-integration APIs cover receiving leads in real time and sending and receiving messages within a lead ([overview](https://developers.thumbtack.com/docs/overview)); integrating requires approval from Thumbtack's partnerships team ([source](https://api.thumbtack.com/)).

| Item | Detail |
| --- | --- |
| Connect a shop | OAuth through the partner-connect URL; separate staging and production credentials ([source](https://pro-api.thumbtack.com/)) |
| Leads | Called negotiations, under `/api/v4/negotiations/` ([source](https://developers.thumbtack.com/docs/pro-integrations/negotiations)) |
| Messages in | Message webhook; a message can arrive before its lead, so hold it until the lead exists ([source](https://developers.thumbtack.com/docs/pro-integrations/messages/troubleshooting)) |
| Reply | `POST /api/v4/negotiations/{negotiationID}/messages` with `text` ([source](https://developers.thumbtack.com/docs/pro-integrations/messages)) |
| Refunds | No webhook; poll recent leads for charge and refund fields ([source](https://developers.thumbtack.com/docs/pro-integrations/negotiations)) |
| Reviews | Fetch reviews and post public responses ([source](https://developers.thumbtack.com/docs/pro-integrations/reviews)) |
| Before approval | Shops can set lead and message webhooks in their own account ([source](https://developers.thumbtack.com/docs/getting-started)), so we can receive but not reply |

**Angi.** New leads arrive as JSON posted to our endpoint, with our key in the `x-api-key` header ([source](https://intercom.help/angi/en/articles/15304819-angi-lead-integration-api)); there is no reply API. Each shop requests setup by emailing its endpoint and account number to Angi ([source](https://intercom.help/angi/en/articles/10288125-setting-up-api-integration-with-angi)). The direct webhook supports one endpoint, so adding ours replaces any existing CRM connection ([source](https://docs.usehatchapp.com/integrations/lead-sources/angi-ads-integration)); agree with the shop whether we forward leads to its job system.

## Job systems and review platforms

One `JobSystemConnector` interface (find or create customer, import estimates, create request, read open slots, create booking, attach notes and photos, receive job updates), implemented per vendor, starting with the first pilot shop's system. Read tools for the conversation engine call it through short-lived caches.

| Vendor | API | Access path | Confirm in a spike |
| --- | --- | --- | --- |
| Jobber | GraphQL at one endpoint, OAuth 2.0, date-versioned through the `X-JOBBER-GRAPHQL-VERSION` header ([source](https://developer.getjobber.com/docs/)) | Developer Center app and a separate test account; test accounts expire after 90 days ([source](https://developer.getjobber.com/docs/getting_started)); serving many shops needs app approval ([source](https://pipedream.com/community/t/why-cant-i-access-my-jobber-account-through-my-pipedream-account/10786)) | Whether a visit can be created, moved and cancelled through the API, and whether quotes and requests can be read. Open slots aren't needed; they are computed from the mirror |
| Housecall Pro | REST, per-shop API key, webhooks | Only the MAX plan includes the open API ([source](https://www.housecallpro.com/?p=56061)); only admins create keys ([source](https://help.housecallpro.com/en/articles/6790722-how-to-make-an-api-key)) | Lead creation into Job Inbox ([source](https://help.housecallpro.com/en/articles/12062219-api-leads-in-job-inbox)); booking and availability coverage |
| ServiceTitan | REST, app credentials | A Certified App from the marketplace or a Customer-Built App; third parties using a shop's App Key is prohibited ([source](https://help.servicetitan.com/construction/docs/understand-approved-integration-paths-in-servicetitan)) | Certification timeline; booking endpoints |

**Jobber in the pilot (W29)**

| Topic | Detail |
| --- | --- |
| API | GraphQL over HTTPS at one endpoint, with an OAuth 2.0 bearer token on every request ([Jobber developer docs](https://developer.getjobber.com/docs/)) |
| Versioning | Pin a dated version in the `X-JOBBER-GRAPHQL-VERSION` header and review Jobber's changelog before raising it |
| Scopes | Chosen when the app is created and shown to the owner on the authorization page; request only clients, properties, requests, jobs, visits and users |
| Webhooks | Configured per app in the Developer Center ([setting up webhooks](https://developer.getjobber.com/docs/using_jobbers_api/setting_up_webhooks)); verify each signature against the app's client secret before storing the event |
| Rate limits | Jobber meters requests by query cost; ask only for the fields needed, page results, and back off when throttled |
| Reads | Team members, upcoming visits with assigned users and times, clients and properties |
| Writes | Create or match a client and property, create the request or job and its visit, change a visit's time or assignee, cancel a visit |
| Disconnect | Handle the app-disconnect event: mark the connection disconnected and pause booking (W29 step 7) |

Confirm every read and write above in Jobber's GraphiQL explorer against a test account before building; the schema is the contract, and anything it can't do becomes a staff task (BR70). Ask Jobber whether a private app for pilot shops is enough or whether the app must pass review first.

Add read access to quotes for estimate import (W10) and to requests for job intake (W12), if the schema offers them. Jobber's webhooks need a public URL, so use a tunnel to the local `api` during Milestone 7D until staging exists. Test accounts expire after 90 days, so create the one for 7D when that milestone starts.

**When writes aren't possible:** the conversation engine still collects everything, a staff task carries the request, photos and the customer's preferred times, and automatic booking stays off for that shop.

**Job-system data the new features need**

| Feature | Data | How | Fallback |
| --- | --- | --- | --- |
| Waitlist fill (W22) | Cancellations and reschedules; open slots | Webhooks where offered, otherwise a 10-minute poll of the schedule | Staff tap "slot opened" in the staff app |
| Quote explainer (W23) | Estimate options, line items, equipment, warranty text, notes | Estimate API or import | Estimator enters options when sending the quote link |
| Post-visit summary (W24) | Job completion, tech notes, photos, recommendations | Job webhooks or poll; attachments API | Tech dictates notes and uploads photos in the staff app |

Confirm each in the connector spike for the first shop's system.

**Google reviews.** The shop copies its review link from its Business Profile (Read reviews, then Get more reviews) and saves it in W02 ([source](https://support.google.com/business/answer/16816815)). Google prohibits offering incentives for reviews ([source](https://support.google.com/business/answer/16816815)), which BR34 already enforces.

## Shop website import

- The owner enters the site address; the importer reads only pages on that domain, follows the site's robots rules, identifies itself with a clear user agent, and limits itself to a few requests per second.
- Pages are converted to text, split into sections, and passed to the small model to draft facts, services and FAQs, each linked to its source URL.
- Nothing from the site is used in a reply until the owner approves it; prices and service areas are flagged for extra review.
- A monthly re-read compares page hashes and drafts proposed changes.

## Later channels

- **RCS.** Rich messages with suggested-reply buttons and cards in the phone's own messaging app, offered through the SMS provider where the customer's device and carrier support it, with automatic fallback to SMS. Requires brand verification; confirm availability and costs with the provider.
- **WhatsApp.** Customer-started conversations can be answered freely; messages the business starts later need pre-approved templates under WhatsApp's rules. Opt-outs and restrictions apply across WhatsApp like any channel. Confirm current rules before building.

## Common webhook rules

1. **Verify first.** Provider signature, shared key, Pub/Sub token, or OAuth-bound subscription. Failures are quarantined and alerted, never processed.
2. **Mask, store, acknowledge fast.** Insert `inbound_event` and return 2xx within about a second; no outside calls in the request path.
3. **Idempotent by external ID.** A duplicate returns 2xx and does nothing.
4. **Order-tolerant.** Status may arrive before the send result, a message before its lead; process by event time and link later.
5. **Replay-safe.** Reprocessing any stored event gives the same result, which is how outages are recovered.
6. **Heartbeats.** Track the last event per source per shop; a silent feed marks the channel unhealthy and blocks app-started messages on it.
7. **Outbound retries** only for clear transient errors before submission; anything ambiguous after the request left becomes `uncertain`.
8. **Rate limits.** A token bucket per provider in each connector; back off on 429 responses.

## Access checklist and sources

Lead times are estimates; confirm with each vendor.

- [ ] Choose the SMS provider; start ISV 10DLC brand and campaign registration for Logic Shades and the first shop (vetting can take 5–30 business days)
- [ ] Decide missed-call routing with the first shop
- [ ] Create the staging and production Google Cloud projects (Terraform bootstrap)
- [ ] Sign the model provider's no-training data terms; set a monthly spend alert
- [ ] Learn which website builder and form tool the first shop uses; plan the chat snippet and form connection
- [ ] Draft SMS consent wording for the form and chat; adviser review
- [ ] Email Thumbtack partnerships for pro-integration access; ask about AI-written replies and disclosure
- [ ] Create a Jobber Developer Center account, test account and app; ask about app approval
- [ ] Confirm the first shop's job system and plan (Housecall Pro needs MAX; ServiceTitan needs a certified or customer-built app)
- [ ] Prepare the Angi endpoint and per-shop key; check the shop's current Angi CRM connection
- [ ] One-week spike per connector against test accounts; record what works

* [ ] Create a Maps platform key restricted to the widget's domains, with a monthly budget alert
* [ ] Confirm the model provider's embeddings and transcription fall under the same no-training terms
* [ ] Add website-import consent to the shop setup checklist

- [ ] Choose the transactional email service and verify the sending domain (SPF, DKIM)
- [ ] Choose the embedding model and record its output size before the first migration
- [ ] Create Cloudflare Turnstile keys for chat and forms

* [ ] Enable Places, Geocoding and Routes in Google Maps Platform; restrict the keys and set a budget alert
* [ ] Choose the calendar library after checking its licence for per-technician lane views

- [ ] In Jobber's GraphiQL explorer, confirm the API can list team members' visits and create, move and cancel a visit
- [ ] Decide with each Jobber shop whether Jobber or OfficeCrew sends booking confirmations and visit reminders

**Sources**

- [Thumbtack Partner Platform overview](https://developers.thumbtack.com/docs/overview)
- [Thumbtack messages API](https://developers.thumbtack.com/docs/pro-integrations/messages)
- [Angi Lead Integration API](https://intercom.help/angi/en/articles/15304819-angi-lead-integration-api)
- [Jobber developer docs](https://developer.getjobber.com/docs/)
- [Housecall Pro plans](https://www.housecallpro.com/?p=56061)
- [ServiceTitan approved integration paths](https://help.servicetitan.com/construction/docs/understand-approved-integration-paths-in-servicetitan)
- [Twilio A2P 10DLC](https://www.twilio.com/docs/messaging/compliance/a2p-10dlc.md)
- [Aircall 10DLC timing and fees](https://support.aircall.io/en-gb/articles/10375354780957)
- [Google review link and incentives policy](https://support.google.com/business/answer/16816815)
