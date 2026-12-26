import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// Reads the OS-configured HTTP/HTTPS proxy (e.g. FlClash / Clash / Surge) on
/// Windows (`Internet Settings` registry) and macOS (`scutil --proxy`), which
/// Dart's default `HttpClient` would otherwise ignore.
abstract final class SystemProxy {
  static const _ttl = Duration(seconds: 20);
  static ({DateTime at, _OsProxy? proxy})? _cached;

  static String directiveFor(Uri uri, {Map<String, String>? environment}) {
    final env = environment ?? Platform.environment;
    if (_hasProxyVariable(env)) {
      return HttpClient.findProxyFromEnvironment(uri, environment: env);
    }
    if (!Platform.isWindows && !Platform.isMacOS) {
      return 'DIRECT';
    }
    final now = DateTime.now();
    final cached = _cached;
    final proxy = cached != null && now.difference(cached.at) < _ttl
        ? cached.proxy
        : (Platform.isWindows ? _readWindows() : _readMacOS());
    _cached = (at: now, proxy: proxy);
    return proxy?.directiveFor(uri) ?? 'DIRECT';
  }

  static String? describe() {
    final env = Platform.environment;
    for (final name in const [
      'https_proxy',
      'HTTPS_PROXY',
      'http_proxy',
      'HTTP_PROXY',
      'all_proxy',
      'ALL_PROXY',
    ]) {
      final value = env[name];
      if (value != null && value.trim().isNotEmpty) {
        return value.trim();
      }
    }
    if (!Platform.isWindows && !Platform.isMacOS) {
      return null;
    }
    final proxy = Platform.isWindows ? _readWindows() : _readMacOS();
    _cached = (at: DateTime.now(), proxy: proxy);
    return proxy?.https ?? proxy?.http;
  }

  static bool _hasProxyVariable(Map<String, String> env) => const [
    'https_proxy',
    'HTTPS_PROXY',
    'http_proxy',
    'HTTP_PROXY',
  ].any((name) => (env[name] ?? '').trim().isNotEmpty);

  static _OsProxy? _readWindows() {
    try {
      const key =
          r'Software\Microsoft\Windows\CurrentVersion\Internet Settings';
      if (_Registry.dword(key, 'ProxyEnable') != 1) {
        return null;
      }
      final server = _Registry.string(key, 'ProxyServer');
      if (server == null || server.trim().isEmpty) {
        return null;
      }
      return _OsProxy.parseWindows(
        server,
        _Registry.string(key, 'ProxyOverride') ?? '',
      );
    } on Object {
      return null;
    }
  }

  static _OsProxy? _readMacOS() {
    try {
      final res = Process.runSync('/usr/sbin/scutil', const ['--proxy']);
      if (res.exitCode != 0) {
        return null;
      }
      return _OsProxy.parseMacOS(res.stdout?.toString() ?? '');
    } on Object {
      return null;
    }
  }
}

class _OsProxy {
  _OsProxy(this.http, this.https, this.bypass);

  final String? http;
  final String? https;
  final List<String> bypass;

  static _OsProxy? parseWindows(String server, String override) {
    String? http;
    String? https;
    String? any;
    for (final part in server.split(';')) {
      final entry = part.trim();
      if (entry.isEmpty) {
        continue;
      }
      final eq = entry.indexOf('=');
      if (eq < 0) {
        any ??= _hostPort(entry);
        continue;
      }
      final scheme = entry.substring(0, eq).trim().toLowerCase();
      final address = _hostPort(entry.substring(eq + 1));
      if (scheme == 'http') {
        http = address;
      }
      if (scheme == 'https') {
        https = address;
      }
    }
    http ??= any;
    https ??= any ?? http;
    if (http == null && https == null) {
      return null;
    }
    final bypass = [
      for (final rule in override.split(';'))
        if (rule.trim().isNotEmpty) rule.trim().toLowerCase(),
    ];
    return _OsProxy(http, https, bypass);
  }

