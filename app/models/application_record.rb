class ApplicationRecord < ActiveRecord::Base
  primary_abstract_class

  # Retry only fully rolled-back work. The optional delivery runs under the same lock,
  # but once it starts no failure may replay external effects. CYRA-1282
  def self.recoverable_transaction(deliver: nil)
    with_connection do |connection|
      outer_transaction = connection.open_transactions.positive?
      retried = false
      begin
        prepared = false
        connection.transaction do
          value = yield
          prepared = true
          deliver.call(value) if deliver
          value
        end
      rescue ActiveRecord::PreparedStatementCacheExpired => error
        raise if outer_transaction || connection.open_transactions.positive? || retried || prepared
        raise unless error.cause.is_a?(PG::FeatureNotSupported) &&
          error.cause.message.include?("cached plan must not change result type")

        retried = true
        # Rails clears stale statements after rolling back the outermost transaction.
        retry
      end
    end
  end
end
