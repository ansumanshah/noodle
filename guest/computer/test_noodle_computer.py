"""The Linux helper's pure parts. Run: python3 -m unittest discover -s guest/computer"""
import importlib.util
import pathlib
import unittest

spec = importlib.util.spec_from_file_location("helper", pathlib.Path(__file__).with_name("noodle-computer.py"))
helper = importlib.util.module_from_spec(spec)
spec.loader.exec_module(helper)


class HelperTests(unittest.TestCase):
    def test_keys_map_to_xdotool(self):
        self.assertEqual(helper.xdotool_key("cmd+shift+T"), "super+shift+t")
        self.assertEqual(helper.xdotool_key("return"), "Return")
        self.assertEqual(helper.xdotool_key("ctrl+f5"), "ctrl+F5")
        self.assertEqual(helper.xdotool_key("alt+,"), "alt+comma")
        self.assertIsNone(helper.xdotool_key("hyper+a"))
        self.assertIsNone(helper.xdotool_key("ctrl+"))
        self.assertIsNone(helper.xdotool_key("f13"))

    def test_tree_lines_match_the_mac_helper(self):
        self.assertEqual(helper.tree_line(3, 1, "push button", "Open", None, (10, 20, 80, 22)), '  [3] pushbutton "Open" 10,20 80x22')
        self.assertEqual(helper.tree_line(4, 0, "text", None, 'say "hi"\nthere', (0, 0, 0, 0)), "[4] text = \"say 'hi' there\"")
        self.assertTrue(helper.is_plain_container("panel", None, " "))
        self.assertFalse(helper.is_plain_container("panel", "Sidebar", None))
        self.assertFalse(helper.is_plain_container("push button", None, None))

    def test_requests_and_targets(self):
        self.assertEqual(helper.target(helper.parse_request('{"op":"click","ref":"[7]"}')), ("ref", 7))
        self.assertEqual(helper.target({"op": "click", "x": 1, "y": 2.5}), ("point", (1, 2.5)))
        with self.assertRaises(helper.HelperError):
            helper.target({"op": "click", "ref": True})
        with self.assertRaises(helper.HelperError):
            helper.parse_request("[1]")
        with self.assertRaises(helper.HelperError):
            helper.parse_request(b"x" * (helper.MAX_REQUEST + 1))

    def test_errors_are_replies(self):
        answer = helper.reply(helper.Desktop(), b'{"op":"nope"}')
        self.assertEqual(answer, b'{"ok": false, "error": "Unknown op nope."}\n')
        self.assertEqual(helper.png_size(b"\x89PNG\r\n\x1a\n" + b"\0" * 8 + b"\0\0\x05\xa0\0\0\x03\x84"), (1440, 900))


if __name__ == "__main__":
    unittest.main()
