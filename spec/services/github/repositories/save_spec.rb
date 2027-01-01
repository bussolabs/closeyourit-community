# frozen_string_literal: true

require "rails_helper"

# The rules of the linked repository. The list of accepted fields is the delicate part: the service slices
# its input, so a forgotten field gives no error, it vanishes while the channel answers "saved".
RSpec.describe Github::Repositories::Save do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let(:production) do
    create(:environment, organization:, code: "production").tap { |env| project.environments << env }
  end
  let(:repository) { create(:github_repository, project:) }

  it "salva il ramo principale" do
    result = described_class.call(repository:, attributes: { default_branch: "develop" })

    expect(result).to be_ok
    expect(repository.reload.default_branch).to eq("develop")
  end

  it "salva la mappa stabilità→ambiente" do
    staging = create(:environment, organization:, code: "staging")
    project.environments << staging

    described_class.call(repository:, attributes: { production_environment_id: production.id,
                                                    staging_environment_id: staging.id })

    expect(repository.reload.production_environment).to eq(production)
    expect(repository.staging_environment).to eq(staging)
  end

  it "changes and clears the production environment" do
    replacement = create(:environment, organization:, code: "live").tap { |env| project.environments << env }
    repository.update!(production_environment_id: production.id)

    changed = described_class.call(repository:, attributes: { production_environment_id: replacement.id })
    expect(changed).to be_ok
    expect(repository.reload.production_environment).to eq(replacement)

    cleared = described_class.call(repository:, attributes: { production_environment_id: "" })
    expect(cleared).to be_ok
    expect(repository.reload.production_environment).to be_nil
  end

  it "accetta le chiavi come stringhe: i parametri di una richiesta non arrivano mai come simboli" do
    described_class.call(repository:, attributes: { "default_branch" => "release" })

    expect(repository.reload.default_branch).to eq("release")
  end

  # I toggle si salvano da soli dal controller (auto-save), non da qui: un campo fuori lista che
  # passasse cambierebbe stato senza che nessuno l'abbia chiesto da questa strada.
  it "ignora i campi fuori dalla lista invece di scriverli" do
    described_class.call(repository:, attributes: { default_branch: "develop", full_name: "altro/repo",
                                                    sync_secrets: true, repo_id: 1 })

    expect(repository.reload.default_branch).to eq("develop")
    expect(repository.full_name).not_to eq("altro/repo")
    expect(repository.sync_secrets).to be(false)
  end

  it "un ambiente che il progetto non dichiara non entra nella mappa" do
    estraneo = create(:environment, organization:, code: "preview")

    result = described_class.call(repository:, attributes: { preview_environment_id: estraneo.id })

    expect(result).to be_err
    expect(result.error.code).to eq("R422-GITHUB-001")
    expect(repository.reload.preview_environment).to be_nil
  end
end
