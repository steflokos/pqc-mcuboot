# SPDX-License-Identifier: Apache-2.0

"""ML-DSA-only and hybrid (classical + ML-DSA) image signing."""

from __future__ import annotations

import hashlib
import re
import struct
from pathlib import Path

import pytest
from click.testing import CliRunner
from imgtool import image as imgtool_image
from imgtool.keys import load, mldsa_supported
from imgtool.main import imgtool

pytestmark = pytest.mark.skipif(
    not mldsa_supported(),
    reason="ML-DSA needs cryptography >= 48 with OpenSSL >= 3.5")

REPO = Path(__file__).resolve().parents[2]
TLV = imgtool_image.TLV_VALUES
SIG_LEN = {44: 2420, 65: 3309, 87: 4627}
SHA_LEN = {"256": 32, "384": 48, "512": 64}

SIGN_ARGS = ["--align", "8", "--version", "1.2.3", "--header-size", "0x200",
             "--slot-size", "0x20000", "--pad-header"]


@pytest.fixture(scope="module")
def keydir(tmp_path_factory):
    d = tmp_path_factory.mktemp("hybrid-keys")
    runner = CliRunner()
    for t in ["ed25519", "ecdsa-p256", "ecdsa-p384", "rsa-2048",
              "ml-dsa-44", "ml-dsa-65", "ml-dsa-87"]:
        for suffix in ["", ".other"]:
            r = runner.invoke(imgtool, ["keygen", "-k", str(d / f"{t}{suffix}.pem"), "-t", t])
            assert r.exit_code == 0, r.output
    return d


@pytest.fixture
def payload(tmp_path):
    p = tmp_path / "app.bin"
    p.write_bytes(bytes(range(256)) * 16)
    return p


def sign(*args):
    return CliRunner().invoke(imgtool, ["sign", *SIGN_ARGS, *map(str, args)])


def verify(*args):
    return CliRunner().invoke(imgtool, ["verify", *map(str, args)])


def unprotected_tlvs(data: bytes):
    """Return [(type, value)] of the unprotected TLV area."""
    _, _, hdr_size, _, img_size = struct.unpack("<IIHHI", data[:16])
    off = hdr_size + img_size
    magic, tot = struct.unpack("<HH", data[off:off + 4])
    if magic == imgtool_image.TLV_PROT_INFO_MAGIC:
        off += tot
        magic, tot = struct.unpack("<HH", data[off:off + 4])
    assert magic == imgtool_image.TLV_INFO_MAGIC
    end = off + tot
    off += 4
    out = []
    while off < end:
        t, ln = struct.unpack("<HH", data[off:off + 4])
        out.append((t, data[off + 4:off + 4 + ln]))
        off += 4 + ln
    return out


def strip_last_tlvs(data: bytes, count: int) -> bytes:
    """Drop the last `count` unprotected TLVs and fix the TLV length."""
    _, _, hdr_size, _, img_size = struct.unpack("<IIHHI", data[:16])
    off = hdr_size + img_size
    magic, tot = struct.unpack("<HH", data[off:off + 4])
    if magic == imgtool_image.TLV_PROT_INFO_MAGIC:
        off += tot
        magic, tot = struct.unpack("<HH", data[off:off + 4])
    tlvs = unprotected_tlvs(data)
    drop = sum(4 + len(v) for _, v in tlvs[-count:])
    new_tot = tot - drop
    out = bytearray(data[:off + tot - drop])
    out[off:off + 4] = struct.pack("<HH", magic, new_tot)
    return bytes(out) + data[off + tot:]


def replace_unprotected_tlvs(data: bytes, tlvs) -> bytes:
    """Rebuild the unprotected TLV area from [(type, value)]."""
    _, _, hdr_size, _, img_size = struct.unpack("<IIHHI", data[:16])
    off = hdr_size + img_size
    magic, tot = struct.unpack("<HH", data[off:off + 4])
    if magic == imgtool_image.TLV_PROT_INFO_MAGIC:
        off += tot
        magic, tot = struct.unpack("<HH", data[off:off + 4])
    body = b"".join(struct.pack("<HH", t, len(v)) + v for t, v in tlvs)
    return (data[:off] + struct.pack("<HH", magic, 4 + len(body)) + body
            + data[off + tot:])


def spki_hash(keyfile: Path, sha: str = "256") -> bytes:
    return hashlib.new(f"sha{sha}", load(str(keyfile)).get_public_bytes()).digest()


