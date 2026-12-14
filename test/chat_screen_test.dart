import 'dart:io';

import 'package:chat_app/data/chat_models.dart';
import 'package:chat_app/data/chat_repository.dart';
import 'package:chat_app/main.dart';
import 'package:chat_app/ui/chat/chat_controller.dart';
import 'package:chat_app/ui/chat/message_history.dart';
import 'package:chat_app/ui/chat/reply_markdown.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _MemoryRepository extends ChatRepository {
  _MemoryRepository({this.saved})
    : super(Directory.current, const FlutterSecureStorage());

  final SavedChats? saved;

  @override
  Future<SavedChats> loadChats() async =>
      saved ?? (sessions: <ChatSession>[], selectedId: null);

  @override
  Future<void> saveChats(SavedChats chats) async {}
}

void main() {
  testWidgets(
    'copies selected words from both message types using the toolbar',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final now = DateTime(2026, 12, 13);
      final repository = _MemoryRepository(
        saved: (
          sessions: [
            ChatSession(
              id: 'copy-fixture',
              updatedAt: now,
              messages: [
                const ChatMessage(MessageRole.user, 'Userword'),
                const ChatMessage(MessageRole.assistant, '**Modelword**'),
              ],
            ),
          ],
          selectedId: 'copy-fixture',
        ),
      );
      final copied = <String>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await tester.pumpWidget(
        ChatApp(load: () => ChatController.restore(repository)),
      );
      await tester.pumpAndSettle();
      for (final word in ['Userword', 'Modelword']) {
        final text = find.text(word, findRichText: true);
        final textRect = tester.getRect(text);
        await tester.longPress(text);
        await tester.pumpAndSettle();
        final handles = find.descendant(
          of: find.byWidgetPredicate(
            (widget) =>
                widget is CompositedTransformFollower &&
                widget.link.leader != null,
          ),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is CustomPaint &&
                widget.painter.runtimeType.toString() ==
                    '_TextSelectionHandlePainter',
          ),
        );
        expect(handles, findsNWidgets(2));
        final centers = [
          for (var i = 0; i < 2; i++) tester.getCenter(handles.at(i)),
        ]..sort((a, b) => a.dx.compareTo(b.dx));
        expect(centers.first.dx, closeTo(textRect.left, 12));
        expect(centers.last.dx, closeTo(textRect.right, 12));
        for (final center in centers) {
          expect(center.dy, closeTo(textRect.bottom, 15));
        }
        await tester.tap(find.text('复制'));
        await tester.pumpAndSettle();
        expect(copied.last, word);
      }
    },
  );

  testWidgets(
    'keeps a paragraph in place when the same reply grows or the keyboard moves',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(400, 700);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetViewInsets);
      final paragraphs = ValueNotifier(50);
      addTearDown(paragraphs.dispose);
      final draft = TextEditingController(text: 'draft');
      addTearDown(draft.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                Expanded(
                  child: ValueListenableBuilder(
                    valueListenable: paragraphs,
                    builder: (_, count, _) => MessageHistory(
                      itemCount: 22,
                      itemBuilder: (_, index) => switch (index) {
                        20 => ReplyMarkdown(
                          text: List.generate(
                            count,
                            (i) => 'Paragraph $i',
                          ).join('\n\n'),
                          onLink: (_) {},
                        ),
                        21 => const Text('Latest footer'),
                        _ => SizedBox(
                          height: index.isEven ? 45 : 83,
                          child: Text('Earlier $index'),
                        ),
                      },
                    ),
                  ),
                ),
                TextField(controller: draft),
                TextButton(onPressed: () {}, child: const Text('Send')),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final history = find.byType(MessageHistory);
      final list = find.descendant(
        of: history,
        matching: find.byType(Scrollable),
      );
      final position = tester.state<ScrollableState>(list).position;
      expect(position.extentAfter, lessThan(1));
      expect(find.text('Latest footer').hitTestable(), findsOneWidget);
      await tester.drag(list, const Offset(0, 430));
      await tester.pumpAndSettle();
      final jump = find.byTooltip('回到最新');
      expect(jump, findsOneWidget);
      expect(find.text('回到最新'), findsNothing);
      final historyRect = tester.getRect(history);
      final arrow = find.widgetWithIcon(
        IconButton,
        Icons.arrow_downward_rounded,
      );
      expect(tester.getCenter(arrow).dx, historyRect.center.dx);
      expect(tester.getRect(arrow).bottom, historyRect.bottom - 8);
      final paragraph = find.text('Paragraph 30', findRichText: true);
      final anchorY = tester.getTopLeft(paragraph).dy;
      paragraphs.value = 72;
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(paragraph).dy, closeTo(anchorY, 1));
      final oldOffset = position.pixels;
      await tester.tap(find.byType(TextField));
      tester.view.viewInsets = const FakeViewPadding(bottom: 255);
      await tester.pumpAndSettle();
      expect(position.pixels, closeTo(oldOffset, 1));
      expect(tester.getTopLeft(paragraph).dy, closeTo(anchorY, 1));
      expect(tester.getRect(arrow).bottom, tester.getRect(history).bottom - 8);
      expect(find.text('Send').hitTestable(), findsOneWidget);
      expect(draft.text, 'draft');
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(paragraph).dy, closeTo(anchorY, 1));

      position.jumpTo(0);
      await tester.pumpAndSettle();
      final oldMessage = find.text('Earlier 1');
      final olderY = tester.getTopLeft(oldMessage).dy;
      paragraphs.value = 89;
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(oldMessage).dy, closeTo(olderY, 1));
      await tester.tap(jump);
      await tester.pumpAndSettle();
      expect(position.extentAfter, lessThan(1));
      paragraphs.value = 96;
      tester.view.viewInsets = const FakeViewPadding(bottom: 255);
      await tester.pumpAndSettle();
      expect(position.extentAfter, lessThan(1));
      expect(find.text('Latest footer').hitTestable(), findsOneWidget);
      await tester.drag(list, const Offset(0, 200));
      await tester.pumpAndSettle();
      await tester.dragFrom(
        tester.getCenter(list) + const Offset(-100, 0),
        const Offset(0, -360),
      );
      await tester.pumpAndSettle();
      expect(jump, findsNothing);
      paragraphs.value = 102;
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(position.extentAfter, lessThan(1));
      expect(find.text('Latest footer').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'folds reasoning and deduplicated sources and shows the complete list',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final now = DateTime(2026, 12, 13);
      final citations = List.generate(
        9,
        (i) => ReplySource('https://example.com/$i', 'Source $i'),
      );
      for (final count in [0, 1, 2, 9]) {
        final repository = _MemoryRepository(
          saved: (
            sessions: [
              ChatSession(
                id: '$count',
                updatedAt: now,
                messages: [
                  const ChatMessage(MessageRole.user, 'Question'),
                  ChatMessage(
                    MessageRole.assistant,
                    'Answer',
                    reasoning: const ReplyReasoning(
                      ReasoningKind.summary,
                      'Separate summary',
                    ),
                    sources: [
                      ...citations.take(count),
                      if (count == 9) citations.first,
                    ],
                  ),
                ],
              ),
            ],
            selectedId: '$count',
          ),
        );
        await tester.pumpWidget(
          ChatApp(
            key: ValueKey(count),
            load: () => ChatController.restore(repository),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('思考摘要'), findsOneWidget);
        expect(find.text('Separate summary'), findsNothing);
        await tester.tap(find.text('思考摘要'));
        await tester.pumpAndSettle();
        expect(find.text('Separate summary'), findsOneWidget);
        expect(find.text('Answer', findRichText: true), findsOneWidget);
        expect(
          find.text('Source 0'),
          count == 0 ? findsNothing : findsOneWidget,
        );
        expect(
          find.text('Source 1'),
          count < 2 ? findsNothing : findsOneWidget,
        );
        expect(find.text('Source 2'), findsNothing);
        final all = find.text('查看全部 9 条');
        if (count <= 2) {
          expect(all, findsNothing);
          continue;
        }
        await tester.tap(all);
        await tester.pumpAndSettle();
        expect(find.text('全部来源 · 9 条'), findsOneWidget);
        expect(
          find.widgetWithText(ListTile, 'Source 2').hitTestable(),
          findsOneWidget,
        );
        final sheetList = find.descendant(
          of: find.byType(BottomSheet),
          matching: find.byType(Scrollable),
        );
        await tester.scrollUntilVisible(
          find.widgetWithText(ListTile, 'Source 8'),
          220,
          scrollable: sheetList,
        );
        expect(
          find.widgetWithText(ListTile, 'Source 8').hitTestable(),
          findsOneWidget,
        );
      }
    },
  );

  testWidgets('formats complete equations, Markdown links, code and currency', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 600);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    String? opened;
    Future<void> show(String text) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ReplyMarkdown(text: text, onLink: (link) => opened = link),
          ),
        ),
      ),
    );
    await show(r'当 \(\theta=\pi\) 时');
    expect(find.byType(Math), findsOneWidget);
    await show(
      r'当 \(\theta=\pi\) 时'
      '\n\n'
      r'\[e^{i\theta}',
    );
    expect(find.byType(Math), findsOneWidget);
    await show(r'''
当 \(\theta=\pi\) 时，行内 $x^2$，普通金额 $5 和 $10。

\[e^{i\theta}=\cos\theta+i\sin\theta\]
\[e^{i\pi}+1=0\]
\[V-E+F=2\]

$$
\frac{1}{2}+e^{i\theta}+\cos\theta+\sin\theta+\cos\theta+\sin\theta+\cos\theta
$$

- **加粗** [网页](https://example.com)

~~~tex
\[x^2\]
~~~
''');
    await tester.pumpAndSettle();
    expect(find.byType(Math), findsNWidgets(6));
    expect(
      find.textContaining(r'普通金额 $5 和 $10', findRichText: true),
      findsOneWidget,
    );
    expect(find.textContaining(r'\[x^2\]', findRichText: true), findsOneWidget);
    final richText = find.text('加粗 网页', findRichText: true);
    expect(richText, findsOneWidget);
    final render = tester.widget<RichText>(richText);
    final link = render.text.getSpanForPosition(
      const TextPosition(offset: 4),
    ) as TextSpan;
    expect(link.recognizer, isNotNull);
    final box = tester.renderObject<RenderBox>(richText);
    await tester.tapAt(
      box.localToGlobal(Offset(box.size.width - 4, box.size.height / 2)),
    );
    expect(opened, 'https://example.com');
    expect(tester.takeException(), isNull);
  });

  testWidgets('switches model and effort with a draft on a narrow screen', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 600);
    tester.view.viewInsets = const FakeViewPadding(bottom: 225);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    FlutterSecureStorage.setMockInitialValues({});
    final chat = await ChatController.restore(_MemoryRepository());
    await chat.saveConfiguration(
      const ApiConfiguration(
        providers: [
          ProviderConfig(
            id: 'fixture',
            name: '测试服务商',
            address: 'https://example.com',
            key: 'mock-key',
            models: [
              ModelConfig(name: 'simple'),
              ModelConfig(
                name: 'thinking',
                protocol: ApiProtocol.responses,
                thinking: ThinkingStyle.openAi,
                efforts: [ReasoningEffort.low],
                images: true,
                webSearch: true,
              ),
            ],
          ),
        ],
      ),
    );
    await tester.pumpWidget(ChatApp(load: () async => chat));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '键盘打开时的草稿');
    await tester.tap(find.text('simple'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('simple · 测试服务商'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('thinking · 测试服务商').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('低').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(chat.selected.effort, ReasoningEffort.low);
    expect(chat.connection?.model.name, 'thinking');
    expect(find.text('键盘打开时的草稿'), findsOneWidget);
    final field = find.byType(TextField);
    final focus = tester.widget<TextField>(field).focusNode!;
    expect(focus.hasFocus, isFalse);
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.tap(field);
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isTrue);
    tester.testTextInput.hide();
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isTrue);
    tester.testTextInput.log.clear();
    await tester.tapAt(const Offset(25, 100));
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isFalse);
    expect(tester.testTextInput.isVisible, isFalse);
    expect(
      tester.testTextInput.log.map((call) => call.method),
      isNot(contains('TextInput.show')),
    );
    expect(find.text('键盘打开时的草稿'), findsOneWidget);
    await tester.tap(find.byTooltip('添加附件'));
    await tester.pumpAndSettle();
    expect(find.text('从相册选择 PNG、JPEG'), findsOneWidget);
    expect(find.text('TXT · MD · CSV'), findsOneWidget);
    await tester.tapAt(const Offset(15, 65));
    await tester.pumpAndSettle();
    final textInput = tester.getRect(find.byType(TextField));
    final model = tester.getRect(find.widgetWithText(FilledButton, 'thinking'));
    final compress = tester.getRect(find.widgetWithText(OutlinedButton, '压缩'));
    final search = tester.getRect(find.widgetWithText(OutlinedButton, '联网搜索'));
    expect(textInput.center.dy, lessThan(model.center.dy));
    expect(model.width, greaterThan(search.width));
    expect(search.width, greaterThan(compress.width));
    expect(model.height, compress.height);
    expect(compress.height, search.height);
    expect(model.right, lessThan(compress.left));
    expect(compress.right, lessThan(search.left));
    await tester.tap(find.text('联网搜索'));
    await tester.pumpAndSettle();
    expect(chat.selected.webSearch, isTrue);
    expect(find.text('联网已开启'), findsOneWidget);
    await tester.tap(find.text('联网已开启'));
    await tester.pumpAndSettle();
    expect(chat.selected.webSearch, isFalse);
    await tester.tap(find.text('压缩'));
    await tester.pumpAndSettle();
    expect(find.textContaining('至少需要 4 轮对话'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('renders markdown and keeps the selected background on its row', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 600);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    FlutterSecureStorage.setMockInitialValues({});
    final longLine = 'SELECT ${'value, ' * 80}last_column;';
    final now = DateTime(2026, 12, 11, 10, 11);
    final sessions = [
      for (var index = 0; index < 24; index++)
        ChatSession(
          id: '$index',
          title: '历史会话 $index',
          updatedAt: now.subtract(Duration(minutes: index)),
          messages: index == 0
              ? [
                  ChatMessage(
                    MessageRole.assistant,
                    '# 示例标题\n\n可见的 **加粗文字**\n\n- 第一项\n\n```sql\n$longLine\n```',
                    createdAt: now,
                    usage: const TokenUsage(17, 23),
                  ),
                ]
              : [],
        ),
    ];
    final repository = _MemoryRepository(
      saved: (sessions: sessions, selectedId: '0'),
    );
    await tester.pumpWidget(
      ChatApp(load: () => ChatController.restore(repository)),
    );
    await tester.pumpAndSettle();
    expect(find.text('示例标题', findRichText: true), findsOneWidget);
    expect(find.text('可见的 加粗文字', findRichText: true), findsOneWidget);
    expect(find.text('第一项', findRichText: true), findsOneWidget);
    expect(find.textContaining('10:11'), findsOneWidget);
    expect(find.textContaining('输入 17 · 输出 23 Token'), findsOneWidget);
    final code = find.textContaining('SELECT', findRichText: true);
    expect(code, findsOneWidget);
    final horizontal = find.ancestor(
      of: code,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is SingleChildScrollView &&
            widget.scrollDirection == Axis.horizontal,
      ),
    );
    expect(horizontal, findsOneWidget);

    await tester.tap(find.byTooltip('对话记录'));
    await tester.pumpAndSettle();
    final drawer = find.byType(Drawer);
    final scrollable = find.descendant(
      of: drawer,
      matching: find.byType(Scrollable),
    );
    final selectedRow = find.descendant(
      of: drawer,
      matching: find.byKey(const ValueKey('0')),
    );
    expect(
      tester.widget<Material>(selectedRow).color,
      isNot(Colors.transparent),
    );
    await tester.drag(scrollable, const Offset(0, -680));
    await tester.pumpAndSettle();
    expect(selectedRow.hitTestable(), findsNothing);
    expect(find.text('历史会话 12').hitTestable(), findsOneWidget);
    await tester.tap(find.text('历史会话 12'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, '历史会话 12'), findsOneWidget);
    await tester.tap(find.byTooltip('对话记录'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.descendant(of: drawer, matching: find.text('历史会话 12')),
      150,
      scrollable: scrollable,
    );
    final newSelected = find.descendant(
      of: drawer,
      matching: find.byKey(const ValueKey('12')),
    );
    expect(
      tester.widget<Material>(newSelected).color,
      isNot(Colors.transparent),
    );
    await tester.drag(scrollable, const Offset(0, -1000));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ListTile, '设置').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'narrow display supports settings, demo, prompt, and session switching',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 600);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      FlutterSecureStorage.setMockInitialValues({});
      await tester.pumpWidget(
        ChatApp(load: () => ChatController.restore(_MemoryRepository())),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('配置 API'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('服务商与模型'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('添加服务商'));
      await tester.pumpAndSettle();
      final save = find.text('保存设置');
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(find.text('请输入有效的 HTTP 或 HTTPS 地址'), findsOneWidget);
      await tester.ensureVisible(find.text('手动添加'));
      await tester.tap(find.text('手动添加'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect(find.text('请输入模型 ID'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();

      await tester.tap(find.text('使用本地演示'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('对话记录'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, '设置'));
      await tester.pumpAndSettle();
      expect(find.text('模型上下文上限的 80%'), findsOneWidget);
      expect(find.textContaining('上下文上限未知'), findsOneWidget);
      await tester.enterText(find.byType(TextFormField).first, '请简洁回答');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '你好，演示');
      await tester.pump();
      await tester.tap(find.byTooltip('发送消息'));
      await tester.pump();
      expect(find.byTooltip('停止生成'), findsOneWidget);
      for (var part = 0; part < 4; part++) {
        await tester.pump(const Duration(milliseconds: 450));
      }
      await tester.pumpAndSettle();
      final demoReply = find.byWidgetPredicate(
        (widget) => widget is MarkdownBody && widget.data.contains('已收到你的消息'),
      );
      expect(demoReply, findsOneWidget);
      expect(tester.getTopLeft(demoReply).dy, lessThan(250));
      expect(
        find.ancestor(of: demoReply, matching: find.byType(SelectionArea)),
        findsOneWidget,
      );

      await tester.tap(find.byTooltip('对话记录'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('新建会话'));
      await tester.pumpAndSettle();
      expect(find.text('开始一段对话'), findsOneWidget);
      await tester.tap(find.byTooltip('对话记录'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, '你好，演示'));
      await tester.pumpAndSettle();
      expect(demoReply, findsOneWidget);

      await tester.tap(find.byTooltip('对话记录'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, '设置'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('服务商与模型'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('添加服务商'));
      await tester.pumpAndSettle();
      final fields = find.byType(TextFormField);
      await tester.enterText(fields.at(0), 'https://api.example.com/v1');
      await tester.enterText(fields.at(1), 'mock-key');
      await tester.ensureVisible(find.text('手动添加'));
      await tester.tap(find.text('手动添加'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextFormField, '模型 ID'),
        'mock-model',
      );
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(find.textContaining('mock-model'), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('mock-model'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
