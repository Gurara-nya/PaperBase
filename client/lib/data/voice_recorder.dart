import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

import '../app/platform_bridge.dart';
import 'openai_service.dart';

/// Wraps raw 16-bit signed little-endian mono PCM samples into a standard
/// 44-byte RIFF `WAVE` container in memory.
Uint8List buildPcm16MonoWav(Uint8List pcmBytes, {int sampleRate = 16000}) {
  final dataLen = pcmBytes.length & ~1;
  final totalLen = 44 + dataLen;
  final out = Uint8List(totalLen);
  final bd = ByteData.sublistView(out);

  void writeFourCC(int offset, String tag) {
    for (var i = 0; i < 4; i++) {
      out[offset + i] = tag.codeUnitAt(i);
    }
  }

  writeFourCC(0, 'RIFF');
  bd.setUint32(4, 36 + dataLen, Endian.little);
  writeFourCC(8, 'WAVE');
  writeFourCC(12, 'fmt ');
  bd.setUint32(16, 16, Endian.little); // PCM chunk size
  bd.setUint16(20, 1, Endian.little); // AudioFormat = 1 (Linear PCM)
  bd.setUint16(22, 1, Endian.little); // NumChannels = 1 (Mono)
  bd.setUint32(24, sampleRate, Endian.little);
  bd.setUint32(28, sampleRate * 2, Endian.little); // ByteRate
  bd.setUint16(32, 2, Endian.little); // BlockAlign
  bd.setUint16(34, 16, Endian.little); // BitsPerSample
  writeFourCC(36, 'data');
  bd.setUint32(40, dataLen, Endian.little);
  out.setRange(44, 44 + dataLen, pcmBytes, 0);
  return out;
}

/// Computes normalized visual speech amplitude `[0.0 .. 1.0]` from 16-bit PCM.
double computePcm16NormalizedLevel(Uint8List pcmBytes) {
  final sampleCount = pcmBytes.length ~/ 2;
  if (sampleCount == 0) {
    return 0.0;
  }
  final bd = ByteData.sublistView(pcmBytes);
  var sumSq = 0.0;
  for (var i = 0; i < sampleCount; i++) {
    final s = bd.getInt16(i * 2, Endian.little) / 32768.0;
    sumSq += s * s;
  }
  final rms = math.sqrt(sumSq / sampleCount);
  // Speech RMS typically sits in 0.015 .. 0.25; map smoothly to 0..1
  return (rms * 5.2).clamp(0.0, 1.0);
}

// ---------------------------------------------------------------------------
// Cross-platform 16 kHz Mono PCM16 Microphone Capture
// ---------------------------------------------------------------------------

abstract class RawVoiceCapturer {
  factory RawVoiceCapturer() {
    if (!kIsWeb && Platform.isWindows) {
      return _Win32WaveInCapturer();
    }
    return _PlatformChannelVoiceCapturer();
  }

  Future<void> start();
  Future<({Uint8List pcm, double level})> poll();
  Future<Uint8List> stop();
}

// --- Windows `winmm.dll` FFI implementation (zero external DLLs) ---

@ffi.Packed(1)
final class _WAVEFORMATEX extends ffi.Struct {
  @ffi.Uint16()
  external int wFormatTag;
  @ffi.Uint16()
  external int nChannels;
  @ffi.Uint32()
  external int nSamplesPerSec;
  @ffi.Uint32()
  external int nAvgBytesPerSec;
  @ffi.Uint16()
  external int nBlockAlign;
  @ffi.Uint16()
  external int wBitsPerSample;
  @ffi.Uint16()
  external int cbSize;
}

final class _WAVEHDR extends ffi.Struct {
  external ffi.Pointer<ffi.Uint8> lpData;
  @ffi.Uint32()
  external int dwBufferLength;
  @ffi.Uint32()
  external int dwBytesRecorded;
  @ffi.IntPtr()
  external int dwUser;
  @ffi.Uint32()
  external int dwFlags;
  @ffi.Uint32()
  external int dwLoops;
  external ffi.Pointer<_WAVEHDR> lpNext;
  @ffi.IntPtr()
  external int reserved;
}

typedef _WaveInOpenN = ffi.Uint32 Function(
  ffi.Pointer<ffi.IntPtr> phwi,
  ffi.Uint32 uDeviceID,
  ffi.Pointer<_WAVEFORMATEX> pwfx,
  ffi.IntPtr dwCallback,
  ffi.IntPtr dwInstance,
  ffi.Uint32 fdwOpen,
);
typedef _WaveInOpenD = int Function(
  ffi.Pointer<ffi.IntPtr> phwi,
  int uDeviceID,
  ffi.Pointer<_WAVEFORMATEX> pwfx,
  int dwCallback,
  int dwInstance,
  int fdwOpen,
);

