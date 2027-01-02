import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/lan_sync_server.dart';

export '../data/lan_sync_server.dart'
    show LanHostStatus, discoverLanIpv4Addresses, generateLanHostToken;

class LanHostNotifier extends Notifier<LanHostStatus> {
  @override
  LanHostStatus build() => const LanHostStatus();

  void update(LanHostStatus next) => state = next;
}

final lanHostProvider = NotifierProvider<LanHostNotifier, LanHostStatus>(
  LanHostNotifier.new,
);
