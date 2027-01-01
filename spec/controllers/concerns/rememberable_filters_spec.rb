# frozen_string_literal: true

require "rails_helper"

# A release can take a filter away while sessions still remember it. CYRA-1512
RSpec.describe RememberableFilters, type: :controller do
  controller(ActionController::Base) do
    include RememberableFilters

    remembers_filters :kind, only: :index

    def index = render(plain: "list")
  end

  def visit_remembering(filters)
    get :index, session: { described_class::SESSION_KEY => { "/anonymous" => filters } }
  end

  # The redirect would carry a key the list does not know, find no filter in the address, and start again.
  it "opens the list when the session remembers only a filter that no longer exists" do
    visit_remembering("workflow" => "active")

    expect(response).to have_http_status(:ok)
  end

  it "brings back the filters that still exist, without the ones that left" do
    visit_remembering("kind" => [ "bug" ], "workflow" => "active")

    expect(response).to redirect_to("/anonymous?#{{ kind: [ "bug" ] }.to_query}")
  end
end
