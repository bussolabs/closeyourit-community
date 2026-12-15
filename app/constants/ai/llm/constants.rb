# frozen_string_literal: true

module Ai
  module Llm
    # Parametri del fornitore generativo: LiteLLM davanti a vLLM sul server AI di casa (CYRA-765).
    # Nessun magic value nei service (rules/constants.md).
    module Constants
      # Alias LiteLLM (config del proxy sul DGX), non un nome HuggingFace. `vlm-fast` è Qwen3.8-27B
      # SENZA ragionamento: con `vlm` il modello spende il budget di token a pensare e risponde vuoto
      # (misurato il 2026-09-02: 1200 token di reasoning, zero testo). Un alias sbagliato dà
      # 400 "Invalid model name", non un errore di rete.
      MODEL = "vlm-fast"

      # Whisper alias on the gateway; it accepts only 16 kHz mono PCM WAV (verified 2026-10-01). CYRA-908
      TRANSCRIPTION_MODEL = "whisper"

      # Prosa per un umano (assistente): un po' di varietà. Estrazioni strutturate: nessuna.
      TEMPERATURE = 0.2
      STRUCTURED_TEMPERATURE = 0.0

      MAX_OUTPUT_TOKENS = 1024
      STRUCTURED_MAX_OUTPUT_TOKENS = 2048

      # The most a request may cost, reserved before it reaches the model (CYRA-1125, Ai::TokenEstimate).
      # Text counts one token per UTF-8 byte: a token is never shorter than a byte, so the estimate
      # never falls below the real count. Each message adds the tokens of its chat template wrapping.
      PER_MESSAGE_TOKENS = 16
      # What the chat template writes beyond the messages, one token per byte: the answer prompt with
      # an empty thinking block, once; the tools preamble, once when tools are sent; the wrapping of
      # each tool call and of each tool answer. spec/support/qwen_chat_template.rb renders it.
      PROMPT_TEMPLATE_TOKENS = 32
      TOOLS_TEMPLATE_TOKENS = 512
      TOOL_CALL_TEMPLATE_TOKENS = 64
      TOOL_RESPONSE_TEMPLATE_TOKENS = 48
      # One image costs at most the pixels the model server lets through, in 32×32 pixel tokens
      # (Qwen3-VL: 16 px patches merged 2×2), plus the two markers around it. The pixels are the
      # server's own setting (vLLM `--mm-processor-kwargs` max_pixels), given to the app as
      # AI_IMAGE_MAX_PIXELS; without it, the default of the model's processor, 16,777,216 pixels.
      # A larger image is scaled down by the server to fit: it costs this much, never more.
      IMAGE_PIXELS_PER_TOKEN = 32 * 32
      IMAGE_MARKER_TOKENS = 2
      DEFAULT_IMAGE_MAX_PIXELS = 16_777_216
      # Whisper reads 50 frames per second of audio (1,500 per 30 s window). Measured from the WAV
      # header, the only format the transcription alias accepts.
      AUDIO_TOKENS_PER_SECOND = 50

      # Il DGX genera ~18 token/s per richiesta e ne serve 4 in parallelo, poi mette in coda: una
      # bozza da 3000 token può volerci 3 minuti. Il tetto è alto di proposito, ed è per questo che le
      # funzioni lunghe girano in coda e non in una richiesta web.
      #
      # L'apertura è larga (CYRA-766, era 5 s): è una macchina di casa, e se è spenta il primo
      # sintomo è l'handshake che non parte — non un handshake lento. Il read è l'attesa fra un pezzo
      # e l'altro dello stream, non la durata totale: il tetto TOTALE lo mette chi chiama, con
      # `deadline_seconds` (Knowledge::Constants::REVIEW_DEADLINE_SECONDS).
      OPEN_TIMEOUT_SECONDS = 10
      READ_TIMEOUT_SECONDS = 300

      # A value that is not a whole number above zero is a typo: the model's default stands, and the
      # log says so.
      def self.image_max_pixels
        pixels = Integer(ENV.fetch("AI_IMAGE_MAX_PIXELS", DEFAULT_IMAGE_MAX_PIXELS), exception: false)
        return pixels if pixels&.positive?

        Rails.logger.warn("[Ai::Llm::Constants] AI_IMAGE_MAX_PIXELS is not a whole number above zero: using #{DEFAULT_IMAGE_MAX_PIXELS}")
        DEFAULT_IMAGE_MAX_PIXELS
      end

      def self.image_tokens = image_max_pixels.fdiv(IMAGE_PIXELS_PER_TOKEN).ceil + IMAGE_MARKER_TOKENS
    end
  end
end
