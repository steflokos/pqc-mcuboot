"""
ML-DSA (FIPS 204) key management.

MCUboot signs the image digest with pure ML-DSA, the same way it uses
Ed25519.  The context string is empty unless set with set_context(); it must
match the bootloader's MCUBOOT_MLDSA_CONTEXT.  Public keys are embedded in
SubjectPublicKeyInfo form (RFC 9881); private keys are stored as PKCS#8
(seed-only form).
"""

# SPDX-License-Identifier: Apache-2.0

from __future__ import annotations

from cryptography.hazmat.primitives import serialization

from .general import DigestSigner, KeyClass, override

try:
    from cryptography.hazmat.primitives.asymmetric import mldsa as _mldsa
except ImportError:  # cryptography < 47
    _mldsa = None


class MLDSAUsageError(Exception):
    pass


# Per level: signature length and public key length (FIPS 204, Table 2).
MLDSA_LEVELS = {
    44: {"sig_len": 2420, "pk_len": 1312},
    65: {"sig_len": 3309, "pk_len": 1952},
    87: {"sig_len": 4627, "pk_len": 2592},
}

# FIPS 204 limits the context string to 255 bytes.
MLDSA_MAX_CONTEXT_LEN = 255

# Hash algorithms imgtool may use for the signed digest.  SHA-256 is allowed
# for every level, as with the other algorithms; docs/pqc.md recommends
# SHA-512 for ML-DSA-65/87 so the hash is not the weakest link.
MLDSA_ALLOWED_SHA = ["256", "384", "512"]


def mldsa_supported() -> bool:
    """True if the installed cryptography/OpenSSL can do ML-DSA."""
    if _mldsa is None:
        return False
    try:
        _mldsa.MLDSA44PrivateKey.from_seed_bytes(bytes(32))
    except Exception:  # UnsupportedAlgorithm on backends without ML-DSA
        return False
    return True


def _require_support():
    if not mldsa_supported():
        raise MLDSAUsageError(
            "ML-DSA needs the 'cryptography' package >= 48 built with "
            "OpenSSL >= 3.5 (or its bundled wheels)")


def _private_classes():
    _require_support()
    return {44: _mldsa.MLDSA44PrivateKey, 65: _mldsa.MLDSA65PrivateKey,
            87: _mldsa.MLDSA87PrivateKey}


def level_of(key) -> int | None:
    """Return 44, 65 or 87 for a cryptography ML-DSA key object, else None."""
    if _mldsa is None:
        return None
    for level, (priv, pub) in {
            44: (_mldsa.MLDSA44PrivateKey, _mldsa.MLDSA44PublicKey),
            65: (_mldsa.MLDSA65PrivateKey, _mldsa.MLDSA65PublicKey),
            87: (_mldsa.MLDSA87PrivateKey, _mldsa.MLDSA87PublicKey)}.items():
        if isinstance(key, (priv, pub)):
            return level
    return None


def is_private(key) -> bool:
    return _mldsa is not None and isinstance(
        key, (_mldsa.MLDSA44PrivateKey, _mldsa.MLDSA65PrivateKey,
              _mldsa.MLDSA87PrivateKey))


class MLDSAPublic(KeyClass):
    """An ML-DSA public key (verification only)."""

    def __init__(self, key):
        self.key = key
        self.level = level_of(key)
        if self.level is None:
            raise MLDSAUsageError(f"Not an ML-DSA key: {type(key)}")
        self.context = b""

    def set_context(self, context: bytes):
        """Set the FIPS 204 context string used to sign and verify."""
        if len(context) > MLDSA_MAX_CONTEXT_LEN:
            raise MLDSAUsageError(
                f"ML-DSA context is {len(context)} bytes; at most "
                f"{MLDSA_MAX_CONTEXT_LEN} are allowed")
        self.context = bytes(context)

    def shortname(self):
        return f"mldsa{self.level}"

    def _unsupported(self, name):
        raise MLDSAUsageError(f"Operation {name} requires private key")

    def _get_public(self):
        return self.key

    def get_public_bytes(self):
        # Embedded in MCUboot as SubjectPublicKeyInfo DER, like Ed25519.
        return self._get_public().public_bytes(
            encoding=serialization.Encoding.DER,
            format=serialization.PublicFormat.SubjectPublicKeyInfo)

    def get_public_pem(self):
        return self._get_public().public_bytes(
            encoding=serialization.Encoding.PEM,
            format=serialization.PublicFormat.SubjectPublicKeyInfo)

    def get_private_bytes(self, minimal, format):
        self._unsupported('get_private_bytes')

    def export_private(self, path, passwd=None):
        self._unsupported('export_private')

    def export_public(self, path):
        """Write the public key to the given file."""
        with open(path, 'wb') as f:
            f.write(self.get_public_pem())

    def sig_type(self):
        return f"MLDSA{self.level}"

    def sig_tlv(self):
        return f"MLDSA{self.level}"

    def sig_len(self):
        return MLDSA_LEVELS[self.level]["sig_len"]

    def verify_digest(self, signature, digest):
        """Verify a signature over the image digest.

        Raises cryptography.exceptions.InvalidSignature if it does not verify.
        """
        k = self.key
        if is_private(k):
            k = k.public_key()
        if len(signature) != self.sig_len():
            from cryptography.exceptions import InvalidSignature
            raise InvalidSignature(
                f"ML-DSA-{self.level} signature must be {self.sig_len()} "
                f"bytes, got {len(signature)}")
        return k.verify(signature, digest, self.context)


class MLDSA(MLDSAPublic, DigestSigner):
    """Wrapper around an ML-DSA private key."""

    def __init__(self, key):
        super().__init__(key)
        if not is_private(key):
            raise MLDSAUsageError("MLDSA needs a private key; use MLDSAPublic")

    @staticmethod
    def generate(level: int) -> MLDSA:
        if level not in MLDSA_LEVELS:
            raise MLDSAUsageError(f"Unsupported ML-DSA level: {level}")
        return MLDSA(_private_classes()[level].generate())

    @staticmethod
    def from_seed(level: int, seed: bytes) -> MLDSA:
        """Derive a key from a 32-byte seed (FIPS 204 ML-DSA.KeyGen_internal)."""
        if level not in MLDSA_LEVELS:
            raise MLDSAUsageError(f"Unsupported ML-DSA level: {level}")
        return MLDSA(_private_classes()[level].from_seed_bytes(seed))

    def _get_public(self):
        return self.key.public_key()

    def get_private_bytes(self, minimal, format):
        raise MLDSAUsageError(
            f"Operation not supported with {self.shortname()} keys")

    def export_private(self, path, passwd=None):
        """Write the private key (PKCS#8, seed-only) to the given file,
        protecting it with the optional password."""
        if passwd is None:
            enc = serialization.NoEncryption()
        else:
            enc = serialization.BestAvailableEncryption(passwd)
        pem = self.key.private_bytes(
            encoding=serialization.Encoding.PEM,
            format=serialization.PrivateFormat.PKCS8,
            encryption_algorithm=enc)
        with open(path, 'wb') as f:
            f.write(pem)

    @override
    def sign_digest(self, digest: bytes) -> bytes:
        """Pure ML-DSA over the digest with self.context (hedged signing)."""
        return self.key.sign(digest, self.context)
