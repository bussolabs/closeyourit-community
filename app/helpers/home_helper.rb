# frozen_string_literal: true

module HomeHelper
  # CYRA-324 — nelle card la data relativa serve finché è recente: «3 ore fa» si legge al volo,
  # «11 giorni fa» costringe comunque a fare il conto. Oltre la soglia si passa alla forma assoluta
  # breve («lun 5 ago»), che a quella distanza è più utile e non invecchia mentre la pagina è aperta.
  # Soglia a 3 giorni: entro il fine settimana il relativo resta l'informazione giusta.
  ABSOLUTE_AFTER = 3.days

  def card_time(time, now: Time.current)
    return nil if time.blank?

    return t("member.home.time_ago", time: time_ago_in_words(time)) if now - time < ABSOLUTE_AFTER

    l(time.to_date, format: :card)
  end

  # CYRA-884 — the queue total split by state, in the order and with the labels of the approvals filter, so
  # the number on the home and the one on the filter always match.
  def queue_breakdown(totals)
    Home::Approvals::Queue::STATES.filter_map do |state|
      count = totals[state].to_i
      [ t("member.approvals.filters.#{state}"), count ] if count.positive?
    end
  end

  # CYRA-1288 — the questions a delivery left on its ticket, oldest first, withdrawn ones out.
  def delivery_questions(card)
    return [] unless card.ticket

    card.ticket.questions.readable_by(Current.account, organization: Current.organization)
        .where(closed_at: nil).chronological.includes(:resolved_answer).to_a
  end
end
