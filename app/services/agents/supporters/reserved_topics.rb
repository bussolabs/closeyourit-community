# frozen_string_literal: true

module Agents
  module Supporters
    # CYAU-235 — the topics the supporter never decides alone: the built-in ones, plus those the organization
    # and the project add. Lists only add up, and a project removes nothing. Matching is by whole word, or by
    # path prefix for an entry with a slash. CYRA-1326 — built in are money, secrets and deleting data; access
    # code, secrets and CI files stay with a person through RiskScore::SENSITIVE_PATHS, not through this list.
    class ReservedTopics
      Entry = Data.define(:value, :source, :topic) do
        def path? = value.include?("/")
      end

      BUILT_IN = {
        "money" => %w[price prices pricing prezzo prezzi payment payments pagamento pagamenti vat iva invoice invoices
                      fattura fatture billing refund refunds rimborso rimborsi discount sconto],
        "security" => %w[password passwords secret secrets segreto segreti credential credentials credenziali token tokens
                         permission permissions permessi authentication autenticazione authorization],
        "data_deletion" => [ "delete data", "cancellare dati", "cancella i dati", "purge", "truncate", "drop table" ]
      }.freeze
      # CYRA-1333 — the files of secrets and money: a plan that touches them is reserved, whatever words it uses.
      # Listed one by one in the shape of RiskScore::SENSITIVE_PATHS, whose credentials entry they reuse; a file
      # outside the list is not reserved by its name alone (a ticket subscription is not a paid one).
      BUILT_IN_PATHS = {
        "security" => [
          *RiskScore::SECRET_PATHS, %r{\Aconfig/master\.key\z}, %r{(\A|/)\.env(\.|\z)},
          %r{\Aapp/(models|services|controllers|jobs|policies)/secrets(/|\.rb\z)}, %r{\Aapp/helpers/secrets_helper\.rb\z},
          %r{\Aapp/models/agents/[a-z_]*credential\.rb\z}, %r{\Aapp/models/integrations/credential\.rb\z},
          %r{\Aapp/models/connections/account_secret_access\.rb\z}
        ],
        "money" => [
          %r{(\A|/)(payments|pagamenti|billing|pricing|prices|invoices|fatture|subscriptions|abbonamenti)/},
          %r{(\A|/)(payment|billing|pricing|price|invoice)s?(_[a-z_]+)?(\.[a-z]+)+\z}
        ]
      }.freeze

      def initialize(organization:, project: nil)
        @organization = organization
        @project = project
      end

      def entries
        @entries ||= (built_in + listed(organization_topics, :organization) + listed(project&.supporter_reserved_topic_list, :project))
          .uniq(&:value)
      end

      # The entries the text or the touched paths hit; empty when none. A built-in file comes back named after it.
      def match(text:, paths: [])
        clean_paths = paths.map { |path| path.to_s.downcase.delete_prefix("./").delete_prefix("/") }
        entries.select do |entry|
          entry.path? ? clean_paths.any? { |path| path.start_with?(entry.value) } : word?(text.to_s, entry.value)
        end + built_in_paths(clean_paths)
      end

      private

      attr_reader :organization, :project

      def built_in = BUILT_IN.flat_map { |topic, words| words.map { |word| Entry.new(value: word, source: :built_in, topic: topic) } }

      def built_in_paths(paths)
        BUILT_IN_PATHS.flat_map do |topic, patterns|
          paths.select { |path| RiskScore.sensitive?(path, patterns) }.map { |path| Entry.new(value: path, source: :built_in, topic: topic) }
        end.uniq(&:value)
      end

      def listed(values, source) = Array(values).map { |value| Entry.new(value: value, source: source, topic: nil) }

      def organization_topics = AutomatorSetting.find_by(organization: organization)&.supporter_reserved_topic_list

      def word?(text, value) = text.match?(/(?<![[:alnum:]])#{Regexp.escape(value)}(?![[:alnum:]])/i)
    end
  end
end
