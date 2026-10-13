//! The lifecycle commands an open account answers: the passphrase, the
//! repair, the recovery kit and the API keys.
//!
//! They live here and not in `session.rs` because each one needs the
//! open [`Account`] the [`Application`] owns, and they live here and not
//! in `application.rs` because they are one group over the facade — the
//! same shape the note commands have.
//!
//! **Each one's work is a call, so each is parked on it** (`calls.rs`):
//! [`Application::lifecycle_call`] makes the first call, and
//! [`Application::lifecycle_arrived`] turns each answer into the reply
//! or the next call. The core serves every other command meanwhile.
//! Setting or removing a passphrase makes two, the read of the key
//! material and the write of it rewrapped; the Argon2id work between
//! them runs where the read's answer is handed back, and holds the core
//! for as long as it takes (`application-api.md`, "What a passphrase's
//! stretch holds").
//!
//! **Neither the passphrase nor the kit changes a key** (ADR-0020). The
//! whole of what they do is on `account/keys.rs` and
//! `account/devices.rs`; this file turns those calls into messages and
//! their errors into refusals.
//!
//! [`Account`]: crate::account::Account

use keepclone_sync::{Answer, Clock, Http, Request};

use super::messages::{ApiKey, Command, Failure, Reply};
use super::{Application, refusal as account_refusal};
use crate::account::{AccountError, ApiKeyListing};
use crate::secret::SecretString;

/// Whether the command is one of this group's.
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

/// Where a parked lifecycle command is: what its call's answer is for.
///
/// **A typed secret waits here as the [`SecretString`] the command
/// carried**, and goes in the step that opens the key material with it.
/// The keyring that opens is never kept. No `Debug`, so nothing here is
/// ever printed.
pub(super) enum Step {
    /// The key material read, to say whether a passphrase is set.
    Passphrase,
    /// The key material read, to open with `current` and seal again
    /// under `passphrase`.
    Setting {
        current: Option<SecretString>,
        passphrase: SecretString,
    },
    /// The key material read, to open with `current` and write back
    /// without its passphrase wrap.
    Removing {
        current: Option<SecretString>,
    },
    /// The rewrapped key material written back.
    Rewrapped,
    Restoring,
    RecoveryKit,
    ApiKeys,
    MintApiKey,
    RevokingApiKey {
        key_id: String,
    },
}

/// What a lifecycle command, or its call's answer, leads to.
pub(super) enum Next {
    Reply(Reply),
    /// A call, and the step its answer is for.
    Call(Request, Step),
}

impl<H: Http, C: Clock + Clone + 'static> Application<H, C> {
    /// A lifecycle command's first call, and the step its answer is for;
    /// or its reply, where it is refused before any call is made.
    pub(super) fn lifecycle_call(&self, command: Command) -> Next {
        let account = &self.account;
        let key_material = || account.key_material_request();
        match command {
            Command::Passphrase => Next::Call(key_material(), Step::Passphrase),
            Command::SetPassphrase {
                current,
                passphrase,
            } => Next::Call(
                key_material(),
                Step::Setting {
                    current,
                    passphrase,
                },
            ),
            Command::RemovePassphrase { current } => {
                Next::Call(key_material(), Step::Removing { current })
            }
            Command::RestoreKeys => {
                match account.restore_key_material_request() {
                    Ok(request) => Next::Call(request, Step::Restoring),
                    Err(error) => Next::Reply(refused(error)),
                }
            }
            Command::RecoveryKit => {
                Next::Call(account.mint_api_key_request(), Step::RecoveryKit)
            }
            Command::ApiKeys => {
                Next::Call(account.api_keys_request(), Step::ApiKeys)
            }
            Command::MintApiKey => {
                Next::Call(account.mint_api_key_request(), Step::MintApiKey)
            }
            Command::RevokeApiKey { key_id } => Next::Call(
                account.revoke_api_key_request(&key_id),
                Step::RevokingApiKey { key_id },
            ),
            other => Next::Reply(super::not_a_write(&other)),
        }
    }

    /// A lifecycle command's answer: its reply, or its second call. None
    /// of them moves a record, so none of them reprojects a view.
    pub(super) fn lifecycle_arrived(&self, step: Step, answer: Answer) -> Next {
        let account = &self.account;
        let reply = match step {
            Step::Passphrase => {
                account.key_material_answered(answer).map(|material| {
                    Reply::Passphrase {
                        set: material.has_passphrase(),
                    }
                })
            }
            Step::Setting {
                current,
                passphrase,
            } => {
                let current = current.as_ref().map(SecretString::reveal);
                let rewrap = account.passphrase_set_request(
                    answer,
                    current,
                    passphrase.reveal(),
                );
                return rewrapped(rewrap);
            }
            Step::Removing { current } => {
                let current = current.as_ref().map(SecretString::reveal);
                let rewrap =
                    account.passphrase_removed_request(answer, current);
                return rewrapped(rewrap);
            }
            Step::Rewrapped => {
                account.key_material_replaced(answer).map(|()| Reply::Done)
            }
            Step::Restoring => {
                account.key_material_restored(answer).map(|stored| {
                    Reply::KeysRestored {
                        already_restored: !stored,
                    }
                })
            }
            Step::RecoveryKit => {
                account.recovery_kit_answered(answer).map(|kit| {
                    Reply::RecoveryKit {
                        server_url: kit.server_url,
                        api_key: kit.api_key,
                        recovery_code: kit.recovery_code,
                    }
                })
            }
            Step::ApiKeys => {
                account
                    .api_keys_answered(answer)
                    .map(|keys| Reply::ApiKeys {
                        keys: keys.into_iter().map(api_key_of).collect(),
                    })
            }
            Step::MintApiKey => account.minted_api_key(answer).map(|minted| {
                Reply::ApiKeyMinted {
                    key_id: minted.id,
                    api_key: minted.api_key,
                }
            }),
            Step::RevokingApiKey { key_id } => {
                return Next::Reply(revoked_key(
                    key_id,
                    account.revoke_answered(answer),
                ));
            }
        };
        Next::Reply(reply.unwrap_or_else(refused))
    }
}

/// The write a passphrase change makes next, or the refusal it met
/// opening the key material.
fn rewrapped(rewrap: Result<Request, AccountError>) -> Next {
    match rewrap {
        Ok(request) => Next::Call(request, Step::Rewrapped),
        Err(error) => Next::Reply(refused(error)),
    }
}

/// A key that is already gone is said so rather than answered a silent
/// success: it is what a key revoked from another device looks like, and
/// a shell refreshing its list wants to be told.
fn revoked_key(key_id: String, revoked: Result<bool, AccountError>) -> Reply {
    match revoked {
        Ok(true) => Reply::Done,
        Ok(false) => Reply::Refused {
            failure: Failure::NoSuchApiKey { key_id },
        },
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
/// other command answers anything different than it did.
fn refusal(error: AccountError) -> Failure {
    match error {
        AccountError::SecretRequired => Failure::SecretRequired,
        AccountError::WrongSecret => Failure::WrongSecret,
        AccountError::NoKeyMaterial => Failure::NoKeyMaterial,
        AccountError::KeysUnusable => Failure::KeysUnusable,
        other => account_refusal(other),
    }
}
