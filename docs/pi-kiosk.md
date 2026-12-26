# Raspberry Pi kiosk

`roles/pi_kiosk` turns a Raspberry Pi running Raspberry Pi OS (trixie) into a
screen that boots to one web page. Decision record:
[ADR-0008](adr/0008-pi-cards-and-kiosk-base.md). Cards are written and built
with [`forge/pi/`](../forge/pi/README.md).

## What it sets up

- **The page, full screen.** cage runs Chromium on tty1 and nothing else.
  systemd restarts it if it exits. No desktop, no login prompt, no pointer.
- **Either HDMI port, or both.** Both are forced on at 1080p and show the same
  picture, so the Pi can boot with the monitor off.
- **A read-only root, if you ask for it.** Pulling the plug can't damage the
  card. The browser's profile lives on `/data`, an image on the boot partition,
  so a page's offline copy survives a reboot.
- **Key-only SSH.** No passwords, no root login.
- **A wifi watchdog.** If the router stops answering for three minutes while
  NetworkManager still says "connected", it joins the network again.

## Variables

| Variable | Default | |
|---|---|---|
| `pi_kiosk_url` | none, required | The page |
| `pi_kiosk_after` | `[]` | systemd units the browser waits for |
| `pi_kiosk_hostname` | the inventory name | |
| `pi_kiosk_timezone` | empty: unchanged | An IANA zone |
| `pi_kiosk_data_mb` | `256` | Size of `/data`, fixed when it is created |
| `pi_kiosk_cmdline` | 1080p on both ports | Kernel arguments |
| `pi_kiosk_wifi_watchdog` | `true` | |

## From nothing to a screen

1. Write stock Raspberry Pi OS with Raspberry Pi Imager, setting a user, an SSH
   key and the wifi. Boot it once. That first boot grows the card, creates the
   user and unlocks the wifi, and the role refuses to make the root read-only
   until it has happened.
2. Run the play over SSH, and reboot.
3. Once it works, capture it with `forge/pi/card-capture.sh`. Later cards come
   from that image: written as they are, or changed with `card-build.sh`.

`card-build.sh` also runs the role against a stock image, which tests a change
with no Pi on the desk. That card still owes its first boot, so it is not one
to install.

## Use it in a product

The product's repo pins one kalmia commit, checks it out, and puts its
`roles/` on `ANSIBLE_ROLES_PATH`. Its play adds what is its own:

```yaml
- hosts: screens
  become: true
  roles:
    - role: pi_kiosk
      vars:
        pi_kiosk_url: http://127.0.0.1:8080/
        pi_kiosk_after: [my-page.service]
  tasks:
    - name: Install the page's server
      # …
    - name: Turn on the read-only root, last
      ansible.builtin.include_role:
        name: pi_kiosk
        tasks_from: overlay
```

Serve the page from the Pi itself where you can. The browser shows an error
page if its first load fails, so a page that must survive an outage needs a
local server that always answers.

## Changing a kiosk

With the overlay on, a change made on the Pi is gone at the next boot, and the
role refuses to run. Turn it off, change it, turn it back on:

```bash
ssh <pi> 'sudo raspi-config nonint disable_overlayfs && sudo reboot'
ansible-playbook …        # with the overlay step on
ssh <pi> sudo reboot
```
