import os
from pathlib import Path
import sys
import unittest
from unittest.mock import mock_open, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "panel-stats@lu5je0"))
import monitor


class MonitorTest(unittest.TestCase):
    def test_stat_and_unwrap(self):
        fields = ["S"] + ["0"] * 21
        fields[11], fields[12], fields[19], fields[21] = "11", "2", "306", "1024"
        self.assertEqual(monitor.process_stat("12 (ab ) cd) " + " ".join(fields)),
                         ("ab ) cd", 13, 306, 1024 * monitor.PAGE))
        with patch("os.readlink", return_value="/nix/store/pkg/bin/.gnome-shell-wrapped"):
            name = monitor.process_name(10, ".gnome-shell-wr")
        self.assertEqual(name, "gnome-shell")
        self.assertFalse(monitor.allowed(10, os.getuid(), name))
        self.assertFalse(monitor.allowed(10, os.getuid() + 1, "example"))

    def test_no_signal_on_reused_pid(self):
        with patch("os.pidfd_open", create=True, return_value=42), patch("os.close") as close, \
                patch("signal.pidfd_send_signal", create=True) as send, \
                patch("builtins.open", mock_open(read_data="12 (test) S " + "0 " * 21)), \
                patch("os.fstat") as stat:
            stat.return_value.st_uid = os.getuid()
            with self.assertRaises(PermissionError):
                monitor.terminate(os.getpid(), -1)
            close.assert_called_once_with(42)
            send.assert_not_called()

    def test_physical_disks(self):
        text = "".join(f"8 0 {dev} 0 0 2 0 0 0 4 0\n" for dev in
                       ["nvme0n1", "nvme0n1p1", "sda", "sda1", "dm-0", "loop0", "zram0"])
        disks = monitor.disk_counters(text)
        self.assertEqual(disks, {"sda": (2, 4), "nvme0n1": (2, 4)})
        self.assertIsNone(monitor.disk_rates({}, disks, 1))
        self.assertEqual(monitor.disk_rates({"sda": (1, 2)}, disks, 0.5), {"read": 1024, "write": 2048})

    def test_gpu_power_units(self):
        with patch.object(monitor, "number", side_effect=lambda path:
                          {"power1_average": 51_500_000, "temp1_input": 50000}.get(path.name)):
            self.assertEqual(monitor.gpu_stats(Path("/gpu"))["watts"], 51.5)

    def test_gpu_only_avoids_other_sources(self):
        with patch.object(monitor, "devices", return_value=(None, None)), \
                patch.object(monitor, "processes") as processes, patch("os.statvfs") as fs, \
                patch.object(Path, "read_text") as read, patch.object(monitor, "number") as number:
            self.assertEqual(list(monitor.samples({"gpu"}, [1])), [{"gpu": {}}])
            for call in (processes, fs, read, number):
                call.assert_not_called()

    def test_process_only_skips_all_hardware(self):
        with patch.object(Path, "glob") as glob, patch.object(monitor, "gpu_stats") as gpu, \
                patch.object(monitor, "processes", return_value=({}, [])):
            self.assertEqual(list(monitor.samples({"processes"}, [1])), [{"processes": []}])
            glob.assert_not_called()
            gpu.assert_not_called()


if __name__ == "__main__":
    unittest.main()
