# frozen_string_literal: true

module StalePreparedPlan
  def stale_prepared_plan(message = "cached plan must not change result type")
    ActiveRecord::PreparedStatementCacheExpired.new(message).tap do |error|
      allow(error).to receive(:cause).and_return(PG::FeatureNotSupported.new(message))
    end
  end
end
