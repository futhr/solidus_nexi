# Operating Solidus Nexi

This guide is for the people who support payments after deployment. It explains what the extension records, when it retries, and how to recover without creating duplicate financial actions.

## Source of truth

Nexi's retrieved payment resource is the financial source of truth. A browser return means only that the customer reached a return URL. A webhook means an event was delivered. In both cases, the extension retrieves the payment and validates its ID, order reference, amount, and currency before applying a Solidus state.

The adapter keeps terminal state from moving backwards when an older webhook arrives late. It also creates missing capture or refund records idempotently when Nexi completed an action whose local response was lost.

A failure event with no retrieved financial activity remains nonterminal and requires reconciliation. It does not prove that the hosted checkout is closed or safe to replace. A previously failed or invalid local payment with a potentially live hosted page also blocks replacement; retirement still requires the post-expiry safety margin and a later snapshot showing no financial activity.

A recovered provider payment ID without a usable hosted URL or known expiry remains blocked for investigation. An older zero-total snapshot cannot erase a confirmed reservation; a retrieved charge or cancellation can account for its conversion.

## Local records

Three extension-owned tables support operations:

| Table | What it answers |
| --- | --- |
| `solidus_nexi_payment_sources` | Which Nexi payment and charge belong to this Solidus payment, and what cumulative amounts were last retrieved? |
| `solidus_nexi_operations` | What logical mutation was requested, which idempotency key was used, and is its outcome known? |
| `solidus_nexi_webhook_receipts` | Which event IDs were received, queued, processed, ignored, or failed? |

The operation states are `pending`, `dispatched`, `accepted`, `succeeded`, `rejected`, `unknown`, `reconciled`, and `abandoned`. An `accepted` refund has a Nexi refund ID but is not financially complete until provider retrieval reports completion. An `unknown` operation does not mean failure. It means the request may have reached Nexi but the application cannot safely claim success or retry without following the endpoint-specific policy. `abandoned` is used only for a local checkout intent that was never dispatched and has been idle for more than five minutes. An expired hosted page is not evidence that a dispatched payment was never completed.

## Retry policy

| Operation | Provider idempotency used | Behavior after an uncertain response |
| --- | --- | --- |
| Create payment | No | Persist any returned payment ID and recover it through retrieval. A dispatched request with no provider ID stays blocked until its outcome is investigated in Nexi. |
| Charge | Yes | Retry only the same logical operation with the persisted key and unchanged amount. |
| Cancel | No | Do not replay. Retrieve the payment and reconcile before another operator action. |
| Refund | Yes | Retry only the same logical operation with the persisted key and unchanged charge/amount. A 201 response is recorded as accepted; completion or failure is determined by retrieval. |
| Retrieve | Not needed | Background jobs use bounded backoff for transport, provider-availability, and rate-limit failures. |

The adapter deliberately generates no hidden client retries for mutations. A timeout or server error after dispatch is preserved as an uncertain outcome instead of being reported as a clean failure.

Nexi refund initiation is asynchronous. While it is pending, the payment remains completed and the source remains flagged for reconciliation. Completion retains one Solidus refund with the provider refund ID. A retrieved failed, cancelled, or expired refund removes only the matching local refund. When the exact retrieved refund object exists but omits its state, a matching `payment.refund.failed` event can settle an already identified attempt. Removing the refund restores `credit_allowed`, marks a linked reimbursement errored, recalculates the order, and preserves the rejected operation as the audit record.

An unknown refund without a provider refund ID stays uncertain. Callback IDs, refund list order, and cumulative totals cannot identify which local attempt created a refund. Retry the same logical operation with its persisted idempotency key to recover its own response, or investigate it with Nexi. Retrieved aggregate refunded money can update the financial record while the operation remains unresolved; an unrelated failed attempt must not release its refundable value.

## Webhook behavior

Webhooks are registered separately on every Nexi payment. The receiver:

