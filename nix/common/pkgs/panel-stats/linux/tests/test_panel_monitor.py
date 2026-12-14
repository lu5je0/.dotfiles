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

    def test_detail_sources_only_on_selected_page(self):
        with patch.object(monitor, "connections", return_value=[]) as links, \
                patch.object(monitor, "processes", return_value=({}, [{"pid": 1}])) as processes, \
                patch.object(monitor, "process_io", return_value={"read": 12, "write": 34}) as io:
            data = list(monitor.samples(set(), ["", "connection", "disk", ""]))
            self.assertEqual(data, [{}, {"links": []}, {"processes": [{"pid": 1, "read": 12, "write": 34}]}, {}])
            processes.assert_called_once()
            links.assert_called_once()
            io.assert_called_once_with(1)

    def test_cpu_and_memory_detail_request_processes_without_overview_list(self):
        with patch.object(monitor, "processes", return_value=({}, [{"pid": 10}])) as processes, \
                patch.object(monitor, "voltage_path", return_value=Path("/cpu")) as volts, \
                patch.object(monitor, "number", return_value=1056), \
                patch.object(monitor, "cpu_name", return_value="Intel Core i7-13700KF") as name, \
                patch.object(monitor, "memory_hardware", return_value={"memoryType": "DDR5"}) as ram, \
                patch.object(Path, "read_text", return_value="cpu0 1 0 2 3 0 0 0 0"):
            cpu, memory, home = monitor.samples(set(), ["cpu", "memory", ""])
            self.assertEqual(cpu, {"cores": [{"user": 1, "system": 2, "idle": 3}], "cpuVolts": 1.056,
                                   "cpuName": "Intel Core i7-13700KF", "processes": [{"pid": 10}]})
            self.assertEqual(memory["memoryType"], "DDR5")
            self.assertEqual(memory["processes"], cpu["processes"])
            self.assertNotIn("cpuVolts", memory)
            self.assertEqual(home, {})
            self.assertEqual(processes.call_count, 2)
            for call in (volts, name, ram):
                call.assert_called_once()

    def test_memory_spec_prefers_configured_rate_and_ignores_empty_slots(self):
        data = """E:MEMORY_DEVICE_0_PRESENT=0
E:MEMORY_DEVICE_0_TYPE=DDR4
E:MEMORY_DEVICE_1_TYPE=DDR5
E:MEMORY_DEVICE_1_SPEED_MTS=7200
E:MEMORY_DEVICE_1_CONFIGURED_SPEED_MTS=6800
E:MEMORY_DEVICE_2_TYPE=Unknown
E:MEMORY_DEVICE_2_SPEED_MTS=0
"""
        self.assertEqual(monitor.memory_spec(data), {"memoryType": "DDR5", "memoryMTs": 6800})
        self.assertEqual(monitor.memory_spec(data + "E:MEMORY_DEVICE_3_SPEED_MTS=4800"), {"memoryType": "DDR5"})
        self.assertEqual(monitor.memory_spec(""), {})

    def test_io_permission_and_wireless(self):
        with patch.object(Path, "read_text", side_effect=PermissionError):
            self.assertEqual(monitor.process_io(1), {})
        self.assertEqual(monitor.wireless("SSID: Home Wifi\nsignal: -55 dBm\ntx bitrate: 1201.0 MBit/s"),
                         {"ssid": "Home Wifi", "signal": -55, "speed": 1201.0})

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
