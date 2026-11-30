# frozen_string_literal: true

# Documento che autorizza l'app iPhone ad aprire i link del sito (Universal Links, CYRA-1277). Apple
# lo scarica da /.well-known/apple-app-site-association senza cookie e SENZA seguire rinvii: per
# questo è pubblico, eredita da ActionController::Base come VersionController (niente auth, niente
# contesto org) e risponde solo sugli host che non rinviano — l'apex manda tutto al www prima di
# arrivare qui, quindi l'app non deve dichiararlo.
#
# Autorizza SOLO la scheda di un ticket, `/member/tickets/<uuid>`: elenco, creazione, sotto-pagine
# e ogni altra pagina restano nel browser. Team e bundle dell'app arrivano dall'ambiente
# (APPLE_TEAM_ID, IOS_BUNDLE_ID in config/deploy.yml): con uno dei due assente l'indirizzo risponde
# 404, come una pagina che non esiste, invece di pubblicare un appID monco.
class AppleAppSiteAssociationController < ActionController::Base
  # Apple applica la PRIMA regola che combacia: l'esclusione delle sotto-pagine viene prima. Il
  # ticket si apre per UUID (8-4-4-4-12), e `?` vale un carattere solo: `new`, `list`, `ask` e le
  # altre pagine di raccolta non hanno quella forma, quindi non combaciano.
  TICKET_COMPONENTS = [
    { "/" => "/member/tickets/*/*", "exclude" => true, "comment" => "Sotto-pagine di un ticket" },
    { "/" => "/member/tickets/????????-????-????-????-????????????", "comment" => "Scheda di un ticket" }
  ].freeze

  def show
    team_id = ENV["APPLE_TEAM_ID"].presence
    bundle_id = ENV["IOS_BUNDLE_ID"].presence
    return head :not_found unless team_id && bundle_id

    render json: { applinks: { details: [ { appIDs: [ "#{team_id}.#{bundle_id}" ], components: TICKET_COMPONENTS } ] } }
  end
end
