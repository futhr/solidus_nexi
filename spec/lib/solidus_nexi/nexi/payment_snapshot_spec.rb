# frozen_string_literal: true

RSpec.describe SolidusNexi::Nexi::PaymentSnapshot do
  it "extracts authoritative amounts and operation identifiers" do
    body = JSON.parse(fixture("nexi/payments/refunded.json"))
    snapshot = described_class.new(body, expected_payment_id: "06afca06db214766b3a230c991e14a5d")

    expect(snapshot.amounts).to eq(reserved: 10_000, charged: 10_000, refunded: 10_000, cancelled: 0)
    expect(snapshot.charge_id).to eq("050491ace345418d8ca70605a0c9df96")
    expect(snapshot.completed_refund_id).to eq("60e208b88b94403bb9ced1cca661db99")
    expect(snapshot.refund_state_for("60e208b88b94403bb9ced1cca661db99")).to eq("completed")
    expect(snapshot.refund_id_with_state(:completed)).to eq("60e208b88b94403bb9ced1cca661db99")
  end

  it "extracts an exact asynchronous refund state" do
    body = JSON.parse(fixture("nexi/payments/refund_failed.json"))
    snapshot = described_class.new(body)

    expect(snapshot.refund_state_for("60e208b88b94403bb9ced1cca661db99")).to eq("failed")
    expect(snapshot.refund_state_for("another-refund")).to be_nil
    expect(snapshot.refund_id_with_state("failed")).to eq("60e208b88b94403bb9ced1cca661db99")
  end

  it "distinguishes an omitted refund state from an absent refund object" do
    body = JSON.parse(fixture("nexi/payments/charged.json"))
    body.fetch("payment")["refunds"] = [{"refundId" => "present-refund"}]
    snapshot = described_class.new(body)

    expect(snapshot.refund_present?("present-refund")).to be(true)
    expect(snapshot.refund_state_for("present-refund")).to be_nil
    expect(snapshot.refund_present?("absent-refund")).to be(false)
    expect(snapshot.refund_present?("invalid/refund")).to be(false)
  end

  it "rejects a response for a different payment" do
    body = JSON.parse(fixture("nexi/payments/charged.json"))

    expect { described_class.new(body, expected_payment_id: "different") }
      .to raise_error(SolidusNexi::Nexi::MalformedResponseError, /different payment/)
  end

  it "extracts the merchant reference used for unambiguous recovery" do
    body = JSON.parse(fixture("nexi/payments/reserved.json"))
    body.fetch("payment")["myReference"] = "P123456789"

    expect(described_class.new(body).my_reference).to eq("P123456789")
  end

  it "rejects unbounded merchant and order references" do
    body = JSON.parse(fixture("nexi/payments/reserved.json"))
    body.fetch("payment")["myReference"] = "x" * 129

    expect { described_class.new(body) }
      .to raise_error(SolidusNexi::Nexi::MalformedResponseError, /myReference/)
  end

  [10_000.9, "10000", nil, true, 2_147_483_648].each do |value|
    it "rejects an invalid order amount #{value.inspect}" do
      body = JSON.parse(fixture("nexi/payments/reserved.json"))
      body.fetch("payment").fetch("orderDetails")["amount"] = value

      expect { described_class.new(body) }.to raise_error(SolidusNexi::Nexi::MalformedResponseError)
    end

    it "rejects an invalid summary amount #{value.inspect}" do
      body = JSON.parse(fixture("nexi/payments/reserved.json"))
      body.fetch("payment").fetch("summary")["reservedAmount"] = value

      expect { described_class.new(body).amounts }.to raise_error(SolidusNexi::Nexi::MalformedResponseError)
    end
  end

  %w[charges refunds].each do |key|
    it "rejects malformed #{key} instead of treating them as absent" do
      [{}, "invalid", [nil]].each do |value|
        body = JSON.parse(fixture("nexi/payments/charged.json"))
        body.fetch("payment")[key] = value

        expect { described_class.new(body) }.to raise_error(SolidusNexi::Nexi::MalformedResponseError, /#{key}/)
      end
    end
  end

  def fixture(path)
    Rails.root.join("..", "fixtures", path).read
  end
end
