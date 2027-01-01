# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ticketing::RejectReview do
  let(:org) { create(:organization) }
  let(:project) { create(:project, organization: org) }
  let(:in_review) { create(:ticket_status, :in_review, organization: org, position: 2) }
  let!(:in_progress) { create(:ticket_status, :in_progress, organization: org, position: 1) }
  let(:ticket) { create(:ticket, organization: org, project: project, status: in_review) }
  let(:actor) { ticket.reporter }
  let(:reason) { "The edge case has no test" }

  def reject(**overrides)
    described_class.call(
      **{ organization: org, ticket: ticket, reason: reason, actor: actor }.merge(overrides)
    )
  end

  it "takes the ticket back to the first in-progress status without a review gate" do
    expect(reject).to be_ok
    expect(ticket.reload.status).to eq(in_progress)
  end

  it "picks the in-progress status by position" do
    ahead = create(:ticket_status, :in_progress, organization: org, position: 0, label: "Doing")

    reject

    expect(ticket.reload.status).to eq(ahead)
  end

  it "ignores the inactive statuses" do
    in_progress.update!(active: false)
    fallback = create(:ticket_status, :in_progress, organization: org, position: 5, label: "WIP")

    reject

    expect(ticket.reload.status).to eq(fallback)
  end

  it "records a review_rejected event with the labels before and after and the reason" do
    expect { reject }.to change(Ticketing::Event, :count).by(1)

    event = Ticketing::Event.last
    expect(event.action).to eq("review_rejected")
    expect(event.actor).to eq(actor)
    expect(event.data).to eq(
      "status" => { "from" => in_review.label, "to" => in_progress.label },
      "reason" => reason
    )
  end

  it "records who was really there during an impersonation" do
    god = create(:account)

    reject(true_actor: god)

    expect(Ticketing::Event.last.true_actor).to eq(god)
  end

  it "publishes the reason as a comment signed by whoever rejects" do
    expect { reject }.to change(Ticketing::Comment, :count).by(1)

    comment = Ticketing::Comment.last
    expect(comment.body).to eq(reason)
    expect(comment.author).to eq(actor)
    expect(comment.ticket).to eq(ticket)
  end

  it "enqueues the notice of the event and the one of the comment" do
    expect { reject }.to have_enqueued_job(Ticketing::NotifyJob)
      .and have_enqueued_job(Ticketing::CommentNotifyJob)
  end

  # CYRA-1512 — what the machines left on a ticket is history: a rejection neither reads it nor changes it.
  it "rejects a ticket with an old run and leaves the run as it is" do
    run = leave_old_run(ticket, triage_started_at: 1.day.ago, autopilot_started_at: 2.hours.ago,
                                autopilot_completed_at: 1.hour.ago, candidate_verified_at: 1.hour.ago)

    expect { reject }.not_to change { old_run(run) }

    expect(ticket.reload.status).to eq(in_progress)
  end

  # Two people open the same review: the second one decides on a page that is already old.
  describe "a decision taken meanwhile" do
    let!(:stale) { Ticketing::Ticket.find(ticket.id).tap(&:status) }

    it "refuses a ticket closed before the lock" do
      ticket.update!(status: create(:ticket_status, :done, organization: org))

      expect(reject(ticket: stale).error.code).to eq("R409-WORKFLOW-013")
      expect(ticket.events).to be_empty
      expect(ticket.reload.status).to be_category_done
    end

    it "refuses a ticket that left the review before the lock" do
      expect(reject).to be_ok

      expect { @result = reject(ticket: stale) }.to not_change(Ticketing::Event, :count)
        .and not_change(Ticketing::Comment, :count)

      expect(@result.error.code).to eq("R422-TICKET-006")
    end
  end

  describe "refusals" do
    it "refuses a ticket that is not in review and changes nothing" do
      ticket.update!(status: in_progress)

      expect { @result = reject }.to not_change(Ticketing::Event, :count)
        .and not_change(Ticketing::Comment, :count)

      expect(@result.error.code).to eq("R422-TICKET-006")
      expect(ticket.reload.status).to eq(in_progress)
    end

    it "refuses without a reason" do
      [ nil, "", "   " ].each do |blank|
        expect(reject(reason: blank).error.code).to eq("R422-TICKET-007")
      end

      expect(ticket.reload.status).to eq(in_review)
      expect(Ticketing::Comment.count).to eq(0)
    end

    it "refuses when there is no in-progress status without a review gate" do
      in_progress.destroy!

      expect(reject.error.code).to eq("R422-TICKET-008")
      expect(ticket.reload.status).to eq(in_review)
    end

    # The limit is the report's, where a long reason ends up. It is checked before anything is written, so
    # whoever rejects gets the error with the text still in hand. CYRA-389
    it "refuses a reason longer than a report" do
      result = reject(reason: "x" * (Ticketing::Constants::REVIEW_REASON_MAX_CHARS + 1))

      expect(result.error.code).to eq("R422-TICKET-018")
      expect(ticket.reload.status).to eq(in_review)
      expect(Ticketing::Comment.count).to eq(0)
      expect(Ticketing::Report.count).to eq(0)
    end
  end

  # A comment holds 240 characters, a reason can need more: it must never be lost. CYRA-389
  describe "where the reason goes" do
    let(:long_reason) { "The edge case is off. " * 25 }

    it "keeps a short reason in the discussion" do
      expect { reject }.to change(Ticketing::Comment, :count).by(1)
        .and not_change(Ticketing::Report, :count)

      expect(Ticketing::Comment.last.body).to eq(reason)
    end

    # A form sends CRLF, the comment counts LF: a text that fits must not be sent elsewhere.
    it "measures the reason with the line ends of the comment" do
      limit = Ticketing::Constants::COMMENT_MAX_CHARS
      fits = "#{'a' * (limit - 11)}\r\n#{'b' * 10}"

      expect { reject(reason: fits) }.to change(Ticketing::Comment, :count).by(1)
        .and not_change(Ticketing::Report, :count)

      expect(Ticketing::Comment.last.body.length).to eq(limit)
    end

    it "writes a long reason in the report, whole" do
      expect { reject(reason: long_reason) }.to change(Ticketing::Report, :count).by(1)

      report = ticket.reload.current_report
      expect(report.body).to eq(long_reason.strip)
      expect(report).to be_source_review_rejection
      expect(report.author).to eq(actor)
    end

    # It is the same line a new report always leaves, so there is no second place to learn.
    it "leaves in the discussion the line that points to the report" do
      expect { reject(reason: long_reason) }.to change(Ticketing::Comment, :count).by(1)

      comment = Ticketing::Comment.last
      expect(comment.body).to eq(I18n.t("ticketing.reports.service_line.review_rejection"))
      expect(comment.body.length).to be <= Ticketing::Constants::COMMENT_MAX_CHARS
      expect(comment).to be_kind_service
    end

    it "keeps the long reason in the event too" do
      reject(reason: long_reason)

      expect(Ticketing::Event.last.data["reason"]).to eq(long_reason.strip)
    end

    it "rejects even when the report cannot be written" do
      allow(Ticketing::RecordReport).to receive(:call)
        .and_return(Result.err(AppError.new("boom", code: "R422-REPORT-001")))

      expect(reject(reason: long_reason)).to be_ok

      expect(ticket.reload.status).to eq(in_progress)
      expect(Ticketing::Event.last.data["reason"]).to eq(long_reason.strip)
    end

    it "rejects even when the comment cannot be written" do
      allow(Ticketing::AddComment).to receive(:call)
        .and_return(Result.err(AppError.new("boom", code: "R422-COMMENT-001")))

      expect(reject).to be_ok

      expect(ticket.reload.status).to eq(in_progress)
      expect(Ticketing::Event.last.data["reason"]).to eq(reason)
    end
  end

  it "keeps the status and writes no comment when the event cannot be written" do
    allow(Ticketing::RecordActivity).to receive(:call).and_raise(ActiveRecord::RecordInvalid)

    expect { reject }.to raise_error(ActiveRecord::RecordInvalid)

    expect(ticket.reload.status).to eq(in_review)
    expect(Ticketing::Comment.count).to eq(0)
  end

  describe "live update, after the commit" do
    let(:board_stream) { Realtime::Streams.project_board(ticket.project) }
    let(:card_id) { "ticketing_ticket_#{ticket.id}" }

    it "refreshes the project board without the card's HTML (CYRA-257)" do
      seen = []
      expect { reject }.to have_broadcasted_to(board_stream).exactly(:once).with { |html| seen << html }

      expect(seen.first).to include(%(action="refresh"))
      expect(seen.first).not_to include(card_id, ticket.title)
    end

    it "sends nothing when the rejection is refused" do
      ticket.update!(status: in_progress)

      expect { reject }.not_to have_broadcasted_to(board_stream)
    end
  end
end
