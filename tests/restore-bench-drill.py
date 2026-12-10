#!/usr/bin/env python3
"""Unit tests for the restore bench's drill (roles/restore_bench/files/restore-bench-drill, #449).

The parts that keep a restored guest off the LAN are pure functions: the bridge
check, the config sanitiser and the check run on the config PVE reads back.
They are tested here against the shapes the estate's own guests have. Run:
python3 tests/restore-bench-drill.py
"""

import importlib.machinery
import importlib.util
import os
import sys
import tempfile
import time
import unittest

sys.dont_write_bytecode = True  # the drill has no .py suffix; keep roles/ free of __pycache__

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
SCRIPT = os.path.join(ROOT, "roles", "restore_bench", "files", "restore-bench-drill")

loader = importlib.machinery.SourceFileLoader("drill", SCRIPT)
spec = importlib.util.spec_from_loader("drill", loader)
drill = importlib.util.module_from_spec(spec)
loader.exec_module(drill)

BR, MEM, CORES = "vmbr0", 12288, 4

HAOS = """\
#Home Assistant
agent: enabled=1
balloon: 8192
bios: ovmf
cores: 2
cpu: Broadwell-noTSX-IBRS
memory: 8192
net0: virtio=02:8B:4F:E2:7B:AF,bridge=vmbr0
onboot: 1
protection: 1
scsi0: drill:vm-100-disk-1,size=32G
serial0: socket
serial1: /dev/ttyS1
startup: order=1
usb0: host=303a:831a
usb1: host=303a:4001

[PENDING]
usb2: host=1234:5678
"""

XWS = """\
agent: 1
balloon: 24576
cores: 6
cpu: cputype=Broadwell-noTSX-IBRS,flags=+md-clear;+ssbd
memory: 24576
net0: virtio=BC:24:11:15:3D:2A,bridge=vmbr0,firewall=1
hostpci0: 0000:00:02.0
sockets: 1
"""

PUB = """\
arch: amd64
cores: 2
features: nesting=1
hostname: pub
memory: 1024
mp0: /mnt/neptune-lentago/web,mp=/srv/www
mp1: /mnt/neptune-lentago/claude-jobs,mp=/srv/claude-jobs,ro=1
mp2: drill:vm-114-disk-1,mp=/data,size=8G
net0: name=eth0,bridge=vmbr1,gw=192.168.139.1,hwaddr=BC:24:11:00:00:01,ip=192.168.139.9/24,tag=5,type=veth
onboot: 1
rootfs: drill:vm-114-disk-0,size=8G
dev0: /dev/net/tun
lxc.mount.entry: /dev/kmsg dev/kmsg none defaults,bind,create=file
lxc.cgroup2.devices.allow: c 189:* rwm
unprivileged: 1
"""


def pairs(text):
    return drill.parse_conf(text)


