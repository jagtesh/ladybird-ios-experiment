#!/usr/bin/env python3

import argparse
import re
import unittest
from pathlib import Path


class InteractionLogTest(unittest.TestCase):
    log = ""

    def require(self, marker, message):
        if marker not in self.log:
            self.fail(message)

    def test_interaction_page_finished_loading(self):
        self.require("load finish about:interaction", "about:interaction did not finish loading")

    def test_browser_injected_javascript_runs(self):
        self.require(
            "url about:interaction#ui-injected-js-ran",
            "WebContent did not execute JavaScript injected by the browser UI",
        )

    def test_packaged_interaction_module_initializes(self):
        self.require(
            "url about:interaction#script-initialized",
            "interaction.js did not initialize after about:interaction loaded",
        )

    def test_checkbox_activation_reaches_its_handler(self):
        if not re.search(r"url about:interaction#checkbox-(?:checked|unchecked)", self.log):
            self.fail("the checkbox change handler never exposed its state")

    def test_button_activation_reaches_its_handler(self):
        self.require(
            "url about:interaction#click-worked",
            "the button click handler never exposed its state",
        )

    def test_browser_injected_checkbox_handler_runs(self):
        self.require(
            "url about:interaction#injected-checkbox-clicked",
            "a browser-injected checkbox click handler did not run",
        )
        self.require(
            "url about:interaction#injected-checkbox-worked",
            "the checkbox default action did not fire change",
        )

    def test_browser_injected_button_handler_runs(self):
        self.require(
            "url about:interaction#injected-click-worked",
            "a browser-injected button handler did not run",
        )

    def test_taps_are_acknowledged_by_web_content(self):
        downs = re.findall(r"input ack id=\d+ type=0 result=\d+", self.log)
        ups = re.findall(r"input ack id=\d+ type=1 result=\d+", self.log)
        self.assertGreater(len(downs), 0, "no primary-button down event was acknowledged")
        self.assertEqual(len(downs), len(ups), "primary-button down/up acknowledgements are unbalanced")

    def test_frames_arrive_after_interaction_navigation(self):
        interaction = self.log.find("load finish about:interaction")
        self.assertNotEqual(interaction, -1)
        self.assertIn(
            "frame accepted count=",
            self.log[interaction:],
            "no presented frame arrived after the interaction page loaded",
        )


def main():
    parser = argparse.ArgumentParser(description="Validate an iOS Ladybird interaction telemetry log")
    parser.add_argument("log", type=Path)
    args = parser.parse_args()

    InteractionLogTest.log = args.log.read_text(encoding="utf-8")
    unittest.main(argv=[__file__])


if __name__ == "__main__":
    main()
