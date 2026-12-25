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

    def test_type_attaches_types_and_detaches_virtual_keyboard(self):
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

        with patch.object(panel.socket, "create_connection", return_value=Sock()), \
                patch.object(panel, "Frames") as frames, patch.object(panel.time, "sleep"):
            frames.return_value.cond = threading.Condition()
            panel.main(["type", "Ab!"])

        # Attach (188 B) + 'A' (4 IDKK) + 'b' (2 IDKK) + '!' (4 IDKK) + detach (188 B) = 12 packets.
        self.assertEqual(len(sent), 12)
        attach = struct.unpack("<5I40s128s", sent[0])
        self.assertEqual(attach[:5], (panel.KEYBOARD, panel.KEYBOARD_SLOT, 0, 0, panel.KEYBOARD_ATTACH_FLAGS))
        self.assertTrue(attach[5].startswith(b"idroid-panel-kbd\x00"))
        self.assertTrue(attach[6].startswith(b"iDroid Panel Keyboard\x00"))

        keys = [struct.unpack("<5I", pkt) for pkt in sent[1:-1]]
        self.assertEqual(
            [(k[0], k[1], k[2], k[3], k[4]) for k in keys],
            [
                (panel.KEYBOARD_KEY, panel.KEYBOARD_SLOT, 0x07, 0xE1, 1),  # Shift down
                (panel.KEYBOARD_KEY, panel.KEYBOARD_SLOT, 0x07, 0x04, 1),  # 'A' down
                (panel.KEYBOARD_KEY, panel.KEYBOARD_SLOT, 0x07, 0x04, 0),  # 'A' up
                (panel.KEYBOARD_KEY, panel.KEYBOARD_SLOT, 0x07, 0xE1, 0),  # Shift up
                (panel.KEYBOARD_KEY, panel.KEYBOARD_SLOT, 0x07, 0x05, 1),  # 'b' down
                (panel.KEYBOARD_KEY, panel.KEYBOARD_SLOT, 0x07, 0x05, 0),  # 'b' up
                (panel.KEYBOARD_KEY, panel.KEYBOARD_SLOT, 0x07, 0xE1, 1),  # Shift down
                (panel.KEYBOARD_KEY, panel.KEYBOARD_SLOT, 0x07, 0x1E, 1),  # '!' down
                (panel.KEYBOARD_KEY, panel.KEYBOARD_SLOT, 0x07, 0x1E, 0),  # '!' up
                (panel.KEYBOARD_KEY, panel.KEYBOARD_SLOT, 0x07, 0xE1, 0),  # Shift up
            ],
        )

        detach = struct.unpack("<5I40s128s", sent[-1])
        self.assertEqual(detach[:5], (panel.KEYBOARD, panel.KEYBOARD_SLOT, 0, 0, 0))

    def test_type_rejects_empty_or_unsupported_before_connecting(self):
        for bad in ("", "café", "a\x07b"):
            with self.subTest(bad=bad), patch.object(panel.socket, "create_connection") as connect:
                with self.assertRaises(SystemExit):
                    panel.main(["type", bad])
                connect.assert_not_called()


if __name__ == "__main__":
    unittest.main()
