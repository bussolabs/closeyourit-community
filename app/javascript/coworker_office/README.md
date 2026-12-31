# Coworker office

The member page and the native iPhone and Mac app use the same scene. Rails supplies the visible
characters, room IDs, localized controls and the 64 most recently updated published Knowledge titles
visible to the person. The app receives the versioned public assets via `GET /cli/v1/coworkers/office`.
Knowledge content is fetched separately on selection and subject to a fresh authorization check.
The browser opens the member page. The native app uses the existing API client to read the page.
No account credential, run input or Knowledge body is passed to the WebView.

## Ownership

- `world.js`: the detailed landscape uses 16 fixed terrain tiles with a one-unit grid. The lighter
  standalone landscape still supports recycling. `bounds.js` limits pan and zoom using elevation and terrain height.
- `campus.js`: materials, rooms, chairs, reading targets, lamps and appliances. A book or paper
  without an available page is decorative. Titles cycle in order across the reading targets.
- `park.js` and `forest.js`: garden, grove, orchard and distant vegetation. A clearing takes the
  place of each inactive wing.
- `figures.js`: seating, plush figure and gallery choices, walks, and mascot preference changes.
- `controls.js`: shared navigation, lighting, chair, library and zoom controls.
- `menu.js`: the office's own menu for place, Puckies and light, used instead of the browser's
  `<select>` on the member page and in the app. It copies the look and keys of the site's menu
  (`controllers/ui/select_controller.js`) without Stimulus, which the app does not load: Arrow Down or
  Up opens it, typing filters the list, arrows, Home and End move the highlight, Enter chooses, Escape and Tab close.
  Keys pressed inside it never reach the scene. Setting `value` only shows the entry; `onchange`
  runs when the person chooses. Its style lives in `office.css`, light and dark.
- `details.js`: furniture-scale stationery, mail, photographs, headphones, pastries and seven
  interactive secrets. Each reaction lasts 3.2 seconds, then returns to its resting pose.
- `rooms.js`: archive, observatory and workshop geometry, built only for room IDs supplied by Rails;
  shared paths connect these north wings to the existing campus.
- `scene.js`: instance batches and picking, camera, cutaways, lighting, animation and resource cleanup.
- `mascots.js`: twenty procedural Three.js characters, IDs `01` through `20`,
  based on the gallery identities in `public/coworkers/mascots`.
- `garden.js`: five pond fish, three birds continuously flying, landing, perching,
  and departing over a 32-second cycle, two squirrels, and reactive cafe umbrellas.
- `atmosphere.js`: translucent water above the fish, animated surface normals,
  expanding ripples, and a procedural cubemap for ambient reflections, not live scene reflections.
- `batching.js`: repeated static meshes become `InstancedMesh` batches, preserving world transforms
  and children while excluding transparent materials and animated subtrees. Scene cleanup explicitly disposes instances.
- `../controllers/coworker_office_controller.js`: lazy scene loading, selection,
  reset, discovery messages, fallback, and connection lifecycle.
- `app/views/member/coworker_office/`: real Puck data and accessible detail controls.

## Data and identity

The server supplies Puck IDs, names, detail cards, and activity state.
`busy` still means the newest run is active (queued or running).
Busy Puckies remain at their desks; idle walking is decorative, not telemetry.
Mascots blink, gesture while working, greet, turn smoothly, and face the pond during nearby stops.
The eight workstations have chairs; selected park routes include a bench stop, and cafe stops include a coffee gesture.
Routes use directional offsets up to 0.46 world units and wait when approaching another Puck within 0.85 units.
These are local spacing rules, not general pathfinding or a guarantee of collision-free movement.
Fish gather toward a Puck within 5 units of the pond center; squirrels pause and face Puckies within 2.8 units.
All seating, gestures, routes, and wildlife responses are decorative, not activity telemetry.
Vegetation and open umbrellas sway gently; these gestures and wind effects are decorative.

Mascot choice uses the gallery's existing localStorage key:
`coworkers:mascot:{organization_id}:{account_id}:{puck_id}`.
Missing, invalid, or inaccessible stored choices default to `01`.
`coworker-mascot:change` updates the current page; `storage` synchronizes tabs.
Changing a mascot replaces its geometry without changing activity or selection.
One umbrella stays open; others open within 3.6 world units of a Puck and close
when all Puckies are beyond 4.6 units, with smooth transitions and hysteresis.

## Conditional rooms

`Coworkers::Office::Rooms` receives only Puckies from `visible.coworker_puckies`.
The workshop connection query is restricted to those Puck IDs and reads only IDs, never credentials.

- Archive: at least one visible Puck has the saved `researcher@version` preset.
- Observatory: at least one visible Puck has `watch_every_minutes` enabled.
- Workshop: at least one visible Puck has a connected app.

Names and instructions never infer a role. There is no separate research-enabled flag in the current
model: the archive reflects the saved Researcher role, not permission to perform research.
Reload the office after changing configuration. The location selector only lists active rooms.

## Discoveries

Seven objects can be selected in the scene.
a reception cat waves, a meeting-room paper plane flies, a lounge arcade lights up, a cafe tin reveals
a golden star, a garden snail moves, the server robot turns its head, and a coordination-room book
reveals a brass key. The member page announces the discovery through a status region.
These are decorative reactions; they do not unlock permissions or perform Puck actions.
Reduced motion shows a static revealed pose instead of continuous movement.

## Viewing and accessibility

The desktop camera frames the grounds. Portrait mobile starts in the open space.
Orbit controls support pan and pinch zoom; reset restores the starting view.
Selection frames the Puck. Optional follow stops when an orbit interaction starts.
Three presets frame the office, park, or cafe. Lighting defaults to the device local wall clock, refreshed every second and after tab resume.
Art-directed dawn runs 05:00–08:00, daylight 08:00–16:00, dusk 16:00–20:00, and night 20:00–05:00.
Transitions interpolate smoothly; these are fixed local hours, not astronomical sunrise/sunset.
Day/evening overrides remain available; Local time restores automatic lighting.
Reduced motion stops walks, camera transitions and hover animations. Native lighting uses the same
local clock and overrides as the member page. The web controls follow the document color scheme.

## Verification

Run `mise exec -- node --test test/javascript/coworker_*_test.mjs`.
With a dedicated TEST_SLOT, run `bundle exec rspec spec/requests/member/coworker_office_spec.rb
spec/requests/cli/v1/coworkers/office_spec.rb spec/models/coworkers/office/rooms_spec.rb`.
With Chrome, `spec/system/member/coworker_office_controls_spec.rb` checks that no browser menu is left,
chooses place, Puck and light from the keyboard, and presses the arrows with each menu open to prove
the framed place does not change. It runs on the `cyi_chrome_headless_webgl` driver, which draws WebGL in
software (SwiftShader), because the shared driver disables the GPU. When the scene still does not draw, it
fails with the browser console in the message.
Verify day and night, chair rotation, special rooms, pan at maximum zoom out, and opening a book in
a real WebGL context. Verify the app against the same Rails build before release.
