# frozen_string_literal: true

module Coworkers
  module Rooms
    class Post < Operation
      LIMIT = 8_000
      attr_reader :message_id

      # The ordinary chat controller never authorizes or broadcasts a Coworkers post.
      def permits?(conversation, author)
        @conversation && conversation.equal?(@conversation) && author == @account
      end

      def populate(message)
        message.id = message_id
        message.assign_attributes(@selection)
        @files.each { |attrs| message.room_files.build(attrs) }
      end

      private

      def lock_audience
        # Follow the same device, membership and team lock order as receipt and revocation.
        Device.macs.live.where(account: @account, organization: @organization).lock("FOR SHARE").pick(:id) unless @options[:storage]
        super
      end

      def perform
        body = message_text
        return invalid unless body
        if @options[:storage]
          return unavailable unless @options[:mention] == "inform" && @options[:action].nil? && @options[:ticket_token].nil?

          @selection = {}
          @destination = nil
        else
          @selection = ticket_access.selection(@options[:ticket_token])
          @destination = @routing.selection(@options[:mention], body, @selection[:coworker_project_id])
          return unavailable if @options[:action] && !@destination
        end

        @files = Uploads.new(files: @options[:files], count: @options[:count]).attributes
        return invalid if body.strip.blank? && @selection.empty? && @files.empty?

        record(body)
      rescue Uploads::Invalid
        Result.err(AppError.new(I18n.t("member.coworker_chat.upload_invalid"), code: "R422-COWORKERS-022"))
      ensure
        @conversation = nil
        @files = nil
      end

      def message_text
        body = @options[:body] || ""
        return unless body.is_a?(String) && body.valid_encoding? && !body.include?("\0") && body.length <= LIMIT
        return body if @options[:action].nil?
        return unless @options[:action] == "status_v1" && body.empty? && @options[:ticket_token].nil?
        return unless @options[:files].nil? || @options[:files] == []

        I18n.t("member.coworker_chat.ask_status")
      end

      def record(body)
        room.lock!
        @conversation = room.conversation || room.create_conversation!(kind: :coworker, organization: @organization, created_by: @account)
        previous = @conversation.messages.find_by(id: message_id)
        if previous
          return unavailable unless replay?(previous, body)

          return Result.ok(previous)
        end
        result = Chat::PostMessage.call(conversation: @conversation, author: @account, params: { body: }, coworker_post: self)
        deliver(result.value) if result.ok? && @entry.team?
        Turn.open_for(result.value, puck_id: @destination&.fetch(:recipient_id)) if result.ok? && asks_model?(body)
        if result.ok? && @destination
          RoomEvent.create!(**@destination, action: @options[:action], organization_id: @organization.id, account_id: @account.id,
                            team_id: @entry.team_id, message: result.value)
        end
        result
      end

      # The director, a team lead and a single colleague answer the person's own words. Attached files are material for them, and
      # without words nobody is asked. A message with a ticket keeps the approved plan path.
      def asks_model?(body)
        return false if @options[:storage] || @options[:mention] == "inform" || @options[:action] || body.strip.blank?

        @entry.director? || (@destination.present? && @selection.empty?)
      end

      def replay?(previous, body)
        return false if previous.deleted? || previous.author_id != @account.id
        # A structured question has no user text. Its localized display label may have changed.
        return false if @options[:action].nil? && previous.body != body.strip.presence
        return false unless previous.coworker_ticket_id == @selection[:coworker_ticket_id]
        return false unless authorized_messages.exists?(id: previous.id)
        recorded = RoomEvent.find_by(message_id: previous.id)
        return false unless recorded&.action == @options[:action]
        return false unless recorded&.slice(:device_id, :recipient_id, :recipient_identity, :routing)&.symbolize_keys == @destination

        previous.room_files.map(&:signature) == @files.map { |attrs| attrs.values_at(:filename, :content_type, :byte_size, :digest) }
      end

      def deliver(message)
        ids = @options[:action] ? [ @entry.team_membership_id ] : @audience.ids
        Connections::CoworkerRecipient.insert_all!(ids.map { |id| { team_membership_id: id, message_id: message.id } })
      end

      def invalid
        Result.err(AppError.new(I18n.t("member.coworker_chat.invalid"), code: "R422-COWORKERS-021"))
      end
    end
  end
end
