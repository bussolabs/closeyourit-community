# frozen_string_literal: true

module Cli
  module V1
    module Coworkers
      # This boundary only archives human messages. Never include CoworkerApi or LocalApi here.
      class ChatsController < Cli::V1::BaseController
        Rooms = ::Coworkers::Rooms
        UUID = /\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z/

        prepend_before_action :require_tls
        before_action :authorize_storage
        before_action :validate_request
        around_action :account_locale

        def index
          entries = Rooms::Directory.new(**context).entries
          return unavailable if entries.empty?

          rooms = entries.map do |entry|
            { channel: entry.channel, kind: entry.kind, title: label(entry.title) || entry.channel,
              team_name: label(entry.team_name), favorite: entry.favorite? }
          end
          render_ok({ account_id: Current.account.id, organization_id: Current.organization.id,
                      organization_name: label(Current.organization.name) || Current.organization.id, rooms: })
        end

        def show
          resolve(Rooms::History, before: query["before"], receipt: query["receipt"]) do |page|
            render_ok({ channel:, token: page.token, recipients: page.recipients.map { |name| human_name(name) }, before: page.before,
                        messages: page.messages.map { |row| serialize(row, page.tickets) } })
          end
        end

        def create
          resolve(Rooms::Post, token: form["token"], body: form["input"], count: form["input_count"],
                  files: form["input_files"], mention: "inform") do |message|
            render_created({ id: message.id, channel: })
          end
        end

        def favorite
          resolve(Rooms::Favorite, token: form["token"], selected: form["selected"]) { render_no_content }
        end

        def download
          resolve(Rooms::Download, file_id: params[:id]) do |file|
            response.headers["Content-Security-Policy"] = "default-src 'none'; sandbox"
            send_data file.payload, filename: filename(file.filename), type: "application/octet-stream", disposition: "attachment"
          end
        end

        private

        def require_tls
          response.headers["Cache-Control"] = "no-store"
          response.headers["Referrer-Policy"] = "no-referrer"
          response.headers["X-Content-Type-Options"] = "nosniff"
          unavailable unless request.ssl?
        end

        def authorize_storage
          @storage = Rooms::Storage.for_request(request)
          unavailable unless @storage
        end

        def account_locale(&action)
          I18n.with_locale(Current.account.effective_locale, &action)
        end

        def context = { account: Current.account, organization: Current.organization, storage: @storage }
        def channel = request.path_parameters[:channel]
        def query = request.query_parameters
        def form = request.request_parameters

        def validate_request
          valid = case action_name
          when "index" then query.empty? && form.empty?
          when "download" then query.empty? && form.empty? && UUID.match?(params[:id])
          when "show" then form.empty? && valid_selector?
          when "create" then query.empty? && valid_post?
          when "favorite" then query.empty? && valid_favorite?
          end
          render_error("R422-COWORKERS-021", "Invalid chat request", status: :unprocessable_content) unless valid
        end

        def valid_selector?
          query.size <= 1 && query.all? { |key, id| %w[before receipt].include?(key) && id.is_a?(String) && UUID.match?(id) }
        end

        def valid_post?
          request.media_type == "multipart/form-data" &&
            form.except("input", "input_count", "input_files", "token").empty? &&
            %w[input input_count token].all? { |key| form[key].is_a?(String) }
        end

        def valid_favorite?
          form.except("selected", "token").empty? && form["token"].is_a?(String) && [ true, false ].include?(form["selected"])
        end

        def resolve(service, **options)
          result = service.call(**context, channel:, **options)
          return yield(result.value) if result.ok?

          error = result.error
          render_error(error.code, error.message, status: error.status)
        end

        # Web history may contain deleted authors and multiline labels. Keep names display-only.
        def label(value)
          value.to_s.gsub(/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/, " ").gsub(/\A[[:space:]]+|[[:space:]]+\z/, "").presence
        end

        def human_name(value) = label(value) || I18n.t("member.coworker_chat.former")

        def filename(name)
          name.gsub(/[\p{Zl}\p{Zp}]/, " ").sub(/\A[[:space:]]+/, "_")
        end

        def serialize(row, tickets)
          files = row.room_files.map { |file| { id: file.id, name: filename(file.filename), size: file.byte_size } }
          body = row.body
          if body.nil? && files.empty?
            ticket = tickets[row.coworker_ticket_id] || raise(ActiveRecord::RecordNotFound)
            body = ticket.code
          end
          { id: row.id, body:, mine: row.author_id == Current.account.id, author: human_name(row.author&.name),
            created_at: row.created_at.utc.iso8601(6), files: }
        end

        def unavailable
          render_error("R404-COWORKERS-021", "Conversation unavailable", status: :not_found)
        end
      end
    end
  end
end
