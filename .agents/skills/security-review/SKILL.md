---
name: security-review
description: "Assess requested security reviews or audits and changed Nexi payment/refund routing, callback authentication, replay, credentials or financial-effect identity. Trace Solidus ownership and uncertain provider outcomes; exclude routine storefront presentation."
---

# Security review

Read [the repository instructions](../../../AGENTS.md), SECURITY, CONTRIBUTING
and the affected payment contract. Identify the store actor, order/payment,
provider account and exact irreversible effect. Hosted card collection does not
establish authorization for the store's payment or refund operations.

Follow checkout input, stored provider identifiers, gateway action, durable
operation identity, provider response and callback consumer. For
[callback authentication](../../../lib/solidus_nexi/nexi/webhook/authenticator.rb),
inspect the configured secret boundary and actual controller/parser before
assuming a signature protocol. Verify receipt deduplication, payment/order
binding, event ordering and the authority of a subsequent worker.

Review amount/currency translation, refunds, retries, credential redaction and
endpoint selection at their actual owners. A timeout or lost response is an
unknown effect until the owning reconciliation settles it; it is not evidence
that another charge or refund is safe. Check concurrent and interrupted paths
with existing synthetic provider fixtures.

Read callback request/job regressions and the selected gateway/operation specs.
Use CONTRIBUTING for available local commands. Provider test-account receipts,
actual hosted checkout, real settlements and release certification are separate
evidence; a unit fixture establishes none of them.

## Scope, evidence and execution

For the requested review, record the revision and relevant working-tree changes,
checked entry/control/effect paths and deferred or excluded areas. A focused
review does not require a whole-repository audit.

Establish each claim against the strongest current control and owning contract.
Confirmed findings need a complete reachable boundary trace and evidence for
the stated consequence. Keep decisive unobserved facts as `needs_validation`,
with the exact missing check and no severity; reject disproved claims.
Distinguish source inspection, inspected tests, executed local tests and live
evidence. Group duplicate root causes and recheck previous findings against
current source and conditions.

Use the existing validation owner for authorized dummy-data regressions.
Executing untrusted code or hostile native/availability checks requires verified
OS isolation, no external networking, a sanitized environment and resource/time
limits. If unavailable, leave that execution unverified and continue source
review. A review grants no live/provider operations or agent-permission changes.
Independent verification is conditional on authorized, available delegation;
otherwise state the single-reviewer limit. Return findings in chat unless the
requested deliverable and repository contract permit a report.

Audit-method background: [Cloudflare's source-first workflow](https://github.com/cloudflare/security-audit-skill/tree/c1c8a8c1471069fb0e188eeaff69b8e8db6564a8/skills/security-audit).
