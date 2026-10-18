# Losing access: what happens, and what to do

Your notes are encrypted with a key only your devices hold. That is the point
of this software, and it is also why some of the answers below are blunt: there
is no one to appeal to.

The mechanics are in [`encryption.md`](encryption.md).

> **Status: built.** Everything below describes what the app does today.

## First, the thing to do now

**Save your recovery kit.** It is one artifact holding three things: your
server address, an API key, and a recovery code. Any unlocked device can show
it again at any time, and doing so mints a fresh API key.

Almost every answer below is either "use your recovery kit" or "you needed the
recovery kit".

## I want to use my notes on a second device

Open the app, enter the server address, and paste an API key. Then enter your
recovery code — or your passphrase, if you set one — once, to unlock. After
that the device unlocks itself.

You can mint a new API key from any device you are already signed in on, which
is the normal way to add one.

## I lost my phone

**Revoke it, then carry on.** From another signed-in device, open your devices
list and remove it. Its access stops immediately.

Do this even though your notes were encrypted on that phone, because the phone
was signed in and could keep syncing.

Be aware of what revoking does *not* do: it cannot reach the lost phone and
erase it. Whoever holds it can still read whatever was already on it, exactly
as they could before you revoked it. Your device's own lock screen is what
protects that, which is why having one matters.

## I lost my phone and it was my only device

**Use your recovery kit** on a new device. The kit's API key gets you back to
the server, and the recovery code decrypts your notes.

Without the kit, your notes are gone. Not withheld, not recoverable by the
operator — gone. Nobody but your devices ever held the key.

## I lost my recovery kit, but I still have a signed-in device

**You are fine, and you should fix it today.** Open the app on that device and
display your recovery kit again. Save the new one; the old API key in it can be
revoked from your keys list.

## I lost my recovery kit and I have no signed-in device

Your notes cannot be recovered. This is the case the kit exists for.

If the server is one you run, the encrypted data is still in your database —
but it is encrypted with a key that no longer exists anywhere, so it cannot be
turned back into notes.

## Someone may have seen my recovery kit

**Treat it as both an access leak and a content leak.**

Revoke every API key you did not mint yourself, from your keys list. That stops
anyone new from reaching your account.

Then understand the limit honestly: if someone copied your encrypted notes
*and* had the recovery code, they can read those notes, and nothing you do now
changes that. Changing keys protects what you write from here on, not what you
already wrote. If that is your situation, a new account is the clean answer.

## I want a passphrase, or I want to change the one I have

Open the account screen and pick **Passphrase**. You can set one, change it or
remove it from there.

A passphrase is a convenience rather than protection: it exists so you can
unlock a new device with something you remember, instead of looking up your
recovery code. Your recovery code goes on working either way, and it is
stronger than anything you would remember — so nothing about your account gets
safer by adding one. Pick one that is hard to guess even so, because it
becomes a second way in.

**It replaces the recovery code, not the kit.** Connecting a new device still
takes an API key, which is the other half of what you saved; a passphrase only
saves you looking up the code.

You are asked for it only when you connect a new device, never to read or
write a note, and it does not protect the notes already on a device — the
device's own lock screen does that.

## I forgot my passphrase

**Use your recovery code instead** — it unlocks the same keyring. Type it into
the current-passphrase field on any unlocked device and set a new one there;
that field takes either secret, for exactly this reason.

Setting a passphrase is a small operation. It does not re-encrypt your notes
and it does not change any key, so it is instant no matter how much you have
stored.

## Someone got hold of one API key

Revoke it from your keys list. Devices already signed in keep working; an API
key is only used to enrol a new device, so revoking one does not sign anything
out.

## Can the server operator recover my notes for me?

**No, and this is deliberate.** There is no escrow, no master key, and no
support process that can decrypt an account — including on a hosted service.
Anyone able to recover your notes would also be able to read them.

If you run the server yourself, this applies to you too: being the
administrator gives you no way in.

## What if I lose the server?

**Today this is the weak spot, and it is worth knowing before it happens.**
Your devices hold every note, but they treat the server's log as the truth
about what still exists — they have to, because that is the only way a note
you delete on one device stays deleted on the others. A server that has lost
notes, without saying so, therefore looks exactly like an account whose notes
were deleted. A server restored from its own backup does say so, below.

What that means in practice:

- **A brand new server is a different account.** Enrolling into one wipes the
  device, on the rule that keeps one account's notes from surfacing under
  another. There is no "point my phone at the new server and re-upload"
  today, and pointing it at one will not rescue your notes — it will destroy
  the copy on that device.
