# frozen_string_literal: true

module Member
  module Tickets
    # «Da riordinare» (CYRA-1149): the open tickets that look forgotten, in five groups with the reason
    # written, and the bulk changes made from here — close, set aside, move, close a duplicate. Only the
    # visible tickets appear; every change asks tickets.edit on each ticket's project, as the single
    # change does. A bulk change is undone by its author, once, within a day.
    class TidyController < Member::BaseController
      permission_not_required "Lists only the tickets the reader already sees; every change asks tickets.edit " \
                              "on the project of each ticket.",
                              only: :show

      # The undo buttons shown: the author's latest bulk changes still inside the window.
      UNDO_SHOWN = 5

      def show
        @report = ::Ticketing::Tidy::Detect.call(tickets: visible.tickets).value
        @undoable = ::Ticketing::BulkAction.undoable_by(Current.account).where(organization: Current.organization)
                                          .order(created_at: :desc).limit(UNDO_SHOWN).to_a
        @can_act = !@report.empty? && can_any?("tickets.edit")
        @milestone_options = milestone_options if @can_act
      end

      def change
        result = ::Ticketing::Tidy::BulkChange.call(**change_args, ticket_ids: params[:ticket_ids], kind: params[:kind],
                                                                   milestone_id: params[:milestone_id])
        # A selection outside the visible tickets never reaches the per-ticket gate.
        nothing_to_authorize!
        respond_with_change(result)
      end

      def duplicate
        ticket = visible.tickets.find(params[:ticket_id])
        twin = visible.tickets.find(params[:twin_id])
        respond_with_change(::Ticketing::Tidy::CloseDuplicate.call(**change_args, ticket:, twin:))
      end

      # The gate is authorship, not a key: Tidy::Undo refuses anyone but the author.
      def undo
        action = ::Ticketing::BulkAction.find_by!(id: params[:id], organization: Current.organization)
        note_permission_check!
        result = ::Ticketing::Tidy::Undo.call(organization: Current.organization, action:, actor: Current.account,
                                              true_actor: Current.true_account, tickets: visible.tickets,
                                              allowed: editable)
        return redirect_to(tidy_member_tickets_path, alert: result.error.message) if result.err?

        redirect_to tidy_member_tickets_path, **undo_flash(result.value)
      end

      private

      def change_args
        { organization: Current.organization, actor: Current.account, true_actor: Current.true_account,
          tickets: visible.tickets, allowed: editable }
      end

      def editable = ->(ticket) { can?("tickets.edit", scope: ticket.project) }

      def respond_with_change(result)
        return redirect_to(tidy_member_tickets_path, alert: result.error.message) if result.err?

        redirect_to tidy_member_tickets_path, **change_flash(result.value)
      end

      # One message that says everything: changed, skipped, failed with the codes. One failure is enough
      # for an alert — whoever changed twenty tickets must notice the one that did not move.
      def change_flash(outcome)
        pieces = [ t("member.tickets.tidy.flash.changed", count: outcome.changed) ]
        pieces << t("member.tickets.tidy.flash.skipped", count: outcome.skipped) if outcome.skipped.positive?
        return { notice: pieces.join(" ") } if outcome.failed.zero?

        pieces << t("member.tickets.tidy.flash.failed", count: outcome.failed, codes: outcome.failures.map(&:code).join(", "),
                                                        message: outcome.failures.first.message)
        { alert: pieces.join(" ") }
      end

      def undo_flash(outcome)
        pieces = [ t("member.tickets.tidy.flash.restored", count: outcome.restored) ]
        if outcome.changed_since.any?
          pieces << t("member.tickets.tidy.flash.changed_since", count: outcome.changed_since.size,
                                                                 codes: outcome.changed_since.join(", "))
        end
        if outcome.failed.positive?
          pieces << t("member.tickets.tidy.flash.failed", count: outcome.failed, codes: outcome.failures.map(&:code).join(", "),
                                                          message: outcome.failures.first.message)
        end
        outcome.changed_since.empty? && outcome.failed.zero? ? { notice: pieces.join(" ") } : { alert: pieces.join(" ") }
      end

      # Milestones of the visible projects, grouped by project, for the «Sposta» picker.
      def milestone_options
        ::Projects::Milestone.where(project_id: visible.projects.select(:id)).preload(:project)
                             .ordered.group_by(&:project)
                             .sort_by { |project, _| project.name.to_s }
                             .map { |project, milestones| [ project.name, milestones.map { |milestone| [ milestone.label, milestone.id ] } ] }
      end
    end
  end
end
