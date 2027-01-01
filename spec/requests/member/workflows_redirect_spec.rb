# frozen_string_literal: true

require "rails_helper"

# The list of the machines' work is gone: bookmarks and a published changelog entry still land on the approvals.
RSpec.describe "GET /member/workflows", type: :request do
  it "lands on the approvals" do
    get "/member/workflows"

    expect(response).to redirect_to("http://www.example.com/member/home/approvals")
  end
end
