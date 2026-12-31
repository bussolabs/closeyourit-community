# frozen_string_literal: true

module Coworkers
  module Knowledge
    class Decide < Operation
      private

      def perform
        raise Denied unless @manager && uuid?(@options[:id])
        raise Invalid unless @options[:confirmed] == true

        receipt
        row = records.lock.find(@options[:id])
        check_lead(row) if lead
        raise Conflict unless @options[:version].to_s == row.version.to_s

        case @options[:command]
        when "approve" then approve(row)
        when "reject" then review(row, "rejected")
        when "retire" then lead ? raise(Denied) : retire(row)
        else raise Invalid
        end
        item(row)
      end

      def lead = @options[:lead]

      # The team row is locked, so the lead cannot change while it decides. Text learned from outside waits for a person.
      def check_lead(row)
        raise Denied unless lead.team_id == @team.id && Rooms::Routing.root_id(@organization, @team.id) == lead.id
        raise Denied if row.author_puck_id.nil? || row.external
      end

      def approve(row)
        if row.source_run_id
          origin = authorized_source(row.source_run_id, row.author_id)
          raise Denied unless origin.puck_id == row.author_puck_id
        end
        if row.previous_id
          previous = records.current.lock.find_by(id: row.previous_id, topic_id: row.topic_id)
          raise Conflict unless previous

          previous.update!(status: "superseded")
        end
        review(row, "active")
      end

      def review(row, status)
        raise Conflict unless row.status == "pending"

        row.update!(status:, reviewed_at: Time.current, reviewer_name: (lead || @account).name, reviewer_id: @account.id,
                    reviewer_puck_id: lead&.id, review_note: @options[:note])
      end

      def retire(row)
        raise Conflict unless row.status == "active"

        row.update!(status: "retired", retired_at: Time.current, retired_by_id: @account.id)
      end
    end
  end
end
