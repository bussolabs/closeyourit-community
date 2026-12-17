# frozen_string_literal: true

RSpec.describe "Production backup runbook (CYRA-1259)" do
  let(:runbook) { File.read(File.expand_path("../../docs/runbooks/database-backup.md", __dir__)) }
  let(:monitoring) { runbook.split(/^## 7\./).fetch(1).split(/^## 8\./).first }

  it "documents the exact HTTPS check-in endpoint for the production backup" do
    project = "e3e38dc6-eef3-4bb6-b95c-5af54c2936b3"
    endpoint = "https://app.closeyour.it/api/v1/projects/#{project}/crons/db-backup-production/check_in"
    expect(monitoring.scan(%r{https?://[^\s`]+/check_in})).to eq([ endpoint ])
    expect(monitoring.lines.grep(/\| `DB_BACKUP_HEARTBEAT_URL` \|/).first).to include("`#{endpoint}`")
  end

  it "checks the application directly when verifying recovery" do
    urls = runbook.scan(%r{https?://[^/\s]+/(?:up(?:/workers|/embedding)?|version)(?=[\s`])})
    expect(urls.uniq.sort).to eq(%w[/up /up/embedding /up/workers /version].map { "https://app.closeyour.it#{it}" })
  end

  it "offers a read-only command to check the latest production heartbeat" do
    expect(monitoring.lines.grep(/cyi cron-monitors/)).to include(
      "CLOSEYOURIT_ORGANIZATION=bussolabs cyi cron-monitors list -p CYRA --json\n"
    )
  end
end