typedef _WaveInHdrN = ffi.Uint32 Function(
  ffi.IntPtr hwi,
  ffi.Pointer<_WAVEHDR> pwh,
  ffi.Uint32 cbwh,
);
typedef _WaveInHdrD = int Function(
  int hwi,
  ffi.Pointer<_WAVEHDR> pwh,
  int cbwh,
);

typedef _WaveInSimpleN = ffi.Uint32 Function(ffi.IntPtr hwi);
typedef _WaveInSimpleD = int Function(int hwi);

class _Win32WaveInCapturer implements RawVoiceCapturer {
  static const int _waveMapper = 0xFFFFFFFF;
  static const int _waveFormatPcm = 1;
  static const int _callbackNull = 0;
  static const int _whdrDone = 0x00000001;
  static const int _numBuffers = 8;
  // 100 ms per buffer at 16 kHz * 2 bytes = 3200 bytes
  static const int _bufBytes = 3200;

  late final ffi.DynamicLibrary _winmm = ffi.DynamicLibrary.open('winmm.dll');
  late final _waveInOpen =
      _winmm.lookupFunction<_WaveInOpenN, _WaveInOpenD>('waveInOpen');
  late final _waveInPrepareHeader =
      _winmm.lookupFunction<_WaveInHdrN, _WaveInHdrD>('waveInPrepareHeader');
  late final _waveInUnprepareHeader =
      _winmm.lookupFunction<_WaveInHdrN, _WaveInHdrD>('waveInUnprepareHeader');
  late final _waveInAddBuffer =
      _winmm.lookupFunction<_WaveInHdrN, _WaveInHdrD>('waveInAddBuffer');
  late final _waveInStart =
      _winmm.lookupFunction<_WaveInSimpleN, _WaveInSimpleD>('waveInStart');
  late final _waveInReset =
      _winmm.lookupFunction<_WaveInSimpleN, _WaveInSimpleD>('waveInReset');
  late final _waveInClose =
      _winmm.lookupFunction<_WaveInSimpleN, _WaveInSimpleD>('waveInClose');

  int _hWaveIn = 0;
  final List<ffi.Pointer<_WAVEHDR>> _headers = [];
  final List<ffi.Pointer<ffi.Uint8>> _buffers = [];
  bool _running = false;

  @override
  Future<void> start() async {
    if (_running) {
      return;
    }
    final phwi = calloc<ffi.IntPtr>();
    final fmt = calloc<_WAVEFORMATEX>();
    try {
      fmt.ref
        ..wFormatTag = _waveFormatPcm
        ..nChannels = 1
        ..nSamplesPerSec = 16000
        ..wBitsPerSample = 16
        ..nBlockAlign = 2
        ..nAvgBytesPerSec = 32000
        ..cbSize = 0;

      final rc = _waveInOpen(
        phwi,
        _waveMapper,
        fmt,
        0,
        0,
        _callbackNull,
      );
      if (rc != 0) {
        throw StateError('无法打开麦克风设备（winmm 错误码 $rc），请检查系统麦克风权限');
      }
      _hWaveIn = phwi.value;
    } finally {
      calloc.free(phwi);
      calloc.free(fmt);
    }

    final hdrSize = ffi.sizeOf<_WAVEHDR>();
    for (var i = 0; i < _numBuffers; i++) {
      final buf = calloc<ffi.Uint8>(_bufBytes);
      final hdr = calloc<_WAVEHDR>();
      hdr.ref
        ..lpData = buf
        ..dwBufferLength = _bufBytes
        ..dwBytesRecorded = 0
        ..dwFlags = 0;
      _waveInPrepareHeader(_hWaveIn, hdr, hdrSize);
      _waveInAddBuffer(_hWaveIn, hdr, hdrSize);
      _buffers.add(buf);
      _headers.add(hdr);
    }

    final startRc = _waveInStart(_hWaveIn);
    if (startRc != 0) {
      await stop();
      throw StateError('启动麦克风采集失败（错误码 $startRc）');
    }
    _running = true;
  }

  @override
  Future<({Uint8List pcm, double level})> poll() async {
    if (!_running || _hWaveIn == 0) {
      return (pcm: Uint8List(0), level: 0.0);
    }
    final out = BytesBuilder(copy: false);
    final hdrSize = ffi.sizeOf<_WAVEHDR>();
    for (final hdr in _headers) {
      if ((hdr.ref.dwFlags & _whdrDone) != 0) {
        final recorded = hdr.ref.dwBytesRecorded;
        if (recorded > 0) {
          out.add(Uint8List.fromList(hdr.ref.lpData.asTypedList(recorded)));
        }
        hdr.ref.dwBytesRecorded = 0;
        _waveInAddBuffer(_hWaveIn, hdr, hdrSize);
      }
    }
    final bytes = out.takeBytes();
    return (pcm: bytes, level: computePcm16NormalizedLevel(bytes));
  }

