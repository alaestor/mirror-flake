"""Generate a random token or read a secret from stdin and optionally hash it."""

import argparse
import base64
import hashlib
import json
import secrets
import sys


def byte_count(value):
    if not value.isascii() or not value.isdecimal() or not 1 <= int(value) <= 65536:
        raise argparse.ArgumentTypeError("expected a byte count from 1 to 65536")
    return int(value)


def main():
    parser = argparse.ArgumentParser(
        prog="keygen", description=__doc__, allow_abbrev=False,
        epilog="All output modes include the secret. Hashes cover its UTF-8 text, not decoded bytes.",
    )
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--hex", type=byte_count, metavar="BYTES",
                        help="generate lowercase hex (default: 32 bytes)")
    source.add_argument("--base64", type=byte_count, metavar="BYTES",
                        help="generate standard padded Base64")
    source.add_argument("--stdin", action="store_true",
                        help="read UTF-8 text, removing one final LF (e.g. pw | keygen --stdin --hash sha512)")
    parser.add_argument("--hash", choices=("sha256", "sha384", "sha512"),
                        help="also print the hexadecimal digest")
    parser.add_argument("--json", action="store_true", help="emit a JSON object")
    args = parser.parse_args()

    if args.stdin:
        raw = sys.stdin.buffer.read().removesuffix(b"\n")
        if not raw or b"\0" in raw:
            parser.error("expected nonempty text without NUL bytes")
        try:
            secret = raw.decode("utf-8")
        except UnicodeDecodeError:
            parser.error("expected UTF-8 text")
    elif args.base64:
        secret = base64.b64encode(secrets.token_bytes(args.base64)).decode("ascii")
    else:
        secret = secrets.token_hex(args.hex or 32)

    fields = {"secret": secret}
    if args.hash:
        fields[args.hash] = hashlib.new(args.hash, secret.encode("utf-8")).hexdigest()

    if args.json:
        print(json.dumps(fields))
    elif args.hash:
        for name, value in fields.items():
            print(f"{name}: {value}")
    else:
        print(secret)


if __name__ == "__main__":
    main()
