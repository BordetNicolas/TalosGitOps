#!/usr/bin/env python3
"""Presign an S3/MinIO GET URL with SigV4 (standard library only).

Needed because a VMDisk `source.http.url` must be an unauthenticated URL and the
ISO bucket is private. The URL is only read when the DataVolume is created, so a
7-day expiry is enough; regenerate it when a VMDisk has to be recreated.

Environment (same variables as the other scripts, see cluster.env):
  AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY, MINIO_ENDPOINT, MINIO_REGION

Usage:
  scripts/minio-presign.py <bucket> <key> [expires_seconds]

Example:
  scripts/minio-presign.py cozy-isos \\
      windows/windows-server-2022-eval-en-us.iso
"""

import argparse
import hashlib
import hmac
import os
import sys
import urllib.parse
from datetime import datetime, timezone

ALGORITHM = "AWS4-HMAC-SHA256"
SERVICE = "s3"


def _sign(key: bytes, msg: str) -> bytes:
    return hmac.new(key, msg.encode(), hashlib.sha256).digest()


def presign(bucket: str, key: str, expires: int) -> str:
    endpoint = os.environ["MINIO_ENDPOINT"].rstrip("/")
    region = os.environ.get("MINIO_REGION", "us-east-1")
    access_key = os.environ["AWS_ACCESS_KEY_ID"]
    secret_key = os.environ["AWS_SECRET_ACCESS_KEY"]

    parsed = urllib.parse.urlsplit(endpoint)
    scheme = parsed.scheme or "https"
    host = parsed.netloc
    base_path = parsed.path.rstrip("/")

    now = datetime.now(timezone.utc)
    amz_date = now.strftime("%Y%m%dT%H%M%SZ")
    datestamp = now.strftime("%Y%m%d")

    canonical_uri = base_path + "/" + urllib.parse.quote(f"{bucket}/{key}", safe="/~")
    scope = f"{datestamp}/{region}/{SERVICE}/aws4_request"

    query = {
        "X-Amz-Algorithm": ALGORITHM,
        "X-Amz-Credential": f"{access_key}/{scope}",
        "X-Amz-Date": amz_date,
        "X-Amz-Expires": str(expires),
        "X-Amz-SignedHeaders": "host",
    }
    canonical_query = "&".join(
        f"{urllib.parse.quote(k, safe='-_.~')}={urllib.parse.quote(v, safe='-_.~')}"
        for k, v in sorted(query.items())
    )

    canonical_request = "\n".join(
        ["GET", canonical_uri, canonical_query, f"host:{host}\n", "host", "UNSIGNED-PAYLOAD"]
    )
    string_to_sign = "\n".join(
        [ALGORITHM, amz_date, scope, hashlib.sha256(canonical_request.encode()).hexdigest()]
    )

    signing_key = _sign(("AWS4" + secret_key).encode(), datestamp)
    signing_key = _sign(signing_key, region)
    signing_key = _sign(signing_key, SERVICE)
    signing_key = _sign(signing_key, "aws4_request")
    signature = hmac.new(signing_key, string_to_sign.encode(), hashlib.sha256).hexdigest()

    return f"{scheme}://{host}{canonical_uri}?{canonical_query}&X-Amz-Signature={signature}"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("bucket")
    parser.add_argument("key")
    parser.add_argument(
        "expires",
        nargs="?",
        type=int,
        default=604800,
        help="URL lifetime in seconds (SigV4 maximum: 604800 = 7 days)",
    )
    args = parser.parse_args()

    if not 1 <= args.expires <= 604800:
        parser.error("expires must be between 1 and 604800 seconds")

    for name in ("MINIO_ENDPOINT", "AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY"):
        if not os.environ.get(name):
            print(f"error: {name} is not set", file=sys.stderr)
            return 1

    print(presign(args.bucket, args.key, args.expires))
    return 0


if __name__ == "__main__":
    sys.exit(main())
