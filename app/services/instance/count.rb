# frozen_string_literal: true

module Instance
  class Count
    def self.call
      return unless App::SelfHosted.enabled? && ENV.fetch("CLOSEYOURIT_COMMUNITY_COUNT", "true") == "true"
      return unless CommunityCount::VERSION.match?(App::Version.tag)

      settings = Settings::Global.instance
      # Reserve before network I/O, so a second worker never sends the same day's message.
      today = Time.current.utc.to_date
      installation = settings.with_lock do
        next if settings.community_count_day && settings.community_count_day >= today

        settings.update!(community_count_day: today, community_count_id: settings.community_count_id || SecureRandom.uuid)
        settings.community_count_id
      end
      yield({ installation:, version: App::Version.tag }) if installation
    end
  end
end
