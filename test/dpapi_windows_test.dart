import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:vistream/services/dpapi_windows.dart';

void main() {
  test('protect/unprotect round-trips on Windows', () {
    if (!Platform.isWindows) {
      // DPAPI is Windows-only; this test only runs meaningfully there.
      return;
    }
    const secret = 'sk-test-1234567890';
    final encrypted = DpapiWindows.protect(secret);
    expect(encrypted, isNotNull);
    expect(encrypted, isNot(contains(secret))); // ciphertext, not plaintext

    final decrypted = DpapiWindows.unprotect(encrypted!);
    expect(decrypted, secret);
  });

  test('unprotect returns null for empty or garbage input', () {
    if (!Platform.isWindows) return;
    expect(DpapiWindows.unprotect(''), isNull);
    expect(DpapiWindows.unprotect('not-valid-base64-ciphertext!!!'), isNull);
  });
}
