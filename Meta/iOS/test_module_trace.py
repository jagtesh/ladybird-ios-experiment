import unittest

from check_module_trace import check


class ModuleTraceTests(unittest.TestCase):
    url = "resource://ladybird/about-pages/interaction.js"
    complete = (
        f"resolved {url}\nopen {url}\nread 23\n"
        "response status=200 bytes=23 mime=text/javascript\n"
        "compile-start\ncompile-finish script=true\n"
    )

    def test_complete(self):
        check(self.complete)

    def test_failure_includes_first_engine_error(self):
        with self.assertRaisesRegex(ValueError, "open-error ENOENT"):
            check(f"resolved {self.url}\nopen {self.url}\nopen-error ENOENT\n")

    def test_truncated_body_fails(self):
        with self.assertRaisesRegex(ValueError, "response length differs"):
            check(self.complete.replace("bytes=23", "bytes=2"))

    def test_missing_compile_callback_fails(self):
        with self.assertRaisesRegex(ValueError, "finish compilation"):
            check(self.complete.replace("compile-finish script=true", ""))


if __name__ == "__main__":
    unittest.main()
