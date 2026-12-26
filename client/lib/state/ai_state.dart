import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/openai_service.dart';
import '../data/secret_store.dart';
import '../model/model.dart';
import 'base.dart';

final secretStoreProvider = Provider<SecretStore>((ref) => SecretStore());

final openAiServiceProvider = Provider<OpenAiService>(
  (ref) => const OpenAiService(),
);

/// Loaded from `SecretStore` in `main.dart` before `ProviderContainer` opens.
final savedAiApiKeyProvider = Provider<String>((ref) => '');

/// Holds the user's global OpenAI / ChatGPT API key in memory and persists
/// changes securely via [SecretStore] (never into `settings.json` or backups).
class AiApiKeyNotifier extends Notifier<String> {
  @override
  String build() => ref.read(savedAiApiKeyProvider).trim();

  bool get hasKey => state.trim().isNotEmpty;

  static String mask(String key) {
    final k = key.trim();
    if (k.isEmpty) {
      return '';
    }
    if (k.length <= 10) {
      return '••••••';
    }
    return '${k.substring(0, 6)}••••${k.substring(k.length - 4)}';
  }

  Future<void> setKey(String nextKey) async {
    final trimmed = nextKey.trim();
    if (trimmed == state) {
      return;
    }
    state = trimmed;
    await ref
        .read(secretStoreProvider)
        .write(SecretStore.globalAiKeyName, trimmed);
    // Automatically retry a pending translation that failed solely for missing key.
    final currentJob = ref.read(translationProvider);
    if (trimmed.isNotEmpty &&
        currentJob.phase == TranslationPhase.failed &&
        currentJob.source.isNotEmpty) {
      ref.read(translationProvider.notifier).retry();
    }
  }
}

final aiApiKeyProvider = NotifierProvider<AiApiKeyNotifier, String>(
  AiApiKeyNotifier.new,
);

/// Manages live streaming AI translation in the reader sidebar (learned from
/// Lumina PDF's translation engine, with 80-entry LRU cache & burst coalescing).
class TranslationNotifier extends Notifier<TranslationJob> {
  static const int maxChars = 4500;
  static const int _cacheLimit = 80;

  final Map<String, String> _cache = {};
  StreamSubscription<String>? _sub;
  int _generation = 0;

  @override
  TranslationJob build() {
    ref.onDispose(() => unawaited(_sub?.cancel()));
    return TranslationJob.idle;
  }

  String _cacheKey(
    String source,
    TranslationLanguage target,
    List<GlossaryEntry> terms,
  ) {
    final s = ref.read(settingsProvider);
    return '${s.effectiveAiBaseUrl}|${s.effectiveAiModel}|'
        '${s.translateThinkingLevel.name}|${target.name}|'
        '${s.translateSecondary.name}|${s.translateInstructions.trim().hashCode}|'
        '${Object.hashAll(terms)}|$source';
  }

  void translate(
    String rawText, {
    String paperId = '',
    String paperTitle = '',
    int? page,
    bool force = false,
  }) {
    var source = PdfSelectionNormalizer.normalize(rawText);
    if (source.isEmpty) {
      return;
    }
    final truncated = source.length > maxChars;
    if (truncated) {
      source = source.substring(0, maxChars);
    }
    final settings = ref.read(settingsProvider);
    final target = settings.targetLanguageFor(source);
    final terms = settings.matchedGlossaryIn(source);
    final isTerm = PdfSelectionNormalizer.isShortTerm(source);

    if (!force &&
        state.source == source &&
        state.target == target &&
        state.phase != TranslationPhase.failed &&
        listEquals(state.terms, terms)) {
      return;
    }

    cancel();
    final gen = ++_generation;
    final apiKey = ref.read(aiApiKeyProvider).trim();
    if (apiKey.isEmpty) {
      state = TranslationJob(
        source: source,
        target: target,
        paperId: paperId,
        page: page,
        phase: TranslationPhase.failed,
        truncated: truncated,
        isTerm: isTerm,
        terms: terms,
        error: '填写全局 ChatGPT / OpenAI API Key 后即可流式翻译',
      );
      return;
    }

    final key = _cacheKey(source, target, terms);
    final cached = force ? null : _cache.remove(key);
    if (cached != null) {
      _cache[key] = cached;
      state = TranslationJob(
        source: source,
        target: target,
        paperId: paperId,
        page: page,
        phase: TranslationPhase.done,
        result: cached,
        truncated: truncated,
        fromCache: true,
        isTerm: isTerm,
        terms: terms,
      );
      return;
    }

    state = TranslationJob(
      source: source,
      target: target,
      paperId: paperId,
      page: page,
      phase: TranslationPhase.waiting,
      truncated: truncated,
      isTerm: isTerm,
      terms: terms,
    );

    final endpoint = OpenAiEndpoint.forTranslation(settings, apiKey);
    final systemPrompt = TranslationPrompt.buildSystem(
      target: target,
      secondary: settings.translateSecondary,
      isTerm: isTerm,
      instructions: settings.translateInstructions,
      terms: terms,
      paperTitle: paperTitle,
    );

    final buffer = StringBuffer();
    var flushScheduled = false;
    var settledLen = -1;

    void flushBurst() {
      if (!flushScheduled || gen != _generation || !ref.mounted) {
        return;
      }
      if (buffer.length != settledLen) {
        settledLen = buffer.length;
        scheduleMicrotask(flushBurst);
        return;
      }
      flushScheduled = false;
      state = state.copyWith(
        phase: TranslationPhase.streaming,
        result: buffer.toString(),
      );
    }

    _sub = ref
        .read(openAiServiceProvider)
        .streamChat(
          endpoint: endpoint,
          thinkingLevel: settings.translateThinkingLevel,
          messages: [
            {'role': 'system', 'content': systemPrompt},
            {'role': 'user', 'content': source},
          ],
        )
        .listen(
          (delta) {
            if (gen != _generation || !ref.mounted) {
              return;
            }
            buffer.write(delta);
            if (!flushScheduled) {
              flushScheduled = true;
              settledLen = -1;
              scheduleMicrotask(flushBurst);
            }
          },
          onError: (Object err) {
            flushScheduled = false;
            if (gen != _generation || !ref.mounted) {
              return;
            }
            _sub = null;
            final failure = err is AiServiceException
                ? err
                : OpenAiService.describeError(err, endpoint);
            state = state.copyWith(
              phase: TranslationPhase.failed,
              error: failure.message,
              errorDetail: failure.detail ?? '',
            );
          },
          onDone: () {
            flushScheduled = false;
            if (gen != _generation || !ref.mounted) {
              return;
            }
            _sub = null;
            final outText = buffer.toString().trim();
            if (outText.isEmpty) {
              if (state.phase != TranslationPhase.failed) {
                state = state.copyWith(
                  phase: TranslationPhase.failed,
                  error: 'AI 服务未返回译文内容',
                );
              }
              return;
            }
            _cache[key] = outText;
            while (_cache.length > _cacheLimit) {
              _cache.remove(_cache.keys.first);
            }
            state = state.copyWith(
              phase: TranslationPhase.done,
              result: outText,
            );
          },
          cancelOnError: true,
        );
  }

