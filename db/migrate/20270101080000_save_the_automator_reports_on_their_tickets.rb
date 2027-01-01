# frozen_string_literal: true

# CYRA-1512 — what a machine delivered is told only inside its run, and the next migration deletes the runs. A ticket
# with no delivery report of its own gets the last one as an ordinary report. Written straight to the table:
# Ticketing::RecordReport would also write in the discussion. A second run finds the report and writes nothing.
class SaveTheAutomatorReportsOnTheirTickets < ActiveRecord::Migration[8.1]
  class Delivery < ActiveRecord::Base
    self.table_name = "agents_attempts"
  end

  class Report < ActiveRecord::Base
    self.table_name = "ticketing_reports"
  end

  # As Ticketing::Report stores them. A rejection is the reason a person gave, not the story of a delivery.
  AGENT = 1
  REVIEW_REJECTION = 3

  # The delivery the ticket page showed until 0.304.0, with the security notices of every run of the ticket.
  LAST_DELIVERIES = <<~SQL.squish
    SELECT DISTINCT ON (agents_workflows.ticket_id)
           agents_attempts.id, agents_workflows.ticket_id, agents_attempts.service_account_id,
           COALESCE(accounts.name, 'Automator') AS author_name,
           COALESCE(agents_attempts.finished_at, agents_attempts.started_at) AS delivered_at,
           agents_attempts.result -> 'work_report' AS work_report,
           agents_plans.definition_of_done AS criteria,
           (SELECT jsonb_agg(DISTINCT notice)
              FROM agents_attempts AS runs
             CROSS JOIN LATERAL jsonb_array_elements(
                     CASE WHEN jsonb_typeof(runs.result -> 'security_findings') = 'array'
                          THEN runs.result -> 'security_findings' ELSE '[]' END) AS notice
             WHERE runs.workflow_id = agents_workflows.id) AS security_notices
      FROM agents_attempts
      JOIN agents_workflows ON agents_workflows.id = agents_attempts.workflow_id
      LEFT JOIN agents_plans ON agents_plans.id = agents_workflows.frozen_plan_id
      LEFT JOIN accounts ON accounts.id = agents_attempts.service_account_id
     WHERE agents_attempts.phase = 'autopilot'
       AND jsonb_typeof(agents_attempts.result -> 'work_report') = 'object'
     ORDER BY agents_workflows.ticket_id, agents_attempts.started_at DESC, agents_attempts.created_at DESC
  SQL

  # A report of a person or of a Puck is never covered, nor is the rejection of this very delivery.
  # A ticket deleted at the same moment drops out: the others cannot go until their report is written.
  MISSING_REPORTS = <<~SQL.squish
    SELECT deliveries.*,
           (SELECT COALESCE(MAX(version), 0) + 1 FROM ticketing_reports
             WHERE ticketing_reports.ticket_id = deliveries.ticket_id) AS next_version
      FROM (#{LAST_DELIVERIES}) AS deliveries
      JOIN ticketing_tickets ON ticketing_tickets.id = deliveries.ticket_id
     WHERE NOT EXISTS (SELECT 1 FROM ticketing_reports
                        WHERE ticketing_reports.ticket_id = deliveries.ticket_id
                          AND (ticketing_reports.source <> #{REVIEW_REJECTION}
                               OR ticketing_reports.created_at > deliveries.delivered_at))
       FOR KEY SHARE OF ticketing_tickets
  SQL

  # Content, not interface: the machine wrote in Italian, and these are the labels of every work report.
  # Label => parts of the machine's report => the fields of one entry, in reading order. Only what the ticket page
  # showed: whoever sees the ticket reads its report, customers too, and the other parts were never on any page.
  SECTIONS = {
    "Come si prova" => { "tests" => %w[status command summary], "acceptance_evidence" => %w[status criterion evidence] },
    "Da sapere" => { "deviations" => %w[title reason impact], "changed_files" => %w[path summary] },
    "Rischi" => { "security_notices" => %w[kind title detail], "risks" => %w[title impact mitigation] }
  }.freeze
  CODE = %w[command path].freeze
  WORDS = { "passed" => "superato", "failed" => "fallito", "not_run" => "non eseguito",
            "verified" => "provato", "partial" => "provato in parte", "missing" => "non provato" }.freeze
  SEVERITIES = { "low" => "bassa", "medium" => "media", "high" => "alta", "critical" => "critica" }.freeze

  # A person who writes a report at the same moment wins: the version is taken and this row is left out.
  def up
    return unless table_exists?(:agents_attempts)

    reports = Delivery.find_by_sql(MISSING_REPORTS).map do |delivery|
      { ticket_id: delivery.ticket_id, version: delivery.next_version, source: AGENT, body: body_of(delivery),
        author_id: delivery.service_account_id, author_name: delivery.author_name,
        created_at: delivery.delivered_at, updated_at: delivery.delivered_at }
    end
    Report.insert_all(reports, unique_by: %i[ticket_id version]) if reports.any?
    say "#{reports.size} reports saved on their tickets"
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end

  private

  def body_of(delivery)
    report = delivery.work_report.merge("security_notices" => notices_of(delivery))
    sections = SECTIONS.filter_map do |label, parts|
      lines = parts.flat_map { |part, fields| Array.wrap(report[part]).map { |entry| line(entry, fields, delivery) } }
      "**#{label}:**\n#{lines.compact_blank.map { |text| "- #{text}" }.join("\n")}" if lines.any?(&:present?)
    end
    [ "**Fatto:** #{report["summary"]}", *sections, origin_of(delivery) ].join("\n\n")
  end

  def line(entry, fields, delivery)
    return entry.to_s.squish unless entry.is_a?(Hash)

    entry = entry.merge("criterion" => criterion_of(entry, delivery))
    fields.filter_map do |field|
      text = entry[field].to_s.squish
      next if text.empty?

      CODE.include?(field) ? "`#{text}`" : WORDS.fetch(text, text)
    end.join(" — ")
  end

  # The evidence names a criterion by code: its words are in the plan that was approved.
  def criterion_of(entry, delivery)
    known = Array.wrap(delivery.criteria).find { |item| item.is_a?(Hash) && item["id"] == entry["criterion_id"] }
    (known && known["text"]).presence || entry["criterion_id"]
  end

  # As on the ticket page: a notice without a title is not shown, nor is a severity outside the list.
  def notices_of(delivery)
    Array.wrap(delivery.security_notices).grep(Hash).select { |notice| notice["title"].present? }.map do |notice|
      severity = SEVERITIES[notice["severity"].to_s.downcase]
      notice.merge("kind" => "avviso di sicurezza#{", gravità #{severity}" if severity}")
    end
  end

  def origin_of(delivery)
    commit = delivery.work_report["commit"]
    "Consegna della macchina del #{delivery.delivered_at.strftime("%d/%m/%Y")}" \
      "#{" (commit `#{commit}`)" if commit.present?}, salvata qui prima di cancellare le sue lavorazioni."
  end
end
