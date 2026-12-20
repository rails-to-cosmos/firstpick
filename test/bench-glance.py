"""Run Firstpick inside org-glance's disposable keyboard benchmark."""

import importlib.util
from pathlib import Path
import sys


def main():
    if len(sys.argv) < 2:
        sys.exit("Pass the path to bench-picker-terminal.py and its options")
    spec = importlib.util.spec_from_file_location("picker", sys.argv.pop(1))
    picker = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(picker)
    original_measure = picker.measure
    original_validate = picker.validate_samples
    test = Path(__file__).resolve().parent

    def measure(argv, env, directory, command, args):
        extra = ["-L", str(test.parent), "-l", str(test / "bench-glance.el")]
        return original_measure(argv + extra, env,
                                directory, command, args)

    def validate(records, command, size, samples):
        for row in records:
            if row["displayed"] != min(row["candidates"], 100):
                raise ValueError(f"{command}: wrong first page")
        # P0 assumes that every candidate appears on the first page.
        original_validate([dict(r, displayed=r["candidates"]) for r in records],
                          command, size, samples)

    class Terminal(picker.Terminal):
        def finish(self):
            self.send(b"\x03t")
            self.expect("twins")
            for suffix, query, target in ((b"j", b"twin-b", "twin"),
                                          (b"m", b"twin-b", "twin"),
                                          (b"j", b"z", "zebra"),
                                          (b"m", b"z", "zebra"),
                                          (b"o", b"z", "tag")):
                self.send(b"\x18j")
                self.expect("menu")
                self.send(suffix)
                self.expect("display")
                self.send(query)
                self.expect("hit")
                self.send(b"\r")
                self.expect(target)
            super().finish()

    picker.Terminal = Terminal
    picker.validate_samples = validate
    picker.measure = measure
    picker.main()


if __name__ == "__main__":
    main()
