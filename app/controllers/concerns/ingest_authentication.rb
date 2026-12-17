# frozen_string_literal: true

# Autenticazione dell'ingest Sentry via DSN public key (NON segreta, viaggia negli SDK). La chiave
# arriva dall'header X-Sentry-Auth (sentry_key=...) o dal query param ?sentry_key=. Pinna org+project
# su Current e verifica che il token appartenga al :project_id del path (anti-confusione/BOLA).
module IngestAuthentication
  extend ActiveSupport::Concern
  include OrganizationSuspension
  include RequestBodyLimit

  private

  def authenticate_ingest!
    token = resolve_dsn_token
    # expired? è ridondante col filtro .active di resolve_dsn_token (difesa in profondità, CYRA-716):
    # una DSN scaduta non autentica, esattamente come una revocata.
    if token.nil? || token.expired? || !ingest_project_matches?(token)
      return render_error("R401-AUTH-001", "Missing or invalid DSN", status: :unauthorized)
    end

    Current.api_token = token
    Current.project = token.project
    Current.organization = token.project.organization

    # CYRA-722 — la DSN pubblica non è un'eccezione: un'organizzazione sospesa non riceve dati da
    # nessun canale, nemmeno da quello che gli SDK browser portano in chiaro.
    return if reject_suspended_organization!

    unless token.scope?(:ingest)
      Rails.logger.warn({ event: "auth.unauthorized", project_id: token.project_id, reason: "ingest_scope_required" }.to_json)
      return render_error("R403-AUTH-001", "Ingest scope required", status: :forbidden)
    end

    token.update_column(:last_used_at, Time.current) if token.stale_usage?
  end

  # Difesa browser AGGIUNTIVA del public ingest (CYRA-109), MAI un'autenticazione. Se il progetto ha
  # dichiarato un'allowlist di origini e la richiesta porta un header Origin (= browser) non elencato,
  # rifiuta con 403 e un errore chiaro. Le richieste SENZA Origin (client non-browser: SDK server, CI)
  # e la lista vuota non vengono mai bloccate. Da montare come before_action DOPO l'autenticazione
  # (Current.project pinnato). L'enforcement vive qui, non in CORS (che resta permissivo per consegnare
  # comunque l'errore al browser).
  def enforce_origin_allowlist!
    origin = request.headers["Origin"].presence
    return if origin.nil?
    return if Current.project.blank?
    return if Current.project.origin_allowed?(origin)

    render_error("R403-INGEST-002", "Origin not allowed for this project", status: :forbidden)
  end

  # CYRA-1249 — past the project's daily data limit the request is refused and the organization is told
  # once a day. Mounted after authentication, before the admission header.
  def enforce_daily_ingest_limit!
    project = Current.project
    return if project.blank?
    return if Ingest::DailyVolume.admit?(project:, bytes: ingest_body_bytes)

    if Ingest::DailyVolume.first_refusal?(project:)
      Projects::IngestLimitNotifyJob.perform_later(project.id, Time.current.utc.to_date.iso8601)
    end
    response.set_header("Retry-After", Ingest::DailyVolume.seconds_until_reset.to_s)
    render_error("R429-INGEST-002", "Daily data limit reached for this project", status: :too_many_requests)
  end

  # The declared size, or the bytes received when none is declared (chunked), measured up to 5 MB.
  def ingest_body_bytes
    declared = request.get_header("CONTENT_LENGTH")
    return declared.to_i if declared.present? && !request.has_header?("HTTP_TRANSFER_ENCODING")

    received_body_bytes(5.megabytes)
  end

  # Emitted only after all admission callbacks succeed; never trust a request-side copy.
  def mark_ingest_authorized!
    response.set_header("X-CloseYourIt-Ingest-Authorized", "true")
  end

  # Only the gateway-generated header identifies a delivery. The ordinary request ID can be client-supplied.
  GATEWAY_SECRET_HEADER = "X-CloseYourIt-Gateway-Secret"
  GATEWAY_DELIVERY_HEADER = "X-CloseYourIt-Request-Id"
  GATEWAY_DELIVERY_ID = /\A[A-Za-z0-9._:-]{1,255}\z/

  def admit_gateway_delivery!
    delivery_id = request.headers[GATEWAY_DELIVERY_HEADER].to_s
    @gateway_delivery_id = (delivery_id if GATEWAY_DELIVERY_ID.match?(delivery_id) && trusted_gateway?)
  end

  def gateway_delivery_id = @gateway_delivery_id

  def stamp_delivery_ids(items, key: "event_id", format: :uuid)
    ::Ingest::DeliveryIdentity.stamp(items, key:, format:, delivery_id: gateway_delivery_id, project: Current.project)
  end

  def trusted_gateway?
    expected = ENV["INGEST_GATEWAY_SECRET"].to_s
    given = request.headers[GATEWAY_SECRET_HEADER].to_s
    return false if expected.blank? || given.blank?

    ActiveSupport::SecurityUtils.fixed_length_secure_compare(
      OpenSSL::Digest::SHA256.digest(given), OpenSSL::Digest::SHA256.digest(expected)
    )
  end

  def resolve_dsn_token
    key = sentry_key
    key && Projects::Token.active.find_by(public_key: key)
  end

  def ingest_project_matches?(token)
    identifier = request.path_parameters[:project_id].to_s
    identifier == token.project_id.to_s || identifier == token.project.sentry_project_id.to_s
  end

  def sentry_key
    query_key = request.query_parameters["sentry_key"].presence
    return nil if query_key && header_key && query_key != header_key

    header_key || query_key
  end

  def header_key
    raw = request.headers["X-Sentry-Auth"] || request.authorization
    raw && raw[/sentry_key=([0-9a-f]+)/i, 1]
  end
end
