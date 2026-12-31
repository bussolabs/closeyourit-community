# frozen_string_literal: true

module Coworkers
  module Knowledge
    class Browse < Operation
      Page = Data.define(:teams, :team_id, :projects, :project_id, :entries, :view, :manager, :token, :page, :more, :notes)
      SIZE = 20

      private

      def writing? = false

      def perform
        return Page.new({}, nil, {}, nil, [], "current", false, nil, 1, false, []) if @teams.empty?

        view = @options[:view] || "current"
        page = @options.fetch(:page, 1)
        raise Invalid unless page.to_s.match?(/\A[1-9]\d{0,4}\z/)

        query = clean(@options.fetch(:query, ""), max: 100)
        return personal(page.to_i) if view == "own"

        rows = collection(view).matching(query).order(created_at: :desc, id: :desc)
                               .offset((page.to_i - 1) * SIZE).limit(SIZE + 1).to_a
        Page.new(@teams, @team_id, labels, @project_id, rows.first(SIZE).map { |row| item(row) }, view, @manager,
                 receipt, page.to_i, rows.length > SIZE, [])
      end

      def labels = Projects::Project.where(organization: @organization, id: @links.keys).order(:key).pluck(:id, :key).to_h

      # What each colleague keeps for itself, only from projects the reader can open.
      def personal(page)
        rows = notes.offset((page - 1) * SIZE).limit(SIZE + 1).to_a
        Page.new(@teams, @team_id, labels, @project_id, [], "own", @manager, nil, page, rows.length > SIZE, rows.first(SIZE))
      end

      def notes
        ids = @project_id ? [ @project_id ] : @links.keys
        tasks = Task.where(account_id: @account.id, project_id: ids).select(:id)
        MemoryNote.active.where(puck_id: @team.roles.select(:id), task_attempt_id: TaskAttempt.where(task_id: tasks).select(:id))
                  .preload(:puck, task_attempt: :task).order(created_at: :desc, id: :desc)
      end

      def collection(view)
        case view
        when "current" then records.current
        when "pending" then @manager ? records.where(status: "pending") : records.where(status: "pending", author_membership_id: @seat.id)
        when "history"
          statuses = %w[superseded retired]
          statuses << "rejected" if @manager
          records.where(status: statuses)
        else raise Invalid
        end
      end
    end
  end
end
