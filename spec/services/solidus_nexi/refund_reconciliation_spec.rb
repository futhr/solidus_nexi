# frozen_string_literal: true

RSpec.describe SolidusNexi::RefundReconciliation do
  it "keeps a lost reply unresolved across worker restarts until its own ID is recovered" do
    refunds = double("refunds")
    payment = double("payment", refunds:)
    operation = double("operation", status: "unknown", provider_refund_id: nil,
      logical_reference: "refund:attempt:1", amount_minor: 700)
    snapshot = double("snapshot", payment_id: "payment-1", charge_id: "charge-1",
      completed_refund_id: "earlier", refund_id_with_state: nil)
    scope = double("refund scope")
    allow(SolidusNexi::Operation).to receive(:where).with(payment:, kind: "refund").and_return(scope)
    allow(scope).to receive(:where).and_return(scope)
    allow(scope).to receive(:order).with(:created_at).and_return([operation])
    allow(snapshot).to receive(:refund_state_for).with("earlier").and_return("completed")
    # Two independent readers see the same total and an unrelated completion.
    2.times do
      outcome = described_class.new(payment:, snapshot:, amounts: {refunded: 700}, event_refund_id: "earlier").call
      expect(outcome.status).to eq(:unknown)
      expect(outcome.provider_refund_id).to be_nil
    end

    allow(operation).to receive(:provider_refund_id).and_return("own")
    allow(snapshot).to receive(:refund_state_for).with("own").and_return("completed")
    allow(refunds).to receive(:find_by).with(transaction_id: "own").and_return(nil)
    expect(operation).to receive(:update!).with(
      provider_payment_id: "payment-1", provider_charge_id: "charge-1", provider_refund_id: "own"
    ).once
    expect(operation).to receive(:mark_reconciled!).once
    result = described_class.new(payment:, snapshot:, amounts: {refunded: 700}).call
    expect(result.status).to eq(:completed)
    expect(result.provider_refund_id).to eq("own")
  end
end
