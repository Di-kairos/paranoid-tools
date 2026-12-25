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
> that the steps depend on (see Decisions at the end). There is no tested way to change
> this key. What follows describes what Sparkle allows and what would have to be built
> and done during an incident.
> The Sparkle behaviour it relies on was read in the Sparkle 2.9.6 source that Rubis
> builds with; it has not been exercised end to end.

`verify-releases.sh --rubis` pins the Rubis Sparkle EdDSA public key in
`rubis-verify/rubis-verify.swift` — SHA-256 of its 32 bytes:
`dd37bb3a1d2a5e51c6273f45e54fa8c6e7dd1ec9b995a58b3a826b9e7cc9671b`. There is one such key,
in one place: the keychain of the release MacBook, which also holds the Developer ID
identity of team `TA24A89R8H` (Rubis D-022). Rubis source requires a signed feed and checks
the update before extracting it (`SURequireSignedFeed`, `SUVerifyUpdateBeforeExtraction`,
`SUSignedFeedFailureExpirationInterval` = 20 days; Rubis D-033). The first release with
these keys is 0.11.11 (build 42, published 2026-12-21); copies of 0.11.10 and older were
built without them.

**What Sparkle 2.9.6 does when the key changes.** An installed copy knows only the key it
shipped with.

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
app's user defaults); 20 days after it, that copy reads the feed anyway, in a reduced mode:
an update is shown but downloaded only after the user clicks Install (never on its own, even
with automatic install on), with no release notes, links or critical flag, and
informational and package updates are dropped. The disk-image checks above do not relax.
The 20 days count per user account from its own first failed check, so a copy that is
rarely opened waits longer; any feed that verifies resets the count.

