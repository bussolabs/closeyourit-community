# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Error email concurrency", :real_concurrency do
  self.use_transactional_tests = false

  it "shares ten slots across independent workers and counts repeated errors only once" do
    organization = create(:organization)
    project = create(:project, organization: organization)
    account = create(:account)
    rule = create(:alerting_rule, organization: organization)
    groups = create_list(:error_group, 12, project: project)
    ready, proceed = Queue.new, Queue.new
    threads = 2.times.map do |worker|
      Thread.new do
        ApplicationRecord.connection_pool.with_connection do
          ready << true
          proceed.pop
          groups.each do |group|
            Alerting::Deliver.email(
              rule: Alerting::Rule.find(rule.id), account: account, subject: group, event_type: "error_new",
              content: Alerting::Content.new(title: "Error", body: nil, url: "/", project: project),
              dedup_key: "#{worker}:#{group.id}", limit_new_errors: true
            )
          end
        end
      end
    end
    Timeout.timeout(10) { 2.times { ready.pop } }
    2.times { proceed << true }
    threads.each(&:value)
    window = Alerting::ErrorEmailWindow.where(rule: rule).sole
    expect(window.immediate_count).to eq(10)
    expect(window.entries.count).to eq(12)
    expect(window.entries.where(immediate: false).count).to eq(2)
    expect(rule.notifications.status_pending.count).to eq(10)
  ensure
    2.times { proceed << true } if proceed
    threads&.each(&:join)
    organization&.destroy!
    account&.destroy!
  end
end