@pytest.mark.parametrize("level", [44, 65, 87])
@pytest.mark.parametrize("sha", ["256", "512"])
def test_mldsa_only(level, sha, keydir, payload, tmp_path):
    key = keydir / f"ml-dsa-{level}.pem"
    out = tmp_path / "signed.bin"
    r = sign("-k", key, "--sha", sha, payload, out)
    assert r.exit_code == 0, r.output

    tlvs = unprotected_tlvs(out.read_bytes())
    assert [t for t, _ in tlvs] == [TLV[f"SHA{sha}"], TLV["KEYHASH"], TLV[f"MLDSA{level}"]]
    assert len(tlvs[0][1]) == SHA_LEN[sha]
    assert tlvs[1][1] == spki_hash(key, sha)
    assert len(tlvs[2][1]) == SIG_LEN[level]

    assert verify("-k", key, out).exit_code == 0
    assert verify("-k", keydir / f"ml-dsa-{level}.other.pem", out).exit_code != 0


@pytest.mark.parametrize("classical,level,sha,sig_tlv", [
    ("ed25519", 65, "256", "ED25519"),
    ("ecdsa-p256", 44, "256", "ECDSASIG"),
    ("rsa-2048", 44, "256", "RSA2048"),
    ("ecdsa-p384", 87, "384", "ECDSASIG"),
])
def test_hybrid_sign_verify(classical, level, sha, sig_tlv, keydir, payload, tmp_path):
    ckey = keydir / f"{classical}.pem"
    pqkey = keydir / f"ml-dsa-{level}.pem"
    out = tmp_path / "signed.bin"
    r = sign("-k", ckey, "--pq-key", pqkey, payload, out)
    assert r.exit_code == 0, r.output

    tlvs = unprotected_tlvs(out.read_bytes())
    assert [t for t, _ in tlvs] == [TLV[f"SHA{sha}"], TLV["KEYHASH"], TLV[sig_tlv],
                                    TLV["KEYHASH"], TLV[f"MLDSA{level}"]]
    assert tlvs[3][1] == spki_hash(pqkey, sha)
    assert len(tlvs[4][1]) == SIG_LEN[level]

    # Both keys together, and each key on its own, verify.
    assert verify("-k", ckey, "--pq-key", pqkey, out).exit_code == 0
    assert verify("-k", ckey, out).exit_code == 0
    assert verify("-k", pqkey, out).exit_code == 0

    # A wrong ML-DSA key fails the hybrid check.
    other = keydir / f"ml-dsa-{level}.other.pem"
    assert verify("-k", ckey, "--pq-key", other, out).exit_code != 0


def test_mldsa_context(keydir, payload, tmp_path):
    ckey = keydir / "ed25519.pem"
    pqkey = keydir / "ml-dsa-65.pem"
    ctx = ["--mldsa-context", "MCUboot-test"]

    hybrid = tmp_path / "hybrid.bin"
    assert sign("-k", ckey, "--pq-key", pqkey, *ctx, payload, hybrid).exit_code == 0
    assert verify("-k", ckey, "--pq-key", pqkey, *ctx, hybrid).exit_code == 0
    # Without the context, or with another one, the ML-DSA signature fails.
    assert verify("-k", ckey, "--pq-key", pqkey, hybrid).exit_code != 0
    assert verify("-k", ckey, "--pq-key", pqkey, "--mldsa-context", "other",
                  hybrid).exit_code != 0

    only = tmp_path / "mldsa.bin"
    assert sign("-k", pqkey, *ctx, payload, only).exit_code == 0
    assert verify("-k", pqkey, *ctx, only).exit_code == 0
    assert verify("-k", pqkey, only).exit_code != 0


def test_hybrid_stripped_pq_signature_fails(keydir, payload, tmp_path):
    ckey = keydir / "ed25519.pem"
    pqkey = keydir / "ml-dsa-65.pem"
    out = tmp_path / "signed.bin"
    assert sign("-k", ckey, "--pq-key", pqkey, payload, out).exit_code == 0

    stripped = tmp_path / "stripped.bin"
    stripped.write_bytes(strip_last_tlvs(out.read_bytes(), 2))
    assert [t for t, _ in unprotected_tlvs(stripped.read_bytes())][-1] == TLV["ED25519"]

    assert verify("-k", ckey, stripped).exit_code == 0
    r = verify("-k", ckey, "--pq-key", pqkey, stripped)
    assert r.exit_code != 0
    assert "No signature found" in r.output


