# Raspberry Pi card images

Three scripts, for any Raspberry Pi. The reasoning is in
[ADR-0008](../../docs/adr/0008-pi-cards-and-kiosk-base.md); the kiosk that goes
on some of these cards is in [docs/pi-kiosk.md](../../docs/pi-kiosk.md).

| Script | What it does |
|---|---|
| `card-write.sh` | Writes an image to a card, compares the card with the image byte for byte, then gives it a hostname and new SSH host keys |
| `card-capture.sh` | Makes an image of a running Pi whose root is read-only, shrunk to fit any 32 GB card |
| `card-build.sh` | Runs a playbook against a copy of an image, in a chroot, with no Pi |

**An image holds secrets**: saved wifi, SSH host keys and any key the product
put there. The scripts write to `CARD_DIR` (default `~/pi-images`, mode 0700).
Never put an image on a shared folder, a web
server or GitHub. `CARD_NAS` is for a private directory only its owner can read;
the script creates it mode 0700 and the files 0600.

## Write a card

```bash
ls -l /dev/disk/by-id/ | grep -v part        # find the card's name
forge/pi/card-write.sh ~/pi-images/kiosk.img.zst /dev/disk/by-id/usb-… kiosk-2
```

It overwrites the card without asking. It refuses a plain `/dev/sdX` name, any
disk holding a mounted filesystem or swap (through LVM, LUKS and RAID),
anything that is not an SD card or a USB reader, and anything over 300 GB.

**Leave the hostname out for a vendor image** such as Batocera. The card is
written and verified, and nothing on it is changed.

## Build an image

Needs `qemu-user-binfmt`, Ansible with `community.general`, `zstd` and sudo.
The base needs the hash of the raw image beside it, as `<base>.img.sha256`.

```bash
forge/pi/card-build.sh ~/pi-images/kiosk-2026-12-26.img.zst kiosk-new -- \
  -i kiosk-1, pi-kiosk.yml -e pi_kiosk_url=http://127.0.0.1:8080/
```

Start from a captured image. A stock download works too, with `--size 8` to
make room, but it has not had its first boot, so use that to test a play and
not to make a card to install.

A play that must run both here and on a live Pi tests `ansible_is_chroot` and
skips what needs a running system.

## Capture a card

```bash
forge/pi/card-capture.sh --check /etc/pi-kiosk/kiosk.env me@kiosk-1 kiosk-2026-12-26
```

`CARD_NAS=user@host:/dir` also copies the image there and verifies the copy.
`--jump user@host` reaches the Pi through another machine.

## Hooks

`--hook <script>` runs a product's own step with the card mounted. It gets
`CARD_ROOT`, `CARD_HOST` and `CARD_BOOT` (empty during a capture). A hook that
fails fails the run, and a build or capture then deletes its image. Use one to
remove a key that must not be copied to a second card, or to check a build.
The mounted files belong to root, so a hook uses `sudo`.

The target checks and image handling are tested by `tests/pi-cards.sh`.
