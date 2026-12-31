# frozen_string_literal: true

module Member
  module CoworkerGoalsHelper
    # A Puck writes its own note. When the Mac stops the work itself it sends a fixed code.
    def coworker_note(note)
      code = note[/\Amac:([a-z_]+)\z/, 1]
      code ? t("member.coworker_goals.mac.#{code}", default: t("member.coworker_goals.mac.other")) : note
    end
  end
end
