# frozen_string_literal: true

require "rails_helper"

# Cluster alerts (CYAG-22): organization branch for the cluster and its machines, project branch
# for a workload whose namespace is linked to a project.
RSpec.describe Alerting::Evaluate do
  let(:organization) { create(:organization) }
  let(:owner) { create(:account) }
  let(:cluster) { create(:cluster, organization:) }

  before { create(:membership, account: owner, organization:, role: :owner) }

  it "delivers cluster_down at organization level, linking the cluster" do
    create(:alerting_rule, organization:, event_type: :cluster_down, name: "Silent")

    result = described_class.call(event_type: "cluster_down", subject_type: "Clusters::Cluster", subject_id: cluster.id,
                                  project_id: nil, organization_id: organization.id)

    expect(result.value).to be > 0
    notification = Alerting::Notification.find_by(account: owner, event_type: "cluster_down")
    expect(notification.subject).to eq(cluster)
    expect(notification.project).to be_nil
    expect(notification.url).to eq("/member/monitoring/clusters/#{cluster.id}")
  end

  it "delivers a workload alert of a linked namespace as a project alert" do
    project = create(:project, organization:)
    namespace = create(:cluster_namespace, cluster:, project:)
    workload = create(:cluster_workload, cluster:, namespace:, desired: 3, ready: 1)
    create(:alerting_rule, organization:, event_type: :cluster_workload_degraded, name: "Half")

    result = described_class.call(event_type: "cluster_workload_degraded", subject_type: "Clusters::Workload",
                                  subject_id: workload.id, project_id: project.id, organization_id: organization.id)

    expect(result.value).to be > 0
    notification = Alerting::Notification.find_by(account: owner, event_type: "cluster_workload_degraded")
    expect(notification.subject).to eq(workload)
    expect(notification.title).to include(workload.name)
  end

  # CYRA-1208 — same rule as the machines: a second silence inside the throttle window is a new
  # episode and alerts again; the same episode processed twice stays one alert.
  describe "episodes inside the same window" do
    let(:at) { Time.zone.at(1_700_000_000) }

    before { create(:alerting_rule, organization:, event_type: :cluster_down, name: "Silent", throttle_seconds: 300) }

    def evaluate_down(episode_ms, at: self.at)
      described_class.call(event_type: "cluster_down", subject_type: "Clusters::Cluster", subject_id: cluster.id,
                           project_id: nil, organization_id: organization.id, at:, episode_ms:)
    end

    def in_app_count
      Alerting::Notification.where(account: owner, event_type: "cluster_down", via: :in_app).count
    end

    it "alerts again when the cluster goes silent a second time" do
      evaluate_down(Alerting::EvaluateJob.episode_ms(at - 2.minutes))
      evaluate_down(Alerting::EvaluateJob.episode_ms(at), at: at + 1.second)

      expect(in_app_count).to eq(2)
    end

    it "alerts once when the same silence is processed twice" do
      episode = Alerting::EvaluateJob.episode_ms(at)
      evaluate_down(episode)
      evaluate_down(episode, at: at + 1.second)

      expect(in_app_count).to eq(1)
    end

    # The processing time never enters the key of an episode: 1_700_000_100 is a multiple of 300.
    it "alerts once when the same silence is processed across a window boundary" do
      episode = Alerting::EvaluateJob.episode_ms(at)
      evaluate_down(episode, at: Time.zone.at(1_700_000_099))
      evaluate_down(episode, at: Time.zone.at(1_700_000_100))

      expect(in_app_count).to eq(1)
    end
  end
end
