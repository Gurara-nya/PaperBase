import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/chip_strip.dart';
import '../../widgets/count_chip.dart';
import '../../widgets/empty.dart';
import 'claim_card.dart';

/// What the library says on the questions its papers share, with both sides.
class ClaimsTab extends ConsumerStatefulWidget {
  const ClaimsTab({super.key});

  @override
  ConsumerState<ClaimsTab> createState() => _ClaimsTabState();
}

class _ClaimsTabState extends ConsumerState<ClaimsTab> {
  static const _page = 40;

  final _scroll = ScrollController();
  ClaimBalance? _balance;
  String? _topic;
  var _limit = _page;

  void _pick({required ClaimBalance? balance, required String? topic}) {
    setState(() {
      _balance = balance;
      _topic = topic;
    });
    if (_scroll.hasClients && _scroll.offset > 0) {
      unawaited(
        _scroll.animateTo(0, duration: commonDuration, curve: Easing.standard),
      );
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final claims = ref.watch(knowledgeProvider.select((state) => state.claims));
    return StateSwap(
      state: claims.isEmpty,
      child: claims.isEmpty
          ? const EmptyState(
              clearsBar: true,
              glyph: PaperGlyphs.balance,
              title: '还没有论断',
              detail: '论文整理完成后，多篇论文都谈到的结论会汇总到这里，并列出支持、限定和反驳它的原文',
            )
          : _narrowed(claims),
    );
  }

  Widget _narrowed(List<Claim> claims) {
    final topics = {
      for (final claim in claims)
        if (claim.topic.isNotEmpty) claim.topic,
    };
    // One that went with the last claim on it narrows nothing down.
    final topic = topics.contains(_topic) ? _topic : null;
    bool isBalanced(Claim claim) =>
        _balance == null || claim.balance == _balance;
    bool isOnTopic(Claim claim) => topic == null || claim.topic == topic;
    return FloatingStrip(
      height: ChipStrip.height,
      strip: ChipStrip(
        children: [
          CountChip(
            isBare: true,
            label: '全部',
            count: claims.length,
            selected: _balance == null && topic == null,
            onPressed: () => _pick(balance: null, topic: null),
          ),
          for (final balance in ClaimBalance.values)
            if (claims.any((claim) => claim.balance == balance))
              CountChip(
                isBare: true,
                label: balance.label,
                count: claims
                    .where(isOnTopic)
                    .where((claim) => claim.balance == balance)
                    .length,
                selected: _balance == balance,
                onPressed: () => _pick(
                  balance: _balance == balance ? null : balance,
                  topic: topic,
                ),
              ),
          if (topics.length > 1) ...[
            const ChipStripDivider(),
            for (final name in topics)
              CountChip(
                isBare: true,
                label: name,
                count: claims
                    .where(isBalanced)
                    .where((claim) => claim.topic == name)
                    .length,
                selected: topic == name,
                onPressed: () => _pick(
                  balance: _balance,
                  topic: topic == name ? null : name,
                ),
              ),
          ],
        ],
      ),
      body: Builder(
        builder: (context) =>
            _list(context, claims.where(isBalanced).where(isOnTopic).toList()),
      ),
    );
  }

  Widget _list(BuildContext context, List<Claim> shown) => PageScroll(
    controller: _scroll,
    padding: EdgeInsets.fromLTRB(
      ReadingLayout.pageStart(context),
      context.contentTopPadding + ReadingLayout.gap,
      context.listInsets.margin,
      context.bottomInset + 32,
    ),
    child: Align(
      alignment: AlignmentDirectional.topStart,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1040),
        child: MotionColumn(
          gap: ReadingLayout.gap,
          children: [
            if (shown.isEmpty)
              const EmptyNote(
                key: ValueKey('none'),
                glyph: PaperGlyphs.balance,
                text: '没有这一类论断',
              ),
            for (final claim in shown.take(_limit))
              ClaimCard(key: ValueKey(claim.id), claim: claim),
            if (shown.length > _limit)
              Center(
                key: const ValueKey('more'),
                child: TonalButton(
                  label: '显示更多',
                  onPressed: () => setState(() => _limit += _page),
                ),
              ),
          ],
        ),
      ),
    ),
  );
}
