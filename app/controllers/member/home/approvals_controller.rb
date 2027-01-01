# frozen_string_literal: true

module Member
  module Home
    # The approvals page (CYRA-262): the queue as a table, or one open request with its text and its decisions. The
    # home shows one decision at a time; here the whole backlog is worked through.
    #
    # After a decision it REDIRECTS instead of streaming: the address must change with the page (`?item=` is the
    # open request, and reloading must reopen that one), and the page works without JS too. What the redirect
    # redraws is only the work frame, see WORK_FRAME. CYRA-825
    class ApprovalsController < Member::BaseController
      permission_not_required "Coda delle approvazioni: il confine è rispondere dei progetti; ogni decisione la " \
                              "autorizza il proprio service."

      # How many rows the board loads before cutting them into pages: a table read across every project cannot
      # stop at the cap of the queue while its header counts them all. CYRA-592
      BOARD_LIMIT = 500

      # Where the decision was taken, to go back there. A CLOSED word and not an address: a parameter that takes an
      # address is an open door, and anybody can write a link to this page. Anything else means the board. CYRA-655
      HOME_RETURN = "home"

      # The frame redrawn at every decision: header with its counts, outcome of the decision and body, together or
      # not at all. Turbo asks for it with a header, never with a parameter, so a shared link is always the whole
      # page. CYRA-825
      WORK_FRAME = "approvals-work"

      # The counts of the header alone: a row action that runs without reloading refreshes only these. CYRA-1059
      COUNTS_FRAME = "approvals-counts"

      # CYRA-694
      remembers_filters :state, :project, only: :index

      # Without an open request the board, with `?item=` the text to read and the decision: never both.
      def index
        @card = selected_card
        @batch = queue(limit: (BOARD_LIMIT unless @card))
        @board = board unless @card
        @unfiltered = unfiltered_queue if filters_empty_board?
        render_work_frame
      end

      # One request on a page of its own. CYRA-591
      #
      # A card that is not there may have been decided by somebody else, or not concern me: the two answer alike, or
      # comparing them would tell what exists elsewhere. The queue says how it ended, for the retired kinds too:
      # links to them are still around. Only a made-up kind is a wrong address, a 404. CYRA-325, CYRA-1512
      def show
        key = "#{params[:kind]}:#{params[:id]}"
        @card = ::Home::Approvals::Detail.call(**scope_args, key: key)
        return if @card

        raise ActiveRecord::RecordNotFound unless ::Home::Approvals::Settled::KINDS.include?(params[:kind])

        redirect_to member_home_approvals_path(item: key)
      end

      # CYRA-899 — the row preview: the same detail the decision panel shows, alone in its frame.
      def preview
        @card = ::Home::Approvals::Detail.call(**scope_args, key: "#{params[:kind]}:#{params[:id]}")
        raise ActiveRecord::RecordNotFound unless @card

        render layout: false
      end

      def decide
        result = ::Home::Approvals::Decide.call(**scope_args, key: params[:item], decision: params[:decision],
                                                              text: params[:text], true_actor: Current.true_account)
        # A refused decision goes back to where the button was, with the error to read. CYRA-655
        return redirect_to(return_to_home? ? root_path : board_path, alert: result.error.message) if result.err?

        # In the queue the outcome shows by itself, the row leaves; from the full page nothing would say so.
        flash[:notice] = t("member.approvals.decided") if params[:from_card].present?
        return redirect_to(root_path) if return_to_home?

        redirect_to board_path(item: next_key(params[:item]))
      end

      # The ticked cards, approved together. Back WITHOUT an open request: which one to open after a cut like that
      # would be a guess. CYRA-284
      def bulk
        result = ::Home::Approvals::BulkApprove.call(**scope_args, keys: params[:keys],
                                                     true_actor: Current.true_account)
        return row_approve_outcome(result) if params[:from_row].present? && request.format.turbo_stream?
        return redirect_to(board_path, alert: result.error.message) if result.err?

        redirect_to board_path, **bulk_flash(result.value)
      end

      private

      # The board with the filters in force: who is working through one project stays in it.
      def board_path(**options) = member_home_approvals_path(state: state, project: project_key, **options)

      # CYRA-825 — a request for a frame alone gets the SAME view without the layout, so there is no second version
      # of the page to keep in step.
      def render_work_frame
        render layout: false if turbo_frame_request_id.in?([ WORK_FRAME, COUNTS_FRAME ])
      end

      # CYRA-1059 — Approve on a row, run without reloading: the row goes only when its key went through.
      def row_approve_outcome(result)
        if result.err?
          flash.now[:alert] = result.error.message
          return render("member/home/approvals/row_outcome", locals: { keys: [] }, status: :unprocessable_content)
        end

        outcome = result.value
        bulk_flash(outcome).each { |type, message| flash.now[type] = message }
        done = outcome.skipped.zero? && outcome.failed.zero?
        render "member/home/approvals/row_outcome", locals: { keys: (done ? Array(params[:keys]).map(&:to_s).grep(Member::ApprovalsBoardHelper::ROW_KEY) : []) },
                                                    status: (outcome.failed.zero? ? :ok : :unprocessable_content)
      end

      # One message with all that happened: approved, left in the queue, failed. One failure makes it an alert.
      def bulk_flash(outcome)
        pieces = [ t("member.approvals.bulk.done", count: outcome.approved) ]
        pieces << t("member.approvals.bulk.skipped", count: outcome.skipped) if outcome.skipped.positive?
        if outcome.failed.positive?
          pieces << t("member.approvals.bulk.failed", count: outcome.failed,
                                                      message: outcome.failures.first.message)
          return { alert: pieces.join(" ") }
        end
        { notice: pieces.join(" ") }
      end

      # The state in force, checked against the words of the queue: a made-up one must not enter the addresses built
      # here. It travels through the decisions, so nobody has to turn it on again. CYRA-290
      def state = @state ||= params[:state].to_s.presence_in(::Home::Approvals::Queue::STATES)

      # Checked by the queue, which knows the projects. CYRA-319
      def project_key = @project_key ||= params[:project].to_s.presence

      def return_to_home? = params[:return_to].to_s == HOME_RETURN

      def queue(limit: nil)
        ::Home::Approvals::Queue.call(**scope_args, include_paused: include_paused?, state: state, project: project_key,
                                                    limit: limit)
      end

      def board
        ::Home::Approvals::Board.call(batch: @batch, page: params[:page], sort: params[:sort],
                                      per: params[:per] || Pagination::DEFAULT_PER)
      end

      # CYRA-1194 — a filter on and not one row on the board: the remembered filter is hiding the work, and the board
      # has to say so.
      def filters_empty_board?
        @board&.page&.records&.empty? && [ @batch.filter, @batch.project ].any?(&:present?)
      end

      # The whole queue, with the same call and limit as the number next to Approvals in the menu:
      # what the empty filter hides is exactly that number, and two counts would give two numbers.
      def unfiltered_queue = ::Home::Approvals::Queue.call(**scope_args, include_paused: include_paused?)

      def include_paused? = params[:include_paused] == "1"

      # The card of `?item=`, always from the visible scopes. When it is gone the board loads all the same, and the
      # notice says how it ended. CYRA-325
      def selected_card
        key = params[:item].presence
        return nil if key.blank?

        card = ::Home::Approvals::Detail.call(**scope_args, key: key)
        @settled = ::Home::Approvals::Settled.call(**scope_args, key: key) if card.nil?
        card
      end

      # The next card to open: the first of the queue counted again, filter included. The decided one is still there
      # only after a question, and is skipped.
      def next_key(decided_key)
        queue.items.find { |item| item.key != decided_key }&.key
      end

      def scope_args
        { account: Current.account, organization: current_organization,
          visible_projects: visible.projects, visible_tickets: visible.tickets }
      end
    end
  end
end