  void retry() {
    if (state.source.isEmpty) {
      return;
    }
    translate(
      state.source,
      paperId: state.paperId,
      page: state.page,
      force: true,
    );
  }

  void cancel() {
    _generation++;
    final active = _sub;
    _sub = null;
    if (active != null) {
      unawaited(active.cancel());
      if (state.busy) {
        state = state.result.isEmpty
            ? TranslationJob.idle
            : state.copyWith(phase: TranslationPhase.done);
      }
    }
  }

  void clear() {
    cancel();
    state = TranslationJob.idle;
  }
}

final translationProvider =
    NotifierProvider<TranslationNotifier, TranslationJob>(
      TranslationNotifier.new,
    );

@immutable
class AiModelCatalogState {
  const AiModelCatalogState({
    this.models = const [],
    this.loading = false,
    this.error = '',
  });

  final List<String> models;
  final bool loading;
  final String error;
}

/// Merged quick-pick model catalog combining dynamically discovered `/models`,
/// active user-configured models, and [kRecommendedAiModels].
class AiModelCatalogNotifier extends Notifier<AiModelCatalogState> {
  @override
  AiModelCatalogState build() {
    final settings = ref.watch(settingsProvider);
    return AiModelCatalogState(models: _merged(settings));
  }

  static List<String> _merged(dynamic settings) {
    final seen = <String>{};
    final out = <String>[];
    void add(String raw) {
      final clean = raw.trim();
      if (clean.isNotEmpty && seen.add(clean)) {
        out.add(clean);
      }
    }

    add(settings.effectiveAiQaModel as String);
    add(settings.effectiveAiModel as String);
    for (final m in settings.aiCachedModels as List<String>) {
      add(m);
    }
    for (final m in kRecommendedAiModels) {
      add(m);
    }
    return out;
  }

  Future<bool> refreshFromEndpoint() async {
    final apiKey = ref.read(aiApiKeyProvider).trim();
    final settings = ref.read(settingsProvider);
    if (apiKey.isEmpty) {
      state = AiModelCatalogState(
        models: _merged(settings),
        error: '请先填写全局 API Key',
      );
      return false;
    }
    state = AiModelCatalogState(models: state.models, loading: true);
    try {
      final endpoint = OpenAiEndpoint.forQa(settings, apiKey);
      final fetched = await ref.read(openAiServiceProvider).listModels(endpoint);
      if (!ref.mounted) {
        return false;
      }
      ref
          .read(settingsProvider.notifier)
          .change((s) => s.copyWith(aiCachedModels: fetched.take(40).toList()));
      state = AiModelCatalogState(
        models: _merged(ref.read(settingsProvider)),
      );
      return true;
    } on Object catch (e) {
      if (ref.mounted) {
        state = AiModelCatalogState(
          models: _merged(ref.read(settingsProvider)),
          error: '$e',
        );
      }
      return false;
    }
  }
}

final aiModelCatalogProvider =
    NotifierProvider<AiModelCatalogNotifier, AiModelCatalogState>(
      AiModelCatalogNotifier.new,
    );
