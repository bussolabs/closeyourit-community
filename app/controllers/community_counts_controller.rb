# frozen_string_literal: true

class CommunityCountsController < ActionController::API
  wrap_parameters false
  rate_limit to: 60, within: 1.minute

  def create
    return head :not_found if App::SelfHosted.enabled?
    return head :bad_request unless request.media_type == "application/json" && request.content_length.between?(1, 256)
    return head :bad_request if request.query_string.present?

    data = request.request_parameters
    return head :bad_request unless data.keys.sort == %w[installation version]
    return head :bad_request unless CommunityCount::INSTALLATION === data["installation"] && CommunityCount::VERSION === data["version"]

    CommunityCount.upsert({ fingerprint: Digest::SHA256.hexdigest(data["installation"]),
                            version: data["version"], last_seen_at: Time.current }, unique_by: :fingerprint)
    head :no_content
  end
end
