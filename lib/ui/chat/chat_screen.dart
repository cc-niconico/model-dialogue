import 'dart:async';
import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../data/chat_api.dart';
import '../../data/chat_models.dart';
import '../app_theme.dart';
import '../settings/settings_screen.dart';
import 'chat_controller.dart';
import 'chat_selection.dart';
import 'message_history.dart';
import 'reply_markdown.dart';

class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key, required this.chat});

  final ChatController chat;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _input = TextEditingController();
  final _inputFocus = FocusNode();
  final _drafts = <String, String>{};
  final _attachments = <String, List<ChatAttachment>>{};
  final _picking = <String>{};
  ChatController get _chat => widget.chat;

  @override
  void initState() {
    super.initState();
    if (Platform.isAndroid) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _recoverPhoto());
    }
  }

  Future<void> _recoverPhoto() async {
    final sessionId = _chat.selected.id;
    try {
      final recovered = await ImagePicker().retrieveLostData();
      if (!mounted || recovered.isEmpty) return;
      if (recovered.exception != null) throw recovered.exception!;
      if (recovered.files?.firstOrNull case final file?) {
        await _stageAttachment(file, sessionId, photo: true);
      }
    } on Exception {
      _showNotice('无法恢复刚才选择的图片，请重新选择。');
    }
  }

  void _settings() {
    FocusScope.of(context).unfocus();
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => SettingsScreen(chat: _chat)),
    );
  }

  void _switchSession(VoidCallback select) {
    FocusScope.of(context).unfocus();
    _drafts[_chat.selected.id] = _input.text;
    select();
    _input.text = _drafts[_chat.selected.id] ?? '';
  }

  Future<void> _viewSupplement(ChatSession session) async {
    final clear = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('会话补充提示词'),
        scrollable: true,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(session.title, style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 8),
            SelectableText(session.systemPrompt),
            const SizedBox(height: 12),
            const Text('清除后，下次请求只使用全局系统提示词。'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('清除补充提示词'),
          ),
        ],
      ),
    );
    if (clear != true || !mounted) return;
    try {
      await _chat.clearSystemPrompt(session.id);
    } catch (_) {
      _showNotice('会话补充提示词保存失败，请重试。');
    }
  }

  Future<void> _deleteSession(ChatSession session) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除会话'),
        content: Text('删除「${session.title}」及其本地消息？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final wasSelected = _chat.selected.id == session.id;
    if (wasSelected) _inputFocus.unfocus();
    _drafts.remove(session.id);
    final staged = _attachments.remove(session.id) ?? [];
    final deleting = _chat.deleteSession(session.id);
    if (wasSelected) _input.text = _drafts[_chat.selected.id] ?? '';
    for (final item in staged) {
      unawaited(_chat.discardAttachment(item));
    }
    await deleting;
  }

  void _send() {
    if (!_chat.canChat) {
      _settings();
      return;
    }
    final id = _chat.selected.id;
    final issue = _chat.send(_input.text, _attachments[id] ?? []);
    if (issue != null) {
      _showNotice(issue);
      return;
    }
    setState(() => _attachments.remove(id));
    // Only clear the draft once the controller has accepted the message.
    _input.clear();
  }

  void _retry() {
    if (!_chat.canChat) {
      _settings();
      return;
    }
    final issue = _chat.retry();
    if (issue != null) _showNotice(issue);
  }

  void _showNotice(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _chooseModel() async {
    if (_chat.connection == null) {
      _settings();
      return;
    }
    _inputFocus.unfocus();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => _ModelAndEffortPanel(chat: _chat),
    );
  }

  Future<void> _attachmentMenu() async {
    final connection = _chat.connection;
    final formats = AttachmentKind.values
        .where((kind) => !kind.isImage && connection?.accepts(kind) == true)
        .map((kind) => kind.label)
        .join(' · ');
    final canPickPhoto = connection?.accepts(AttachmentKind.jpeg) == true;
    final choice = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('添加附件', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: _AttachmentChoice(
                      icon: Icons.image_outlined,
                      label: '图片',
                      details: canPickPhoto
                          ? '从相册选择 PNG、JPEG'
                          : connection?.attachmentIssue(AttachmentKind.jpeg) ??
                                '请先配置模型',
                      onTap: canPickPhoto
                          ? () => Navigator.pop(context, true)
                          : null,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _AttachmentChoice(
                      icon: Icons.description_outlined,
                      label: '文件',
                      details: formats.isEmpty ? '请先配置模型' : formats,
                      onTap: formats.isNotEmpty
                          ? () => Navigator.pop(context, false)
                          : null,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (mounted && choice != null) await _pickAttachment(photo: choice);
  }

  Future<void> _pickAttachment({required bool photo}) async {
    final sessionId = _chat.selected.id;
    if ((_attachments[sessionId]?.length ?? 0) >= ChatAttachment.maxCount) {
      _showNotice('每条消息最多添加 3 个附件。');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() => _picking.add(sessionId));
    try {
      final file = photo
          ? await ImagePicker().pickImage(
              source: ImageSource.gallery,
              requestFullMetadata: false,
            )
          : await openFile();
      if (!mounted || file == null) return;
      await _stageAttachment(file, sessionId, photo: photo);
    } catch (error) {
      _showNotice(
        error is ChatApiException ? error.message : '无法打开或读取附件，请重新选择。',
      );
    } finally {
      if (mounted) setState(() => _picking.remove(sessionId));
    }
  }

  Future<void> _stageAttachment(
    XFile file,
    String sessionId, {
    required bool photo,
  }) async {
    if (!_chat.hasSession(sessionId)) return;
    final connection = _chat.connectionFor(sessionId);
    var kind = photo ? null : AttachmentKind.forName(file.name);
    if (!photo) {
      if (kind == null) {
        throw ChatApiException('不支持「${file.name}」的文件格式。请查看附件菜单中的可用格式。');
      }
      if (kind.isImage) {
        throw const ChatApiException('请从「图片」入口选择 PNG 或 JPEG。');
      }
      final issue = connection?.attachmentIssue(kind);
      if (issue != null) throw ChatApiException(issue);
    }
    if (await file.length() > ChatAttachment.maxSize) {
      throw const ChatApiException('单个附件最多 10 MB。');
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in file.openRead()) {
      if (bytes.length + chunk.length > ChatAttachment.maxSize) {
        throw const ChatApiException('单个附件最多 10 MB。');
      }
      bytes.add(chunk);
    }
    if (!mounted || !_chat.hasSession(sessionId)) return;
    final data = bytes.takeBytes();
    if (photo) {
      kind = [
        AttachmentKind.png,
        AttachmentKind.jpeg,
      ].where((kind) => kind.matches(data)).firstOrNull;
    }
    if (kind == null) throw const ChatApiException('请选择 PNG 或 JPEG 图片。');
    final updated = _chat.connectionFor(sessionId);
    if (updated == null) throw const ChatApiException('请先配置模型。');
    final issue = updated.attachmentIssue(kind);
    if (issue != null) throw ChatApiException(issue);
    if ((_attachments[sessionId]?.length ?? 0) >= ChatAttachment.maxCount) {
      throw const ChatApiException('每条消息最多添加 3 个附件。');
    }
    final attachment = await _chat.addAttachment(file.name, kind, data);
    if (!mounted || !_chat.hasSession(sessionId)) {
      unawaited(_chat.discardAttachment(attachment));
      return;
    }
    setState(
      () => _attachments.putIfAbsent(sessionId, () => []).add(attachment),
    );
  }

  void _removeAttachment(ChatAttachment item) {
    setState(() => _attachments[_chat.selected.id]?.remove(item));
    unawaited(_chat.discardAttachment(item));
  }

  Future<void> _preview(ChatAttachment item) async {
    try {
      final document = item.kind.isText || item.kind.isOffice;
      final excerpt = document ? await _chat.previewTextAttachment(item) : null;
      final bytes = document ? null : await _chat.previewAttachment(item);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(item.name),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!item.kind.isImage)
                Text(
                  '${item.kind.label} · ${(item.size / 1024).toStringAsFixed(1)} KB'
                  '${item.kind == AttachmentKind.pdf ? ' · 首页' : ''}',
                ),
              if (document)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: SelectableText(excerpt ?? '没有可预览的正文。'),
                )
              else if (bytes == null)
                const Text('无法预览此文件。')
              else
                InteractiveViewer(
                  child: Image.memory(
                    bytes,
                    errorBuilder: (_, _, _) => const Text('无法预览此文件。'),
                  ),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('关闭'),
            ),
          ],
        ),
      );
    } catch (_) {
      _showNotice('无法预览此附件。');
    }
  }

  Future<void> _openLink(String link) async {
    final uri = ChatApi.sourceUri(link);
    try {
      if (uri != null &&
          await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        return;
      }
    } catch (_) {
      // A browser may be unavailable on the device.
    }
    _showNotice('无法打开此链接。');
  }

  void _compress() {
    if (_chat.compressionIssue case final reason?) {
      _showNotice(reason);
    } else {
      _chat.compress();
    }
  }

  @override
  void dispose() {
    for (final items in _attachments.values) {
      for (final item in items) {
        unawaited(_chat.discardAttachment(item));
      }
    }
    _input.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _chat,
    builder: (context, _) {
      final session = _chat.selected;
      final connection = _chat.connection;
      final attachments = _attachments[session.id] ?? [];
      return Scaffold(
        appBar: AppBar(
          centerTitle: true,
          leading: Builder(
            builder: (context) => IconButton(
              tooltip: '对话记录',
              icon: const Icon(Icons.history_rounded),
              onPressed: () {
                FocusScope.of(context).unfocus();
                Scaffold.of(context).openDrawer();
              },
            ),
          ),
          title: Text(
            session.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
        drawer: _SessionDrawer(
          chat: _chat,
          onSelect: (id) => _switchSession(() => _chat.select(id)),
          onNew: () => _switchSession(_chat.newSession),
          onSettings: _settings,
          onSupplement: _viewSupplement,
          onDelete: _deleteSession,
        ),
        body: SafeArea(
          top: false,
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: Column(
                children: [
                  if (_chat.compressionNotice case final notice?)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                      child: _ReplyNotice(
                        text: notice,
                        actionText: '关闭',
                        onAction: _chat.dismissCompressionNotice,
                      ),
                    ),
                  if (_chat.storageFailed)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                      child: _ReplyNotice(
                        text: '本地历史保存失败。',
                        actionText: '重新保存',
                        onAction: _chat.retrySave,
                      ),
                    ),
                  Expanded(
                    child: session.messages.isEmpty
                        ? _EmptyChat(
                            chatReady: _chat.canChat,
                            onSettings: _settings,
                            onDemo: _chat.startDemo,
                          )
                        : _messages(session),
                  ),
                  _Composer(
                    input: _input,
                    inputFocus: _inputFocus,
                    modelLabel:
                        connection?.model.label ??
                        (_chat.isDemo ? '本地演示' : '选择模型'),
                    effortLabel: session.effort?.label ?? '默认',
                    searchEnabled: session.webSearch,
                    supportsSearch: connection?.canSearch == true,
                    generating: _chat.isGenerating,
                    picking: _picking.contains(session.id),
                    attachments: attachments,
                    onAdd: _attachmentMenu,
                    onModel: _chooseModel,
                    onSearch: () => _chat.setSearch(!session.webSearch),
                    onCompress: _compress,
                    thumbnail: _chat.previewAttachment,
                    onRemove: _removeAttachment,
                    onPreview: _preview,
                    onSend: _send,
                    onStop: _chat.stop,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );

  Widget _messages(ChatSession session) {
    final latest = session.messages.last;
    final live = _chat.liveReply;
    final count = session.messages.length;
    final footer = _chat.isCompressing
        ? const Padding(
            padding: EdgeInsets.only(bottom: 14),
            child: Text('正在压缩上下文…', style: TextStyle(color: mutedColor)),
          )
        : live == null && _chat.canRetry
        ? _ReplyNotice(
            text:
                latest.searchError ??
                switch (latest.status) {
                  ReplyStatus.failed => latest.error ?? '生成失败。',
                  ReplyStatus.stopped => '已停止生成。',
                  ReplyStatus.complete => '这条消息还没有回复。',
                },
            actionText: '重试',
            onAction: _retry,
          )
        : null;
    final showLive = live != null && !_chat.isCompressing;
    return MessageHistory(
      key: ValueKey(session.id),
      itemCount: count + (showLive || footer != null ? 1 : 0),
      itemBuilder: (context, index) {
        if (index == count && !showLive) return footer!;
        final generating = index == count;
        final message = generating ? live! : session.messages[index];
        return _MessageTile(
          key: ValueKey((index, message.createdAt)),
          message: message,
          generating: generating,
          progress: _chat.replyProgress,
          onLink: _openLink,
          onPreview: _preview,
        );
      },
    );
  }
}

class _ModelAndEffortPanel extends StatelessWidget {
  const _ModelAndEffortPanel({required this.chat});
  final ChatController chat;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: chat,
    builder: (context, _) {
      final model = chat.connection?.model;
      final efforts = model?.supportedEfforts ?? const [];
      return SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '模型与思考强度',
                style: Theme.of(context).textTheme.titleLarge
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<ModelSelection>(
                key: ValueKey(chat.connection?.selection),
                initialValue: chat.connection?.selection,
                decoration: const InputDecoration(
                  filled: true,
                  fillColor: panelColor,
                  border: InputBorder.none,
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.all(Radius.circular(14)),
                    borderSide: BorderSide.none,
                  ),
                ),
                isExpanded: true,
                items: [
                  for (final item in chat.configuration.models)
                    DropdownMenuItem(
                      value: item.selection,
                      child: Text(
                        '${item.model.label} · ${item.provider.name}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: chat.isGenerating
                    ? null
                    : (selection) {
                        if (selection != null) chat.chooseModel(selection);
                      },
              ),
              const SizedBox(height: 20),
              Text('思考强度', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 4),
              Wrap(
                spacing: 8,
                children: [
                  for (final effort in [null, ...efforts])
                    ChoiceChip(
                      label: Text(effort?.label ?? '默认'),
                      selected:
                          (efforts.contains(chat.selected.effort)
                              ? chat.selected.effort
                              : null) ==
                          effort,
                      selectedColor: tintColor,
                      showCheckmark: true,
                      shape: const StadiumBorder(),
                      onSelected: chat.isGenerating || efforts.isEmpty
                          ? null
                          : (selected) {
                              if (selected) chat.setEffort(effort);
                            },
                    ),
                ],
              ),
              if (efforts.isEmpty)
                Text(
                  model?.thinkingConfirmed == false ? '该模型没有可选档位' : '思考档位未确认',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              const SizedBox(height: 24),
              FilledButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('完成'),
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _EmptyChat extends StatelessWidget {
  const _EmptyChat({
    required this.chatReady,
    required this.onSettings,
    required this.onDemo,
  });

  final bool chatReady;
  final VoidCallback onSettings;
  final VoidCallback onDemo;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final theme = Theme.of(context);
      return SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: (constraints.maxHeight - 40)
                .clamp(0, double.infinity)
                .toDouble(),
          ),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 82,
                  height: 82,
                  decoration: BoxDecoration(
                    color: tintColor,
                    borderRadius: BorderRadius.circular(28),
                    border: Border.all(color: const Color(0xFFDAD0FF)),
                  ),
                  child: const Icon(
                    Icons.auto_awesome_rounded,
                    color: accentColor,
                    size: 38,
                  ),
                ),
                const SizedBox(height: 22),
                Text(
                  '开始一段对话',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  chatReady ? '发一条消息开始聊天。' : '连接你的模型 API，或先体验本地演示。',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: mutedColor,
                    height: 1.5,
                  ),
                ),
                if (!chatReady) ...[
                  const SizedBox(height: 24),
                  FilledButton.icon(
                    onPressed: onSettings,
                    icon: const Icon(Icons.link_rounded, size: 20),
                    label: const Text('配置 API'),
                  ),
                  const SizedBox(height: 4),
                  TextButton(onPressed: onDemo, child: const Text('使用本地演示')),
                ],
              ],
            ),
          ),
        ),
      );
    },
  );
}

