# frozen_string_literal: true

module Coworkers
  module Rooms
    class Operation < ApplicationService
      def initialize(account:, organization:, channel:, **options)
        @account = account
        @organization = organization
        @channel = channel
        @options = options
      end

      def call
        return unavailable if @options[:storage] && ![ History, Post, Download, Favorite ].include?(self.class)
        return unavailable unless @account && @organization && @channel.is_a?(String)

        # Rails filters input/query parameters. SQL debug logging can still include the bound text.
        Rails.logger.silence(Logger::INFO) { execute }
      rescue ActiveRecord::RecordNotFound
        unavailable
      end

      private

      def execute
        ApplicationRecord.uncached do
          Room.transaction(requires_new: true) do
            lock_audience if writing?
            @directory = Directory.new(account: @account, organization: @organization, storage: @options[:storage])
            @entry = @directory.find(@channel)
            next unavailable unless @entry

            @routing = if @options[:storage]
              Storage::ROUTING
            else
              Routing.new(account: @account, organization: @organization, entry: @entry, directory: @directory)
            end
            @audience = Audience.new(account: @account, organization: @organization, entry: @entry, routing: @routing)
            if @options[:storage] && (@audience.people.map(&:id) - @options[:storage].account_ids).any?
              next unavailable
            end
            if writing?
              @message_id = @audience.message_id(@options[:token])
              next unavailable unless @message_id
            end
            perform
          end
        end
      end

      def writing? = true

      def authorized_messages
        room = Room.find_by(organization: @organization, identity: @entry.identity)
        return Chat::Message.none unless room

        conversation = Chat::Conversation.kind_coworker.where(organization: @organization, contextable: room).select(:id)
        rows = ticket_access.readable(Chat::Message.kept.where(organization: @organization, conversation_id: conversation))
        return rows unless @entry.team?

        recipients = Connections::CoworkerRecipient.where(team_membership_id: @entry.team_membership_id)
        rows.where(id: recipients.select(:message_id))
      end

      def ticket_access
        @ticket_access ||= TicketAccess.new(account: @account, organization: @organization, entry: @entry, audience: @audience)
      end

      def lock_audience
        Connections::CoworkerMembership.internal(@organization).lock("FOR UPDATE OF connections_memberships")
                                       .find_by!(account_id: @account.id)
        kind, id = @channel.to_s.split("-", 2)
        team_id = case kind
        when "team" then id
        when "puck" then Puck.where(organization: @organization).where(id:).pick(:team_id)
        end
        Team.where(organization: @organization).lock("FOR SHARE").find(team_id) if team_id
      end

      def room
        @room ||= Room.find_or_create_by!(organization: @organization, identity: @entry.identity) do |record|
          record.assign_attributes(@entry.room_attributes)
        end
      end

      def unavailable
        Result.err(AppError.new("Conversation unavailable", code: "R404-COWORKERS-021", status: :not_found))
      end
    end
  end
end
