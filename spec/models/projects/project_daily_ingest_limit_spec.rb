# frozen_string_literal: true

require "rails_helper"

RSpec.describe Projects::Project, "daily ingest limit (CYRA-1249)", type: :model do
  it "is blank by default, which means the generous default" do
    expect(create(:project).daily_ingest_limit_mb).to be_nil
  end

  it "stores a whole number of megabytes" do
    project = create(:project)
    project.update!(daily_ingest_limit_mb: "500")
    expect(project.reload.daily_ingest_limit_mb).to eq(500)
  end

  it "turns an empty field back into the default" do
    project = create(:project, daily_ingest_limit_mb: 10)
    project.update!(daily_ingest_limit_mb: "")
    expect(project.reload.daily_ingest_limit_mb).to be_nil
  end

  it "refuses zero and negative values" do
    expect(build(:project, daily_ingest_limit_mb: 0)).not_to be_valid
    expect(build(:project, daily_ingest_limit_mb: -5)).not_to be_valid
  end
end