class Sanitise(unittest.TestCase):
    def check(self, kind, text):
        new, changes = drill.sanitise(kind, text, BR, MEM, CORES)
        self.assertEqual(drill.check_config(kind, pairs(new), BR, MEM, CORES), [], new)
        return dict(pairs(new)), new, changes

    def test_haos_loses_radios_and_pending(self):
        cfg, new, _ = self.check("qemu", HAOS)
        self.assertNotIn("usb0", cfg)
        self.assertNotIn("usb1", cfg)
        self.assertNotIn("[PENDING]", new)
        self.assertNotIn("usb2", new)
        self.assertNotIn("startup", cfg)
        self.assertNotIn("protection", cfg)  # it would block the destroy (kalmia#388)
        self.assertEqual(cfg["serial0"], "socket")  # a socket serial console stays
        self.assertNotIn("serial1", cfg)  # a host serial device does not
        self.assertEqual(cfg["onboot"], "0")
        self.assertEqual(cfg["memory"], "8192")
        self.assertEqual(cfg["scsi0"], "drill:vm-100-disk-1,size=32G")

    def test_original_haos_fails_the_check(self):
        problems = drill.check_config("qemu", pairs(HAOS), BR, MEM, CORES)
        self.assertTrue(any("usb0" in p for p in problems))
        self.assertTrue(any("onboot" in p for p in problems))

    def test_workstation_fits_the_bench(self):
        cfg, _, changes = self.check("qemu", XWS)
        self.assertEqual(cfg["memory"], "12288")
        self.assertEqual(cfg["balloon"], "0")
        self.assertEqual(cfg["cores"], "4")
        self.assertEqual(cfg["sockets"], "1")
        self.assertNotIn("hostpci0", cfg)
        self.assertEqual(cfg["net0"], "virtio=BC:24:11:15:3D:2A,bridge=vmbr0")
        self.assertIn("memory 24576 -> 12288", changes)

    def test_container_keeps_volumes_and_loses_binds(self):
        cfg, _, _ = self.check("lxc", PUB)
        self.assertNotIn("mp0", cfg)
        self.assertNotIn("mp1", cfg)
        self.assertEqual(cfg["mp2"], "drill:vm-114-disk-1,mp=/data,size=8G")
        self.assertNotIn("dev0", cfg)
        self.assertNotIn("lxc.mount.entry", cfg)
        self.assertNotIn("lxc.cgroup2.devices.allow", cfg)
        self.assertEqual(cfg["onboot"], "0")
        net = dict(drill.split_opts(cfg["net0"]))
        self.assertEqual(net["bridge"], BR)
        self.assertNotIn("tag", net)
        self.assertEqual(net["hwaddr"], "BC:24:11:00:00:01")

    def test_nic_without_bridge_gets_the_isolated_one(self):
        cfg, _, _ = self.check("qemu", "memory: 512\nnet0: virtio=AA:BB:CC:DD:EE:FF\n")
        self.assertIn("bridge=vmbr0", cfg["net0"])

    def test_check_catches_each_leak(self):
        for kind, text, needle in (
            ("qemu", "net0: virtio=AA,bridge=vmbr1\n", "bridge is vmbr1"),
            ("qemu", "net0: virtio=AA,bridge=vmbr0,tag=5\n", "has tag"),
            ("qemu", "usb0: host=1:2\n", "usb0"),
            ("qemu", "memory: 16384\n", "memory"),
            ("qemu", "cores: 4\nsockets: 2\n", "vCPUs"),
            ("lxc", "mp0: /mnt/x,mp=/y\n", "bind mount"),
            ("lxc", "onboot: 1\n", "onboot"),
            ("qemu", "protection: 1\n", "protection"),
            ("qemu", "serial1: /dev/ttyS0\n", "host serial"),
            ("lxc", "lxc.cgroup2.devices.allow: c 189:* rwm\n", "lxc.cgroup2.devices.allow"),
            ("lxc", "protection: 1\n", "protection"),
        ):
            problems = drill.check_config(kind, pairs(text), BR, MEM, CORES)
            self.assertTrue(any(needle in p for p in problems), (text, problems))


class Isolation(unittest.TestCase):
    def tree(self, layout):
        root = tempfile.mkdtemp()
        for dev, info in layout.items():
            os.makedirs(os.path.join(root, dev))
            if info.get("hw"):
                os.makedirs(os.path.join(root, dev, "device"))
            if "members" in info:
                os.makedirs(os.path.join(root, dev, "brif"))
                for m in info["members"]:
                    open(os.path.join(root, dev, "brif", m), "w").close()
        return root

    OK_FWD = {"net.ipv4.ip_forward": "0", "net.ipv6.conf.all.forwarding": "0"}

    def test_bench_layout_passes(self):
        root = self.tree({"lan0": {"hw": True}, "vmbr0": {"members": ["tap100i0", "veth114i0"]},
                          "tap100i0": {}, "veth114i0": {}})
        self.assertEqual(drill.check_isolation(root, self.OK_FWD, {"vmbr0": []}), [])

    def test_installer_layout_fails(self):
        root = self.tree({"lan0": {"hw": True}, "vmbr0": {"members": ["lan0"]}})
        problems = drill.check_isolation(root, self.OK_FWD, {"vmbr0": ["192.168.139.8/24"]})
        self.assertTrue(any("member lan0" in p for p in problems))
        self.assertTrue(any("address" in p for p in problems))

    def test_vlan_or_bond_member_fails(self):
        root = self.tree({"vmbr0": {"members": ["lan0.5"]}, "lan0.5": {}})
        self.assertTrue(drill.check_isolation(root, self.OK_FWD, {}))

    def test_forwarding_fails(self):
        root = self.tree({"vmbr0": {"members": []}})
        fwd = dict(self.OK_FWD, **{"net.ipv4.ip_forward": "1"})
        self.assertTrue(drill.check_isolation(root, fwd, {}))


