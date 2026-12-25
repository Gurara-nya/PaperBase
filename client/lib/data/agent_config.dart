import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import '../model/model.dart';
import 'importer.dart' show newId;

String agentUrlOf(int port) => 'http://127.0.0.1:$port/mcp';

/// What an MCP client such as Claude Code wants in its configuration.
String agentConfigOf(int port, {String secret = '<你的密钥>'}) =>
    const JsonEncoder.withIndent('  ').convert({
      'mcpServers': {
        'paperbase': {
          'type': 'http',
          'url': agentUrlOf(port),
          'headers': {'Authorization': 'Bearer $secret'},
        },
      },
    });

/// A fresh key and the secret behind it, which is not kept.
({AgentKey key, String secret}) mintKey(String name, Set<AgentScope> scopes) {
  const letters = 'abcdefghijkmnpqrstuvwxyz23456789';
  final random = Random.secure();
  final secret =
      'pb_${[for (var i = 0; i < 40; i++) letters[random.nextInt(letters.length)]].join()}';
  return (
    key: AgentKey(
      id: newId('key'),
      name: name,
      prefix: secret.substring(0, 9),
      digest: sha256.convert(utf8.encode(secret)).toString(),
      scopes: scopes,
      createdAt: DateTime.now(),
    ),
    secret: secret,
  );
}
