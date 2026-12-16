# SPDX-License-Identifier: Apache-2.0
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

import subprocess

import pytest

# List of tests expected to fail for some reason
XFAILED_TESTS = {
    "tests/test_keys.py::test_getpriv[openssl-ed25519]",
    "tests/test_keys.py::test_getpriv[openssl-x25519]",
    "tests/test_keys.py::test_getpriv[pkcs8-rsa-2048]",
    "tests/test_keys.py::test_getpriv[pkcs8-rsa-3072]",
    "tests/test_keys.py::test_getpriv[pkcs8-ed25519]",
    "tests/test_keys.py::test_getpub[pem-ed25519]",
    "tests/test_keys.py::test_sign_verify[x25519]",
    # Like Ed25519, ML-DSA keys have no getpriv export.
    "tests/test_keys.py::test_getpriv[openssl-ml-dsa-44]",
    "tests/test_keys.py::test_getpriv[openssl-ml-dsa-65]",
    "tests/test_keys.py::test_getpriv[openssl-ml-dsa-87]",
    "tests/test_keys.py::test_getpriv[pkcs8-ml-dsa-44]",
    "tests/test_keys.py::test_getpriv[pkcs8-ml-dsa-65]",
    "tests/test_keys.py::test_getpriv[pkcs8-ml-dsa-87]",
}


# Probed once per session (functools.cache is not available on Python 3.8).
_PROBES = {}


def _mldsa_supported():
    if "imgtool" not in _PROBES:
        from imgtool.keys import mldsa_supported
        _PROBES["imgtool"] = mldsa_supported()
    return _PROBES["imgtool"]


def _openssl_knows_mldsa():
    """The keygen_type tests parse `openssl pkey -text`: OpenSSL >= 3.5."""
    if "openssl" not in _PROBES:
        try:
            out = subprocess.run(["openssl", "list", "-signature-algorithms"],
                                 capture_output=True, text=True, check=False)
            _PROBES["openssl"] = "ML-DSA" in out.stdout.upper()
        except OSError:
            _PROBES["openssl"] = False
    return _PROBES["openssl"]


def _is_mldsa_test(item):
    return "ml-dsa" in item.nodeid or "mldsa" in item.nodeid.lower()


def pytest_runtest_setup(item):
    if _is_mldsa_test(item):
        if not _mldsa_supported():
            pytest.skip("ML-DSA needs cryptography >= 48 with OpenSSL >= 3.5")
        if "test_keygen_type" in item.nodeid and not _openssl_knows_mldsa():
            pytest.skip("openssl CLI does not know ML-DSA (needs >= 3.5)")
    if item.nodeid in XFAILED_TESTS:
        pytest.xfail()
