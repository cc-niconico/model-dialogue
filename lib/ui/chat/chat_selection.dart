import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

final _selectionPointers = <int>{};

class ChatBinding extends WidgetsFlutterBinding {
  @override
  BinaryMessenger createBinaryMessenger() =>
      _ChatPlatformMessenger(super.createBinaryMessenger());
}

class _ChatPlatformMessenger implements BinaryMessenger {
  _ChatPlatformMessenger(this._delegate);

  final BinaryMessenger _delegate;
  static final _codec = SystemChannels.platform.codec;

  @override
  Future<ByteData?>? send(String channel, ByteData? message) {
    // Flutter emits haptics directly from SelectableRegion and its handle
    // overlay. Both use this platform channel, outside the toolbar's controls.
    if (channel == SystemChannels.platform.name &&
        _selectionPointers.isNotEmpty &&
        message != null &&
        _codec.decodeMethodCall(message).method == 'HapticFeedback.vibrate') {
      return Future.value(_codec.encodeSuccessEnvelope(null));
    }
    return _delegate.send(channel, message);
  }

  @override
  void setMessageHandler(String channel, MessageHandler? handler) =>
      _delegate.setMessageHandler(channel, handler);

  @override
  Future<void> handlePlatformMessage(
    String channel,
    ByteData? data,
    PlatformMessageResponseCallback? callback,
  ) {
    // Ignore the deprecation on this compatibility method of BinaryMessenger.
    // ignore: deprecated_member_use
    return _delegate.handlePlatformMessage(channel, data, callback);
  }
}

class ChatSelection extends StatelessWidget {
  const ChatSelection({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => _QuietSelectionGesture(
    child: SelectionArea(
      selectionControls: Theme.of(context).platform == TargetPlatform.android
          ? _androidHandles
          : null,
      contextMenuBuilder: (_, region) => _QuietSelectionGesture(
        child: AdaptiveTextSelectionToolbar.selectableRegion(
          selectableRegionState: region,
        ),
      ),
      child: child,
    ),
  );

  static final _androidHandles = _QuietMaterialHandles();
}

class _QuietSelectionGesture extends StatelessWidget {
  const _QuietSelectionGesture({required this.child});

  final Widget child;

  void _begin(PointerDownEvent event) {
    final pointer = event.pointer;
    if (!_selectionPointers.add(pointer)) return;
    final router = GestureBinding.instance.pointerRouter;
    void finished(PointerEvent event) {
      if (event is! PointerUpEvent && event is! PointerCancelEvent) return;
      router.removeRoute(pointer, finished);
      scheduleMicrotask(() => _selectionPointers.remove(pointer));
    }

    router.addRoute(pointer, finished);
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.translucent,
    onPointerDown: _begin,
    child: child,
  );
}

class _QuietMaterialHandles extends MaterialTextSelectionControls
    with TextSelectionHandleControls {
  @override
  Size getHandleSize(double textLineHeight) =>
      const Size.square(kMinInteractiveDimension);

  @override
  Offset getHandleAnchor(TextSelectionHandleType type, double textLineHeight) =>
      super.getHandleAnchor(type, textLineHeight) +
      Offset(_handlePadding(textLineHeight), _handlePadding(textLineHeight));

  double _handlePadding(double textLineHeight) =>
      (kMinInteractiveDimension - super.getHandleSize(textLineHeight).width) /
      2;

  @override
  Widget buildHandle(
    BuildContext context,
    TextSelectionHandleType type,
    double textHeight, [
    VoidCallback? onTap,
  ]) => _QuietSelectionGesture(
    // Flutter lays out the handle in an overlay with loose constraints.
    // Padding keeps the painter and its anchor in the same 48 px area.
    child: Padding(
      padding: EdgeInsets.all(_handlePadding(textHeight)),
      child: super.buildHandle(context, type, textHeight, onTap),
    ),
  );
}
