# frozen_string_literal: true

require "rails_helper"

# Capture a rendered view with transitions disabled to isolate keyboard movement. CYRA-1508
RSpec.describe "Coworkers office — the menus over the scene", :js, type: :system do
  let(:organization) { create(:organization) }
  let(:account) { create(:account) }
  let!(:puck) { Coworkers::Puck.create!(account:, organization:, name: "Researcher", instructions: "Cite your sources") }

  before do
    # The shared driver starts Chrome with --disable-gpu: no WebGL, so the office would show its fallback.
    driven_by(:cyi_chrome_headless_webgl)
    # The CPU alone draws the scene: a frame can take over 8 seconds on the slower CI server. CYRA-1514
    Capybara.default_max_wait_time = 30
    page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", features: [ { name: "prefers-reduced-motion", value: "reduce" } ])
    allow(Coworkers).to receive(:enabled?).and_return(true)
    create(:membership, account:, organization:, role: :owner)
    sign_in_as(account)
  end

  after { Capybara.default_max_wait_time = 8 }

  def open_office
    visit member_coworker_office_path
    return if page.has_css?(".office-scene .office-tools", wait: 20)

    fallback = page.has_css?("[data-coworker-office-target='fallback']", visible: true, wait: 0)
    # The fallback appears for any error thrown while building the scene, not only for a missing WebGL:
    # the browser console says which one it was.
    console = page.driver.browser.logs.get(:browser).map(&:message).last(5).join(" | ")
    raise "The 3D office did not draw in the test browser (fallback shown: #{fallback}): the menus " \
          "cannot be checked without it. Browser console: #{console.presence || '(empty)'}"
  end

  def menu(id) = find(".office-tools [data-office-menu='#{id}']")
  def trigger(id) = menu(id).find("button.office-menu-trigger")
  def shown(id) = menu(id).find(".office-menu-value").text
  def framed_place = menu("where")["data-value"]
  def press(*keys) = page.send_keys(*keys)

  def camera_view
    page.evaluate_async_script(<<~JS)
      const done = arguments[0]
      import("three").then(({ Scene }) => {
        const original = Scene.prototype.onBeforeRender
        Scene.prototype.onBeforeRender = function(renderer, scene, camera, ...args) {
          original.call(this, renderer, scene, camera, ...args)
          if (!renderer.domElement.matches(".office-scene canvas") || !camera.isOrthographicCamera) return
          Scene.prototype.onBeforeRender = original
          done([...camera.matrixWorld.elements, ...camera.projectionMatrix.elements])
        }
      })
    JS
  end

  def active_option(id)
    search = menu(id).find("[role='combobox']")
    menu(id).find("##{search['aria-activedescendant']}")["data-value"]
  end

  # Opens the menu from the keyboard and checks that the arrows move only the highlight.
  def open_and_wander(id)
    place = framed_place
    view = camera_view
    choice = menu(id)["data-value"]
    trigger(id).send_keys(:arrow_down)
    expect(menu(id)).to have_css("[role='listbox']", visible: true)
    expect(trigger(id)["aria-expanded"]).to eq("true")
    first = active_option(id)
    expect(first).to eq(choice)
    press :arrow_down
    expect(active_option(id)).not_to eq(first)
    expect(menu(id).find("[aria-selected='true']")["data-value"]).to eq(choice)
    expect(camera_view).to eq(view)
    press :arrow_up, :arrow_right, :arrow_left
    expect(active_option(id)).to eq(first)
    expect(framed_place).to eq(place)
    expect(camera_view).to eq(view)
    press :arrow_down, :escape
    expect(trigger(id)["aria-expanded"]).to eq("false")
    expect(menu(id)["data-value"]).to eq(choice)
    expect(camera_view).to eq(view)
    trigger(id).send_keys(:enter)
  end

  it "shows no browser menu over the scene" do
    open_office

    stage = find("[data-test='coworkers-office-stage']")
    expect(stage).to have_no_css("select", visible: :all)
    expect(stage).to have_css("[data-office-menu]", count: 3)
    %w[where people light].each do |id|
      expect(trigger(id)["aria-haspopup"]).to eq("listbox")
    end
  end

  it "chooses place, Puck and light from the keyboard without moving the scene" do
    open_office
    start = framed_place
    initial_view = camera_view

    open_and_wander("where")
    press :arrow_down, :enter
    expect(menu("where")).to have_no_css("[role='listbox']", visible: true)
    expect(framed_place).not_to eq(start)
    expect(camera_view).not_to eq(initial_view)
    chosen = framed_place

    open_and_wander("people")
    press "research", :enter
    expect(shown("people")).to eq("Researcher")
    expect(page).to have_css("[data-coworker-office-target='panel'][data-puck-id='#{puck.id}']")
    expect(framed_place).to eq(chosen)

    open_and_wander("light")
    press :home, :arrow_down, :enter
    expect(menu("light")["data-value"]).to eq("day")
    expect(framed_place).to eq(chosen)
  end

  it "filters available locations and lets a pointer confirm a choice" do
    open_office
    trigger("where").click
    expect(menu("where")).to have_no_css("[role='option'][data-value='12']", visible: :all)
    press "zzzz", :enter
    expect(menu("where")).to have_css("[role='status']")
    press :escape
    trigger("light").click
    menu("light").find("[data-value='night']").click
    expect(menu("light")["data-value"]).to eq("night")
  end

  it "shows the new place when the scene changes it by itself" do
    open_office
    before = shown("where")

    find(".office-scene canvas").send_keys(:arrow_right)

    expect(menu("where")).to have_no_css(".office-menu-value", exact_text: before)
    expect(menu("people")["data-value"]).to eq("")
  end
end