@pytest.mark.parametrize("bad_first", [True, False])
def test_hybrid_any_bad_trusted_pq_signature_fails(bad_first, keydir, payload, tmp_path):
    """As in the bootloader, a second ML-DSA signature from the trusted key
    that does not verify fails the image, even next to a valid one."""
    ckey = keydir / "ed25519.pem"
    pqkey = keydir / "ml-dsa-65.pem"
    out = tmp_path / "signed.bin"
    assert sign("-k", ckey, "--pq-key", pqkey, payload, out).exit_code == 0
    data = out.read_bytes()
    tlvs = unprotected_tlvs(data)
    keyhash, sig = tlvs[-2], tlvs[-1]
    bad_sig = (sig[0], sig[1][:100] + bytes([sig[1][100] ^ 1]) + sig[1][101:])
    pairs = [keyhash, bad_sig, keyhash, sig] if bad_first else \
        [keyhash, sig, keyhash, bad_sig]
    damaged = tmp_path / "damaged.bin"
    damaged.write_bytes(replace_unprotected_tlvs(data, tlvs[:-2] + pairs))

    assert verify("-k", ckey, "--pq-key", pqkey, damaged).exit_code != 0
    assert verify("-k", pqkey, damaged).exit_code != 0
    # Extra signatures from another key are ignored.
    other = load(str(keydir / "ml-dsa-65.other.pem"))
    extra = tmp_path / "extra.bin"
    extra.write_bytes(replace_unprotected_tlvs(
        data, tlvs + [(TLV["KEYHASH"], hashlib.sha256(other.get_public_bytes()).digest()),
                      bad_sig]))
    assert verify("-k", ckey, "--pq-key", pqkey, extra).exit_code == 0


def test_hybrid_tampered_payload_fails(keydir, payload, tmp_path):
    ckey = keydir / "ed25519.pem"
    pqkey = keydir / "ml-dsa-65.pem"
    out = tmp_path / "signed.bin"
    assert sign("-k", ckey, "--pq-key", pqkey, payload, out).exit_code == 0
    data = bytearray(out.read_bytes())
    data[0x200 + 10] ^= 1
    out.write_bytes(bytes(data))
    assert verify("-k", ckey, "--pq-key", pqkey, out).exit_code != 0


@pytest.mark.parametrize("args,message", [
    (["-k", "ml-dsa-65.pem", "--pq-key", "ml-dsa-44.pem"], "classical -k"),
    (["--pq-key", "ml-dsa-65.pem"], "give the classical key"),
    (["-k", "ed25519.pem", "--pq-key", "ecdsa-p256.pem"], "must be an ML-DSA key"),
    (["-k", "ed25519.pem", "--pq-key", "ml-dsa-65.pem", "--public-key-format", "full"],
     "hash"),
    (["-k", "ml-dsa-65.pem", "--pure"], "--pure"),
    (["-k", "ed25519.pem", "--pq-key", "ml-dsa-65.pem", "--compression", "lzma2"],
     "Compression"),
    (["-k", "ed25519.pem", "--pq-key", "ml-dsa-65.pem", "--vector-to-sign", "digest"],
     "--vector-to-sign"),
    (["-k", "ed25519.pem", "--mldsa-context", "x"], "needs an ML-DSA key"),
    (["-k", "ml-dsa-65.pem", "--mldsa-context", "x" * 256], "at most 255"),
])
def test_hybrid_rejected_options(args, message, keydir, payload, tmp_path):
    args = [str(keydir / a) if a.endswith(".pem") else a for a in args]
    out = tmp_path / "signed.bin"
    r = sign(*args, payload, out)
    assert r.exit_code != 0
    assert message in r.output
    assert not out.exists()


def test_getpriv_is_a_usage_error(keydir):
    """ML-DSA keys have no getpriv export: a usage error, not a traceback."""
    r = CliRunner().invoke(imgtool, ["getpriv", "-k", str(keydir / "ml-dsa-65.pem")])
    assert r.exit_code == 2, r.output
    assert "not supported with mldsa65 keys" in r.output


@pytest.mark.parametrize("level", [44, 65, 87])
def test_committed_test_keys_match_sim_header(level):
    """getpub of root-mldsa-NN.pem must equal the key in the simulator."""
    pem = REPO / f"root-mldsa-{level}.pem"
    header = (REPO / "sim/mcuboot-sys/csupport/mldsa_keys.h").read_text()
    branch = re.search(rf"MCUBOOT_SIGN_MLDSA_LEVEL == {level}\n(.*?)#(?:elif|else)",
                       header, re.S)
    assert branch, f"no level {level} branch in mldsa_keys.h"
    body = branch.group(1)
    array = body[body.index("{") + 1:body.index("}")]
    header_bytes = bytes(int(b, 16) for b in re.findall(r"0x([0-9a-fA-F]{2})", array))

    assert load(str(pem)).get_public_bytes() == header_bytes

    r = CliRunner().invoke(imgtool, ["getpub", "-k", str(pem), "-e", "raw"])
    assert r.exit_code == 0
    assert r.stdout_bytes == header_bytes