1. finds the payment method named in the route;
2. authenticates the HTTP Authorization value;
3. validates and minimizes the event envelope;
4. inserts or finds the receipt under a unique event-ID constraint;
5. queues provider retrieval when work is required; and
6. returns HTTP 200 with an empty body.

Unknown event names are retained and acknowledged, then handled through the same provider-retrieval path. Failed, received, and stale processing receipts are recovered by a database-backed sweep; processed and ignored receipts are terminal.

Run the recovery sweep from the host scheduler at least every five minutes:

```sh
bin/rails solidus_nexi:recover_webhooks
```

The task enqueues a background sweep; it does not process provider calls inline. Duplicate sweeps are safe. A receipt becomes eligible immediately when it is `received` or `failed`, or after five minutes in `enqueued`/`processing`. Provider `Retry-After` seconds or HTTP dates are honored between one second and one hour; malformed or missing values use 30 seconds.

Deactivating a payment method blocks it from new checkout sessions but keeps its webhook endpoint available for existing payments. Deleting the payment method would remove that recovery path and should not be part of a routine cutover.

## Manual reconciliation

Enqueue a known payment source by local source ID:

```sh
bin/rails 'solidus_nexi:reconcile[42]'
```

Enqueue all sources whose provider state or known operations are stale or require reconciliation:

```sh
bin/rails solidus_nexi:reconcile
```

The task queues work; it does not perform provider calls inside the command. Make sure the Active Job backend is running.

The all-sources form also recovers a provider ID retained only on a create operation. Sources with no ID in either record cannot be retrieved. When checkout creation has an uncertain result before that ID is known, wait for an authenticated webhook to recover it from the matching order reference. If Nexi returned an ID before local persistence failed, the operation retains it and reconciliation uses that exact ID. Creating a second checkout stays blocked while the original outcome is unknown.

## Incident checklist

### A checkout cannot be created

Confirm that the payment method is active and available to the order's store. Check the API key, `test`/`live` setting, terms URL, public base URL, supported currency, and order total. A current unknown create operation must be reconciled rather than replaced. If no provider identity can be recovered, investigate the attempt in the Nexi portal before replacing it. Expiry alone cannot rule out a payment that completed earlier.

### Webhooks receive 401

Compare the value registered on the affected Nexi payment with the current and previous configured webhook secrets. Do not log the inbound header. During normal rotation, keep the previous generation until callbacks for payments created with it are no longer needed.

### Webhooks repeat

Repeated delivery is expected until Nexi receives HTTP 200. Check the receipt's status and job backend. The unique event ID prevents duplicate receipts, while repeated reconciliation is designed to be idempotent.

### An operation remains unknown

If the source has a provider payment ID, enqueue reconciliation and inspect the next retrieved status. For create without a known ID, use the authenticated webhook recovery path. Do not manually mark the Solidus payment successful merely because the request was sent.

### Retrieval is rate-limited

Let the job's bounded retry policy honor the provider delay. Avoid repeatedly running the all-sources task: Nexi limits retrieval frequency for an individual payment.

## Routine checks

- Review operations where `reconciliation_required` is true.
- Review payment sources where `reconciliation_required` is true; this includes unexpected partial provider state and conflicts with a terminal local payment.
- Review failed webhook receipts and confirm the job backend is healthy.
- Alert when the webhook recovery scheduler has not completed for more than ten minutes.
- Watch sources whose `last_reconciled_at` is unexpectedly old during an active payment.
- Confirm that logs contain identifiers and result classes, not credentials or provider bodies.
- Remove an expired previous webhook secret after its operational window closes.
- Run the merchant test lifecycle again before changing credentials, checkout settings, or provider API assumptions.

## Current limitations

The extension supports full capture, full cancellation, and full refund only. It does not implement recurring payments, payment profiles, partial financial actions, or a provider reporting interface. A Nexi checkout session can remain open for 48 hours. Replacement requires a retrieval after expiry plus five minutes showing no reservation, charge, cancellation, or refund. Changed order context or an unknown provider identity can require manual investigation.