class Archives(unittest.TestCase):
    def test_newest_complete_archive(self):
        names = [
            "vzdump-qemu-100-2026_12_09-20_00_01.vma.zst",
            "vzdump-qemu-100-2026_12_10-00_00_02.vma.zst",
            "vzdump-qemu-100-2026_12_10-04_00_01.vma.dat",
            "vzdump-qemu-100-2026_12_10-00_00_02.log",
            "vzdump-lxc-100-2026_12_11-00_00_00.tar.zst",
            "vzdump-qemu-1000-2026_12_12-00_00_00.vma.zst",
        ]
        ts, name = drill.newest_archive(names, 100, "qemu")
        self.assertEqual(name, "vzdump-qemu-100-2026_12_10-00_00_02.vma.zst")
        self.assertEqual(drill.busy(names), ["vzdump-qemu-100-2026_12_10-04_00_01.vma.dat"])
        self.assertIsNone(drill.newest_archive(names, 105, "lxc"))


class Rotation(unittest.TestCase):
    COVERED = [(100, "qemu"), (102, "qemu"), (105, "lxc")]

    def test_never_drilled_first_then_oldest(self):
        state = {"guests": {"100": {"last_drill_ts": 50}, "102": {"last_drill_ts": 10}}}
        self.assertEqual(drill.next_guest(self.COVERED, state), (105, "lxc"))
        state["guests"]["105"] = {"last_drill_ts": 99}
        self.assertEqual(drill.next_guest(self.COVERED, state), (102, "qemu"))

    def test_cycle_completes_and_restarts(self):
        state = {}
        now = time.time()
        for vmid, _ in self.COVERED:
            drill.advance_cycle(state, self.COVERED, vmid, now)
        self.assertEqual(state["cycle"], 2)
        self.assertEqual(state["cycle_done"], [])
        self.assertEqual(state["last_cycle_completed"], now)

    def test_done_guests_wait_for_the_next_cycle(self):
        state = {"cycle_done": [105], "guests": {"105": {"last_drill_ts": 0}}}
        self.assertNotEqual(drill.next_guest(self.COVERED, state)[0], 105)


class Receipt(unittest.TestCase):
    def test_fragment_and_summary_carry_no_names(self):
        rec = {"started_at": "2026-12-11T10:15:00Z", "finished_at": "2026-12-11T10:40:00Z",
               "vmid": 100, "type": "qemu", "class": "haos", "dump_age_hours": 6.2,
               "restore_minutes": 9.5, "boot_minutes": 2.1, "boot_state": "agent",
               "result": "pass", "stage": None, "bench_pve": "9.3.1", "notes": ["x"],
               "detail": "secret detail"}
        state = {"covered_cache": [[100, "qemu"]], "guests": {"100": {**rec, "last_drill": rec["started_at"]}},
                 "cycle_done": [100]}
        frag = drill.fragment(state, rec, "9.3.1", time.time())
        self.assertNotIn("detail", str(frag))
        self.assertNotIn("notes", frag["last_run"])
        self.assertEqual(frag["rotation"]["drilled"], 1)
        md = drill.monthly_summary([rec], "2026-12", "9.3.1")
        self.assertIn("| All checks green? | Yes |", md)
        self.assertIn("haos 100", md)
        self.assertNotIn("secret", md)


if __name__ == "__main__":
    unittest.main(verbosity=1)
