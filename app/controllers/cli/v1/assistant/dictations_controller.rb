# frozen_string_literal: true

module Cli
  module V1
    module Assistant
      class DictationsController < Cli::V1::BaseController
        def create
          result = ::Assistant::Dictate.call(audio: params[:audio])
          return render_ok({ text: result.value }) if result.ok?

          render_error(result.error.code, result.error.message, status: result.error.status)
        end
      end
    end
  end
end