  @override
  Future<Uint8List> stop() async {
    if (_hWaveIn == 0) {
      _running = false;
      return Uint8List(0);
    }
    _running = false;
    _waveInReset(_hWaveIn);
    final tail = BytesBuilder(copy: false);
    final hdrSize = ffi.sizeOf<_WAVEHDR>();
    for (var i = 0; i < _headers.length; i++) {
      final hdr = _headers[i];
      final recorded = hdr.ref.dwBytesRecorded;
      if (recorded > 0) {
        tail.add(Uint8List.fromList(hdr.ref.lpData.asTypedList(recorded)));
      }
      _waveInUnprepareHeader(_hWaveIn, hdr, hdrSize);
      calloc.free(hdr);
      calloc.free(_buffers[i]);
    }
    _headers.clear();
    _buffers.clear();
    _waveInClose(_hWaveIn);
    _hWaveIn = 0;
    return tail.takeBytes();
  }
}

class _PlatformChannelVoiceCapturer implements RawVoiceCapturer {
  @override
  Future<void> start() async {
    final ok = await PlatformBridge.startVoiceCapture();
    if (!ok) {
      throw StateError('无法启动麦克风录音，请授予麦克风权限');
    }
  }

  @override
  Future<({Uint8List pcm, double level})> poll() =>
      PlatformBridge.pollVoiceCapture();

  @override
  Future<Uint8List> stop() => PlatformBridge.stopVoiceCapture();
}

// ---------------------------------------------------------------------------
// Streaming / Rolling-VAD Live Dictation Session
// ---------------------------------------------------------------------------

@immutable
class VoiceDictationStatus {
  const VoiceDictationStatus({
    this.recording = false,
    this.transcribingCount = 0,
    this.elapsed = Duration.zero,
    this.waveform = const [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    this.error = '',
  });

  final bool recording;
  final int transcribingCount;
  final Duration elapsed;
  final List<double> waveform;
  final String error;

  bool get isBusy => recording || transcribingCount > 0;
}

/// Captures live speech with animated 12-bar waveform and streams recognized
/// clauses into [onClauseRecognized] continuously using pause-based VAD + 4s
/// rolling segmentation over `POST /v1/audio/transcriptions`.
class VoiceDictationController extends ChangeNotifier {
  VoiceDictationController({
    required this.service,
    required this.buildEndpoint,
    required this.readVoiceModel,
    required this.onClauseRecognized,
    this.domainPrompt =
        '学术论文阅读提问与专业术语翻译，包含流体力学、传热、石蜡燃料、雷诺数、退移率、计算机科学与数学公式。',
  });

  final OpenAiService service;
  final OpenAiEndpoint Function() buildEndpoint;
  final String Function() readVoiceModel;
  final ValueChanged<String> onClauseRecognized;
  final String domainPrompt;

  RawVoiceCapturer? _capturer;
  Timer? _pollTimer;
  DateTime? _startedAt;
  final BytesBuilder _segmentBuffer = BytesBuilder(copy: false);
  bool _segmentHasSpeech = false;
  int _silenceMs = 0;
  int _speechMs = 0;
  int _inFlight = 0;
  Future<void> _serialQueue = Future.value();

  VoiceDictationStatus _status = const VoiceDictationStatus();
  VoiceDictationStatus get status => _status;

  static const double _speechThreshold = 0.11;
  // Minimum 1.0 s of speech + 380 ms pause -> stream clause immediately!
  static const int _minSpeechBeforePauseFlushMs = 950;
  static const int _pauseFlushSilenceMs = 380;
  // Force flush after 4.5 s of continuous speech even without a pause!
  static const int _maxContinuousSegmentBytes = 16000 * 2 * 5; // ~5.0s

  Future<void> toggle() async {
    if (_status.recording) {
      await stop();
    } else {
      await start();
    }
  }

  Future<void> start() async {
    if (_status.recording) {
      return;
    }
    final ep = buildEndpoint();
    if (ep.apiKey.trim().isEmpty) {
      _status = const VoiceDictationStatus(
        error: '请先填写全局 ChatGPT / OpenAI API Key',
      );
      notifyListeners();
      return;
    }

    final cap = RawVoiceCapturer();
    try {
      await cap.start();
    } on Object catch (e) {
      _status = VoiceDictationStatus(error: '$e');
      notifyListeners();
      return;
    }

    _capturer = cap;
    _segmentBuffer.clear();
    _segmentHasSpeech = false;
    _silenceMs = 0;
    _speechMs = 0;
    _startedAt = DateTime.now();
    _status = const VoiceDictationStatus(recording: true);
    notifyListeners();

    _pollTimer = Timer.periodic(const Duration(milliseconds: 75), (_) {
      unawaited(_tick());
    });
  }