**Why `sign-appcast.sh` cannot change the key today.** It refuses unless the keychain key
equals `SUPublicEDKey` in `App/Info.plist` and `project.yml`; it checks the previously
committed feed with the keychain key, so the first feed under a new key is rejected as
"changed by someone else"; and it allows no change to already published items beyond the
text of titles and notes, so their signatures cannot be redone. Every key change below therefore depends on a rotation mode of that script that
is **not implemented today and not planned** (owner's decision, 2026-12-23). A draft of
it sits on an unmerged branch of Rubis (`wip/key-rotation`); it has never signed a
release and is not maintained. A key change would begin with finishing and testing that
mode, during the incident itself.

#### If the key is stolen

Stolen means someone else has a copy; the owner may still have it too. Whoever holds it,
together with a way to serve the feed (the `Di-kairos/rubis-releases` repository, or an
interception of HTTPS), can ship an update every installed copy accepts as genuine.

1. Stop publishing. State at the top of this file, of the Rubis README and of the
   `rubis-releases` README the date from which the key is not trusted and the last build
   believed honest, with the SHA-256 of its disk image; repeat it on the channel that does
   not depend on GitHub (see decision i). *Does not give:* a warning to anyone who does
   not read those pages. Installed copies with automatic checks on keep checking on their own
   (at launch and hourly since 0.8.9, daily before), and trust anything signed with the old key.
2. Treat everything in the MacBook keychain as exposed until shown otherwise: Developer ID,
   notarization credentials, and any GitHub credentials stored there. Revoke what was exposed (Developer ID with
   Apple) and lock down `rubis-releases`. *Does not give:* if both the EdDSA key and the
   Developer ID were taken, nothing in Sparkle can tell the thief from the owner — both
   paths above are open to them. What revoking the Developer ID does to copies already
   installed has not been checked.
3. Make a new key on a clean machine. Build a transition release whose app carries the new
   key, sign its image and the feed with the **old** key, and publish the image's SHA-256
   through the independent channel. Installed copies take it the normal way, without the
   20-day wait. *Does not give:* any way for a user to tell this release from one the
   thief signs with the same key, other than the out-of-band hash. Needs the script's
   rotation mode (not implemented today). Copies that never install it stay on the old key.
   If the owner no longer has the old key (the MacBook itself was taken), this step cannot
   be done: go to steps 2–3 of the lost-key route. *Does not give:* any edge over the thief,
   who holds the old key and, unless revoked, the Developer ID that route relies on.
4. From the next release on, sign image and feed with the new key only. Copies of 0.8.5
   to 0.11.10 take it through the app's Developer ID; copies with D-033 still on the old key
   fall back to the 20-day route. *Does not give:* protection for those copies — a
   thief who can serve the feed signs it with the old key, which keeps them out of the
   fallback and in the thief's hands. Their way out is downloading the disk image by hand
   and checking its hash.
5. Copies that already installed a thief's build run the thief's code, with whatever key it
   carries; no release of the owner's is guaranteed to reach them. Tell users to delete the
   app and install the honest image by hand after checking its hash. *Does not give:* a way
   to find or reach those copies; automatic recovery is **not implemented today**.
6. Release Paranoid Tools with the new key pinned. *Does not give:* anything to copies of the
   helper built before — they keep reporting releases signed with the old key as verified
   (the thief's too, if they also pass its Developer ID, notarization and bundle ID checks),
   and the owner's new releases as a mismatch. The helper's revoked
   list, as written today, fires only when the pinned key itself is listed; a build pinning
   the new key rejects old-key releases as a plain mismatch, not as "revoked". Naming the
   revoked key in that result is **not implemented today**.
7. Keep the old fingerprint published as revoked, with the date. Older releases are not
   re-signed: Sparkle installs only the highest compatible version newer than the copy, and
   the helper downloads only the top release (of the rest it checks structure and build
   numbers).

#### If the key is lost

Lost means nobody has it — for example the only MacBook is destroyed. Nobody can sign with
it, the owner included. If the machine is merely missing, it may be in someone's hands:
follow the stolen-key steps instead.

1. Say so at the top of this file and of the Rubis README: updates are paused, this is not
   a compromise, the last release stays valid; anyone who wants the next release early can
   download it by hand once it exists. *Does not give:* a message inside the app — a
   background check shows nothing; a copy with D-033 shows "The update feed is improperly
   signed…" only when the user chooses Check for Updates.
2. On the new release machine: a new EdDSA key, and a Developer ID certificate of the same
   team if the old one went with the machine (the fallback matches the team, not the
   certificate). Build with the new key; Developer ID–sign, notarize and staple the image;
   sign image and feed with the new key — the feed step needs the script's rotation mode,
   **not implemented today**.
3. Copies of 0.8.5 to 0.11.10 take the release at once through the app's Developer ID;
   0.8.4 and older may need a download by hand.
   Copies with D-033 move through the 20-day route: no update for at least 20 days after
   each copy's first refusal, then an offer the user must click, without release notes.
   *Does not give:* security fixes to D-033 copies in those 20 days, or anything to a copy
   that is not opened, has checks off, or whose user declines. Not rehearsed.
4. Release Paranoid Tools with the new key pinned. *Does not give:* anything to older copies
   of the helper; they report every new Rubis release as a mismatch.

Before any of this can be relied on: Sparkle's documentation
(https://sparkle-project.org/documentation/customization/, read 2026-12-21) lists
`SUAllowsKeyRotationBeforeExtraction`, available since Sparkle 2.11, default YES unless
`SUSignedFeedFailureExpirationInterval` is 0; the 2.9.6 source does not have it. A Rubis
built with a newer Sparkle must not set it to NO, or its copies cannot take the lost-key
route. A newer Sparkle's source has not been read.

#### Decisions (owner, 2026-12-22; iii withdrawn 2026-12-23)

The owner accepted the three recommendations below on 2026-12-22. On 2026-12-23 he
withdrew the third: the rotation mode will not be built and the rehearsal will not be
held. He weighed the work — the tests and the rehearsal read Sparkle keys from the login
keychain, and macOS asked for its password on every run — against how likely this key is
to be a target, and decided against it. Of the other two, i is not in effect yet (no DNS
record is published) and ii is.

i. **Where the fingerprint is published outside GitHub.** Decided: a DNS TXT
   record on the owner's own domain, in a registrar/DNS account with its own credentials and
   second factor, DNSSEC-signed if the registrar offers it. It is the only option that needs
   a second, unrelated account to be broken; a website deployed from the same GitHub
   account, or a mirror pushed from it, adds nothing, and a printed copy protects only the
   owner, not users.
ii. **How many copies of the secret key, and where.** Decided: keep one, as D-022
   decided. Loss has a route through Developer ID (step 3 above); theft has none, and
   every extra copy adds a way to be stolen. On 2026-12-22 this was to be revisited after
   rehearsing the lost-key route; with the rehearsal withdrawn, that route stays unverified
   and one copy stays the decision. *Does not give:* a tested way back if that copy is lost.
iii. **Rehearsal.** Withdrawn on 2026-12-23; not held and not planned. The plan was: on
   the release MacBook, before this section is adopted and again after every Sparkle
   upgrade — a throwaway app (its own bundle ID), throwaway keys under a separate keychain
   account, a local feed, and a shortened `SUSignedFeedFailureExpirationInterval` in the
   test build only. Both routes: transition release signed with the old key, and loss
   through Developer ID — from a build with D-033 and from one without it, as 0.11.10 is.
   *Does not give:* without it, every statement in this section about what installed
   copies will do rests on reading the Sparkle source, not on a run.
