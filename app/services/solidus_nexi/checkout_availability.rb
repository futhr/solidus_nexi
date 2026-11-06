# frozen_string_literal: true

module SolidusNexi
  class CheckoutAvailability
    Result = Data.define(:payment, :error)
    REPLACEMENT_SAFETY_MARGIN = 5.minutes

    def initialize(payments:, amount:, context_fingerprint:)
      @payments = payments
      @amount = amount
      @context_fingerprint = context_fingerprint
    end

    def call
      open_payments = @payments.select { |payment| payment.source.checkout_open? }
      return open_checkout_result(open_payments) if open_payments.any?

      @payments.each do |payment|
        source = payment.source
        next if source.provider_payment_id.blank?

        unless %w[checkout failed invalid].include?(payment.state) && safely_expired?(source)
          return blocked_replacement(payment)
        end

        payment.invalidate! if payment.can_invalidate?
        source.update!(
          hosted_payment_page_url: nil,
          provider_status: "checkout_expired",
          reconciliation_required: false
        )
      end
      Result.new(payment: nil, error: nil)
    end

    private

    def safely_expired?(source)
      source.checkout_expires_at && source.checkout_expires_at < REPLACEMENT_SAFETY_MARGIN.ago &&
        source.last_reconciled_at &&
        source.last_reconciled_at > source.checkout_expires_at + REPLACEMENT_SAFETY_MARGIN &&
        source.reserved_amount_minor.zero? && source.charged_amount_minor.zero? &&
        source.refunded_amount_minor.zero? && source.cancelled_amount_minor.zero?
    end

    def open_checkout_result(open_payments)
      closed_payment = open_payments.find { |payment| payment.failed? || payment.invalid? }
      return blocked_replacement(closed_payment) if closed_payment

      matching = open_payments.select do |payment|
        payment.amount == @amount &&
          payment.source.checkout_context_fingerprint == @context_fingerprint
      end
      return Result.new(payment: matching.first, error: nil) if open_payments.one? && matching.one?

      open_payments.each do |payment|
        payment.source.update!(provider_status: "checkout_context_stale", reconciliation_required: true)
      end
      Result.new(payment: nil, error: :stale_checkout)
    end

    def blocked_replacement(payment)
      payment.source.update!(provider_status: "checkout_replacement_blocked", reconciliation_required: true)
      Result.new(payment: nil, error: :replacement_blocked)
    end
  end
end
