"""
Tests for ML-DSA (FIPS 204) keys
"""

# SPDX-License-Identifier: Apache-2.0

import hashlib
import io
import os.path
import sys
import tempfile

import pytest
from cryptography.exceptions import InvalidSignature

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), '../..')))

from imgtool.keys import MLDSA, MLDSAPublic, MLDSAUsageError, load, mldsa_supported

pytestmark = pytest.mark.skipif(
    not mldsa_supported(),
    reason="ML-DSA needs cryptography >= 48 with OpenSSL >= 3.5")

LEVELS = [44, 65, 87]
SIG_LEN = {44: 2420, 65: 3309, 87: 4627}
PK_LEN = {44: 1312, 65: 1952, 87: 2592}
# SubjectPublicKeyInfo DER prefix: 22 bytes, OID arc .17/.18/.19 at [16].
SPKI_OID_BYTE = {44: 0x11, 65: 0x12, 87: 0x13}


@pytest.fixture
def tmpdir_path():
    with tempfile.TemporaryDirectory() as d:
        yield d


@pytest.mark.parametrize("level", LEVELS)
def test_keygen_export_load(level, tmpdir_path):
    priv = os.path.join(tmpdir_path, "k.pem")
    k = MLDSA.generate(level)
    k.export_private(priv, b'secret')

    assert load(priv) is None  # password protected
    k2 = load(priv, b'secret')
    assert isinstance(k2, MLDSA)
    assert k2.level == level
    assert k2.get_public_bytes() == k.get_public_bytes()

    pub = os.path.join(tmpdir_path, "k-pub.pem")
    k2.export_public(pub)
    pk = load(pub)
    assert isinstance(pk, MLDSAPublic)
    assert not isinstance(pk, MLDSA)
    assert pk.get_public_bytes() == k.get_public_bytes()
    with pytest.raises(MLDSAUsageError):
        pk.export_private(os.path.join(tmpdir_path, "nope.pem"))


@pytest.mark.parametrize("level", LEVELS)
def test_public_bytes_are_spki(level):
    k = MLDSA.generate(level)
    der = k.get_public_bytes()
    assert len(der) == 22 + PK_LEN[level]
    assert der[16] == SPKI_OID_BYTE[level]
    assert k.shortname() == f"mldsa{level}"
    assert k.sig_tlv() == f"MLDSA{level}"
    assert k.sig_len() == SIG_LEN[level]


@pytest.mark.parametrize("level", LEVELS)
def test_sign_verify(level):
    k = MLDSA.generate(level)
    digest = hashlib.sha256(b"image").digest()
    sig = k.sign_digest(digest)
    assert len(sig) == SIG_LEN[level]

    k.verify_digest(sig, digest)
    MLDSAPublic(k.key.public_key()).verify_digest(sig, digest)

    # Tampered digest, tampered signature, wrong key and wrong length fail.
    with pytest.raises(InvalidSignature):
        k.verify_digest(sig, hashlib.sha256(b"other").digest())
    bad = bytearray(sig)
    bad[100] ^= 1
    with pytest.raises(InvalidSignature):
        k.verify_digest(bytes(bad), digest)
    with pytest.raises(InvalidSignature):
        MLDSA.generate(level).verify_digest(sig, digest)
    with pytest.raises(InvalidSignature):
        k.verify_digest(sig[:-1], digest)


@pytest.mark.parametrize("level", LEVELS)
def test_context(level):
    k = MLDSA.generate(level)
    digest = hashlib.sha256(b"image").digest()
    k.set_context(b"MCUboot-test")
    sig = k.sign_digest(digest)
    k.verify_digest(sig, digest)

    # The verifier must use the same context: none or another one fails.
    pub = MLDSAPublic(k.key.public_key())
    with pytest.raises(InvalidSignature):
        pub.verify_digest(sig, digest)
    pub.set_context(b"MCUboot-other")
    with pytest.raises(InvalidSignature):
        pub.verify_digest(sig, digest)
    pub.set_context(b"MCUboot-test")
    pub.verify_digest(sig, digest)


def test_context_length_limit():
    k = MLDSA.generate(44)
    k.set_context(bytes(255))
    with pytest.raises(MLDSAUsageError):
        k.set_context(bytes(256))


def test_from_seed_is_deterministic():
    seed = bytes(range(32))
    a = MLDSA.from_seed(65, seed)
    b = MLDSA.from_seed(65, seed)
    assert a.get_public_bytes() == b.get_public_bytes()
    assert MLDSA.from_seed(44, seed).get_public_bytes() != a.get_public_bytes()


def test_unsupported_level():
    with pytest.raises(MLDSAUsageError):
        MLDSA.generate(42)


def test_emit():
    k = MLDSA.generate(65)
    pem = io.StringIO()
    k.emit_public_pem(pem)
    assert "BEGIN PUBLIC KEY" in pem.getvalue()

    ccode = io.StringIO()
    k.emit_c_public(ccode)
    assert "mldsa65_pub_key" in ccode.getvalue()
    assert "mldsa65_pub_key_len = 1974" in ccode.getvalue()

    with pytest.raises(MLDSAUsageError):
        k.get_private_bytes(False, "pkcs8")
