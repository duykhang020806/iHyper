# SPDX-License-Identifier: GPL-3.0-or-later
"""Check that a command line panel.py cannot run says so instead of crashing."""
import os
import socket
import struct
import sys
import threading
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))
import panel


class PanelArgumentsTest(unittest.TestCase):
    def test_argument(self):
        self.assertEqual(panel.argument(["shot", "out.png"], 0), "out.png")
        with self.assertRaises(SystemExit) as caught:
            panel.argument(["shot"], 0)
        self.assertEqual(caught.exception.code, panel.__doc__)

    def test_numbers(self):
        self.assertEqual(panel.numbers(["tap", "0.5", "0.25"], 0, 2), [0.5, 0.25])
        for argv in (["tap", "0.5"], ["tap", "abc", "0.5"]):
            with self.subTest(argv=argv), self.assertRaises(SystemExit) as caught:
                panel.numbers(argv, 0, 2)
            self.assertEqual(caught.exception.code, panel.__doc__)

    def test_listen_rejects_invalid_duration(self):
        for duration in ("oops", "0", "-1", "nan", "inf"):
            with self.subTest(duration=duration), patch.object(panel, "listen") as listen:
                with self.assertRaises(SystemExit) as caught:
                    panel.main(["listen", "out.wav", duration])
                self.assertEqual(caught.exception.code, panel.__doc__)
                listen.assert_not_called()

    def test_listen_keeps_default_and_explicit_duration(self):
        with patch.object(panel, "listen") as listen:
            panel.main(["listen", "out.wav"])
            listen.assert_called_once_with("out.wav", 5)
            listen.reset_mock()
            panel.main(["listen", "out.wav", "1.25"])
            listen.assert_called_once_with("out.wav", 1.25)

    def test_hold_rejects_invalid_duration(self):
        for duration in ("0", "-1", "1.2.3", "1..5", "nan", "inf", "abc"):
            with self.subTest(duration=duration), patch.object(panel, "touch") as touch:
                with patch.object(panel.socket, "create_connection"), patch.object(panel, "Frames") as frames:
                    frames.return_value.cond = threading.Condition()
                    with self.assertRaises(SystemExit) as caught:
                        panel.main(["hold", "0.5", "0.5", duration])
                self.assertEqual(caught.exception.code, panel.__doc__)
                touch.assert_not_called()

    def test_hold_keeps_default_and_given_duration(self):
        for argv, seconds in ((["hold", "0.5", "0.25"], 0.6),
                              (["hold", "0.5", "0.25", "1.2"], 1.2),
                              (["hold", "0.5", "0.25", ".5"], 0.5)):
            with self.subTest(argv=argv), patch.object(panel, "touch") as touch, patch.object(
                panel.socket, "create_connection"
            ), patch.object(panel, "Frames") as frames, patch.object(panel.time, "sleep") as sleep:
                frames.return_value.cond = threading.Condition()
                panel.main(list(argv))
                self.assertEqual(touch.call_count, 2)
                self.assertEqual(touch.call_args_list[0].args[1:], (0, 0.5, 0.25))
                self.assertEqual(touch.call_args_list[1].args[1:], (2, 0.5, 0.25))
                self.assertEqual(sleep.call_args_list[0].args, (seconds,))

    def test_swipe_rejects_invalid_duration(self):
        for duration in ("1.2.3", "1..5"):
            with self.subTest(duration=duration), patch.object(panel, "touch") as touch:
                with patch.object(panel.socket, "create_connection"), patch.object(panel, "Frames") as frames:
                    frames.return_value.cond = threading.Condition()
                    with self.assertRaises(SystemExit) as caught:
                        panel.main(["swipe", "0", "0", "1", "1", duration])
                self.assertEqual(caught.exception.code, panel.__doc__)
                touch.assert_not_called()

    def test_swipe_keeps_default_and_given_duration(self):
        for argv, seconds in ((["swipe", "0", "0", "1", "1"], 0.3),
                              (["swipe", "0", "0", "1", "1", "0.2"], 0.2),
                              (["swipe", "0", "0", "1", "1", ".5"], 0.5)):
            with self.subTest(argv=argv), patch.object(panel, "touch") as touch, patch.object(
                panel.socket, "create_connection"
            ), patch.object(panel, "Frames") as frames, patch.object(panel.time, "sleep"):
                frames.return_value.cond = threading.Condition()
                panel.main(list(argv))
                self.assertEqual(touch.call_count, max(2, int(seconds / 0.016)) + 2)
                self.assertEqual([c.args[1] for c in (touch.call_args_list[0], touch.call_args_list[-1])], [0, 2])

    def test_save_rejects_zero_stride(self):
        with patch.object(panel.socket, "create_connection"), patch.object(panel, "Frames") as frames:
            frames.return_value.cond = threading.Condition()
            with self.assertRaises(SystemExit) as caught:
                panel.main(["rec", "save", "frames", "0"])
        self.assertEqual(caught.exception.code, panel.__doc__)

    def test_tap_rejects_a_position_off_the_panel(self):
        for x, y in (("2", "0.5"), ("-0.1", "0.5"), ("nan", "0.5"), ("0.5", "inf")):
            with self.subTest(x=x, y=y), patch.object(panel, "touch") as touch:
                with patch.object(panel.socket, "create_connection"), patch.object(panel, "Frames") as frames:
                    frames.return_value.cond = threading.Condition()
                    with self.assertRaises(SystemExit) as caught:
                        panel.main(["tap", x, y])
                self.assertEqual(caught.exception.code, panel.__doc__)
                touch.assert_not_called()

    def test_sleep_rejects_a_negative_or_nan_duration(self):
        for value in ("-1", "nan"):
            with self.subTest(value=value), patch.object(panel.time, "sleep") as sleep:
                with patch.object(panel.socket, "create_connection"), patch.object(panel, "Frames") as frames:
                    frames.return_value.cond = threading.Condition()
                    with self.assertRaises(SystemExit) as caught:
                        panel.main(["sleep", value])
                self.assertEqual(caught.exception.code, panel.__doc__)
                sleep.assert_not_called()

    def test_swipe_rejects_a_negative_duration_before_the_gesture(self):
        with patch.object(panel, "touch") as touch:
            with patch.object(panel.socket, "create_connection"), patch.object(panel, "Frames") as frames:
                frames.return_value.cond = threading.Condition()
                with self.assertRaises(SystemExit) as caught:
                    panel.main(["swipe", "0", "0", "1", "1", "-1"])
            self.assertEqual(caught.exception.code, panel.__doc__)
            touch.assert_not_called()

    def test_panel_port_must_be_a_port_number(self):
        for value in ("abc", "99999", "0", "-1"):
            with self.subTest(value=value), patch.dict(os.environ, {"IDROID_PANEL_PORT": value}):
                with self.assertRaises(SystemExit) as caught:
                    panel.panel_port()
                self.assertIn("IDROID_PANEL_PORT", str(caught.exception.code))
        with patch.dict(os.environ, {"IDROID_PANEL_PORT": "27043"}):
            self.assertEqual(panel.panel_port(), 27043)

    def test_missing_argument_prints_the_usage(self):
        # A link that is there and then gone: `shot` without a file name has to
        # stop with the usage text before it asks the link for a frame.
        server = socket.socket()
        server.bind(("127.0.0.1", 0))
        server.listen(1)
        self.addCleanup(server.close)

        def accept():
            try:
                conn, _ = server.accept()
            except OSError:
                return
            conn.close()

        threading.Thread(target=accept, daemon=True).start()
        with patch.dict(os.environ, {"IDROID_PANEL_PORT": str(server.getsockname()[1])}):
            with self.assertRaises(SystemExit) as caught:
                panel.main(["shot"])
        self.assertEqual(caught.exception.code, panel.__doc__)

    def test_panel_socket_is_closed_after_a_command(self):
        client = socket.socket()
        with client, patch.object(panel.socket, "create_connection", return_value=client), \
                patch.object(panel, "Frames") as frames, patch.object(panel.time, "sleep"):
            frames.return_value.cond = threading.Condition()
            panel.main(["sleep", "0"])
            self.assertEqual(client.fileno(), -1)

    def test_pinch_sends_two_finger_down_move_up_sequence(self):
        for argv, seconds in ((["pinch", "0.5", "0.5", "0.1", "0.3"], 0.3),
                              (["pinch", "0.5", "0.5", "0.3", "0.1", "0.2"], 0.2)):
            with self.subTest(argv=argv), patch.object(panel, "touch") as touch, patch.object(
                panel.socket, "create_connection"
            ), patch.object(panel, "Frames") as frames, patch.object(panel.time, "sleep"):
                frames.return_value.cond = threading.Condition()
                panel.main(list(argv))
                steps = max(2, int(seconds / 0.016))
                self.assertEqual(touch.call_count, 2 * (steps + 2))
                # First two events are finger 0 and finger 1 down (phase 0) at r0
                r0, r1 = float(argv[3]), float(argv[4])
                self.assertEqual(touch.call_args_list[0].args[1:], (0, 0.5 - r0, 0.5, 0))
                self.assertEqual(touch.call_args_list[1].args[1:], (0, 0.5 + r0, 0.5, 1))
                # Last two events are finger 0 and finger 1 up (phase 2) at r1
                self.assertEqual(touch.call_args_list[-2].args[1:], (2, 0.5 - r1, 0.5, 0))
                self.assertEqual(touch.call_args_list[-1].args[1:], (2, 0.5 + r1, 0.5, 1))

    def test_rotate_sends_orientation_sensor_packet(self):
        for name, code in panel.ORIENTATIONS.items():
            sent = []

            class Sock:
                def setsockopt(self, *args):
                    pass

                def sendall(self, data):
                    sent.append(data)

                def shutdown(self, how):
                    pass

                def close(self):
                    pass

            with self.subTest(name=name), patch.object(
                panel.socket, "create_connection", return_value=Sock()
            ), patch.object(panel, "Frames") as frames, patch.object(panel.time, "sleep"):
                frames.return_value.cond = threading.Condition()
                panel.main(["rotate", name])
            self.assertEqual(len(sent), 1)
            self.assertEqual(len(sent[0]), 20)
            magic, sensor, x, y, z = struct.unpack("<2I3f", sent[0])
            self.assertEqual((magic, sensor, x, y, z), (panel.SENSOR, panel.SENSOR_ORIENTATION, float(code), 0.0, 0.0))


if __name__ == "__main__":
    unittest.main()
