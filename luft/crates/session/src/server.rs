use tuist_oauth::{Error, OAuthClient, RefreshGrant, Tokens};
use url::Url;

/// The Tuist server's OAuth endpoints a session needs.
pub trait AuthorizationServer: Send + Sync {
    fn ensure_luft_client(&self, server: &Url) -> Result<(), Error>;
    fn exchange_code(
        &self,
        server: &Url,
        client_id: &str,
        code: &str,
        verifier: &str,
        redirect_uri: &str,
    ) -> Result<Tokens, Error>;
    fn refresh(&self, server: &Url, grant: RefreshGrant<'_>) -> Result<Tokens, Error>;
    fn start_github_connection(
        &self,
        _server: &Url,
        _access: &str,
        _challenge: &str,
        _redirect_uri: &str,
        _state: &str,
    ) -> Result<Url, Error> {
        Err(Error::UnsupportedServer)
    }
    fn finish_github_connection(
        &self,
        _server: &Url,
        _access: &str,
        _code: &str,
        _verifier: &str,
    ) -> Result<String, Error> {
        Err(Error::UnsupportedServer)
    }
    fn github_connection(
        &self,
        _server: &Url,
        _access: &str,
        _disconnect: bool,
    ) -> Result<Option<String>, Error> {
        Err(Error::UnsupportedServer)
    }
}

impl AuthorizationServer for OAuthClient {
    fn ensure_luft_client(&self, server: &Url) -> Result<(), Error> {
        OAuthClient::ensure_luft_client(self, server)
    }

    fn exchange_code(
        &self,
        server: &Url,
        client_id: &str,
        code: &str,
        verifier: &str,
        redirect_uri: &str,
    ) -> Result<Tokens, Error> {
        OAuthClient::exchange_code(self, server, client_id, code, verifier, redirect_uri)
    }

    fn refresh(&self, server: &Url, grant: RefreshGrant<'_>) -> Result<Tokens, Error> {
        OAuthClient::refresh(self, server, grant)
    }

    fn start_github_connection(
        &self,
        server: &Url,
        access: &str,
        challenge: &str,
        redirect_uri: &str,
        state: &str,
    ) -> Result<Url, Error> {
        OAuthClient::start_github_connection(self, server, access, challenge, redirect_uri, state)
    }

    fn finish_github_connection(
        &self,
        server: &Url,
        access: &str,
        code: &str,
        verifier: &str,
    ) -> Result<String, Error> {
        OAuthClient::finish_github_connection(self, server, access, code, verifier)
    }

    fn github_connection(
        &self,
        server: &Url,
        access: &str,
        disconnect: bool,
    ) -> Result<Option<String>, Error> {
        OAuthClient::github_connection(self, server, access, disconnect)
    }
}
