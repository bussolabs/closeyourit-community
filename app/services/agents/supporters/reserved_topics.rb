# frozen_string_literal: true

module Agents
  module Supporters
    # CYAU-235 — the topics the supporter never decides alone: the built-in ones, plus those the organization
    # and the project add. Lists only add up, and a project removes nothing. Matching is by whole word, or by
    # path prefix for an entry with a slash.
    #
    # CYRA-1221 — two lists. The first (PERSON) always goes to a person: money, personal data, deleting data,
    # access and secrets. The second (GUARDED) may be approved by the supporter, with dedicated tests and a longer
    # staging soak: a data change that only adds, release and CI files. The organization and the project add to
    # both; an entry on both lists counts as the first. What decides is what the plan does, not a word it contains:
    # ambiguous words (AMBIGUOUS_WORDS) are not here, access is read from its files and from explicit words, a deletion
    # from phrases like "drop the column". A data change that says neither what it adds nor what it removes
    # counts as the first list.
    class ReservedTopics
      PERSON = "person"
      GUARDED = "guarded"

      Entry = Data.define(:value, :source, :topic, :tier) do
        def path? = value.include?("/")
        def person? = tier == PERSON
      end

      # The entries a plan hit, by list. The tier is the strictest one hit.
      Tiers = Data.define(:person, :guarded) do
        def tier = (PERSON if person.any?) || (GUARDED if guarded.any?)
        def values = (person + guarded).map(&:value).uniq
      end

      BUILT_IN = {
        "money" => %w[price prices pricing prezzo prezzi payment payments pagamento pagamenti vat iva invoice invoices
                      fattura fatture billing refund refunds rimborso rimborsi discount sconto],
        "personal_data" => [ "personal data", "dati personali", "gdpr", "pii", "codice fiscale" ],
        "security" => %w[password passwords secret secrets segreto segreti credential credentials credenziali
                         authentication autenticazione oauth] +
                      [ "api key", "api keys", "chiave api", "chiavi api", "access token", "access tokens",
                        "private key", "chiave privata" ],
        "data_deletion" => [ "delete data", "cancellare dati", "cancellare i dati", "cancella i dati", "purge", "truncate",
                             "drop table", "drop column", "remove column", "drop_table", "remove_column",
                             "remove_reference", "delete_all", "destroy_all" ]
      }.freeze
      # Words a plan often names without changing the topic: reported by #mentions, never a stop (CYRA-1445).
      AMBIGUOUS_WORDS = %w[token tokens permission permissions permessi authorization autorizzazione].freeze
      # CYRA-1455 — the topics whose words stop nothing once the supporter declared what really changes. The words of
      # a deletion are not here: they always count.
      DECLARED_TOPICS = %w[money personal_data security].freeze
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

      # «toglie la colonna», «drop the old table», «cancellare i dati»: a verb that removes, then what it removes.
      DELETION = /(?<![[:alnum:]])(?:remove[sd]?|removing|drop(?:s|ped|ping)?|delete[sd]?|deleting|wipe[sd]?|
                  togli\p{L}*|tolt\p{L}*|rimuov\p{L}*|elimin\p{L}*|cancell\p{L}*|svuot\p{L}*)\s+
                  (?:(?:the|a|an|all|old|la|il|lo|le|gli|i|una|un|uno|tutti|tutte|vecch?i\p{L}*)\s+|l')*
                  (?:columns?|tables?|data|records?|rows?|colonn\p{L}*|tabell\p{L}*|dati|righe|record)
                  (?![[:alnum:]])/ix
      # A data change that says it only adds: a new column, table, index or field.
      ADDITION = /(?<![[:alnum:]])(?:add_column|add_index|add_reference|add_timestamps|create_table|create_join_table|
                  add_check_constraint)(?![[:alnum:]])|
                  (?<![[:alnum:]])(?:add|adds|adding|aggiung\p{L}*|crea|creare|create|creates|new|nuov\p{L}*)\s+
                  (?:(?:a|an|the|new|una|un|uno|la|il|lo|le|i|gli|nuov\p{L}*)\s+)*
                  (?:columns?|tables?|index(?:es)?|indices|fields?|colonn\p{L}*|tabell\p{L}*|indic\p{L}*|camp\p{L}*)
                  (?![[:alnum:]])/ix
      # A migration's own name says what it does: 20261104000000_add_rank.rb, 20261104000000_drop_orders.rb.
      ADDING_MIGRATION = /\A\d+_(?:add|create)_/
      REMOVING_MIGRATION = /\A\d+_(?:remove|drop|delete|destroy|purge|truncate)_/

      # CYRA-1455 — the reserved topics a supporter declares its work really changes, as entries. Nil when it declared
      # nothing readable: the words decide then, as before.
      def self.declared(value)
        return unless value.is_a?(Array)

        known = value & BUILT_IN.keys
        return if known.empty? && value.any?

        known.map { |topic| Entry.new(value: topic, source: :supporter, topic:, tier: PERSON) }
      end

      def initialize(organization:, project: nil)
        @organization = organization
        @project = project
      end

      def entries
        @entries ||= (built_in + listed_for_person +
                      listed(setting&.supporter_guarded_topic_list, :organization, GUARDED) +
                      listed(project&.supporter_guarded_topic_list, :project, GUARDED)).uniq(&:value)
      end

      # The first-list entries the text or the touched paths hit; empty when none. A second-list entry never
      # holds a ticket or a stop for a person: only #classify reads it. `declared`: see .declared.
      def match(text:, paths: [], declared: nil)
        worded = without_declared_words(hits(text, clean(paths)), declared)
        (worded.select(&:person?) + built_in_paths(clean(paths)) + Array(declared)).uniq(&:value)
      end

      # CYRA-1454 — only the first-list entries the organization or the project wrote, also when a built-in word is the same.
      def match_listed(text:)
        listed_for_person.uniq(&:value).select { |entry| !entry.path? && word?(text.to_s, entry.value) }
      end

      # CYRA-1221 — what a plan touches, by list: the listed words and paths, the access, CI and release files,
      # a deletion said in words or in a migration's name, and a data change that only adds.
      def mentions(text)
        (hits(text, []).select { |entry| entry.source == :built_in }.map(&:value) +
          AMBIGUOUS_WORDS.select { |word| word?(text, word) }).uniq
      end

      def classify(text:, paths: [], actions: text, declarations: nil)
        clean_paths = clean(paths)
        # A ticket can mention billing or deletion without changing it. Keep custom rules on the full text.
        listed = hits(text, clean_paths).reject { |entry| entry.source == :built_in }
        found = listed + without_declared_words(hits(actions, clean_paths), declarations) + built_in_paths(clean_paths) +
                path_hits(clean_paths) + deletion_hits(actions) + data_hits(actions, clean_paths) + Array(declarations)
        person = found.select(&:person?).uniq(&:value)
        guarded = found.reject(&:person?).uniq(&:value).reject { |entry| person.any? { |hit| hit.value == entry.value } }
        Tiers.new(person:, guarded:)
      end

      private

      attr_reader :organization, :project

      def hits(text, paths)
        entries.select do |entry|
          entry.path? ? paths.any? { |path| path.downcase.start_with?(entry.value) } : word?(text.to_s, entry.value)
        end
      end

      def without_declared_words(found, declared)
        return found if declared.nil?

        # A word the organization or the project listed still counts, also when a built-in word is the same.
        kept = listed_for_person.map(&:value)
        found.reject do |entry|
          entry.source == :built_in && DECLARED_TOPICS.include?(entry.topic) && kept.exclude?(entry.value)
        end
      end

      def path_hits(paths)
        paths.filter_map do |path|
          if RiskScore.sensitive?(path, RiskScore::ACCESS_PATHS)
            built(path, "security", PERSON)
          elsif RiskScore.sensitive?(path, RiskScore::CI_PATHS)
            built(path, "ci", GUARDED)
          elsif RiskScore.sensitive?(path, RiskScore::RELEASE_PATHS)
            built(path, "release", GUARDED)
          end
        end
      end

      def deletion_hits(text) = text.to_s.scan(DELETION).map { |phrase| built(phrase.squish.downcase, "data_deletion", PERSON) }

      # Database paths: a migration named for a removal is the first list; an addition said in the text or in a
      # migration's name is the second; anything else is the first, because nothing said it only adds.
      def data_hits(text, paths)
        data = paths.select { |path| RiskScore.sensitive?(path, RiskScore::DATA_PATHS) }
        # The schema file alone is read, not changed: only a migration changes it (CYRA-1446).
        return [] if (data - [ "db/schema.rb" ]).empty?

        removing = data.select { |path| File.basename(path).match?(REMOVING_MIGRATION) }
        return removing.map { |path| built(path, "data_deletion", PERSON) } if removing.any?

        migrations = data.reject { |path| path == "db/schema.rb" }
        named = migrations.any? && migrations.all? { |path| File.basename(path).match?(ADDING_MIGRATION) }
        adding = named || (migrations.size <= 1 && text.to_s.match?(ADDITION))
        data.map { |path| adding ? built(path, "data_addition", GUARDED) : built(path, "data_unclear", PERSON) }
      end

      def built(value, topic, tier) = Entry.new(value:, source: :built_in, topic:, tier:)

      def built_in
        BUILT_IN.flat_map { |topic, words| words.map { |word| built(word, topic, PERSON) } }
      end

      def listed_for_person
        listed(setting&.supporter_reserved_topic_list, :organization, PERSON) +
          listed(project&.supporter_reserved_topic_list, :project, PERSON)
      end

      def listed(values, source, tier) = Array(values).map { |value| Entry.new(value:, source:, topic: nil, tier:) }

      def built_in_paths(paths)
        BUILT_IN_PATHS.flat_map do |topic, patterns|
          paths.select { |path| RiskScore.sensitive?(path, patterns) }.map { |path| built(path, topic, PERSON) }
        end.uniq(&:value)
      end

      def setting = defined?(@setting) ? @setting : (@setting = AutomatorSetting.find_by(organization: organization))

      def clean(paths) = Array(paths).map { |path| path.to_s.downcase.delete_prefix("./").delete_prefix("/") }

      def word?(text, value) = text.match?(/(?<![[:alnum:]])#{Regexp.escape(value)}(?![[:alnum:]])/i)
    end
  end
end