- **A server restored from an older backup puts back what your devices
  hold.** Every device still signed in finds the restore on its next sync,
  reads the server again from the start, and sends back every note it
  holds — the ones written after the backup included — so every device ends
  with every note. Nothing asks you anything. A device signed in for the
  first time after the backup is signed out by the restore, since its
  sign-in is not in the backup; sign it in again and it does the same. Two
  things come back that you may not expect: a note deleted for good after
  the backup returns, as the backup had it, and has to be deleted again;
  and pictures added after the backup are not sent again yet, so they stay
  missing (task `B231`). The rule is
  [ADR-0045](adr/0045-a-restored-log-is-found-by-its-identity.md).

  One case it does not reach: if devices signed in after the restore write
  more than the restore lost before an older device syncs, that older device
  cannot tell, and misses those changes as before. After a restore, open
  the devices you already had before you sign in new ones.

So **the server is not your backup, and neither is a device**. Back up the
server's database, the way you would for anything you self-host, and keep
your recovery kit — the kit alone cannot bring notes back that no longer
exist anywhere.

A backup you own, as a file, exported from the app, is the answer to this and
it is not built yet (task `F045`). Until it is, the server's database is the
only copy that can be restored, and losing it loses the account.

## My server has lost my account's keys

**The app tells you, and one of your devices can put them back.** You will
see a banner on your notes list saying your server has lost this account's
keys, and the same offer on the account screen. Nothing is broken on the
device showing it: your notes are all there, you can read and write them, and
they keep syncing.

This happens when whoever runs the server restores a backup that did not
carry the keys along with the notes. The notes are still there and still
encrypted; what is missing is the sealed copy of the key that opens them.

**Any device already signed in can repair it**, and it needs nothing from
you — no recovery code, no passphrase. Your recovery code lives inside the
keys that device is holding, so it can rebuild what the server lost from what
it already has. Open the account screen, choose *Put this account's keys
back*, and confirm.

Two things to know:

- **Your passphrase does not come back with them.** It was built from
  something only you know, and a device cannot rebuild that. The account
  returns opening with its recovery code, and you can set a passphrase again
  afterwards. Your recovery code is unchanged.
- **Connect no new device until you have.** A device joining before the
  repair is told the account's keys are missing and is not signed in, which
  is deliberate: letting it in would give the account brand new keys that
  open none of your existing notes, permanently.

**If no signed-in device is left, the notes cannot be recovered.** There is
no copy of the keys anywhere else — not with whoever runs the server, and not
with us. That is the same "no escrow" this whole design rests on, seen from
its worst day.

## What happens when I sign out?

**Signing out deletes the local copy on that device**, including its keys. The
app asks you to confirm, and warns you if changes have not synced yet.

You can sign back in with an API key and your recovery code, and everything
syncs down again.

If your device is signed out *remotely* — because you revoked it — the local
data is left alone, since deleting it would destroy any changes that never
reached the server. Sign in again on that device and it picks up where it was.

## keepclone could not open its notes on this phone

The notes file on the phone cannot be read: one an earlier version wrote, a
damaged one, or a crash while it was being opened. The screen offers **Start
over**, and asks first.

**Starting over deletes the notes on this phone and keeps you signed in.** The
app keeps its keys and the server's address, so it binds a new, empty notes
file to your account and downloads every note that reached the server. You
type nothing, and you need neither the recovery kit nor another device.

**What is lost is what the server does not hold**: changes made on this
phone since its last sync, and — if the server was restored from an older
backup and this phone never synced since — the notes only this phone could
have sent back. The file holding them cannot be read, so nothing could
bring them back.

Your theme, the log's level and the log on the phone stay. If the server no
longer accepts this phone — a restore from a backup older than this phone's
sign-in signs it out, as above — you land where a signed-out phone lands:
join the account again. Should starting over itself fail, the screen says so
and offers it again.

Three other messages are not this one, and starting over would not help:
notes saved by a newer version (install it again), a phone with no room left
(free some space), and storage that cannot keep the notes safely.

## Is my data safe if my device is stolen?

**Partly, and it depends on the machine.** Your notes are stored on the device
so you can read them offline, so a stolen unlocked machine gives up its notes
the same way it gives up your email.

What protects them is the platform: a phone's lock screen and file encryption
are good, a desktop's depend on whether you use full-disk encryption. See the
on-device section of [`security.md`](security.md) for what we do and do not
rely on.

Revoke the device afterwards so it cannot keep syncing new notes.
