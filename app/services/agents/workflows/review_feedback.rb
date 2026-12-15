# frozen_string_literal: true

module Agents
  module Workflows
    # CYAU-347: a question mark alone is not safe to ignore ("Can you fix this?").
    # Only skip unambiguous acknowledgements and requests for information.
    module ReviewFeedback
      THANKS = /\A(?:ok|okay|perfetto|grazie(?: mille| tante| di cuore| per il lavoro)?|mille grazie|thanks(?: a lot)?|thank you(?: very much)?|great)[\s!.,👍🙏]*\z/i
      QUESTION = /\A
        (?:(?:grazie|thanks|thank\ you)[\s!.,]+)?
        (?:
          (?:quando|a\ che\ ora)\ (?:
            (?:sarà|è|saranno|sono)\ (?:pront[oaie]|disponibil[ei]|online|in\ produzione)|
            (?:va|andrà|arriva)\ (?:online|in\ (?:produzione|staging))|
            (?:arriva|esce)(?:\ (?:la\ versione|il\ rilascio|la\ modifica))?
          )|
          (?:dove|come|quando)\ (?:lo\ |la\ )?(?:trovo|vedo|posso\ (?:veder|trovar|provar|testar|consultar)(?:e|lo|la))
            (?:\ (?:la\ demo|la\ modifica|il\ risultato|il\ link|il\ sito))?|
          a\ che\ punto\ (?:è|siamo)|ci\ sono\ novità|come\ funziona|quanto\ manca|
          when\ (?:will\ (?:this|it|the\ release)\ be|is\ (?:this|it|the\ release))\ (?:ready|live|available|online)|
          (?:(?:when|where|how)\ )?can\ I\ (?:see|test|try|find)\ (?:this|it|the\ demo|the\ changes|the\ link)|
          how\ does\ (?:this|it)\ work|any\ updates
        )
        \s*\?+(?:\s*(?:grazie|thanks|thank\ you)[\s!.]*)?\z/ix

      def self.requested?(ticket, attempt)
        corrections(ticket, attempt).any?
      end

      def self.corrections(ticket, attempt, through: nil)
        return [] unless attempt&.started_at

        comments = ticket.comments.kind_human.joins(:author)
                         .where(accounts: { kind: Accounts::Account.kinds[:human] })
                         .where("ticketing_comments.created_at > ?", attempt.started_at)
        comments = comments.where("ticketing_comments.created_at <= ?", through) if through
        comments.select do |comment|
          text = comment.full_body.squish
          !THANKS.match?(text) && !QUESTION.match?(text)
        end
      end

      def self.requeue(workflow)
        result = Ticketing::RejectReview.call(organization: workflow.organization, ticket: workflow.ticket,
                                              reason: I18n.t("agents.auto_approve.feedback_after_start"), mode: :rework)
        result.err? ? result : Result.ok(nil)
      end
    end
  end
end
