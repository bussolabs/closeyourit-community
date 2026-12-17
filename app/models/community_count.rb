# frozen_string_literal: true

class CommunityCount < ApplicationRecord
  VERSION = /\Av\d{1,6}\.\d{1,6}\.\d{1,6}(?:-beta\.\d{1,6})?\z/
  INSTALLATION = /\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/

  def self.active_versions
    where(last_seen_at: 7.days.ago..Time.current).group(:version).count
  end
end
