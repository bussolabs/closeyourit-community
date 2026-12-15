# frozen_string_literal: true

require "rails_helper"

RSpec.describe Member::AutomationWorkflowHelper, type: :helper do
  describe "#automation_summary_needs" do
    let(:project) { create(:project) }
    let(:summary) { instance_double(Member::AutomationSummary, needs_release_probe?: true, needs: "Set the release rule") }
    let(:visible_scope) { instance_double(Authorization::VisibleScope, projects: Projects::Project.none) }

    before do
      helper.define_singleton_method(:can?) { |*| true }
      helper.define_singleton_method(:visible) { nil }
      allow(helper).to receive(:visible).and_return(visible_scope)
    end

    it "withholds the link even with management permission when the project is invisible" do
      expect(helper).to receive(:can?).with("github.manage", scope: project).and_return(true)

      text = helper.automation_summary_needs(summary, project)

      expect(text).to eq(I18n.t("member.tickets.automation.summary.needs.ask_release_probe_manager"))
      expect(Nokogiri::HTML.fragment(text).css("a")).to be_empty
    end

    it "checks management permission against the requested project" do
      expect(helper).to receive(:can?).with("github.manage", scope: project).and_return(false)

      expect(helper.automation_summary_needs(summary, project))
        .to eq(I18n.t("member.tickets.automation.summary.needs.ask_release_probe_manager"))
    end

    it "preserves the presenter's priority without checking settings access" do
      allow(summary).to receive_messages(needs_release_probe?: false, needs: "Answer the open question")
      expect(helper).not_to receive(:can?)
      expect(helper).not_to receive(:visible)

      expect(helper.automation_summary_needs(summary, project)).to eq("Answer the open question")
    end
  end
end
