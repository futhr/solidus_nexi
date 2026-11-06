# frozen_string_literal: true

RSpec.describe SolidusNexi::Nexi::StateMapper do
  subject(:mapper) { described_class.new }

  it "maps a full reservation to pending" do
    result = mapper.map(summary: {"reservedAmount" => 10_000}, expected_amount_minor: 10_000)
    expect(result).to have_attributes(target_state: "pending", reconciliation_required: false)
  end

  it "maps a full charge to completed" do
    result = mapper.map(summary: {"chargedAmount" => 10_000}, expected_amount_minor: 10_000)
    expect(result.target_state).to eq("completed")
  end

  it "distinguishes pending, completed, failed, and partial refunds" do
    pending = mapper.map(
      summary: {"chargedAmount" => 10_000},
      expected_amount_minor: 10_000,
      event_name: "payment.refund.initiated.v2"
    )
    completed = mapper.map(
      summary: {"chargedAmount" => 10_000, "refundedAmount" => 10_000},
      expected_amount_minor: 10_000,
      event_name: "payment.refund.completed"
    )
    failed = mapper.map(
      summary: {"chargedAmount" => 10_000},
      expected_amount_minor: 10_000,
      event_name: "payment.refund.failed"
    )
    partial = mapper.map(
      summary: {"chargedAmount" => 10_000, "refundedAmount" => 5_000},
      expected_amount_minor: 10_000
    )

    expect(pending).to have_attributes(target_state: "completed", reconciliation_required: true,
      reason: "refund_pending")
    expect(completed).to have_attributes(target_state: "completed", reconciliation_required: false,
      reason: "refunded")
    expect(failed).to have_attributes(target_state: "completed", reconciliation_required: false,
      reason: "refund_failed")
    expect(partial).to have_attributes(target_state: nil, reconciliation_required: true,
      reason: "unexpected_partial_refund")
  end

  it "does not pretend a partial charge is supported" do
    result = mapper.map(summary: {"chargedAmount" => 5_000}, expected_amount_minor: 10_000)
    expect(result).to have_attributes(target_state: nil, reconciliation_required: true,
      reason: "unexpected_partial_charge")
  end

  it "maps full and partial cancellation without inventing financial state" do
    full = mapper.map(summary: {"cancelledAmount" => 10_000}, expected_amount_minor: 10_000)
    partial = mapper.map(summary: {"cancelledAmount" => 5_000}, expected_amount_minor: 10_000)

    expect(full).to have_attributes(target_state: "void", reconciliation_required: false)
    expect(partial).to have_attributes(
      target_state: nil,
      reconciliation_required: true,
      reason: "unexpected_partial_cancel"
    )
  end

  it "requires reconciliation for a partial reservation or non-final provider state" do
    partial = mapper.map(summary: {"reservedAmount" => 5_000}, expected_amount_minor: 10_000)
    empty = mapper.map(summary: {}, expected_amount_minor: 10_000)

    expect(partial.reason).to eq("unexpected_partial_reservation")
    expect(empty.reason).to eq("provider_state_not_final")
  end

  SolidusNexi::Nexi::StateMapper::FAILURE_EVENTS.each do |event_name|
    it "keeps #{event_name} nonterminal without retrieved financial evidence" do
      [{}, {"reservedAmount" => 0}, {reservedAmount: 0}].each do |summary|
        result = mapper.map(summary:, expected_amount_minor: 10_000, event_name:)

        expect(result).to have_attributes(
          target_state: nil, reconciliation_required: true, reason: "provider_failure_unconfirmed"
        )
      end
    end
  end

  it "rejects impossible, negative, and malformed summaries" do
    expect do
      mapper.map(summary: {"chargedAmount" => -1}, expected_amount_minor: 10_000)
    end.to raise_error(SolidusNexi::Nexi::MalformedResponseError, /negative/)

    expect do
      mapper.map(summary: {"reservedAmount" => 10_001}, expected_amount_minor: 10_000)
    end.to raise_error(SolidusNexi::Nexi::MalformedResponseError, /exceeds/)

    expect do
      mapper.map(summary: {"chargedAmount" => 100, "refundedAmount" => 101}, expected_amount_minor: 10_000)
    end.to raise_error(SolidusNexi::Nexi::MalformedResponseError, /refunded/)

    expect do
      mapper.map(summary: {"chargedAmount" => "invalid"}, expected_amount_minor: 10_000)
    end.to raise_error(SolidusNexi::Nexi::MalformedResponseError, /chargedAmount/)
  end

  [10_000.9, "10000", nil, true].each do |value|
    it "rejects a non-integer summary amount #{value.inspect}" do
      expect do
        mapper.map(summary: {"chargedAmount" => value}, expected_amount_minor: 10_000)
      end.to raise_error(SolidusNexi::Nexi::MalformedResponseError, /chargedAmount/)
    end
  end

  it "prevents late events from regressing terminal Solidus state" do
    expect(mapper.transition_allowed?("completed", "pending")).to be(false)
    expect(mapper.transition_allowed?("void", "completed")).to be(false)
  end

  it "allows only the declared forward Solidus transitions" do
    expect(mapper.transition_allowed?("checkout", "pending")).to be(true)
    expect(mapper.transition_allowed?("pending", "completed")).to be(true)
    expect(mapper.transition_allowed?("pending", "checkout")).to be(false)
    expect(mapper.transition_allowed?("unknown", "completed")).to be(false)
  end
end
