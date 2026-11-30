# frozen_string_literal: true

module Member
  # CYRA-1223 — the short note beside a line of the morning summary: who passed the step, whether a person took
  # part, or the phase where the work stopped or waits. A phase without its own words is shown as written.
  module AutomationSummariesHelper
    SUMMARY_SCOPE = "member.automation_summaries.index"

    def automation_summary_detail(line)
      case line.kind
      when "released" then t("#{SUMMARY_SCOPE}.released.#{automation_summary_release(line)}")
      when "plan_approved", "delivery_approved"
        t("#{SUMMARY_SCOPE}.rules.#{line.phase}", default: line.phase.to_s)
      when "blocked", "waiting" then automation_summary_phase(line.phase)
      end
    end

    private

    def automation_summary_release(line)
      return "marked_by_person" if line.marked_by_person
      line.hands_off ? "hands_off" : "with_person"
    end

    def automation_summary_phase(phase)
      return if phase.blank?

      t("#{SUMMARY_SCOPE}.phase", name: t("#{SUMMARY_SCOPE}.phases.#{phase}", default: phase.to_s))
    end
  end
end