  static _OsProxy? parseMacOS(String text) {
    final fields = <String, String>{};
    final bypass = <String>[];
    var inExceptions = false;
    for (final raw in text.split('\n')) {
      final line = raw.trim();
      if (inExceptions) {
        if (line == '}') {
          inExceptions = false;
          continue;
        }
        final sep = line.indexOf(' : ');
        final entry = (sep >= 0 ? line.substring(sep + 3) : line)
            .trim()
            .toLowerCase();
        if (entry.isNotEmpty) {
          bypass.add(entry);
        }
        continue;
      }
      if (line.startsWith('ExceptionsList') && line.endsWith('{')) {
        inExceptions = true;
        continue;
      }
      final sep = line.indexOf(' : ');
      if (sep > 0) {
        fields[line.substring(0, sep).trim()] = line.substring(sep + 3).trim();
      }
    }
    String? endpoint(String enableKey, String hostKey, String portKey) {
      if (fields[enableKey] != '1') {
        return null;
      }
      final host = fields[hostKey];
      final port = fields[portKey];
      if (host == null || host.isEmpty) {
        return null;
      }
      return (port != null && port.isNotEmpty) ? '$host:$port' : host;
    }

    final http = endpoint('HTTPEnable', 'HTTPProxy', 'HTTPPort');
    final https = endpoint('HTTPSEnable', 'HTTPSProxy', 'HTTPSPort') ?? http;
    if (http == null && https == null) {
      return null;
    }
    if (fields['ExcludeSimpleHostnames'] == '1' &&
        !bypass.contains('<local>')) {
      bypass.add('<local>');
    }
    return _OsProxy(http, https, bypass);
  }

  static String? _hostPort(String value) {
    var v = value.trim();
    final scheme = v.indexOf('://');
    if (scheme >= 0) {
      v = v.substring(scheme + 3);
    }
    while (v.endsWith('/')) {
      v = v.substring(0, v.length - 1);
    }
    return v.isEmpty ? null : v;
  }

  String directiveFor(Uri uri) {
    final host = uri.host.toLowerCase();
    if (_bypassed(host)) {
      return 'DIRECT';
    }
    final proxy = uri.scheme == 'https' ? https : http;
    return proxy == null ? 'DIRECT' : 'PROXY $proxy; DIRECT';
  }

  bool _bypassed(String host) {
    for (final rule in bypass) {
      if (rule == '<local>') {
        if (!host.contains('.') || host == '127.0.0.1' || host == '::1') {
          return true;
        }
        continue;
      }
      final pattern = RegExp(
        '^${RegExp.escape(rule).replaceAll(r'\*', '.*')}\$',
      );
      if (pattern.hasMatch(host)) {
        return true;
      }
    }
    return host == 'localhost' || host == '127.0.0.1' || host == '::1';
  }
}

abstract final class _Registry {
  static const int _hkeyCurrentUser = -0x7FFFFFFF;
  static const int _rrfRtRegDword = 0x00000010;
  static const int _rrfRtRegSz = 0x00000002;

  static final _getValue = DynamicLibrary.open('advapi32.dll').lookupFunction<
    Int32 Function(
      IntPtr,
      Pointer<Utf16>,
      Pointer<Utf16>,
      Uint32,
      Pointer<Uint32>,
      Pointer<Void>,
      Pointer<Uint32>,
    ),
    int Function(
      int,
      Pointer<Utf16>,
      Pointer<Utf16>,
      int,
      Pointer<Uint32>,
      Pointer<Void>,
      Pointer<Uint32>,
    )
  >('RegGetValueW');

  static int? dword(String subKey, String value) => using((arena) {
    final sk = subKey.toNativeUtf16(allocator: arena);
    final val = value.toNativeUtf16(allocator: arena);
    final data = arena<Uint32>();
    final size = arena<Uint32>()..value = 4;
    final rc = _getValue(
      _hkeyCurrentUser,
      sk,
      val,
      _rrfRtRegDword,
      nullptr,
      data.cast(),
      size,
    );
    return rc == 0 ? data.value : null;
  });

  static String? string(String subKey, String value) => using((arena) {
    final sk = subKey.toNativeUtf16(allocator: arena);
    final val = value.toNativeUtf16(allocator: arena);
    final size = arena<Uint32>();
    var rc = _getValue(
      _hkeyCurrentUser,
      sk,
      val,
      _rrfRtRegSz,
      nullptr,
      nullptr,
      size,
    );
    if (rc != 0 || size.value <= 2) {
      return null;
    }
    final buf = arena<Uint16>(size.value ~/ 2);
    rc = _getValue(
      _hkeyCurrentUser,
      sk,
      val,
      _rrfRtRegSz,
      nullptr,
      buf.cast(),
      size,
    );
    if (rc != 0) {
      return null;
    }
    return buf.cast<Utf16>().toDartString();
  });
}
