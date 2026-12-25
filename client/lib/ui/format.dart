/// Numbers, sizes and dates as the interface writes them.
library;

/// Digits in threes, where there are more than the four one reads at a glance.
String groupedCount(int value) {
  final digits = value.abs().toString();
  if (digits.length < 5) {
    return '$value';
  }
  final out = StringBuffer(value < 0 ? '-' : '');
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) {
      out.write(',');
    }
    out.write(digits[i]);
  }
  return out.toString();
}

/// Grouped digits until they would outgrow a card, then 万.
String compactCount(int value) => value < 100000
    ? groupedCount(value)
    : '${(value / 10000).toStringAsFixed(1)} 万';

String fileSize(int bytes) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var size = bytes.toDouble();
  var unit = 0;
  while (size >= 1024 && unit < units.length - 1) {
    size /= 1024;
    unit++;
  }
  final digits = unit == 0 || size >= 100 ? 0 : 1;
  return '${size.toStringAsFixed(digits)} ${units[unit]}';
}

String twoDigits(int value) => value.toString().padLeft(2, '0');

String dateText(DateTime time) =>
    '${time.year}-${twoDigits(time.month)}-${twoDigits(time.day)}';

String clockText(DateTime time) =>
    '${twoDigits(time.hour)}:${twoDigits(time.minute)}';

String dateTimeText(DateTime time) => '${dateText(time)} ${clockText(time)}';

String relativeTime(DateTime time, {DateTime? now}) {
  final current = now ?? DateTime.now();
  final passed = current.difference(time);
  if (passed.inSeconds < 60) {
    return '刚刚';
  }
  if (passed.inMinutes < 60) {
    return '${passed.inMinutes} 分钟前';
  }
  final today = DateTime(current.year, current.month, current.day);
  final day = DateTime(time.year, time.month, time.day);
  final days = today.difference(day).inDays;
  return switch (days) {
    0 => '${passed.inHours} 小时前',
    1 => '昨天 ${clockText(time)}',
    < 7 => '$days 天前',
    _ when time.year == current.year => '${time.month} 月 ${time.day} 日',
    _ => dateText(time),
  };
}

String durationText(Duration duration) {
  if (duration.inMilliseconds < 1000) {
    return '${duration.inMilliseconds} ms';
  }
  final seconds = duration.inMilliseconds / 1000;
  return seconds < 60
      ? '${seconds.toStringAsFixed(1)} 秒'
      : '${duration.inMinutes} 分 ${duration.inSeconds % 60} 秒';
}
