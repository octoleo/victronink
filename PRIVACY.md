# Victronink privacy policy

**Updated 2 January 2027 · Version 1.0.0**

Victronink is an independent VRM dashboard for Xteink readers. It is not affiliated with or endorsed by Victron Energy. This policy covers the reader app and the pairing service at [victronink.octoleo.org](https://victronink.octoleo.org/).

## When you scan the QR code

1. Your reader starts a pairing session. The QR code contains a random session link. Compare the six digits on your phone and reader before continuing. Keep the link private.
2. Your phone opens our Cloudflare Worker. The service matches the two devices and redirects you to Victron. You enter your password on Victron’s website. Victronink never asks for or receives that password.
3. If you approve read-only access, Victron redirects the browser to our service with a single-use authorization code. The reader collects the code and exchanges it directly with Victron using a verifier held on the reader. The pairing service has no access to that verifier, your VRM access or refresh tokens, or your energy readings.

The service temporarily processes a session identifier, matching digits, a challenge, verification values for the reader and browser, and the code or denial. It stores hashes of the secret proofs. A secure, HTTP-only first-party cookie ties the browser to the request for up to ten minutes. The service clears it on a valid callback.

Pairing expires after ten minutes. A code or denial can be collected for at most 60 seconds within that window. Collection or cancellation deletes the active record. Expired records become unusable immediately and are removed by a scheduled cleanup that can run later.

Cloudflare processes connection information such as IP addresses and request headers to deliver the service and limit abuse. We use your browser’s language preference to display the pairing page. Victronink includes no advertising or analytics trackers and does not sell personal data.

## When you view your installation

The reader requests read-only access (`vrm:read`) from Victron. It lists the installations available to your account and requests system status, power readings, daily energy totals and timestamps for the installation you choose. It sends Victron the selected installation ID and app version. Victronink cannot change your equipment settings.

The app normally requests updates every minute while open. If you enable the sleep screen, the reader can also update while locked. Anyone who can see the screen can read the displayed name and energy data, including the last saved reading when offline. Disable the sleep screen on a shared reader.

## What stays on your reader

**Stay signed in** is on by default. The app stores access and refresh tokens, expiry information, a random login identifier, your selected installation ID and name, and the most recent readings with timestamps and refresh status. It replaces the saved readings as new data arrives and clears the previous site’s cache when you switch installations.

Credentials and cached readings use AES-GCM encryption tied to the app’s device identifier and deployment. The identifier is not a hardware secret. Display preferences are stored separately in plain text and can include a nickname, scale settings, an awake setting, the random login identifier and the installation ID. Protect the reader and its storage card. These files have no automatic deletion date.

Turn off **Stay signed in** before pairing to keep that session in memory only. Saved sleep updates will be unavailable. Closing a temporary session does not revoke access at Victron.

## Removing access

Choose **Settings → Sign out** and confirm before sharing or disposing of the reader. The app clears its local sign-in, readings and display preferences and asks Victron to revoke the refresh token. If the reader is offline, a request fails or the device is lost, review and revoke access in VRM. Check for a storage error before handing the device to someone else. Signing out of Victronink leaves your VRM account and phone browser session intact.

## Other services and questions

Victron handles account sign-in, authorization and VRM requests. Cloudflare hosts the pairing service. Xteink provides the reader platform and routes Studio preview requests through its proxy. Only use a Studio session you trust. These providers handle network and account information under their own policies. The pairing limits above describe our application records and do not set retention periods for provider infrastructure or backups.

For questions, [contact the Victronink maintainers on GitHub](https://github.com/octoleo/victronink/issues). Issues are public. Never post credentials, QR links, installation identifiers, screenshots of personal data or unredacted logs. Ask for a private contact method if you need to discuss a particular account.
