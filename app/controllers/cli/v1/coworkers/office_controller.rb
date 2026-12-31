# frozen_string_literal: true

module Cli
  module V1
    module Coworkers
      class OfficeController < Cli::V1::BaseController
        include CoworkerApi
        include Localizable

        def show
          visible = Authorization::VisibleScope.new(account: Current.account, organization: Current.organization)
          office = ::Coworkers::Office::Snapshot.new(visible)
          response.headers["Cache-Control"] = "private, no-store"
          render_ok({ puckies: office.characters, rooms: office.rooms, library: office.library,
                      labels: office.labels, imports: scene_imports, stylesheet: ApplicationController.helpers.asset_path("office.css") })
        end

        private

        # Use the same fingerprinted modules as the member page, without loading the site's other scripts.
        def scene_imports
          map = Rails.application.importmap.to_json(resolver: ApplicationController.helpers, cache_key: :office)
          JSON.parse(map).fetch("imports").select do |name, _|
            name == "three" || name.start_with?("three/examples/jsm/controls/", "coworker_office/")
          end
        end
      end
    end
  end
end
