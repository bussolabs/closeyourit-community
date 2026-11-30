# frozen_string_literal: true

module Auth
  class SessionsController < BaseController
    # new/create restano pubblici (da BaseController); il logout richiede una sessione attiva
    # così `resume_session` popola Current.session prima di terminarla.
    before_action :require_authentication, only: :destroy

    def new
    end

    def create
      # authenticate_by calcola l'hash della password anche quando l'email non esiste: il tempo di
      # risposta non rivela se un indirizzo ha un account (CYRA-1235). `.to_s` porta parametri assenti
      # o non stringa al messaggio generico invece che a un'eccezione.
      account = Accounts::Account.authenticate_by(email: params[:email].to_s, password: params[:password].to_s)

      # I service account (non-umani, CLI-only) NON fanno login web: anche con le credenziali giuste
      # niente sessione. Il controllo segue la password, così anche qui il tempo resta lo stesso.
      # Stesso messaggio generico degli altri fallimenti (non si rivela il tipo account).
      if account&.human?
        if account.otp_enabled?
          # 2FA attivo: password superata ma sessione NON ancora creata. Si chiede il secondo fattore.
          start_two_factor_challenge(account)
          redirect_to two_factor_challenge_path
        else
          start_new_session_for(account)
          redirect_to after_authentication_url, notice: t("auth.sessions.signed_in")
        end
      else
        flash.now[:alert] = t("auth.sessions.invalid")
        render :new, status: :unprocessable_content
      end
    end

    def destroy
      terminate_session
      redirect_to login_path, notice: t("auth.sessions.signed_out")
    end
  end
end
