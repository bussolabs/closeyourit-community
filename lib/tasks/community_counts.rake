# frozen_string_literal: true

namespace :community do
  desc "Count community installations active during the last seven days by latest version"
  task counts: :environment do
    puts JSON.generate(CommunityCount.active_versions.sort.to_h)
  end
end
