import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:material_ui/material_ui.dart';

class MessageHistory extends StatefulWidget {
  const MessageHistory({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
  });

  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  @override
  State<MessageHistory> createState() => _MessageHistoryState();
}

class _MessageHistoryState extends State<MessageHistory> {
  bool _following = true;
  late final _scroll = _HistoryController(() => _following);

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth == 0 &&
        (notification is ScrollUpdateNotification ||
            notification is ScrollEndNotification)) {
      final following = notification.metrics.extentAfter <= 2;
      if (following != _following) setState(() => _following = following);
    }
    return false;
  }

  void _jumpToLatest() {
    setState(() => _following = true);
    _scroll.jumpTo(_scroll.position.maxScrollExtent);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      NotificationListener<ScrollNotification>(
        onNotification: _onScroll,
        child: ListView.builder(
          controller: _scroll,
          padding: const EdgeInsets.fromLTRB(18, 18, 18, 8),
          itemCount: widget.itemCount,
          itemBuilder: widget.itemBuilder,
        ),
      ),
      if (!_following)
        Positioned(
          left: 0,
          right: 0,
          bottom: 8,
          child: Center(
            child: IconButton.filledTonal(
              onPressed: _jumpToLatest,
              tooltip: '回到最新',
              icon: const Icon(Icons.arrow_downward_rounded),
            ),
          ),
        ),
    ],
  );
}

class _HistoryController extends ScrollController {
  _HistoryController(this.following) : super(keepScrollOffset: false);

  final bool Function() following;

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _HistoryPosition(
    physics: physics,
    context: context,
    oldPosition: oldPosition,
    following: following,
  );
}

class _HistoryPosition extends ScrollPositionWithSingleContext {
  _HistoryPosition({
    required super.physics,
    required super.context,
    required super.oldPosition,
    required this.following,
  }) : super(keepScrollOffset: false);

  final bool Function() following;

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    // Keep the bottom pinned during layout. While reading, offsets remain
    // relative to the start of the conversation as new paragraphs grow below.
    if (following() &&
        userScrollDirection == ScrollDirection.idle &&
        maxScrollExtent.isFinite &&
        (pixels - maxScrollExtent).abs() > 0.5) {
      correctPixels(maxScrollExtent);
      return false;
    }
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }
}
