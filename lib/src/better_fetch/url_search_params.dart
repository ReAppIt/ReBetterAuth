import 'dart:convert';
import 'dart:typed_data';

/// Minimal port of the WHATWG `URLSearchParams` used to build query strings.
class UrlSearchParams {
  /// Creates an empty parameter list.
  UrlSearchParams();

  /// Parses `a=1&b=2`, with or without a leading `?`.
  factory UrlSearchParams.parse(String query) {
    final params = UrlSearchParams();
    final input = query.startsWith('?') ? query.substring(1) : query;
    if (input.isEmpty) return params;
    for (final pair in input.split('&')) {
      if (pair.isEmpty) continue;
      final index = pair.indexOf('=');
      final name = index == -1 ? pair : pair.substring(0, index);
      final value = index == -1 ? '' : pair.substring(index + 1);
      params.append(_decode(name), _decode(value));
    }
    return params;
  }

  /// Creates parameters from [map]; values go through `toString()`.
  factory UrlSearchParams.fromMap(Map<String, Object?> map) {
    final params = UrlSearchParams();
    map.forEach((name, value) => params.append(name, '$value'));
    return params;
  }

  final List<(String, String)> _entries = <(String, String)>[];

  /// Adds a pair, keeping existing ones with the same [name].
  void append(String name, String value) => _entries.add((name, value));

  /// Replaces the first pair named [name] and drops the rest, or appends one.
  void set(String name, String value) {
    final index = _entries.indexWhere((entry) => entry.$1 == name);
    if (index == -1) {
      append(name, value);
      return;
    }
    _entries[index] = (name, value);
    for (var i = _entries.length - 1; i > index; i--) {
      if (_entries[i].$1 == name) _entries.removeAt(i);
    }
  }

  /// The first value for [name].
  String? get(String name) {
    for (final (key, value) in _entries) {
      if (key == name) return value;
    }
    return null;
  }

  /// Whether a pair named [name] exists.
  bool has(String name) => _entries.any((entry) => entry.$1 == name);

  @override
  String toString() {
    if (_entries.isEmpty) return '';
    final buffer = StringBuffer();
    for (var i = 0; i < _entries.length; i++) {
      if (i > 0) buffer.writeCharCode(0x26 /* & */);
      final (name, value) = _entries[i];
      _writeEncoded(buffer, name);
      buffer.writeCharCode(0x3D /* = */);
      _writeEncoded(buffer, value);
    }
    return buffer.toString();
  }

  static const String _hexDigits = '0123456789ABCDEF';

  static void _writeEncodedByte(StringBuffer buffer, int byte) {
    if (byte == 0x20) {
      buffer.writeCharCode(0x2B /* + */);
    } else if (_isUnescaped(byte)) {
      buffer.writeCharCode(byte);
    } else {
      buffer
        ..writeCharCode(0x25 /* % */)
        ..writeCharCode(_hexDigits.codeUnitAt(byte >> 4))
        ..writeCharCode(_hexDigits.codeUnitAt(byte & 0x0F));
    }
  }

  static void _writeEncoded(StringBuffer buffer, String value) {
    final len = value.length;
    for (var i = 0; i < len; i++) {
      final unit = value.codeUnitAt(i);
      if (unit > 0x7F) {
        for (final byte in utf8.encode(value.substring(i))) {
          _writeEncodedByte(buffer, byte);
        }
        return;
      }
      _writeEncodedByte(buffer, unit);
    }
  }

  static bool _isUnescaped(int byte) =>
      (byte >= 0x30 && byte <= 0x39) ||
      (byte >= 0x41 && byte <= 0x5A) ||
      (byte >= 0x61 && byte <= 0x7A) ||
      byte == 0x2A ||
      byte == 0x2D ||
      byte == 0x2E ||
      byte == 0x5F;

  static int _hexDigit(int unit) {
    if (unit >= 0x30 && unit <= 0x39) return unit - 0x30;
    if (unit >= 0x41 && unit <= 0x46) return unit - 0x37;
    if (unit >= 0x61 && unit <= 0x66) return unit - 0x57;
    return -1;
  }

  static String _decode(String value) {
    if (!value.contains('%') && !value.contains('+')) return value;
    final raw = utf8.encode(value);
    final out = Uint8List(raw.length);
    var outLen = 0;
    for (var i = 0; i < raw.length; i++) {
      final byte = raw[i];
      if (byte == 0x2B /* + */ ) {
        out[outLen++] = 0x20;
      } else if (byte == 0x25 /* % */ && i + 2 < raw.length) {
        final hi = _hexDigit(raw[i + 1]);
        final lo = _hexDigit(raw[i + 2]);
        if (hi != -1 && lo != -1) {
          out[outLen++] = (hi << 4) | lo;
          i += 2;
          continue;
        }
        out[outLen++] = byte;
      } else {
        out[outLen++] = byte;
      }
    }
    return utf8.decode(
      Uint8List.sublistView(out, 0, outLen),
      allowMalformed: true,
    );
  }
}
