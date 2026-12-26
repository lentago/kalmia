# ADR-0008: Raspberry Pi cards and a kiosk base, with the product left out

**Status:** Accepted (2026-12-26; #476)

## Context

Two Raspberry Pi screens run in the estate, and a third is planned. Each boots
to one full-screen web page on a read-only root. Everything that makes that
work was written inside one product's private repo: the card writer, the image
capture, the chroot image build, the browser session, the `/data` image and the
wifi watchdog. The second screen could only be had by adding a mode to the
first product's playbook. A retro-gaming Pi with a vendor operating system
needs the card writer and nothing else.

kalmia already owns the substrate for guests, workstations and the restore
bench, and #20 asks that a new target class land without touching the existing
ones.

## Decision

kalmia owns two things for Raspberry Pis, and they are separate:

- **`forge/pi/`: card images.** `card-write.sh` writes, verifies and gives a
  card its own identity. `card-capture.sh` turns a running Pi into an image.
  `card-build.sh` runs a playbook against an image in a chroot. They know
  nothing about kiosks. Written without a hostname, a card is left exactly as
  the image has it, which is what a vendor image needs.
- **`roles/pi_kiosk`: the kiosk base.** Its contract is one URL in, one
  full-screen page out. It covers the browser session, the read-only root,
  `/data`, key-only SSH and the wifi watchdog.

**The product stays out.** The page, the server behind it, credentials,
tunnels, firewalls, inventories and card images belong to the product's repo.
Two seams carry what a product needs: card scripts take `--hook` scripts that
run with the card mounted, and a product's play includes the role and adds its
own tasks around it.

**A product pins kalmia by commit.** It records one kalmia commit, checks it
out next to its own play and points `ANSIBLE_ROLES_PATH` at it. A change here
reaches an installed screen only when that product moves its pin.

## Alternatives

- **Leave it in the product's repo.** No work now, but each new screen is
  another mode in an unrelated, private playbook, and public products could not
  use it at all.
- **Only move the card scripts.** Enough for the gaming Pi. The kiosk half is
  where the hard-won fixes are, and there are already two users of it.
- **Publish an Ansible collection.** The usual way to version a role. It adds a
  release process for a role with two consumers; a commit pin gives the same
  guarantee. Worth revisiting if someone outside the estate uses it.
- **pi-gen or rpi-image-gen.** They build an operating system from packages.
  The estate starts from a stock image or a proven card, and one playbook
  serves both a live Pi and an image, so there is nothing to keep in step.

## Consequences

- A new card can be built from a captured one with no Pi on the desk, and a
  change to the role can be tried against a stock image the same way. The first
  card of a line still needs one boot in a Pi, which creates its user and
  unlocks its wifi.
- Fixes to the session, the watchdog or the card writer are made once. Each
  product still has to move its pin and test before its screen gets them.
- Card images hold wifi passwords and host keys. They never belong in this
  public repo or on the LAN web server; `forge/pi/README.md` says so and the
  scripts write them mode 0600.
- CI covers the target checks, the lint and the syntax. It cannot boot a Pi, so
  a change to the session needs a bench card before a product adopts it.
- The workstation profiles and `terraform/` are unchanged.
