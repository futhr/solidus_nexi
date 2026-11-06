# frozen_string_literal: true

RSpec.describe SolidusNexi::ReconcilePayment, type: :model do
  let(:payment_method) { SolidusNexi::PaymentMethod.create!(name: "Nexi Checkout") }
  let(:order) { create(:order, currency: "SEK") }
  let(:provider_payment_id) { "06afca06db214766b3a230c991e14a5d" }

  it "applies an authoritative charge once even when reconciliation repeats" do
    source = SolidusNexi::PaymentSource.create!(payment_method:, currency: "SEK", provider_payment_id:)
    payment = create(:payment, order:, payment_method:, source:, amount: 100)
    use_provider_fixture("nexi/payments/charged.json", order:)

    2.times { described_class.new(source:).call }

    expect(payment.reload).to be_completed
    expect(payment.capture_events.count).to eq(1)
    expect(payment.capture_events.sum(:amount)).to eq(BigDecimal("100"))
    expect(source.reload).to have_attributes(
      provider_charge_id: "050491ace345418d8ca70605a0c9df96",
      charged_amount_minor: 10_000,
      provider_status: "charged"
    )
  end

  it "recovers a create response lost before the provider ID was stored" do
    source = SolidusNexi::PaymentSource.create!(payment_method:, currency: "SEK")
    payment = create(:payment, order:, payment_method:, source:, amount: 100)
    source.update!(checkout_context_fingerprint: checkout_context_for(payment))
    operation = SolidusNexi::Operation.create_or_find_intent!(
      payment:,
      kind: :create,
      logical_reference: "checkout:#{payment.number}",
      amount_minor: 10_000,
      currency: "SEK",
      request_fingerprint: "f" * 64
    )
    operation.claim_dispatch!
    operation.mark_unknown!(SolidusNexi::Nexi::TimeoutUnknownOutcome.new("lost response"))
    use_provider_fixture("nexi/payments/reserved.json", order:)

    described_class.new(
      payment_method:,
      provider_payment_id:,
      order_reference: order.number,
      event_name: "payment.created"
    ).call

    expect(source.reload.provider_payment_id).to eq(provider_payment_id)
    expect(payment.reload).to be_pending
    expect(operation.reload.status).to eq("reconciled")
  end

  it "rejects late webhook reconciliation after the checkout context changes" do
    source = SolidusNexi::PaymentSource.create!(payment_method:, currency: "SEK", provider_payment_id:)
    payment = create(:payment, order:, payment_method:, source:, amount: 100)
    source.update!(checkout_context_fingerprint: checkout_context_for(payment))
    SolidusNexi::Operation.create_or_find_intent!(
      payment:,
      kind: :create,
      logical_reference: "checkout:#{payment.number}",
      amount_minor: 10_000,
      currency: "SEK",
      request_fingerprint: "f" * 64
    )
    order.update!(number: "changed-locally")
    use_provider_fixture("nexi/payments/reserved.json", order:)

    expect { described_class.new(source:, event_name: "payment.created").call }
      .to raise_error(SolidusNexi::Nexi::ConflictError)
    expect(source.reload).to have_attributes(
      provider_status: "checkout_context_conflict",
      last_reconciled_at: nil,
      reconciliation_required: true
    )
    expect(payment.reload).to be_checkout
  end

  it "requires manual reconciliation for a legacy checkout without a context fingerprint" do
    source = SolidusNexi::PaymentSource.create!(payment_method:, currency: "SEK", provider_payment_id:)
    payment = create(:payment, order:, payment_method:, source:, amount: 100)
    SolidusNexi::Operation.create_or_find_intent!(
      payment:,
      kind: :create,
      logical_reference: "checkout:#{payment.number}",
      amount_minor: 10_000,
      currency: "SEK",
      request_fingerprint: "f" * 64
    )
    use_provider_fixture("nexi/payments/reserved.json", order:)

    expect { described_class.new(source:).call }
      .to raise_error(SolidusNexi::Nexi::ReconciliationRequired, /predates canonical/)
    expect(source.reload).to have_attributes(
      provider_status: "checkout_context_missing",
      reconciliation_required: true
    )
  end

  it "reconciles the exact provider payment when a newer checkout exists" do
    source = SolidusNexi::PaymentSource.create!(payment_method:, currency: "SEK", provider_payment_id:)
    payment = create(:payment, order:, payment_method:, source:, amount: 100)
    newer_source = SolidusNexi::PaymentSource.create!(payment_method:, currency: "SEK")
    newer_payment = create(:payment, order:, payment_method:, source: newer_source, amount: 100)
    use_provider_fixture("nexi/payments/charged.json", order:)

    described_class.new(payment_method:, provider_payment_id:).call

    expect(payment.reload.capture_events.sum(:amount)).to eq(BigDecimal("100"))
    expect(newer_payment.reload).to be_checkout
    expect(newer_source.reload.provider_payment_id).to be_nil
    expect(source.reload).to have_attributes(
      provider_status: "local_state_conflict",
      reconciliation_required: true,
      charged_amount_minor: 10_000
    )
  end

  it "uses the provider myReference to recover one of several open checkouts" do
    source = SolidusNexi::PaymentSource.create!(payment_method:, currency: "SEK")
    payment = create(:payment, order:, payment_method:, source:, amount: 100)
    other_source = SolidusNexi::PaymentSource.create!(payment_method:, currency: "SEK")
    other_payment = create(:payment, order:, payment_method:, source: other_source, amount: 100)
    payment.update!(state: "checkout")
    other_payment.update!(state: "checkout")
    use_provider_fixture("nexi/payments/reserved.json", order:, my_reference: payment.number)

    described_class.new(payment_method:, provider_payment_id:).call

    expect(source.reload.provider_payment_id).to eq(provider_payment_id)
    expect(payment.reload).to be_pending
    expect(other_source.reload.provider_payment_id).to be_nil
  end

  it "does not guess when several open checkouts have no provider reference" do
    payments = 2.times.map do
      source = SolidusNexi::PaymentSource.create!(payment_method:, currency: "SEK")
      create(:payment, order:, payment_method:, source:, amount: 100)
    end
    payments.each { |payment| payment.update!(state: "checkout") }
    use_provider_fixture("nexi/payments/reserved.json", order:)

    result = described_class.new(payment_method:, provider_payment_id:).call

    expect(result.payment).to be_nil
    expect(order.payments.map(&:source).map(&:provider_payment_id)).to all(be_nil)
  end

  it "records an unexpected partial charge and keeps it visible for reconciliation" do
    source = SolidusNexi::PaymentSource.create!(payment_method:, currency: "SEK", provider_payment_id:)
    payment = create(:payment, order:, payment_method:, source:, amount: 100)
    use_provider_fixture("nexi/payments/partially_charged.json", order:)

    result = described_class.new(source:).call

    expect(result.mapping).to have_attributes(
      target_state: nil,
      reconciliation_required: true,
      reason: "unexpected_partial_charge"
    )
    expect(payment.reload).to be_checkout
    expect(payment.capture_events.sum(:amount)).to eq(BigDecimal("50"))
    expect(source.reload).to have_attributes(
      charged_amount_minor: 5_000,
      reconciliation_required: true,
      provider_status: "unexpected_partial_charge"
    )
  end

  it "requires a payment method and provider payment ID" do
    expect { described_class.new.call }
      .to raise_error(SolidusNexi::Nexi::ValidationError, /payment method and provider payment ID/)
  end

  it "refuses webhook, payment reference, amount, and order mismatches" do
    source = SolidusNexi::PaymentSource.create!(payment_method:, currency: "SEK")
    payment = create(:payment, order:, payment_method:, source:, amount: 100)

    use_provider_fixture("nexi/payments/reserved.json", order:, my_reference: payment.number)
    expect do
      described_class.new(
        payment_method:,
        provider_payment_id:,
        order_reference: "another-order"
      ).call
    end.to raise_error(SolidusNexi::Nexi::ConflictError, /webhook order reference/)

    use_provider_fixture("nexi/payments/reserved.json", order:, my_reference: "missing-payment")
    expect { described_class.new(payment_method:, provider_payment_id:).call }
      .to raise_error(SolidusNexi::Nexi::ConflictError, /reference does not match/)

    source.update!(provider_payment_id:)
    use_provider_fixture("nexi/payments/reserved.json", order:, amount_minor: 9_999)
    expect { described_class.new(source:).call }
      .to raise_error(SolidusNexi::Nexi::ConflictError, /does not match/)

    use_provider_fixture("nexi/payments/reserved.json", order_reference: "another-order")
    expect { described_class.new(source:).call }
      .to raise_error(SolidusNexi::Nexi::ConflictError, /different order reference/)
  end

  it "requires a local Solidus payment for a known provider source" do
    source = SolidusNexi::PaymentSource.create!(payment_method:, currency: "SEK", provider_payment_id:)
    use_provider_fixture("nexi/payments/reserved.json", order:)

    expect { described_class.new(source:).call }
      .to raise_error(SolidusNexi::Nexi::ReconciliationRequired, /no Solidus payment/)
  end

  it "defers state changes while a local provider mutation is still fresh" do
    source = SolidusNexi::PaymentSource.create!(payment_method:, currency: "SEK", provider_payment_id:)
    payment = create(:payment, order:, payment_method:, source:, amount: 100)
    operation = SolidusNexi::Operation.create_or_find_intent!(
      payment:,
      kind: :charge,
      logical_reference: "capture:#{payment.number}",
      amount_minor: 10_000,
      currency: "SEK",
      request_fingerprint: "f" * 64,
      idempotency_key: "stable-charge-key"
    )
    operation.update!(status: "succeeded", completed_at: Time.current)
    use_provider_fixture("nexi/payments/reserved.json", order:)

    expect { described_class.new(source:).call }
      .to have_enqueued_job(SolidusNexi::ReconcilePaymentJob).with(source.id)

    expect(payment.reload).to be_checkout
    expect(source.reload.provider_status).to eq("reserved")
  end

  it "maps authoritative cancellation and retains uncertainty for a failure event" do
    cancelled_source = SolidusNexi::PaymentSource.create!(payment_method:, currency: "SEK", provider_payment_id:)
    cancelled_payment = create(:payment, order:, payment_method:, source: cancelled_source, amount: 100)
    use_provider_fixture("nexi/payments/cancelled.json", order:)

    described_class.new(source: cancelled_source).call
    expect(cancelled_payment.reload).to be_void

    failed_source = SolidusNexi::PaymentSource.create!(
      payment_method:,
      currency: "SEK",
      provider_payment_id: "another-provider-payment"
    )
    failed_payment = create(:payment, order:, payment_method:, source: failed_source, amount: 100)
    use_provider_fixture(
      "nexi/payments/reserved.json",
      order:,
      payment_id: "another-provider-payment",
      summary: {}
    )

    described_class.new(source: failed_source, event_name: "payment.reservation.failed").call
    expect(failed_payment.reload).to be_checkout
    expect(failed_source.reload).to have_attributes(
      provider_status: "provider_failure_unconfirmed", reconciliation_required: true
    )
  end

  it "reconciles aggregate refunded money without inventing an unknown operation's identity" do
    source = SolidusNexi::PaymentSource.create!(payment_method:, currency: "SEK", provider_payment_id:)
    payment = create(:payment, order:, payment_method:, source:, amount: 100, state: "completed")
    refund = create(:refund, payment:, amount: 100, transaction_id: nil)
    operation = SolidusNexi::Operation.create_or_find_intent!(
      payment:,
      kind: :refund,
      logical_reference: "refund:#{refund.id}",
      amount_minor: 10_000,
      currency: "SEK",
      request_fingerprint: "f" * 64,
      idempotency_key: "stable-refund-key"
    )
    operation.update!(status: "unknown", reconciliation_required: true)
    use_provider_fixture("nexi/payments/refunded.json", order:)

    2.times { described_class.new(source:).call }

    expect(refund.reload.transaction_id).to be_nil
    expect(operation.reload).to have_attributes(
      status: "unknown", provider_refund_id: nil, reconciliation_required: true
    )
    expect(payment.refunds.count).to eq(1)
    expect(source.reload).to have_attributes(
      provider_status: "refund_outcome_unknown",
      refunded_amount_minor: 10_000,
      reconciliation_required: true
    )
  end

  it "keeps an accepted refund pending until Nexi completes it" do
    source = SolidusNexi::PaymentSource.create!(payment_method:, currency: "SEK", provider_payment_id:)
    payment = create(:payment, order:, payment_method:, source:, amount: 100, state: "completed")
    refund = create(
      :refund,
      payment:,
      amount: 100,
      transaction_id: "60e208b88b94403bb9ced1cca661db99"
    )
    operation = accepted_refund_operation(payment, refund)
    use_provider_fixture("nexi/payments/refund_pending.json", order:)

    result = described_class.new(source:).call

    expect(result.mapping).to have_attributes(
      target_state: "completed",
      reconciliation_required: true,
      reason: "refund_pending"
    )
    expect(operation.reload).to have_attributes(status: "accepted", reconciliation_required: true)
    expect(refund.reload).to be_persisted
    expect(source.reload).to have_attributes(
      provider_status: "refund_pending",
      refunded_amount_minor: 0,
      reconciliation_required: true
    )
  end

  it "removes only the exact failed local refund and restores refundable value" do
    source = SolidusNexi::PaymentSource.create!(payment_method:, currency: "SEK", provider_payment_id:)
    payment = create(:payment, order:, payment_method:, source:, amount: 100, state: "completed")
    refund = create(
      :refund,
      payment:,
      amount: 100,
      transaction_id: "60e208b88b94403bb9ced1cca661db99"
    )
    operation = accepted_refund_operation(payment, refund)
    use_provider_fixture("nexi/payments/refund_failed.json", order:)
    service = described_class.new(
      source:,
      event_name: "payment.refund.failed",
      event_refund_id: "60e208b88b94403bb9ced1cca661db99"
    )

    2.times { service.call }

    expect(Spree::Refund.where(id: refund.id)).to be_empty
    expect(payment.reload.credit_allowed).to eq(BigDecimal("100"))
    expect(operation.reload).to have_attributes(
      status: "rejected",
      provider_code: "refund_failed",
      provider_refund_id: "60e208b88b94403bb9ced1cca661db99",
      reconciliation_required: false
    )
    expect(source.reload).to have_attributes(
      provider_status: "refund_failed",
      refunded_amount_minor: 0,
      reconciliation_required: false
    )
  end

  it "marks a linked reimbursement errored when its provider refund fails" do
    reimbursement = create(:reimbursement)
    reimbursement.order.update!(currency: "SEK")
    source = SolidusNexi::PaymentSource.create!(payment_method:, currency: "SEK", provider_payment_id:)
    payment = create(
      :payment,
      order: reimbursement.order,
      payment_method:,
      source:,
      amount: 100,
      state: "completed"
    )
    refund = create(
      :refund,
      payment:,
      reimbursement:,
      amount: 100,
      transaction_id: "60e208b88b94403bb9ced1cca661db99"
    )
    reimbursement.update!(reimbursement_status: "reimbursed")
    accepted_refund_operation(payment, refund)
    use_provider_fixture("nexi/payments/refund_failed.json", order: reimbursement.order)

    described_class.new(
      source:,
      event_name: "payment.refund.failed",
      event_refund_id: "60e208b88b94403bb9ced1cca661db99"
    ).call

    expect(reimbursement.reload).to be_errored
    expect(payment.reload.credit_allowed).to eq(BigDecimal("100"))
  end

  it "does not invent a refund record without a provider refund ID" do
    source = SolidusNexi::PaymentSource.create!(payment_method:, currency: "SEK", provider_payment_id:)
    payment = create(:payment, order:, payment_method:, source:, amount: 100, state: "completed")
    use_provider_fixture("nexi/payments/refunded.json", order:, refunds: [])

    expect { described_class.new(source:).call }
      .to raise_error(SolidusNexi::Nexi::ReconciliationRequired, /missing its identifier/)
    expect(payment.refunds).to be_empty
  end

  it "does not bind a recovered identity before validating the amount" do
    source = SolidusNexi::PaymentSource.create!(payment_method:, currency: "SEK")
    payment = create(:payment, order:, payment_method:, source:, amount: 100)
    use_provider_fixture("nexi/payments/reserved.json", order:, my_reference: payment.number, amount_minor: 9_999,
      summary: {"reservedAmount" => 9_999})

    expect { described_class.new(payment_method:, provider_payment_id:).call }
      .to raise_error(SolidusNexi::Nexi::ConflictError)
    expect(source.reload.provider_payment_id).to be_nil
    expect(payment.reload.response_code).not_to eq(provider_payment_id)
  end

  it "refuses to replace an already bound provider identity" do
    source = SolidusNexi::PaymentSource.create!(payment_method:, currency: "SEK", provider_payment_id:)
    create(:payment, order:, payment_method:, source:, amount: 100)
    SolidusNexi.configuration.client_factory = ->(*) { raise "must not retrieve another payment" }

    expect { described_class.new(source:, provider_payment_id: "different-payment").call }
      .to raise_error(SolidusNexi::Nexi::ConflictError, /already bound/)
    expect(source.reload.provider_payment_id).to eq(provider_payment_id)
  end

  it "validates webhook and merchant references even for a known source" do
    source = SolidusNexi::PaymentSource.create!(payment_method:, currency: "SEK", provider_payment_id:)
    payment = create(:payment, order:, payment_method:, source:, amount: 100)
    use_provider_fixture("nexi/payments/reserved.json", order:, my_reference: payment.number)

    expect { described_class.new(source:, order_reference: "another-order").call }
      .to raise_error(SolidusNexi::Nexi::ConflictError, /webhook order reference/)
    use_provider_fixture("nexi/payments/reserved.json", order:, my_reference: "another-payment")
    expect { described_class.new(source:).call }
      .to raise_error(SolidusNexi::Nexi::ConflictError, /payment reference/)
    expect(payment.reload).to be_checkout
  end

  %w[Cancelled Expired].each do |state|
    it "restores refundable value when an accepted refund becomes #{state}" do
      source = SolidusNexi::PaymentSource.create!(payment_method:, currency: "SEK", provider_payment_id:)
      payment = create(:payment, order:, payment_method:, source:, amount: 100, state: "completed")
      refund = create(:refund, payment:, amount: 100, transaction_id: "refund-1")
      operation = accepted_refund_operation(payment, refund)
      operation.update!(provider_refund_id: "refund-1")
      use_provider_fixture("nexi/payments/charged.json", order:,
        refunds: [{"refundId" => "refund-1", "state" => state}])

      2.times { described_class.new(source:).call }

      expect(payment.reload.credit_allowed).to eq(BigDecimal("100"))
      expect(operation.reload.status).to eq("rejected")
      expect(Spree::Refund.where(id: refund.id)).to be_empty
    end
  end

  it "keeps a retry pending even when an earlier refund failed" do
    source = SolidusNexi::PaymentSource.create!(payment_method:, currency: "SEK", provider_payment_id:)
    payment = create(:payment, order:, payment_method:, source:, amount: 100, state: "completed")
    old_refund = create(:refund, payment:, amount: 100, transaction_id: "failed-refund")
    old_operation = accepted_refund_operation(payment, old_refund)
    old_operation.update!(provider_refund_id: "failed-refund")
    old_operation.mark_rejected!(SolidusNexi::Nexi::Error.new("failed", provider_code: "refund_failed"))
    old_refund.destroy!
    refund = create(:refund, payment:, amount: 100, transaction_id: "pending-refund")
    operation = accepted_refund_operation(payment, refund)
    operation.update!(provider_refund_id: "pending-refund")
    use_provider_fixture("nexi/payments/charged.json", order:, refunds: [
      {"refundId" => "failed-refund", "state" => "Failed"},
      {"refundId" => "pending-refund", "state" => "Pending"}
    ])

    described_class.new(source:).call

    expect(source.reload).to have_attributes(provider_status: "refund_pending", reconciliation_required: true)
    expect(refund.reload).to be_persisted
  end

  [["payment.refund.failed", false], ["payment.refund.failed", true], [nil, false], [nil, true]].each do |event_name, reverse|
    it "keeps an unknown refund separate from earlier failure (event #{event_name.inspect}, reverse #{reverse})" do
      source = SolidusNexi::PaymentSource.create!(payment_method:, currency: "SEK", provider_payment_id:)
      payment = create(:payment, order:, payment_method:, source:, amount: 100, state: "completed")
      old_refund = create(:refund, payment:, amount: 100, transaction_id: "failed-refund")
      old_operation = accepted_refund_operation(payment, old_refund)
      old_operation.update!(provider_refund_id: "failed-refund")
      old_operation.mark_rejected!(SolidusNexi::Nexi::Error.new("failed", provider_code: "refund_failed"))
      old_refund.destroy!
      refund = create(:refund, payment:, amount: 100, transaction_id: nil)
      operation = accepted_refund_operation(payment, refund)
      operation.update!(status: "unknown", provider_refund_id: nil)
      refunds = [
        {"refundId" => "failed-refund", "state" => "Failed"},
        {"refundId" => "pending-refund", "state" => "Pending"}
      ]
      use_provider_fixture("nexi/payments/charged.json", order:, refunds: reverse ? refunds.reverse : refunds)

      2.times do
        described_class.new(source:, event_name:, event_refund_id: event_name && "failed-refund").call
      end

      expect(operation.reload).to have_attributes(status: "unknown", provider_refund_id: nil, reconciliation_required: true)
      expect(refund.reload).to have_attributes(transaction_id: nil, amount: BigDecimal("100"))
      expect(payment.reload.credit_allowed).to eq(0)
      expect(source.reload.reconciliation_required).to be(true)
      expect(SolidusNexi::Operation.where(payment:, kind: "refund").count).to eq(2)
    end
  end

  it "does not bind or delete an unknown refund from an identifier absent from retrieval" do
    source = SolidusNexi::PaymentSource.create!(payment_method:, currency: "SEK", provider_payment_id:)
    payment = create(:payment, order:, payment_method:, source:, amount: 100, state: "completed")
    refund = create(:refund, payment:, amount: 100, transaction_id: nil)
    operation = accepted_refund_operation(payment, refund)
    operation.update!(status: "unknown", provider_refund_id: nil)
    use_provider_fixture("nexi/payments/charged.json", order:, refunds: [])

    described_class.new(source:, event_name: "payment.refund.failed", event_refund_id: "absent-refund").call

    expect(operation.reload).to have_attributes(status: "unknown", provider_refund_id: nil)
    expect(refund.reload).to be_persisted
    expect(source.reload.reconciliation_required).to be(true)
  end

  it "keeps an unsaved unknown refund attempt bound to its original retry identity" do
    source = SolidusNexi::PaymentSource.create!(payment_method:, currency: "SEK", provider_payment_id:)
    payment = create(:payment, order:, payment_method:, source:, amount: 100, state: "completed")
    operation = SolidusNexi::Operation.create_or_find_intent!(
      payment:, kind: :refund, logical_reference: "refund:attempt:1", amount_minor: 10_000,
      currency: "SEK", request_fingerprint: "f" * 64, idempotency_key: "original-refund-key"
    )
    operation.update!(status: "unknown", reconciliation_required: true)
    use_provider_fixture("nexi/payments/charged.json", order:,
      refunds: [{"refundId" => "unrelated-refund", "state" => "Failed"}])

    described_class.new(source:, event_name: "payment.refund.failed", event_refund_id: "unrelated-refund").call

    expect(operation.reload).to have_attributes(
      status: "unknown", provider_refund_id: nil, idempotency_key: "original-refund-key"
    )
    expect(source.reload.reconciliation_required).to be(true)
  end

  [false, true].each do |present|
    it "requires an existing retrieved object for callback-only refund failure (present #{present})" do
      source = SolidusNexi::PaymentSource.create!(payment_method:, currency: "SEK", provider_payment_id:)
      payment = create(:payment, order:, payment_method:, source:, amount: 100, state: "completed")
      refund = create(:refund, payment:, amount: 100, transaction_id: "bound-refund")
      operation = accepted_refund_operation(payment, refund)
      operation.update!(provider_refund_id: "bound-refund")
      refunds = present ? [{"refundId" => "bound-refund"}] : []
      use_provider_fixture("nexi/payments/charged.json", order:, refunds:)

      described_class.new(source:, event_name: "payment.refund.failed", event_refund_id: "bound-refund").call

      if present
        expect(operation.reload.status).to eq("rejected")
        expect(Spree::Refund.where(id: refund.id)).to be_empty
      else
        expect(operation.reload.status).to eq("accepted")
        expect(refund.reload).to be_persisted
        expect(source.reload.reconciliation_required).to be(true)
      end
    end
  end

  it "recovers an operation from the transaction ID already bound to its own local refund" do
    source = SolidusNexi::PaymentSource.create!(payment_method:, currency: "SEK", provider_payment_id:)
    payment = create(:payment, order:, payment_method:, source:, amount: 100, state: "completed")
    refund = create(:refund, payment:, amount: 100, transaction_id: "bound-refund")
    operation = accepted_refund_operation(payment, refund)
    operation.update!(status: "unknown", provider_refund_id: nil)
    use_provider_fixture("nexi/payments/charged.json", order:,
      refunds: [{"refundId" => "bound-refund", "state" => "Pending"}])

    described_class.new(source:, event_name: "payment.refund.failed", event_refund_id: "unrelated-refund").call

    expect(operation.reload).to have_attributes(status: "accepted", provider_refund_id: "bound-refund")
    expect(refund.reload).to be_persisted
  end

  it "preserves a local refund whose transaction ID conflicts with its operation" do
    source = SolidusNexi::PaymentSource.create!(payment_method:, currency: "SEK", provider_payment_id:)
    payment = create(:payment, order:, payment_method:, source:, amount: 100, state: "completed")
    refund = create(:refund, payment:, amount: 100, transaction_id: "different-refund")
    operation = accepted_refund_operation(payment, refund)
    operation.update!(provider_refund_id: "failed-refund")
    use_provider_fixture("nexi/payments/charged.json", order:,
      refunds: [{"refundId" => "failed-refund", "state" => "Failed"}])

    expect { described_class.new(source:).call }
      .to raise_error(SolidusNexi::Nexi::ConflictError, /local refund/)
    expect(refund.reload.transaction_id).to eq("different-refund")
    expect(operation.reload.status).to eq("accepted")
  end

  it "recovers an operation left dispatched when its worker died" do
    source = SolidusNexi::PaymentSource.create!(payment_method:, currency: "SEK", provider_payment_id:)
    payment = create(:payment, order:, payment_method:, source:, amount: 100, state: "pending")
    operation = SolidusNexi::Operation.create_or_find_intent!(
      payment:, kind: :charge, logical_reference: "capture:#{payment.number}",
      amount_minor: 10_000, currency: "SEK", request_fingerprint: "f" * 64, idempotency_key: "crashed-charge"
    )
    operation.update!(status: "dispatched", dispatched_at: 6.minutes.ago, updated_at: 6.minutes.ago)
    use_provider_fixture("nexi/payments/charged.json", order:)

    described_class.new(source:).call

    expect(operation.reload).to have_attributes(status: "reconciled", reconciliation_required: false)
    expect(payment.reload).to be_completed
  end

  it "does not overwrite newer financial amounts with a stale retrieval" do
    source = SolidusNexi::PaymentSource.create!(payment_method:, currency: "SEK", provider_payment_id:)
    payment = create(:payment, order:, payment_method:, source:, amount: 100, state: "completed")
    # Another worker updates the database after this worker loaded its source.
    source.class.find(source.id).update!(charged_amount_minor: 10_000, provider_status: "charged")
    use_provider_fixture("nexi/payments/reserved.json", order:)

    expect { described_class.new(source:).call }
      .to raise_error(SolidusNexi::Nexi::ProviderUnavailableError, /older financial snapshot/)
    expect(source.reload).to have_attributes(charged_amount_minor: 10_000, provider_status: "charged")
    expect(payment.reload).to be_completed
  end

  it "does not erase a confirmed reservation with an older zero-total snapshot" do
    source = SolidusNexi::PaymentSource.create!(
      payment_method:, currency: "SEK", provider_payment_id:, reserved_amount_minor: 10_000
    )
    create(:payment, order:, payment_method:, source:, amount: 100, state: "failed")
    use_provider_fixture("nexi/payments/reserved.json", order:, summary: {})

    expect { described_class.new(source:).call }
      .to raise_error(SolidusNexi::Nexi::ProviderUnavailableError, /older financial snapshot/)
    expect(source.reload).to have_attributes(reserved_amount_minor: 10_000, last_reconciled_at: nil)
  end

  %w[charged cancelled].each do |kind|
    it "allows a reservation to become a retrieved full #{kind} amount" do
      source = SolidusNexi::PaymentSource.create!(
        payment_method:, currency: "SEK", provider_payment_id:, reserved_amount_minor: 10_000
      )
      payment = create(:payment, order:, payment_method:, source:, amount: 100, state: "pending")
      use_provider_fixture("nexi/payments/reserved.json", order:, summary: {"#{kind}Amount" => 10_000})

      described_class.new(source:).call

      expect(source.reload.reserved_amount_minor).to eq(0)
      expected_state = (kind == "charged") ? "completed" : "void"
      expect(payment.reload.state).to eq(expected_state)
    end
  end

  private

  def checkout_context_for(payment)
    SolidusNexi::CheckoutContext.fingerprint(
      order: payment.order,
      amount: payment.amount,
      currency: payment.currency
    )
  end

  def use_provider_fixture(path, **attributes)
    body = JSON.parse(Rails.root.join("..", "fixtures", path).read)
    provider_payment = body.fetch("payment")
    apply_provider_attributes(provider_payment, attributes)
    result = SolidusNexi::Nexi::Result.new(body:, http_status: 200, provider_request_id: "retrieve-1")
    client = Object.new
    client.define_singleton_method(:retrieve_payment) { |**| result }
    SolidusNexi.configuration.client_factory = ->(_payment_method) { client }
  end

  def accepted_refund_operation(payment, refund)
    SolidusNexi::Operation.create_or_find_intent!(
      payment:,
      kind: :refund,
      logical_reference: "refund:#{refund.id}",
      amount_minor: 10_000,
      currency: "SEK",
      request_fingerprint: "f" * 64,
      idempotency_key: "stable-refund-key-#{refund.id}"
    ).tap do |operation|
      operation.update!(
        status: "accepted",
        provider_payment_id: provider_payment_id,
        provider_charge_id: "050491ace345418d8ca70605a0c9df96",
        provider_refund_id: "60e208b88b94403bb9ced1cca661db99",
        reconciliation_required: true
      )
    end
  end

  def apply_provider_attributes(provider_payment, attributes)
    provider_payment["paymentId"] = attributes[:payment_id] if attributes[:payment_id]
    provider_payment["myReference"] = attributes[:my_reference]
    provider_payment["summary"] = attributes[:summary] if attributes.key?(:summary)
    provider_payment["refunds"] = attributes[:refunds] if attributes.key?(:refunds)

    order_details = provider_payment.fetch("orderDetails")
    order_details["reference"] = attributes[:order_reference] || attributes[:order]&.number
    order_details["amount"] = attributes[:amount_minor] if attributes[:amount_minor]
  end
end
