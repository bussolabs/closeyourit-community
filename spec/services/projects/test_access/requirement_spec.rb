# frozen_string_literal: true

require "rails_helper"

# CYRA-1304 — a project with a staging environment is worked by the agents only once its test account is filled in.
# Who stops on it is proven where it stops: spec/services/coworkers/assignments/route_spec.rb.
RSpec.describe Projects::TestAccess::Requirement do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }

  def declare_staging
    create(:environment, organization:, code: "staging", label: "Staging").tap { |environment| project.environments << environment }
  end

  def save_password
    Projects::TestAccess::SavePassword.call(project:, password: "S3cret-pass", actor: create(:account))
  end

  it "leaves alone a project with no staging environment" do
    expect(described_class.missing?(project)).to be(false)
  end

  it "asks a project with staging for its test account" do
    declare_staging

    expect(described_class.missing?(project)).to be(true)
  end

  it "still asks while one of the three pieces is missing" do
    declare_staging
    project.update!(test_access_url: "https://staging.example.com/login", test_access_username: "tester@example.com")
    expect(described_class.missing?(project)).to be(true)

    save_password
    project.update!(test_access_username: nil)
    expect(described_class.missing?(project)).to be(true)
  end

  it "is satisfied once link, user and password are all there" do
    declare_staging
    project.update!(test_access_url: "https://staging.example.com/login", test_access_username: "tester@example.com")
    save_password

    expect(described_class.missing?(project.reload)).to be(false)
  end

  it "asks nothing of a project that declares it has nothing to sign in to, and asks again once it takes that back" do
    declare_staging
    project.update!(test_access_not_needed: "1")
    expect(described_class.missing?(project)).to be(false)

    project.update!(test_access_not_needed: "0")
    expect(described_class.missing?(project)).to be(true)
  end
end
