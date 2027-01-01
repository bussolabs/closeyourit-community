# frozen_string_literal: true

module Member
  # How the rows of the approvals board read. CYRA-592
  module ApprovalsBoardHelper
    # CYRA-1059 — a row key as the board writes it (`kind:id`); anything else targets no row.
    ROW_KEY = /\A[a-z_]+:[\w-]+\z/

    # CYRA-1059 — the id of a board row (and of its preview), targeted by the answer of a row action.
    def approval_row_dom_id(key, part = nil) = [ "approvals-row", key.to_s.tr(":", "-"), part ].compact.join("-")

    # How long the row has been waiting, in two units at most: "45s", "12m 07s", "3h 05m", "2g 4h". A dash when
    # nobody knows: that is not zero.
    def approval_wait(since, now: Time.current)
      return "—" if since.blank?

      total = (now - since).round
      return wait_text(total, :seconds) if total < 60
      return wait_text(total / 60, :minutes, total % 60, :seconds) if total < 3600
      return wait_text(total / 3600, :hours, (total % 3600) / 60, :minutes) if total < 86_400

      wait_text(total / 86_400, :days, (total % 86_400) / 3600, :hours, pad: false)
    end

    # CYRA-899 — the wait as a traffic light. Unknown reads as fresh: no age is no alarm.
    AGING_WAIT = 8.hours
    STALE_WAIT = 2.days
    WAIT_CLASSES = {
      fresh: "text-gray-500 dark:text-zinc-400",
      aging: "text-amber-600 dark:text-amber-400 font-semibold",
      stale: "text-red-600 dark:text-red-400 font-semibold"
    }.freeze

    def approval_wait_tone(since, now: Time.current)
      return :fresh if since.blank?

      age = now - since
      return :stale if age >= STALE_WAIT
      return :aging if age >= AGING_WAIT

      :fresh
    end

    def approval_wait_classes(since) = WAIT_CLASSES.fetch(approval_wait_tone(since))

    private

    # The letters come from the texts: the day changes letter with the language (g/d). The zero in front of the
    # smaller unit lines the column up.
    def wait_text(major, major_unit, minor = nil, minor_unit = nil, pad: true)
      text = "#{major}#{t("member.agents.duration.#{major_unit}")}"
      return text unless minor

      "#{text} #{minor.to_s.rjust(pad ? 2 : 1, '0')}#{t("member.agents.duration.#{minor_unit}")}"
    end
  end
end
