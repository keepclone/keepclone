//! The lifecycle commands an open account answers: the passphrase, the
//! repair, the recovery kit and the API keys.
//!
//! They live here and not in `session.rs` because each one needs the
//! open [`Account`] the [`Application`] owns, and they live here and not
//! in `application.rs` because they are one arm group over the facade —
//! the same shape the note commands have.
//!
//! **Neither the passphrase nor the kit changes a key** (ADR-0020). The
//! whole of what they do is on `account/keys.rs` and
//! `account/devices.rs`; this file turns those calls into messages and
//! their errors into refusals.

use keepclone_sync::{Clock, Http};

use super::messages::{ApiKey, Command, Failure, Reply};
use super::{Application, refusal as account_refusal};
use crate::account::{AccountError, ApiKeyListing};

/// Whether the command is one of this group's. It is what `dispatch`
/// branches on, so the whole group is one arm there.
pub(super) fn owns(command: &Command) -> bool {
    matches!(
        command,
        Command::Passphrase
            | Command::SetPassphrase { .. }
            | Command::RemovePassphrase { .. }
            | Command::RestoreKeys
            | Command::RecoveryKit
            | Command::ApiKeys
            | Command::MintApiKey
            | Command::RevokeApiKey { .. }
    )
}

impl<H: Http, C: Clock + Clone + 'static> Application<H, C> {
    /// One lifecycle command on the open account. None of them moves a
    /// record, so none of them reprojects a view.
    pub(super) async fn lifecycle(&mut self, command: Command) -> Reply {
        match command {
            Command::Passphrase => self.passphrase().await,
            Command::SetPassphrase {
                current,
                passphrase,
            } => {
                let current = current.as_ref().map(|secret| secret.reveal());
                answered(
                    self.account
                        .set_passphrase(current, passphrase.reveal())
                        .await,
                )
            }
            Command::RemovePassphrase { current } => {
                let current = current.as_ref().map(|secret| secret.reveal());
                answered(self.account.remove_passphrase(current).await)
            }
            Command::RestoreKeys => self.restore_keys().await,
            Command::RecoveryKit => self.recovery_kit().await,
            Command::ApiKeys => self.api_keys().await,
            Command::MintApiKey => self.mint_api_key().await,
            Command::RevokeApiKey { key_id } => {
                self.revoke_api_key(&key_id).await
            }
            other => super::not_a_write(&other),
        }
    }

    /// Whether the account carries a passphrase wrap — and, by refusing
    /// with [`Failure::NoKeyMaterial`], whether the server still holds
    /// the account's keys at all.
    ///
    /// One round trip serves both, because they are one round trip: the
    /// keys-missing banner and the passphrase screen ask the same
    /// question of the same document.
    async fn passphrase(&mut self) -> Reply {
        match self.account.has_passphrase().await {
            Ok(set) => Reply::Passphrase { set },
            Err(error) => refused(error),
        }
    }

    async fn restore_keys(&mut self) -> Reply {
        match self.account.restore_key_material().await {
            Ok(stored) => Reply::KeysRestored {
                already_restored: !stored,
            },
            Err(error) => refused(error),
        }
    }

    async fn recovery_kit(&mut self) -> Reply {
        match self.account.recovery_kit().await {
            Ok(kit) => Reply::RecoveryKit {
                server_url: kit.server_url,
                api_key: kit.api_key,
                recovery_code: kit.recovery_code,
            },
            Err(error) => refused(error),
        }
    }

    async fn api_keys(&mut self) -> Reply {
        match self.account.api_keys().await {
            Ok(keys) => Reply::ApiKeys {
                keys: keys.into_iter().map(api_key_of).collect(),
            },
            Err(error) => refused(error),
        }
    }

    async fn mint_api_key(&mut self) -> Reply {
        match self.account.mint_api_key().await {
            Ok(minted) => Reply::ApiKeyMinted {
                key_id: minted.id,
                api_key: minted.api_key,
            },
            Err(error) => refused(error),
        }
    }

    /// A key that is already gone is said so rather than answered a
    /// silent success: it is what a key revoked from another device
    /// looks like, and a shell refreshing its list wants to be told.
    async fn revoke_api_key(&mut self, key_id: &str) -> Reply {
        match self.account.revoke_api_key(key_id).await {
            Ok(true) => Reply::Done,
            Ok(false) => Reply::Refused {
                failure: Failure::NoSuchApiKey {
                    key_id: key_id.to_owned(),
                },
            },
            Err(error) => refused(error),
        }
    }
}

fn answered(done: Result<(), AccountError>) -> Reply {
    match done {
        Ok(()) => Reply::Done,
        Err(error) => refused(error),
    }
}

fn api_key_of(listing: ApiKeyListing) -> ApiKey {
    ApiKey {
        id: listing.id,
        created_at: listing.created_at,
        last_used_at: listing.last_used_at,
    }
}

fn refused(error: AccountError) -> Reply {
    Reply::Refused {
        failure: refusal(error),
    }
}

/// The four states only this group can meet, over the mapping every
/// other command shares.
///
/// They are kept here rather than widened into the shared one so that no
/// arm of `dispatch` that existed before this group answers anything
/// different than it did.
fn refusal(error: AccountError) -> Failure {
    match error {
        AccountError::SecretRequired => Failure::SecretRequired,
        AccountError::WrongSecret => Failure::WrongSecret,
        AccountError::NoKeyMaterial => Failure::NoKeyMaterial,
        AccountError::KeysUnusable => Failure::KeysUnusable,
        other => account_refusal(other),
    }
}
