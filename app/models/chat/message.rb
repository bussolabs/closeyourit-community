# frozen_string_literal: true

module Chat
  # Messaggio di una conversazione. author opzionale (nullify): il thread sopravvive alla cancellazione
  # dell'autore. Soft delete via deleted_at (render "messaggio eliminato" senza spezzare la timeline).
  # Le risorse taggate vivono in Chat::MessageReference; gli allegati via Attachable (has_many_attached
  # :files). Contenuto minimo richiesto: testo o allegato (il token di una risorsa taggata sta nel body).
  class Message < ApplicationRecord
    include Attachable

    belongs_to :conversation, class_name: "Chat::Conversation", inverse_of: :messages
    belongs_to :author, class_name: "Accounts::Account", optional: true
    belongs_to :puck_author, class_name: "Coworkers::Puck", optional: true, inverse_of: false
    belongs_to :organization, class_name: "Organizations::Organization"

    has_many :references, class_name: "Chat::MessageReference", inverse_of: :message, dependent: :destroy
    has_many :room_files, -> { select(*Coworkers::RoomFile::METADATA).order(:position) },
             class_name: "Coworkers::RoomFile", inverse_of: :message, dependent: :delete_all

    normalizes :body, with: ->(value) { value.to_s.strip.presence }

    validate :organization_matches_conversation
    validate :author_belongs_to_organization
    validate :human_coworker_author, on: :create
    validate :content_present

    scope :chronological, -> { order(:created_at, :id) }
    scope :kept, -> { where(deleted_at: nil) }

    def deleted? = deleted_at.present?

    def soft_delete!
      update!(deleted_at: Time.current)
    end

    private

    # Mac receipts live on room events. No person can post as a Puck.
    def human_coworker_author
      errors.add(:puck_author_id, :invalid) if puck_author_id
      errors.add(:author, :invalid) if conversation&.kind_coworker? && !author&.human?
    end

    # Un messaggio deve portare almeno testo o un allegato (una risorsa taggata lascia il suo token nel
    # body → body presente). Un messaggio soft-deleted è esente (il body viene svuotato).
    def content_present
      return if deleted?
      return if body.present? || files.attached?
      return if conversation&.kind_coworker? && (coworker_ticket_id.present? || room_files.any?)

      errors.add(:base, :empty)
    end

    def organization_matches_conversation
      return if conversation.blank? || organization_id.blank?

      errors.add(:organization, :mismatch) if organization_id != conversation.organization_id
    end

    # Anti-BOLA: se presente, l'autore dev'essere membro dell'org della conversazione.
    def author_belongs_to_organization
      org_id = conversation&.organization_id
      return if org_id.blank? || author.blank?
      return if Connections::Membership.exists?(account_id: author.id, organization_id: org_id)

      errors.add(:author, :not_member)
    end
  end
end
