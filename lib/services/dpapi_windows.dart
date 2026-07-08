import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart';

/// Encrypts/decrypts small secrets (API keys, tokens) using Windows DPAPI —
/// tied to the current Windows user account, so the ciphertext is useless on
/// any other machine or user login. Pure win32 FFI, no extra native plugin
/// (unlike flutter_secure_storage's Windows backend, which needs the ATL
/// component from Visual Studio and fails to build without it).
///
/// Windows-only; callers must guard with `Platform.isWindows`.
class DpapiWindows {
  DpapiWindows._();

  /// Encrypts [plaintext] and returns it as a base64 string safe to store in
  /// a plain JSON file. Returns null on failure (caller should fall back to
  /// not persisting the secret rather than crashing).
  static String? protect(String plaintext) {
    if (!Platform.isWindows) return null;
    final bytes = utf8.encode(plaintext);
    final inBlob = calloc<CRYPT_INTEGER_BLOB>();
    final outBlob = calloc<CRYPT_INTEGER_BLOB>();
    final buffer = calloc<Uint8>(bytes.isEmpty ? 1 : bytes.length);
    try {
      buffer.asTypedList(bytes.length).setAll(0, bytes);
      inBlob.ref.cbData = bytes.length;
      inBlob.ref.pbData = buffer;

      final ok = CryptProtectData(
        inBlob,
        nullptr,
        nullptr,
        nullptr,
        nullptr,
        0,
        outBlob,
      );
      if (ok == 0) return null;

      final result = outBlob.ref.pbData
          .asTypedList(outBlob.ref.cbData)
          .toList(growable: false);
      LocalFree(outBlob.ref.pbData.cast());
      return base64Encode(result);
    } catch (_) {
      return null;
    } finally {
      calloc.free(inBlob);
      calloc.free(outBlob);
      calloc.free(buffer);
    }
  }

  /// Reverses [protect]. Returns null if [ciphertextBase64] is empty,
  /// malformed, or was protected under a different Windows user account.
  static String? unprotect(String ciphertextBase64) {
    if (!Platform.isWindows || ciphertextBase64.isEmpty) return null;
    List<int> bytes;
    try {
      bytes = base64Decode(ciphertextBase64);
    } catch (_) {
      return null;
    }
    if (bytes.isEmpty) return null;

    final inBlob = calloc<CRYPT_INTEGER_BLOB>();
    final outBlob = calloc<CRYPT_INTEGER_BLOB>();
    final buffer = calloc<Uint8>(bytes.length);
    try {
      buffer.asTypedList(bytes.length).setAll(0, bytes);
      inBlob.ref.cbData = bytes.length;
      inBlob.ref.pbData = buffer;

      final ok = CryptUnprotectData(
        inBlob,
        nullptr,
        nullptr,
        nullptr,
        nullptr,
        0,
        outBlob,
      );
      if (ok == 0) return null;

      final result = outBlob.ref.pbData
          .asTypedList(outBlob.ref.cbData)
          .toList(growable: false);
      LocalFree(outBlob.ref.pbData.cast());
      return utf8.decode(result);
    } catch (_) {
      return null;
    } finally {
      calloc.free(inBlob);
      calloc.free(outBlob);
      calloc.free(buffer);
    }
  }
}
