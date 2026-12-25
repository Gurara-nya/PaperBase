typedef Json = Map<String, dynamic>;

/// Reads that fall back instead of throwing: a library file written by another
/// version must still open.
extension JsonReading on Json {
  String str(String key, [String fallback = '']) => switch (this[key]) {
    final String value => value,
    _ => fallback,
  };

  int integer(String key, [int fallback = 0]) =>
      numeric(key)?.toInt() ?? fallback;

  double number(String key, [double fallback = 0]) =>
      numeric(key)?.toDouble() ?? fallback;

  num? numeric(String key) => switch (this[key]) {
    final num value => value,
    _ => null,
  };

  Json? object(String key) => switch (this[key]) {
    final Map<dynamic, dynamic> value => value.cast<String, dynamic>(),
    _ => null,
  };

  bool flag(String key, [bool fallback = false]) => switch (this[key]) {
    final bool value => value,
    _ => fallback,
  };

  DateTime? time(String key) => switch (this[key]) {
    final String value => DateTime.tryParse(value),
    _ => null,
  };

  List<String> strings(String key) => switch (this[key]) {
    final List<dynamic> values => [...values.whereType<String>()],
    _ => const [],
  };

  List<T> list<T>(String key, T Function(Json json) read) =>
      switch (this[key]) {
        final List<dynamic> values => [
          for (final value in values)
            if (value is Map) read(value.cast<String, dynamic>()),
        ],
        _ => const [],
      };

  T choice<T extends Enum>(String key, List<T> values, T fallback) {
    final name = this[key];
    for (final value in values) {
      if (value.name == name) {
        return value;
      }
    }
    return fallback;
  }
}
