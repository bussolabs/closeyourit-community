# frozen_string_literal: true

module Ingest
  # CYRA-735 — la rimozione dei dati personali dal dato in ingresso, in un punto solo. Il backend è
  # l'autorità PII: ri-scruba anche quando il client ha già scrubato a monte (difesa in profondità).
  # La applicano i tre canali che portano testo scritto dalle persone — errori, log, campioni dei
  # server — più il canale performance, che sovrascrive il criterio di chiave (vedi sotto).
  #
  # Prima viveva compiuta solo nel canale errori: i log redigevano le sole chiavi dei dati strutturati
  # e lasciavano intatto il testo del messaggio, i campioni dei server non redigevano niente pur
  # trasportando i log di sistema della macchina, che è la sorgente di testo più libera del prodotto.
  #
  # Denylist canonica condivisa con gli SDK: closeyourit-docs/decisions/2026-07-09-pii-scrub-parity.md.
  module PiiScrubbing
    REDACTED = "[FILTERED]"
    # Never retain an unscanned suffix or a credential split at the scan boundary. CYRA-1142
    SECRET_SCAN_MAX_BYTES = 64 * 1024
    SCAN_LIMIT_REDACTED = "[FILTERED:scan_limit]"

    # Chiavi il cui valore va redatto (autorità PII backend). La decisione è una sola, #sensitive_name?,
    # e legge due elenchi.
    #
    # Parole lunghe: contano ovunque nel nome, così `userpassword`, `user_email` e `authToken` cadono
    # anche scritti tutti attaccati. Ci sono anche le forme attaccate più comuni delle parole brevi
    # (`cardholder`, `userpin`): scritte così oggi si redigono e devono continuare. CYRA-1255
    SENSITIVE_KEY = /pass|secret|token|bearer|api[_-]?key|apikey|authorization|cookie|csrf|session|credit|iban|e[_-]?mail|phone|telephone|mobile|birth|passport|credential|private[_-]?key|access[_-]?key|jwt|card(?:holder|number|num|no)|pin(?:code|number)|userpin/i

    # Parole brevi: contano solo come parola intera del nome, perché dentro un'altra parola sono quasi
    # sempre innocue — `span_id` contiene "pan", `mapping` e `shipping` contengono "pin", `author`
    # contiene "auth", `company` contiene "pan". CYRA-1255
    SENSITIVE_WORD = /\A(?:pin|pan|card|cvv|dob|ssn|mail|auth|otp)\z/i

    # I confini di parola del nome: separatori, cifre e maiuscole in mezzo (`privateKey`, `userPIN`,
    # `PINCode` si leggono come `private_key`, `user_pin`, `pin_code`).
    NAME_WORD_BOUNDARY = /[^a-z]+/
    CAMEL_CASE_BOUNDARY = /([a-z\d])([A-Z])|([A-Z]+)([A-Z][a-z])/

    # La decisione comune, usabile anche da chi non include il modulo (il canale delle tracce).
    def self.sensitive_name?(key)
      name = key.to_s
      return true if SENSITIVE_KEY.match?(name)

      words = name.gsub(CAMEL_CASE_BOUNDARY) { "#{Regexp.last_match(1) || Regexp.last_match(3)}_#{Regexp.last_match(2) || Regexp.last_match(4)}" }
      words.downcase.split(NAME_WORD_BOUNDARY).any? { |word| SENSITIVE_WORD.match?(word) }
    end

    # Header sempre redatti per NOME (oltre a quelli che matchano SENSITIVE_KEY): autenticazione e
    # indirizzo di chi ha chiamato.
    SENSITIVE_HEADER_NAMES = %w[
      authorization proxy-authorization cookie set-cookie x-api-key x-auth-token
      x-forwarded-for x-real-ip true-client-ip forwarded
    ].freeze
    SENSITIVE_HEADER = /\A(?:#{Regexp.union(SENSITIVE_HEADER_NAMES).source})\z/i

    # Chiavi il cui valore è l'indirizzo di una pagina: strippane la query (può contenere token/email).
    URL_KEY = /\A(url|uri|href|location|referer|referrer)\z/i

    # Free-text rules preserve the surrounding message.

    # 1. "chiave=valore". Il valore si ferma al punto interrogativo oltre che a spazio, & e #:
    # `url=https://x/a?token=SECRET` è una chiave innocua che si porta dietro una query sensibile, e
    # senza quella fermata il token uscirebbe in chiaro dentro il match della chiave innocua.
    INLINE_ASSIGNMENT = /([\w.\-]+)=([^\s&#?]+)/

    # 2. Intestazione scritta col due punti ("Authorization: Bearer …", "Cookie: a=1; sid=…"). Il
    # valore si prende fino a fine RIGA, non fino al primo spazio: uno schema di autenticazione è
    # fatto di due parole e un cookie di più coppie separate da punto e virgola — fermarsi prima
    # lascerebbe in chiaro proprio il segreto.
    HEADER_IN_TEXT = /\b(#{Regexp.union(SENSITIVE_HEADER_NAMES).source}):([ \t]*)([^\r\n]*)/i

    # 3. Dato strutturato citato dentro il testo (il corpo di una richiesta finito nel log):
    # `"password": "hunter2"`. Qui si riconosce solo la chiave; il valore lo legge #quoted_value_end,
    # perché può essere un blocco annidato o un elenco (`"token": {"value": "…"}`) che una regex non
    # sa chiudere (CYRA-1123). Le barre prima delle virgolette sono lo stesso dato citato dentro un
    # altro testo (`{\"password\":\"hunter2\"}`): la chiave deve averne quante la sua chiusura.
    # Il nome può contenere escape Unicode (`to`, la `k` scritta come barra-u-006b, `en` è `token`
    # per chi decodifica il dato): #quoted_key_name li decodifica prima di confrontarlo con la denylist.
    QUOTED_KEY = /(\\*)"((?:[\w.\-]|\\+u\h{4})+)\1"(\s*:\s*)/
    # Una sequenza di escape Unicode nel nome di una chiave, con le barre di qualunque livello.
    UNICODE_ESCAPES = /(?:\\+u\h{4})+/

    # Tetto della lettura di un valore citato: oltre, il valore si considera aperto e si redige fino
    # alla fine del testo. Tiene lineare il costo anche su un messaggio enorme.
    QUOTED_VALUE_SCAN_MAX_BYTES = 64 * 1024
    # Byte che la lettura riconosce: le parentesi di blocco ed elenco (+1 apre, -1 chiude), la
    # virgoletta e la barra che la può precedere.
    QUOTED_BLOCK_DEPTH = { "{".ord => 1, "[".ord => 1, "}".ord => -1, "]".ord => -1 }.freeze
    QUOTE_BYTE = '"'.ord
    BACKSLASH_BYTE = "\\".ord

    # 4. Indirizzo email scritto per intero. Il TLD non può essere un suffisso di unit systemd: nei
    # log di sistema un servizio a istanze si scrive `getty@tty1.service`, con la stessa forma di un
    # indirizzo — redigerlo renderebbe illeggibile proprio la sorgente più libera che copriamo. Il TLD
    # dev'essere alfabetico, così `root@10.0.0.9` resta leggibile: è una macchina, non una persona.
    SYSTEMD_UNIT_SUFFIX = /(?:service|socket|mount|timer|target|device|swap|path|slice|scope|automount)/
    EMAIL_IN_TEXT = /\b[\w.+\-]+@[\w\-]+(?:\.[\w\-]+)*\.(?!#{SYSTEMD_UNIT_SUFFIX}\b)[a-z]{2,24}\b/i

    # 5. Match specific formats. Remove incomplete private key blocks through the end of the string.
    SECRET_SHAPES = {
      "private_key" => /-----BEGIN ((?:[A-Z0-9]+ )*)PRIVATE KEY-----.*?(?:-----END \1PRIVATE KEY-----|\z)/m,
      "github_token" => /\b(?:gh[pousr]_[A-Za-z0-9]{36,255}|github_pat_[A-Za-z0-9_]{22,255})\b/,
      "slack_token" => /\bxox[abposr]-[A-Za-z0-9][A-Za-z0-9-]{8,}[A-Za-z0-9]/,
      "slack_webhook" => %r{\bhttps://hooks\.slack\.com/services/[A-Za-z0-9]+/[A-Za-z0-9]+/[A-Za-z0-9]+},
      "aws_access_key" => /\b(?:AKIA|ASIA)[A-Z0-9]{16}\b/,
      "google_api_key" => /\bAIza[A-Za-z0-9_\-]{35}(?![A-Za-z0-9_\-])/,
      "anthropic_key" => /\bsk-ant-[A-Za-z0-9_\-]{20,}/,
      "openai_key" => /\bsk-(?:(?:proj|svcacct|admin)-[A-Za-z0-9_\-]{20,}|[A-Za-z0-9]{32,}\b)/,
      # CloseYourIt keys may include a type before the random suffix.
      "closeyourit_token" => /\bcyi_(?:[a-z]{1,2}_)?[A-Za-z0-9]{40}\b/,
      "jwt" => /\beyJ[A-Za-z0-9_\-]{8,}\.eyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}/
    }.freeze

    # 6. Scrub URL passwords before email matching to preserve the host.
    URL_PASSWORD = %r{\b([a-z][a-z0-9+.\-]*://[^\s/:@]*:)[^\s/@]+(?=@)}i
    URL_PASSWORD_KIND = "url_password"

    # 7. Match home directories at path boundaries, excluding shared folders and web routes.
    HOME_PATH = %r{(?:(?<=file://)|(?<![\w.~/\-]))/(?:Users|home)/(?!Shared/)[^/\s"'<>:()\[\]{},;]+(?=/)}
    HOME = "~"

    # Typed placeholders survive subsequent passes.
    TYPED_PLACEHOLDER = /\A\[FILTERED:[a-z0-9_]+\]\z/
    # Keep only headers already fully redacted, with an optional authentication scheme.
    TYPED_HEADER_VALUE = /\A(?:(?i:Bearer|Token|Basic|Bot)[ \t]+)?\[FILTERED:[a-z0-9_]+\][ \t]*\z/

    # A typed label keeps the type available to the viewer.
    def self.placeholder_for(kind) = "[FILTERED:#{kind}]"

    # Source maps use the same normalized paths as error frames.
    def self.scrub_home_paths(text) = text.gsub(HOME_PATH, HOME)

    # Applica lo scrub a qualsiasi valore: Hash → chiave per chiave, Array → ricorsione, scalari
    # invariati (il testo libero si redige con #scrub_message, che è una scelta del chiamante).
    def scrub_value(value)
      case value
      when Hash  then scrub_hash(value)
      when Array then value.map { |element| scrub_value(element) }
      else value
      end
    end

    def scrub_hash(hash)
      hash.each_with_object({}) do |(key, value), acc|
        acc[key] = scrub_entry(key, value)
      end
    end

    # Punto di variazione: il canale performance aggiunge il ramo per il testo SQL (che va
    # templatizzato, non redatto) chiamando `super` per il resto.
    def scrub_entry(key, value)
      if sensitive_key?(key)
        REDACTED
      elsif url_key?(key) && value.is_a?(String)
        strip_query(value)
      else
        scrub_value(value)
      end
    end

    # Punto di variazione: il canale performance scruba TUTTO il payload (non solo le sezioni libere)
    # e per questo ancora la denylist al segmento intero della chiave — `span_id` contiene "pan",
    # `mapping` contiene "pin", e redarli romperebbe la correlazione fra campione e richiesta.
    def sensitive_key?(key)
      PiiScrubbing.sensitive_name?(key)
    end

    def url_key?(key)
      URL_KEY.match?(privacy_key(key))
    end

    # Collision suffixes must not bypass exact-name privacy rules, including repeated cleaning.
    # Treat client-supplied numbered names identically so the rule survives serialization. CYRA-1218
    def privacy_key(key)
      key.to_s.sub(/(?:_(?:[2-9]|[1-9]\d+))+\z/, "")
    end

    # Redige gli header il cui NOME matcha la denylist o è un noto header di autenticazione/indirizzo.
    def scrub_headers(headers)
      headers.each_with_object({}) do |(name, value), acc|
        acc[name] = sensitive_header?(name) ? REDACTED : value
      end
    end

    def sensitive_header?(name)
      SENSITIVE_HEADER.match?(privacy_key(name)) || sensitive_key?(name)
    end

    # Redige i soli parametri sensibili di una query string, preservando la struttura.
    def scrub_query_string(query)
      query.split("&").map do |pair|
        key = pair.split("=", 2).first
        sensitive_key?(key) ? "#{key}=#{REDACTED}" : pair
      end.join("&")
    end

    # Rimuove la query (token/email) da un indirizzo, tenendo schema, host e percorso.
    def strip_query(url)
      return url unless url.is_a?(String) && url.include?("?")

      url.split("?", 2).first
    end

    # Scan recognizable values first, then whole headers before individual fields.
    def scrub_message(message)
      return message unless message.is_a?(String)

      redacted = scrub_secrets(message)
      redacted = redacted.gsub(HEADER_IN_TEXT) do
        name, space, value = Regexp.last_match.captures
        TYPED_HEADER_VALUE.match?(value) ? Regexp.last_match(0) : "#{name}:#{space}#{REDACTED}"
      end
      redacted = scrub_quoted_values(redacted)
      redacted = redacted.gsub(INLINE_ASSIGNMENT) do
        key, value = Regexp.last_match.captures
        sensitive_key?(key) && !TYPED_PLACEHOLDER.match?(value) ? "#{key}=#{REDACTED}" : Regexp.last_match(0)
      end
      redacted.gsub(EMAIL_IN_TEXT, REDACTED)
    end

    # These rules also apply where the structured field policy differs, including metrics.
    def scrub_secrets(text)
      return text unless text.is_a?(String)
      return SCAN_LIMIT_REDACTED if text.bytesize > SECRET_SCAN_MAX_BYTES

      redacted = SECRET_SHAPES.reduce(text) do |current, (kind, shape)|
        current.gsub(shape, PiiScrubbing.placeholder_for(kind))
      end
      redacted = redacted.gsub(URL_PASSWORD) { "#{Regexp.last_match(1)}#{PiiScrubbing.placeholder_for(URL_PASSWORD_KIND)}" }
      PiiScrubbing.scrub_home_paths(redacted)
    end

    private

    # Forma 3: sotto una chiave sensibile il valore citato — testo, blocco o elenco — diventa UN
    # segnaposto. Sotto una chiave innocua la lettura riprende subito dopo la chiave, così i segreti
    # dentro il suo blocco (o dentro un testo che ne cita un altro) cadono uno per uno e il resto
    # resta leggibile. Numeri, booleani e null restano come sono. Si lavora a byte: i delimitatori
    # sono tutti ASCII, e un indice a caratteri su testo non ASCII renderebbe quadratica la lettura.
    def scrub_quoted_values(text)
      out = String.new(capacity: text.bytesize, encoding: text.encoding)
      position = 0
      while (key_start = text.byteindex(QUOTED_KEY, position))
        match = Regexp.last_match
        key_end = key_start + match[0].bytesize
        out << text.byteslice(position, key_end - position)
        position = key_end
        next unless sensitive_key?(quoted_key_name(match[2]))

        value_end = quoted_value_end(text, position, match[1].bytesize)
        next unless value_end

        quote = %(#{match[1]}")
        # Preserve the type across repeated filtering.
        next if typed_quoted_value?(text.byteslice(position, value_end - position), quote)

        out << quote << REDACTED << quote
        position = value_end
      end
      out << text.byteslice(position, text.bytesize - position)
    end

    def typed_quoted_value?(value, quote)
      value.bytesize > 2 * quote.bytesize && value.start_with?(quote) && value.end_with?(quote) &&
        TYPED_PLACEHOLDER.match?(value.byteslice(quote.bytesize, value.bytesize - 2 * quote.bytesize))
    end

    # Il nome della chiave come lo legge chi decodifica il dato. Una sequenza di escape si decodifica
    # tutta insieme, come UTF-16: un carattere fuori dal piano base è una coppia di escape. Un escape
    # malformato diventa un carattere sostitutivo, mai un errore che fermerebbe la raccolta. Il nome
    # passa prima in UTF-8, così un testo in un'altra codifica non rende incompatibile la sostituzione.
    def quoted_key_name(raw)
      utf8 = raw.encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
      utf8.gsub(UNICODE_ESCAPES) do |escapes|
        units = escapes.scan(/u(\h{4})/).map { |(hex)| hex.to_i(16) }
        units.pack("n*").force_encoding(Encoding::UTF_16BE)
             .encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
      end
    end

    # Fine (in byte) del valore citato che comincia a `start`, o nil se lì non c'è un testo, un blocco
    # o un elenco. Legge byte per byte contando le parentesi fuori dalle stringhe, perché una graffa
    # dentro un testo non chiude niente. Un valore che non si chiude — il testo è stato tagliato prima
    # del filtro — o che supera il tetto finisce alla fine del testo: un segreto non esce mai a metà.
    #
    # Le virgolette di questo livello hanno davanti `level` barre (0 nel dato nudo, 1 quando è citato
    # dentro un testo, 3 al livello sotto): a ogni livello ogni barra raddoppia e se ne aggiunge una.
    # Un delimitatore ha quindi davanti `level` barre più un numero di coppie multiplo di quel
    # raddoppio; con un altro numero è una virgoletta del contenuto.
    def quoted_value_end(text, start, level)
      quote = %(#{"\\" * level}")
      in_string = text.byteslice(start, quote.bytesize) == quote
      return unless in_string || QUOTED_BLOCK_DEPTH[text.getbyte(start)] == 1

      from = in_string ? start + quote.bytesize : start
      scan_quoted_value(text, from, level, in_string) || text.bytesize
    end

    # La lettura vera e propria: torna la fine del valore, o nil se entro il tetto non si chiude.
    # Fuori dalle stringhe la profondità torna a zero solo alla chiusura del blocco, perché il primo
    # byte letto di un blocco è la sua parentesi d'apertura.
    def scan_quoted_value(text, from, level, in_string)
      period = 2 * (level + 1)
      depth = 0
      backslashes = 0
      text.byteslice(from, QUOTED_VALUE_SCAN_MAX_BYTES).each_byte.with_index(from) do |byte, index|
        if byte == BACKSLASH_BYTE
          backslashes += 1
          next
        end

        if byte == QUOTE_BYTE && backslashes % period == level
          in_string = !in_string
          return index + 1 if !in_string && depth.zero?
        elsif !in_string
          depth += QUOTED_BLOCK_DEPTH.fetch(byte, 0)
          return index + 1 if depth.zero?
        end
        backslashes = 0
      end
      nil
    end
  end
end
