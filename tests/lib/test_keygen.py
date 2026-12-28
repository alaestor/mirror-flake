import base64
import hashlib
import json
import subprocess
import unittest


def run(*args, data=b"", check=True):
    return subprocess.run(["keygen", *args], input=data, capture_output=True, check=check, timeout=10)


class KeygenTests(unittest.TestCase):
    def test_default_ignores_piped_input(self):
        self.assertRegex(run(data=b"ignore").stdout, rb"^[0-9a-f]{64}\n\Z")
        self.assertRegex(run("--hex", "3").stdout, rb"^[0-9a-f]{6}\n\Z")

    def test_digest_covers_encoded_text(self):
        result = run("--base64", "64", "--hash", "sha384", "--json")
        fields = json.loads(result.stdout)
        secret = fields["secret"]
        self.assertEqual(len(base64.b64decode(secret, validate=True)), 64)
        self.assertEqual(fields["sha384"], hashlib.sha384(secret.encode()).hexdigest())

    def test_pw(self):
        phrase = subprocess.check_output(["pw", "-w", "8"], timeout=10)
        secret = phrase.removesuffix(b"\n")
        digest = subprocess.check_output(["sha512sum"], input=secret).split()[0]
        output = run("--stdin", "--hash", "sha512", data=phrase).stdout
        self.assertEqual(output, b"secret: " + secret + b"\nsha512: " + digest + b"\n")

    def test_stdin_preserves_text_except_one_lf(self):
        secret = '  "λ" \\ $ \t\n'
        for data in [secret.encode() + b"\n", b"no newline"]:
            result = run("--stdin", "--hash", "sha256", "--json", data=data)
            raw = data.removesuffix(b"\n")
            self.assertEqual(json.loads(result.stdout), {
                "secret": raw.decode(), "sha256": hashlib.sha256(raw).hexdigest(),
            })

    def test_invalid_input_never_generates_a_fallback(self):
        for args in [("--stdin", "--hex", "32"), ("--base64", "4", "--hex", "2"),
                     ("--hex", "0"), ("--hex", "-1"), ("--hex", "65537"),
                     ("--base64", "1.5"), ("--hash", "unknown"), ("--hex",)]:
            with self.subTest(args=args):
                result = run(*args, data=b"example", check=False)
                self.assertEqual((result.returncode, result.stdout), (2, b""))
        for data in [b"", b"\n", b"example\0", b"example\xff"]:
            result = run("--stdin", data=data, check=False)
            self.assertEqual((result.returncode, result.stdout), (2, b""))
            self.assertNotIn(b"example", result.stderr)


if __name__ == "__main__":
    unittest.main()
