# frozen_string_literal: true

module Knowledge
  # CYAU-286 — after an approved attempt, one cheap call on the home AI server reads the attempt's
  # saved conversation and may write ONE proposal for the knowledge base inbox. A person decides.
  #
  # Outcomes, all Result.ok: the page created, or nil when there is nothing to propose (no
  # conversation, the model found nothing worth keeping, a duplicate, a proposal already made for
  # this attempt, the reviewer said no). Result.err only when the AI server is unavailable.
  #
  # Duplicates are discarded three times: the model sees the pages related to the ticket
  # (Knowledge::FindRelatedPages) and the project's open and rejected proposals; a title that already
  # exists in the project is dropped here; CreatePage's reviewer judges the rest against its
  # neighbours (K13). At most one proposal per attempt: the unique index on source_attempt_id.
  class ProposeFromAttempt < ApplicationService
    PROMPT_PATH = Rails.root.join("app/prompts/knowledge/attempt_proposal.md")
    ORIGIN = "automator"
    # Below this the model's own estimate says the page is not worth a person's minute.
    MIN_VALUE = 7
    # The tail of the conversation the model reads: the end is where the work was settled.
    CONVERSATION_CHARS = 60_000
    # Titles of open and rejected proposals shown to the model so it does not propose them again.
    KNOWN_PROPOSALS = 50
    MAX_OUTPUT_TOKENS = 2_000
    DEADLINE_SECONDS = 180

    SCHEMA = {
      type: "object",
      additionalProperties: false,
      properties: {
        propose: { type: "boolean" },
        value: { type: "integer" },
        title: { type: "string" },
        body: { type: "string" },
        tech_spec: { type: "string" },
        kind: { type: "string", enum: Knowledge::Page.kinds.keys },
        tags: { type: "array", items: { type: "string" } },
        review_note: { type: "string" }
      },
      required: %w[propose value title body tech_spec kind tags review_note]
    }.freeze

    def initialize(attempt:, client: nil)
      @attempt = attempt
      @client = client
    end

    def call
      return Result.ok(nil) unless proposable?

      draft = ask_model
      return Result.ok(nil) unless worth_proposing?(draft)
      return Result.ok(nil) if known_title?(draft["title"])

      create(draft)
    rescue KeyError, Ai::Llm::Client::Error => e
      Rails.logger.warn("[knowledge-proposal] attempt #{@attempt.id}: AI server unavailable (#{e.class})")
      Result.err(AppError.new("AI server unavailable", code: Knowledge::ReviewPage::UNAVAILABLE_CODE,
                                                       status: :service_unavailable))
    end

    private

    def proposable?
      @attempt.status_approved? && @attempt.service_account.present? &&
        !Knowledge::Page.exists?(source_attempt_id: @attempt.id) && Ai::Feature.enabled?(:knowledge_review) &&
        (messages.any? || corrections.any?)
    end

    def corrections
      @corrections ||= begin
        scope = Authorization::VisibleScope.new(account: @attempt.service_account, organization: project.organization)
        events = CorrectionPatterns.events(organization: project.organization, tickets: scope.tickets.where(project:))
        CorrectionPatterns.new(events).for_attempt(ticket)
      end
    end

    def ticket = @attempt.workflow.ticket
    def project = ticket.project

    def messages
      @messages ||= Array(::Agents::AttemptConversation.visible.find_by(attempt_id: @attempt.id)&.messages)
    end

    def ask_model
      client = @client || Ai::Llm::Client.new(credentials: :knowledge_review)
      Ai::Structured.call(client:, system:, user:, schema: SCHEMA,
                          max_output_tokens: MAX_OUTPUT_TOKENS, deadline_seconds: DEADLINE_SECONDS).to_h
    end

    def system = "#{PROMPT_PATH.read}\n\n#{Knowledge::Review::Rules.text}"

    def user
      [
        "Ticket #{ticket.code}: #{ticket.title}",
        "Existing pages (do not repeat them):",
        *known_titles.map { |title| "- #{title}" },
        "",
        "<conversation>",
        conversation_text,
        "</conversation>"
      ].join("\n")
    end

    # Role and text only; the closing tag cannot be forged from inside the data.
    def conversation_text
      text = messages.map { |message| "#{message['role']}: #{message['text']}" }.join("\n")
      [ text, *corrections ].join("\n").gsub(%r{</?conversation}i, "[tag]").last(CONVERSATION_CHARS)
    end

    def known_titles
      @known_titles ||= (related_titles + proposal_titles).uniq
    end

    def related_titles
      related = Knowledge::FindRelatedPages.call(record: ticket)
      related.ok? ? related.value.map { |row| row.page.title } : []
    end

    def proposal_titles
      Knowledge::Page.where(organization_id: project.organization_id, status: %i[in_review rejected])
                     .for_projects([ project.id ]).order(created_at: :desc).limit(KNOWN_PROPOSALS).pluck(:title)
    end

    def worth_proposing?(draft)
      draft["propose"] == true && draft["value"].to_i >= MIN_VALUE &&
        draft["title"].to_s.strip.present? && draft["body"].to_s.strip.present?
    end

    def known_title?(title)
      Knowledge::Page.where(organization_id: project.organization_id).for_projects([ project.id ])
                     .where("lower(title) = ?", title.to_s.strip.downcase).exists?
    end

    def create(draft)
      result = Knowledge::CreatePage.call(
        organization: @attempt.organization, author: @attempt.service_account,
        authored_by: :agent, author_origin: ORIGIN, source_attempt: @attempt,
        params: {
          title: draft["title"], body: draft["body"], tech_spec: draft["tech_spec"].presence,
          kind: draft["kind"], tags: Array(draft["tags"]), review_note: draft["review_note"].to_s.first(Knowledge::Constants::REVIEW_NOTE_MAX_CHARS),
          project_ids: [ project.id ], in_review: true
        }
      )
      return result if result.ok? || result.error.status == :service_unavailable

      # A rejected draft (reviewer, scope, validation) is not an error: nothing is proposed.
      Rails.logger.info("[knowledge-proposal] attempt #{@attempt.id}: draft discarded (#{result.error.code})")
      Result.ok(nil)
    rescue ActiveRecord::RecordNotUnique
      Result.ok(nil)
    end
  end
end