  Future<void> _tick() async {
    final cap = _capturer;
    if (cap == null || !_status.recording) {
      return;
    }
    try {
      final res = await cap.poll();
      final elapsed = DateTime.now().difference(_startedAt ?? DateTime.now());
      final nextWave = [..._status.waveform.skip(1), res.level];

      if (res.pcm.isNotEmpty) {
        _segmentBuffer.add(res.pcm);
        final chunkMs = (res.pcm.length ~/ 32); // 32 bytes per ms at 16kHz PCM16
        if (res.level >= _speechThreshold) {
          _segmentHasSpeech = true;
          _speechMs += chunkMs;
          _silenceMs = 0;
        } else {
          _silenceMs += chunkMs;
        }

        final shouldFlushOnPause =
            _segmentHasSpeech &&
            _speechMs >= _minSpeechBeforePauseFlushMs &&
            _silenceMs >= _pauseFlushSilenceMs;
        final shouldFlushOnLength =
            _segmentHasSpeech &&
            _segmentBuffer.length >= _maxContinuousSegmentBytes;

        if (shouldFlushOnPause || shouldFlushOnLength) {
          _enqueueSegment(_segmentBuffer.takeBytes());
          _segmentHasSpeech = false;
          _speechMs = 0;
          _silenceMs = 0;
        } else if (!_segmentHasSpeech && _segmentBuffer.length > 16000 * 2) {
          // Trim pure background silence > 1s so next utterance starts crisp
          final recent = _segmentBuffer.takeBytes();
          _segmentBuffer.add(recent.sublist(recent.length - 6400));
        }
      }

      _status = VoiceDictationStatus(
        recording: true,
        transcribingCount: _inFlight,
        elapsed: elapsed,
        waveform: nextWave,
      );
      notifyListeners();
    } on Object catch (e) {
      _status = VoiceDictationStatus(error: '$e');
      notifyListeners();
      await stop();
    }
  }

  void _enqueueSegment(Uint8List pcmBytes) {
    // Skip tiny < 250ms noise blips
    if (pcmBytes.length < 8000) {
      return;
    }
    _inFlight++;
    _status = VoiceDictationStatus(
      recording: _status.recording,
      transcribingCount: _inFlight,
      elapsed: _status.elapsed,
      waveform: _status.waveform,
    );
    notifyListeners();

    final wav = buildPcm16MonoWav(pcmBytes);
    final ep = buildEndpoint();
    final voiceModel = readVoiceModel();

    // Serialize clause emissions in exact speaking order!
    _serialQueue = _serialQueue.then((_) async {
      try {
        final text = await service.transcribeAudioWav(
          endpoint: ep,
          wavBytes: wav,
          voiceModel: voiceModel,
          prompt: domainPrompt,
        );
        if (text.trim().isNotEmpty) {
          onClauseRecognized(text.trim());
        }
      } on Object catch (e) {
        _status = VoiceDictationStatus(
          recording: _status.recording,
          transcribingCount: math.max(0, _inFlight - 1),
          elapsed: _status.elapsed,
          waveform: _status.waveform,
          error: '$e',
        );
      } finally {
        _inFlight = math.max(0, _inFlight - 1);
        _status = VoiceDictationStatus(
          recording: _status.recording,
          transcribingCount: _inFlight,
          elapsed: _status.elapsed,
          waveform: _status.waveform,
          error: _status.error,
        );
        notifyListeners();
      }
    });
  }

  Future<void> stop() async {
    _pollTimer?.cancel();
    _pollTimer = null;
    final cap = _capturer;
    _capturer = null;

    if (cap != null) {
      try {
        final tail = await cap.stop();
        if (tail.isNotEmpty) {
          _segmentBuffer.add(tail);
        }
      } on Object {
        // Ignore teardown errors
      }
    }

    final remaining = _segmentBuffer.takeBytes();
    if (_segmentHasSpeech && remaining.length >= 4800) {
      _enqueueSegment(remaining);
    }
    _segmentHasSpeech = false;
    _speechMs = 0;
    _silenceMs = 0;

    _status = VoiceDictationStatus(
      recording: false,
      transcribingCount: _inFlight,
      error: _status.error,
    );
    notifyListeners();
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    final cap = _capturer;
    _capturer = null;
    if (cap != null) {
      unawaited(cap.stop());
    }
    super.dispose();
  }
}