class _MessageTile extends StatelessWidget {
  const _MessageTile({
    super.key,
    required this.message,
    required this.onLink,
    required this.onPreview,
    this.generating = false,
    this.progress,
  });

  final ChatMessage message;
  final ValueChanged<String> onLink;
  final ValueChanged<ChatAttachment> onPreview;
  final bool generating;
  final String? progress;

  @override
  Widget build(BuildContext context) {
    final user = message.role == MessageRole.user;
    final theme = Theme.of(context);
    final localizations = MaterialLocalizations.of(context);
    final time = message.createdAt?.toLocal();
    final usage = message.usage;
    final sources = {for (final source in message.sources) source.url: source}
        .values
        .toList();
    final details = [
      if (time != null)
        '${localizations.formatShortDate(time)} ${localizations.formatTimeOfDay(TimeOfDay.fromDateTime(time), alwaysUse24HourFormat: true)}',
      if (usage != null) '输入 ${usage.input} · 输出 ${usage.output} Token',
      if (message.searched) '已联网搜索',
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Align(
        alignment: user ? Alignment.centerRight : Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: user ? 560 : 700),
          child: Column(
            crossAxisAlignment: user
                ? CrossAxisAlignment.end
                : CrossAxisAlignment.start,
            children: [
              if (message.reasoning case final reasoning?)
                _ReasoningPanel(reasoning: reasoning),
              if (message.text.isNotEmpty || message.attachments.isNotEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 15,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: user ? tintColor : panelColor,
                    borderRadius: BorderRadius.circular(19),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (message.text.isNotEmpty)
                        if (user)
                          ChatSelection(
                            child: Text(
                              message.text,
                              style: theme.textTheme.bodyLarge?.copyWith(
                                height: 1.55,
                              ),
                            ),
                          )
                        else
                          ReplyMarkdown(text: message.text, onLink: onLink),
                      if (message.attachments.isNotEmpty)
                        Wrap(
                          spacing: 6,
                          children: [
                            for (final item in message.attachments)
                              _AttachmentChip(item: item, onPreview: onPreview),
                          ],
                        ),
                    ],
                  ),
                ),
              if (details.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 5, left: 3, right: 3),
                  child: Text(
                    details.join('  ·  '),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: mutedColor,
                    ),
                  ),
                ),
              if (sources.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Wrap(
                    spacing: 6,
                    children: [
                      for (final source in sources.take(2))
                        ActionChip(
                          avatar: const Icon(Icons.open_in_new, size: 15),
                          label: Text(
                            source.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          tooltip: source.url,
                          onPressed: () => onLink(source.url),
                        ),
                      if (sources.length > 2)
                        ActionChip(
                          label: Text('查看全部 ${sources.length} 条'),
                          onPressed: () => _showAllSources(context, sources),
                        ),
                    ],
                  ),
                ),
              if (generating)
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 8, 0, 0),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox.square(
                        dimension: 12,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          progress ?? '正在生成…',
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: mutedColor,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _showAllSources(BuildContext context, List<ReplySource> sources) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => SafeArea(
        top: false,
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * .62,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text(
                  '全部来源 · ${sources.length} 条',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              Expanded(
                child: ListView.builder(
                  itemCount: sources.length,
                  itemBuilder: (context, index) {
                    final source = sources[index];
                    return ListTile(
                      leading: Text('${index + 1}'),
                      title: Text(source.title),
                      subtitle: Text(
                        source.url,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: const Icon(Icons.open_in_new, size: 18),
                      onTap: () => onLink(source.url),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ReasoningPanel extends StatefulWidget {
  const _ReasoningPanel({required this.reasoning});

  final ReplyReasoning reasoning;

  @override
  State<_ReasoningPanel> createState() => _ReasoningPanelState();
}

class _ReasoningPanelState extends State<_ReasoningPanel> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final reasoning = widget.reasoning;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextButton.icon(
            onPressed: () => setState(() => _expanded = !_expanded),
            icon: Icon(_expanded ? Icons.expand_less : Icons.expand_more),
            label: Text(switch (reasoning.kind) {
              ReasoningKind.process => '思考过程',
              ReasoningKind.summary => '思考摘要',
            }),
          ),
          if (_expanded)
            Container(
              padding: const EdgeInsets.fromLTRB(13, 10, 13, 12),
              decoration: BoxDecoration(
                border: Border(
                  left: BorderSide(
                    color: Theme.of(context).colorScheme.outlineVariant,
                    width: 2,
                  ),
                ),
              ),
              child: ChatSelection(
                child: Text(
                  reasoning.text,
                  style: Theme.of(context).textTheme.bodyMedium
                      ?.copyWith(height: 1.52),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ReplyNotice extends StatelessWidget {
  const _ReplyNotice({
    required this.text,
    required this.actionText,
    required this.onAction,
  });

  final String text;
  final String actionText;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(bottom: 10),
    padding: const EdgeInsets.only(left: 12, right: 3),
    decoration: BoxDecoration(
      color: Colors.white,
      border: Border.all(color: lineColor),
      borderRadius: BorderRadius.circular(14),
    ),
    child: Row(
      children: [
        const Icon(Icons.info_outline, size: 18, color: mutedColor),
        const SizedBox(width: 8),
        Expanded(
          child: Text(text, style: const TextStyle(color: mutedColor)),
        ),
        TextButton(onPressed: onAction, child: Text(actionText)),
      ],
    ),
  );
}

class _Composer extends StatelessWidget {
  const _Composer({
    required this.input,
    required this.inputFocus,
    required this.modelLabel,
    required this.effortLabel,
    required this.searchEnabled,
    required this.supportsSearch,
    required this.generating,
    required this.picking,
    required this.attachments,
    required this.onAdd,
    required this.onModel,
    required this.onSearch,
    required this.onCompress,
    required this.thumbnail,
    required this.onRemove,
    required this.onPreview,
    required this.onSend,
    required this.onStop,
  });

  final TextEditingController input;
  final FocusNode inputFocus;
  final String modelLabel;
  final String effortLabel;
  final bool searchEnabled;
  final bool supportsSearch;
  final bool generating;
  final bool picking;
  final List<ChatAttachment> attachments;
  final VoidCallback onAdd;
  final VoidCallback onModel;
  final VoidCallback onSearch;
  final VoidCallback onCompress;
  final Future<Uint8List?> Function(ChatAttachment) thumbnail;
  final ValueChanged<ChatAttachment> onRemove;
  final ValueChanged<ChatAttachment> onPreview;
  final VoidCallback onSend;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final toolStyle = OutlinedButton.styleFrom(
      minimumSize: const Size(0, 44),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      foregroundColor: inkColor,
      backgroundColor: canvasColor,
      shape: const StadiumBorder(),
    );
    return Container(
      margin: const EdgeInsets.fromLTRB(10, 4, 10, 8),
      padding: const EdgeInsets.fromLTRB(9, 8, 9, 6),
      decoration: BoxDecoration(
        color: panelColor,
        borderRadius: BorderRadius.circular(23),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (attachments.isNotEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final item in attachments)
                      Padding(
                        padding: const EdgeInsets.only(right: 6, bottom: 4),
                        child: _AttachmentChip(
                          key: ValueKey(item.id),
                          item: item,
                          thumbnail: thumbnail,
                          onPreview: onPreview,
                          onRemove: onRemove,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          DecoratedBox(
            decoration: BoxDecoration(
              color: canvasColor,
              borderRadius: BorderRadius.circular(26),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  IconButton.outlined(
                    tooltip: '添加附件',
                    onPressed: generating || picking ? null : onAdd,
                    icon: const Icon(Icons.add_rounded),
                    style: IconButton.styleFrom(
                      side: const BorderSide(color: lineColor),
                    ),
                  ),
                  Expanded(
                    child: Semantics(
                      label: '消息输入框',
                      child: TextField(
                        controller: input,
                        focusNode: inputFocus,
                        onTapOutside: (_) => inputFocus.unfocus(),
                        minLines: 1,
                        maxLines: 4,
                        keyboardType: TextInputType.multiline,
                        textCapitalization: TextCapitalization.sentences,
                        decoration: const InputDecoration(
                          hintText: '输入消息',
                          contentPadding: EdgeInsets.fromLTRB(9, 12, 8, 12),
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          filled: false,
                        ),
                      ),
                    ),
                  ),
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: input,
                    builder: (context, value, _) => IconButton.filled(
                      tooltip: generating ? '停止生成' : '发送消息',
                      onPressed: generating
                          ? onStop
                          : picking ||
                                (value.text.trim().isEmpty &&
                                    attachments.isEmpty)
                          ? null
                          : onSend,
                      icon: Icon(
                        generating ? Icons.stop_rounded : Icons.send_rounded,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 5),
          Row(
            children: [
              Expanded(
                flex: 8,
                child: Tooltip(
                  message: '$modelLabel · $effortLabel',
                  child: FilledButton.tonal(
                    onPressed: generating ? null : onModel,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 44),
                      padding: const EdgeInsets.symmetric(horizontal: 9),
                      backgroundColor: tintColor,
                      foregroundColor: inkColor,
                      shape: const StadiumBorder(),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Flexible(
                          flex: 3,
                          child: Text(
                            modelLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 3),
                        Flexible(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text('· $effortLabel'),
                          ),
                        ),
                        const SizedBox(width: 3),
                        const Icon(Icons.expand_more, size: 16),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 5),
              Expanded(
                flex: 3,
                child: Tooltip(
                  message: '压缩上下文',
                  child: OutlinedButton(
                    onPressed: generating ? null : onCompress,
                    style: toolStyle,
                    child: const FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text('压缩'),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 5),
              Expanded(
                flex: 5,
                child: Semantics(
                  toggled: searchEnabled,
                  child: Tooltip(
                    message: supportsSearch
                        ? (searchEnabled ? '关闭联网搜索' : '开启联网搜索')
                        : '当前服务商、接口或模型的联网能力未启用',
                    child: OutlinedButton(
                      onPressed: generating || !supportsSearch
                          ? null
                          : onSearch,
                      style: searchEnabled
                          ? toolStyle.copyWith(
                              backgroundColor: const WidgetStatePropertyAll(
                                tintColor,
                              ),
                              foregroundColor: const WidgetStatePropertyAll(
                                accentColor,
                              ),
                            )
                          : toolStyle,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.language_rounded, size: 17),
                            const SizedBox(width: 4),
                            Text(searchEnabled ? '联网已开启' : '联网搜索'),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _AttachmentChoice extends StatelessWidget {
  const _AttachmentChoice({
    required this.icon,
    required this.label,
    required this.details,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final String details;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: panelColor,
    borderRadius: BorderRadius.circular(16),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 122),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                color: onTap == null ? mutedColor : accentColor,
                size: 27,
              ),
              const SizedBox(height: 5),
              Text(label, style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 4),
              Text(
                details,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: mutedColor),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _AttachmentChip extends StatelessWidget {
  const _AttachmentChip({
    super.key,
    required this.item,
    required this.onPreview,
    this.onRemove,
    this.thumbnail,
  });

  final ChatAttachment item;
  final ValueChanged<ChatAttachment> onPreview;
  final ValueChanged<ChatAttachment>? onRemove;
  final Future<Uint8List?> Function(ChatAttachment)? thumbnail;

  @override
  Widget build(BuildContext context) => InputChip(
    avatar: item.kind.isImage && thumbnail != null
        ? _AttachmentThumbnail(item: item, load: thumbnail!)
        : Icon(
            item.kind.isImage
                ? Icons.image_outlined
                : item.kind == AttachmentKind.pdf
                ? Icons.picture_as_pdf_outlined
                : Icons.description_outlined,
            size: 17,
          ),
    label: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 155),
      child: Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis),
    ),
    tooltip: '预览 ${item.name}',
    onPressed: () => onPreview(item),
    deleteButtonTooltipMessage: '移除 ${item.name}',
    onDeleted: onRemove == null ? null : () => onRemove!(item),
  );
}

class _AttachmentThumbnail extends StatefulWidget {
  const _AttachmentThumbnail({required this.item, required this.load});
  final ChatAttachment item;
  final Future<Uint8List?> Function(ChatAttachment) load;

  @override
  State<_AttachmentThumbnail> createState() => _AttachmentThumbnailState();
}

class _AttachmentThumbnailState extends State<_AttachmentThumbnail> {
  late final _bytes = widget.load(widget.item);

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List?>(
    future: _bytes,
    builder: (context, snapshot) => snapshot.data == null
        ? const Icon(Icons.image_outlined, size: 17)
        : ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: Image.memory(
              snapshot.data!,
              fit: BoxFit.cover,
              cacheWidth: 96,
              errorBuilder: (_, _, _) =>
                  const Icon(Icons.image_outlined, size: 17),
            ),
          ),
  );
}

class _SessionDrawer extends StatelessWidget {
  const _SessionDrawer({
    required this.chat,
    required this.onSelect,
    required this.onNew,
    required this.onSettings,
    required this.onSupplement,
    required this.onDelete,
  });

  final ChatController chat;
  final ValueChanged<String> onSelect;
  final VoidCallback onNew;
  final VoidCallback onSettings;
  final ValueChanged<ChatSession> onSupplement;
  final ValueChanged<ChatSession> onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sessions = chat.sessions;
    return Drawer(
      width: (MediaQuery.sizeOf(context).width * .8).clamp(0.0, 340.0),
      backgroundColor: canvasColor,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 0, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '对话记录',
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: '关闭对话记录',
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
              FilledButton.icon(
                onPressed: () {
                  Navigator.pop(context);
                  onNew();
                },
                icon: const Icon(Icons.add_rounded),
                label: const Text('新建会话'),
                style: FilledButton.styleFrom(alignment: Alignment.centerLeft),
              ),
              const SizedBox(height: 18),
              Expanded(
                child: ListView.separated(
                  itemCount: sessions.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 4),
                  itemBuilder: (context, index) {
                    final session = sessions[index];
                    final date = MaterialLocalizations.of(context)
                        .formatShortDate(session.updatedAt.toLocal());
                    final selected = session.id == chat.selected.id;
                    return Material(
                      key: ValueKey(session.id),
                      color: selected ? tintColor : Colors.transparent,
                      clipBehavior: Clip.antiAlias,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: ListTile(
                        selected: selected,
                        trailing: PopupMenuButton<String>(
                          tooltip: '会话选项',
                          onSelected: (value) {
                            if (value == 'prompt') {
                              onSupplement(session);
                            } else {
                              onDelete(session);
                            }
                          },
                          itemBuilder: (_) => [
                            if (session.systemPrompt.isNotEmpty)
                              const PopupMenuItem(
                                value: 'prompt',
                                child: Text('查看补充提示词'),
                              ),
                            const PopupMenuItem(
                              value: 'delete',
                              child: Text('删除会话'),
                            ),
                          ],
                        ),
                        title: Text(
                          session.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          chat.isSessionGenerating(session.id) ? '正在生成…' : date,
                        ),
                        onTap: () {
                          Navigator.pop(context);
                          onSelect(session.id);
                        },
                      ),
                    );
                  },
                ),
              ),
              const Divider(color: lineColor),
              ListTile(
                leading: const Icon(Icons.settings_outlined),
                title: const Text('设置'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () {
                  Navigator.pop(context);
                  onSettings();
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}
