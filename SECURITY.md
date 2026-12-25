# Security Policy

This repository is the monorepo: the `paranoid` launcher, the ecosystem installer
(`install.sh`), `verify-releases.sh`, the shared docs, the GUI, and all five tools
(`securetrash`, `vaultwatch`, `panic`, `ghostdraft`, `seedsplit`), each of which also
carries its own `SECURITY.md` for tool-specific scope.

## Reporting a vulnerability

**Do not open a public issue for an exploitable vulnerability.**

Use GitHub's private vulnerability reporting:

1. Go to the **Security** tab → **Report a vulnerability**
   (<https://github.com/Di-kairos/paranoid-tools/security/advisories/new>).
2. Describe the issue, the affected version or commit, and a reproduction if possible.

All five tools live in this repository, so this is the single reporting channel —
name the affected tool (securetrash, vaultwatch, panic, ghostdraft, seedsplit,
the launcher, or the GUI) in the report.

## Scope

In scope for this repository:

- **`install.sh`** — anything that lets an unverified or substituted artifact be
  installed: signature or checksum verification that can be skipped, downgraded or
  spoofed; the pinned public key being bypassable; a failure that reports success.
- **`paranoid`** — the launcher executing code from a directory the user did not
  intend (the `Update` item resolves an installer path), or misreporting state in a
  way that leads someone to act on a false belief (e.g. showing a vault as closed
  while it is mounted).
- **`verify-releases.sh`** — reporting a release as verified when it is not.
- **Docs** — a claimed guarantee the code does not provide. In this project a
  misleading claim *is* a security defect, not a documentation nit.

Out of scope here (report upstream or in the tool's repo):

- Behaviour of `hdiutil`, BitLocker, VeraCrypt, `skhd` or `openssl` themselves.
- The limits already stated in [THREAT-MODEL.md](THREAT-MODEL.md) — notably that
  overwriting on an SSD is not a guarantee, that an open vault is readable by anyone
  at the machine, and that a single Ed25519 key signs all five tools.

## Release signing

Releases are signed with an Ed25519 key (`releases@paranoid-tools`); the public key is
published in each tool's `SECURITY.md` and pinned inside every installer. The same key
covers all five tools — the blast radius of a compromise, and the absence of in-band
revocation, are described in [THREAT-MODEL.md](THREAT-MODEL.md#verify-dont-trust).

To check the published releases yourself, without trusting the installer:

```bash
bash verify-releases.sh
```

It checks all four signed files of every release — the tool, its PowerShell twin and
both installers — and treats anything that did not download as a failure, not a pass.

### What protects the process that produces those signatures

A signature proves where an artifact came from; it does not protect the place it comes
from. Stated plainly, because the honesty is the point:

- **One person maintains this project.** There is no second reviewer, and no release
  requires anyone else's approval. Do not read "signed" as "independently reviewed".
- **Releases are cut by `release.yml` from a tag**, in a job whose token is scoped to
  `contents: write`; every other workflow runs with a read-only token, and every
  external action is pinned by commit SHA rather than a moving tag.
- **The signing key lives in Actions secrets** of this repository. Anyone who can push
  a tag here can therefore produce a correctly signed artifact — the release process
  and the source sit in the same trust zone. That is the honest boundary of what the
  signature buys you.
- **`main` blocks force-pushes and deletion; it does not require review.** A repository
  ruleset denies non-fast-forward pushes and branch deletion, with no bypass for anyone,
  the maintainer included: credentials that leak can still add a commit, but they cannot
  quietly rewrite what is already published or erase the branch. Requiring pull requests
  or review would be ceremony with one maintainer, and is deliberately not enabled — that
  part remains what it looks like, a project with a single pair of eyes.

### If the signing key is compromised

There is no in-band revocation — an installer pins the public key, so a key that has
leaked keeps verifying until users update. The plan, in order:

1. Publish the compromise at the top of this file and of the root `README.md`, naming
   the last release believed to be honest and the date the key must no longer be
   trusted. Assume users see this before they see anything else.
2. Generate a new Ed25519 key offline, replace the Actions secret, and re-sign and
   re-publish every current release under the new key.
3. Update the pinned public key in every installer, in `verify-releases.sh` and in each
   `SECURITY.md`, and cut a new patch release of all five tools so a normal update path
   carries the new pin.
4. Keep the old key's fingerprint published as revoked, so an artifact signed with it
   can be recognized as untrusted after the fact rather than merely failing quietly.

### Rubis Music update key — not an adopted procedure, not rehearsed

> Not an adopted procedure and not a promise. Nothing below has been rehearsed, and no
> rehearsal is planned: on 2026-12-23 the owner decided not to build the key-rotation mode
> the release script would need for a key change (see Decisions at the end). There is no
> tested way to change this key, and recovery after its theft or loss is not assured. What
> follows describes what Sparkle allows, what the release process cannot do, and what
> users are left with. The Sparkle behaviour was read in the Sparkle 2.9.6 source that
> Rubis builds with; no key change has been exercised end to end.

`verify-releases.sh --rubis` pins the Rubis Sparkle EdDSA public key in
`rubis-verify/rubis-verify.swift` — SHA-256 of its 32 bytes:
`dd37bb3a1d2a5e51c6273f45e54fa8c6e7dd1ec9b995a58b3a826b9e7cc9671b`. The matching private key
exists in one copy: in the keychain of the release MacBook, which also holds the Developer
ID identity of team `TA24A89R8H` (Rubis D-022). Rubis source requires a signed feed and
checks the update before extracting it (`SURequireSignedFeed`,
`SUVerifyUpdateBeforeExtraction`, `SUSignedFeedFailureExpirationInterval` = 20 days; Rubis
D-033). The first release with these keys is 0.11.11 (build 42, published 2026-12-21);
copies of 0.11.10 and older were built without them.

**What Sparkle does when the key changes (read in the 2.9.6 source).** An installed copy
knows only the key it shipped with. Older releases may have been built with an earlier
Sparkle; only 2.9.6 was read.

*Copies of 0.8.5 to 0.11.10* read the feed without checking any signature on it, so there
is no 20-day wait, and whoever can serve the feed can hide releases or point to any image
without a key. The image is checked after extraction and accepted if either the old EdDSA
key verifies it (the app inside then needs only a valid code signature and some EdDSA
key — Sparkle refuses an update that removes the key), or the app inside
meets the installed app's designated requirement — identifier `com.dikairos.escapement`,
Developer ID of team `TA24A89R8H` — and the new key it carries verifies the image.
Copies of 0.8.4 and older were not signed with Developer ID:
their designated requirement is different, and the Developer ID route is not guaranteed for
them.

*Copies with D-033* accept an update in one of two ways:

- the disk image is signed with the old EdDSA key — then the app inside may carry any key,
  and only needs a valid code signature, not one from team `TA24A89R8H`;
- the old key does not verify, and the disk image itself is Developer ID–signed by the same
  team as the installed app — then the app inside must carry a new key that verifies the
  same image. This is Sparkle's only way to move to a new key without the old one. It does
  not apply to delta or package updates. (Sparkle's documentation also asks for the image to
  be notarized and stapled; Rubis's `make-dmg.sh` does all three.)

The feed carries one signature, checked with the installed copy's key. A feed signed with a
different key is refused. Each user account records the date of its first refusal (in the
app's user defaults); 20 days after it, the next check reads the feed anyway, in a reduced
mode: an eligible update may be shown (background checks leave out versions the user
skipped), and is downloaded only after the user clicks Install (never on its own, even with
automatic install on), with no release notes, links or critical flag, and informational and
package updates are dropped. The disk-image checks above do not relax. The 20 days count per
user account from its own first failed check, so a copy that is rarely opened waits longer;
any feed that verifies resets the count.

**Why `sign-appcast.sh` cannot change the key today.** It refuses unless the keychain key
equals `SUPublicEDKey` in `App/Info.plist` and `project.yml`; it checks the previously
committed feed with the keychain key, so the first feed under a new key is rejected as
"changed by someone else"; and it allows no change to already published items beyond the
text of titles and notes, so their signatures cannot be redone. The release script therefore
cannot publish a feed under a different key. A rotation mode for it was drafted and then
cancelled (owner's decision, 2026-12-23): the draft sits on an unmerged branch of Rubis
(`wip/key-rotation`), has never signed a release, is not maintained, and there is no
commitment to finish it, during an incident or otherwise. Sparkle's `sign_update` can by
itself sign a feed with a different EdDSA private key, without any of the script's release
checks; that has not been tried for a Rubis release.

#### If the key is stolen — what follows

Stolen means someone else has a copy; the owner may still have it too. This is not a
procedure: there is none.

- Whoever holds the key, together with a way to serve the feed (the
  `Di-kairos/rubis-releases` repository, or an interception of HTTPS), can offer an update
  that copies trusting this key accept, if it also passes the image checks above. Installed
  copies with automatic checks on keep checking on their own (at launch and hourly since
  0.8.9, daily before); an announcement does not stop them.
- The owner can stop publishing and say so at the top of this file, of the Rubis README and
  of the `rubis-releases` README, with the date from which the key is not trusted and the
  SHA-256 of the last image believed honest. *Does not give:* a warning to anyone who does
  not read those pages, or a channel independent of GitHub — none exists. Decision i covers
  the key fingerprint only, and its record is not published.
- Everything in the MacBook keychain has to be treated as exposed until shown otherwise:
  Developer ID, notarization credentials, and any GitHub credentials stored there. If both
  the EdDSA key and the Developer ID were taken, nothing in Sparkle can tell the thief from
  the owner. What revoking the Developer ID with Apple does to copies already installed has
  not been checked; if macOS then refuses to launch them, they lose in-app updates as well.
- One possible way to move installed copies to a new key, if the owner still has the old
  one: a transition release — its app carrying the new key, its image and the feed signed
  with the old one — and after it a first feed under the new key. Sparkle allows both (see
  above). The release script can produce
  neither, and its rotation mode was cancelled. Without the old key (the MacBook itself was
  taken) the transition is impossible; what remains is the unverified Developer ID route
  under "If the key is lost", which a thief holding that Developer ID can use too.
- Once the key is shared, the EdDSA signature alone cannot tell a transition release from
  one the thief signs. The Developer ID, notarization and bundle ID checks still can, as
  long as that identity was not taken too. No independently published image hash exists.
  Copies with D-033 that miss the transition may still move through Developer ID, but a
  thief who goes on serving a feed signed with the old key keeps them out of the 20-day
  fallback.
- For an image installed by hand, a hash read from the same GitHub account establishes
  nothing if the thief controls that account; the Developer ID checks are what is left, on
  the same condition as above.
- Copies that already installed a thief's build run the thief's code. Replacing the app
  does not undo what that code did, and there is no way to find or reach those copies.
- Paranoid Tools: copies of the helper already built keep the old key pinned. They go on
  reporting old-key releases as verified (the thief's too, if those also pass its Developer
  ID, notarization and bundle ID checks), report freshness as "could not verify" as they
  always do, and would report a release under a new key as a mismatch. The helper's revoked
  list fires only when the pinned key itself is listed; a helper rebuilt around a new key
  rejects old-key releases as a plain mismatch, not as "revoked".
- Publishing the old fingerprint as revoked changes nothing inside installed copies. Older
  releases would not be re-signed.

#### If the key is lost — what follows

Lost means nobody has it — for example the only MacBook is destroyed. Nobody can sign with
it, the owner included. If the machine is merely missing, it may be in someone's hands:
treat the key as stolen. This is not a procedure either.

- The loss itself compromises nothing, and the last signed release stays valid. Updates New
  releases through the existing release process stop, possibly for good; releases already
  published stay available to older copies. The owner can say so at the top of this file and
  of the Rubis README. The app does not notice the loss: the published feed still verifies,
  so neither a background check nor Check for Updates warns of it.
- A release under a new key would need a new EdDSA key, a Developer ID certificate of the
  same team (the fallback matches the team, not the certificate), an image that is
  Developer ID–signed, notarized and stapled, and a feed signed with the new key. The
  release script cannot publish that feed, and its rotation mode was cancelled.
- If such a feed were published: copies of 0.8.5 to 0.11.10 may take the release through
  the app's Developer ID without a wait; 0.8.4 and older may need a download by hand. Copies
  with D-033 refuse the feed, and 20 days after each copy's first refusal may offer the
  update in the reduced mode — to be clicked by the user, without release notes. None of
  this has been run. *Does not give:* security fixes to D-033 copies in those 20 days, or
  anything to a copy that never checks for updates or whose user declines.
- While the existing feed goes on verifying, the 20 days do not start, and no new fix can
  reach installed copies through it. A later release, if there is one, has to be downloaded
  by hand.
- Paranoid Tools: copies of the helper already built keep the old pin. They go on verifying
  the last old-key feed without establishing its freshness, and would report a feed under a
  new key as a mismatch.

A limitation for later versions: Sparkle's documentation
(https://sparkle-project.org/documentation/customization/, read 2026-12-21) lists
`SUAllowsKeyRotationBeforeExtraction`, available since Sparkle 2.11, default YES unless
`SUSignedFeedFailureExpirationInterval` is 0; the 2.9.6 source does not have it. A Rubis
built with a newer Sparkle must not set it to NO, or its copies cannot take the Developer
ID route at all. Leaving it on does not make that route a working procedure. A newer
Sparkle's source has not been read.

#### Decisions (owner, 2026-12-22; iii withdrawn 2026-12-23)

The owner accepted the three recommendations below on 2026-12-22. On 2026-12-23 he
withdrew the third: the rotation mode will not be built and the rehearsal will not be
held. The draft's tests brought up the login-keychain password window again and again; the
rehearsal would have needed the same access. The owner judged that work out of proportion
to how likely this key is to be a target. Of the other two, i is not in effect yet (no DNS
record is published) and ii is.

i. **Where the fingerprint is to be published outside GitHub.** Decided, not done: a DNS
   TXT record on the owner's own domain, in a registrar/DNS account with its own
   credentials and second factor, DNSSEC-signed if the registrar offers it. Chosen because
   it needs a second, unrelated account to be broken; a website deployed from the same
   GitHub account, or a mirror pushed from it, adds nothing, and a printed copy protects
   only the owner, not users. *Does not give:* anything until the record exists — users
   have no fingerprint from outside GitHub today.
ii. **How many copies of the secret key, and where.** Decided: keep one, with no backup, as
   D-022 decided; every extra copy adds a way to be stolen. After a loss, Developer ID gives
   a possible but unverified way to a new key (above); after a theft, that way is the
   owner's alone only if the Developer ID was not taken with the key. On 2026-12-22 this was
   to be revisited after rehearsing the lost-key route; with the rehearsal withdrawn, one
   copy stays the decision. *Does not give:* an established way back from either loss or
   theft — either may end in-app updates.
iii. **Rehearsal.** Withdrawn on 2026-12-23: not held, and none is planned, Sparkle upgrades
   included. It would have run both routes — a transition release signed with the old key,
   and loss through Developer ID — on a throwaway app with throwaway keys, from a build
   with D-033 and from one without it. *Does not give:* a run of either key-change route.
   What has been run is the ordinary path: signed, unsigned and altered feeds against the
   real Sparkle (Rubis D-033), and a same-key update from 0.11.10 to 0.11.11.
