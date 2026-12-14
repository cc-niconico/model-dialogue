import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../data/chat_api.dart';
import '../../data/chat_models.dart';
import '../../data/chat_repository.dart';
import '../../data/office_document.dart';

class ChatController extends ChangeNotifier {
  ChatController._(
    this._repository,
    this._sessions,
    this._selectedId,
    this._configuration,
    this._conversationSettings,
  );

  static const _recentRounds = 3;
  final ChatRepository _repository;
  final _api = ChatApi();
  final List<ChatSession> _sessions;
  final _responses = <String, _Response>{};
  final _titleRequests = <String, ChatRequest>{};
  final _compressionNotices = <String, String>{};
  String _selectedId;
  ApiConfiguration _configuration;
  ConversationSettings _conversationSettings;
  bool _demo = false;
  bool _disposed = false;
  bool storageFailed = false;

  ApiConfiguration get configuration => _configuration;
  ConversationSettings get conversationSettings => _conversationSettings;
  ModelConnection? get connection => connectionFor(selected.id);
  ModelConnection? connectionFor(String sessionId) =>
      _configuration.resolve(
        _sessions.firstWhere((session) => session.id == sessionId).model,
      ) ??
      _configuration.defaultConnection;
  bool get isDemo => _demo;
  bool get canChat => connection != null || _demo;
  ChatSession get selected =>
      _sessions.firstWhere((item) => item.id == _selectedId);
  bool get isGenerating => _responses.containsKey(_selectedId);
  bool get isCompressing => _responses[_selectedId]?.compressing ?? false;
  String? get replyProgress => _responses[_selectedId]?.progress;
  int? get compressionThreshold =>
      _conversationSettings.thresholdFor(connection?.model);
  String? get compressionNotice => _compressionNotices[_selectedId];
  bool get canCompress => compressionIssue == null;
  String? get compressionIssue {
    if (isGenerating) return '请等待当前回复或停止生成。';
    if (connection == null) return '请先配置可用的模型。';
    if (_compressionEnd(selected) > _covered(selected)) return null;
    return selected.summary == null
        ? '至少需要 4 轮对话。压缩会保留最近 3 轮原文。'
        : '最近 3 轮以外没有可加入摘要的新内容。';
  }

  ChatMessage? get liveReply {
    final response = _responses[_selectedId];
    return response == null || response.manual
        ? null
        : response.message(ReplyStatus.complete);
  }

  bool get canRetry {
    final messages = selected.messages;
    return !isGenerating &&
        messages.isNotEmpty &&
        (messages.last.role == MessageRole.user ||
            messages.last.status != ReplyStatus.complete ||
            messages.last.searchError != null);
  }

  List<ChatSession> get sessions =>
      List.of(_sessions)
        ..sort((first, second) => second.updatedAt.compareTo(first.updatedAt));

  bool isSessionGenerating(String id) => _responses.containsKey(id);
  bool hasSession(String id) => _sessions.any((session) => session.id == id);

  static Future<ChatController> restore(ChatRepository repository) async {
    final configuration = await repository.loadConfiguration();
    final chats = await repository.loadChats();
    final sessions = chats.sessions;
    final settings = await repository.loadConversationSettings(
      configuration,
      sessions,
    );
    if (sessions.isEmpty) {
      final now = DateTime.now();
      sessions.add(
        ChatSession(id: '${now.microsecondsSinceEpoch}', updatedAt: now),
      );
    }
    for (final session in sessions) {
      session.model ??= configuration.defaultConnection?.selection;
    }
    final selectedId = sessions.any((item) => item.id == chats.selectedId)
        ? chats.selectedId!
        : sessions.first.id;
    return ChatController._(
      repository,
      sessions,
      selectedId,
      configuration,
      settings,
    );
  }

  void startDemo() {
    if (connection != null) return;
    _demo = true;
    notifyListeners();
  }

  Future<void> saveConfiguration(ApiConfiguration configuration) async {
    await _repository.saveConfiguration(configuration);
    if (_disposed) return;
    _configuration = configuration;
    _demo = false;
    for (final session in _sessions) {
      final entry = configuration.resolve(session.model);
      if (entry == null) {
        session.model = configuration.defaultConnection?.selection;
        session.effort = null;
        session.webSearch = false;
      } else {
        if (!entry.model.supportedEfforts.contains(session.effort)) {
          session.effort = null;
        }
        if (!entry.canSearch) session.webSearch = false;
      }
    }
    _changed();
  }

  void newSession() {
    final now = DateTime.now();
    var id = now.microsecondsSinceEpoch;
    while (_sessions.any((session) => session.id == '$id')) {
      id++;
    }
    _sessions.add(
      ChatSession(
        id: '$id',
        updatedAt: now,
        model: configuration.defaultConnection?.selection,
      ),
    );
    select('$id');
  }

  void select(String id) {
    _selectedId = id;
    _changed();
  }

  Future<void> deleteSession(String id) async {
    final index = _sessions.indexWhere((session) => session.id == id);
    if (index < 0) return;
    _titleRequests.remove(id)?.close();
    _responses.remove(id)?.request?.close();
    _compressionNotices.remove(id);
    final removed = _sessions.removeAt(index);
    if (id == _selectedId) {
      if (_sessions.isEmpty) {
        newSession();
      } else {
        select(sessions.first.id);
      }
    } else {
      _changed();
    }
    await retrySave();
    if (storageFailed) return;
    final retained = _sessions
        .expand((session) => session.messages)
        .expand((message) => message.attachments)
        .map((item) => item.id)
        .toSet();
    for (final item in removed.messages.expand(
      (message) => message.attachments,
    )) {
      if (retained.add(item.id)) await discardAttachment(item);
    }
  }

  Future<void> clearSystemPrompt(String id) async {
    final session = _sessions.where((session) => session.id == id).firstOrNull;
    if (session == null || session.systemPrompt.isEmpty) return;
    await _saveSystemPrompt(session, '');
  }

  Future<void> setSystemPrompt(String prompt) =>
      _saveSystemPrompt(selected, prompt);

  Future<void> _saveSystemPrompt(ChatSession session, String prompt) async {
    session.systemPrompt = prompt.trim();
    session.updatedAt = DateTime.now();
    notifyListeners();
    await retrySave();
    if (storageFailed) throw StateError('会话补充提示词保存失败');
  }

  void chooseModel(ModelSelection selection) {
    if (isGenerating ||
        configuration.resolve(selection) == null ||
        connection?.selection == selection) {
      return;
    }
    selected
      ..model = selection
      ..effort = null
      ..webSearch = false;
    _changed();
  }

  void setEffort(ReasoningEffort? effort) {
    if (isGenerating ||
        (effort != null &&
            connection?.model.supportedEfforts.contains(effort) != true)) {
      return;
    }
    selected.effort = effort;
    _changed();
  }

  void setSearch(bool enabled) {
    if (isGenerating || connection?.canSearch != true) return;
    selected.webSearch = enabled;
    _changed();
  }

  Future<void> saveConversationSettings(ConversationSettings settings) async {
    await _repository.saveConversationSettings(settings);
    if (_disposed) return;
    _conversationSettings = settings;
    notifyListeners();
  }

  Future<ChatAttachment> addAttachment(
    String name,
    AttachmentKind kind,
    Uint8List bytes,
  ) async {
    if (bytes.length > ChatAttachment.maxSize) {
      throw const ChatApiException('单个附件最多 10 MB。');
    }
    if (!kind.matches(bytes)) {
      if (kind.isText) {
        throw ChatApiException('「$name」无法按 UTF-8 读取，请转换编码后重新选择。');
      }
      throw ChatApiException('「$name」的内容与文件格式不符。');
    }
    if (kind.isOffice) {
      try {
        await compute((bytes) {
          OfficeDocument.read(bytes, kind);
        }, bytes);
      } catch (_) {
        throw ChatApiException('「$name」不是可读取的 ${kind.label} 文件，请检查格式或打开密码。');
      }
    }
    return _repository.saveAttachment(name, kind, bytes);
  }

  Future<Uint8List?> previewAttachment(ChatAttachment item) {
    if (item.kind.isImage) return _repository.readAttachment(item);
    return const MethodChannel(
      'com.modeldialogue.chat_app/attachments',
    ).invokeMethod<Uint8List>('previewPdf', _repository.attachmentPath(item));
  }

  Future<String?> previewTextAttachment(ChatAttachment item) async {
    final bytes = await _repository.readAttachment(item);
    final kind = item.kind;
    return compute((bytes) {
      final content = kind.isOffice
          ? OfficeDocument.read(bytes, kind).excerpt(kind)
          : utf8.decode(bytes);
      if (content == null || content.isEmpty) return null;
      return content.runes.length > 8000
          ? '${String.fromCharCodes(content.runes.take(8000))}\n…'
          : content;
    }, bytes);
  }

  Future<void> discardAttachment(ChatAttachment item) async {
    try {
      await _repository.discardAttachment(item);
    } on Exception {
      // A staged file can already have been removed by the OS.
    }
  }

  String? _attachmentIssue(List<ChatAttachment> attachments) {
    if (attachments.length > ChatAttachment.maxCount ||
        attachments.any((item) => item.size > ChatAttachment.maxSize)) {
      return '每条消息最多 3 个附件，单个附件最多 10 MB。';
    }
    for (final item in attachments) {
      if (connection?.accepts(item.kind) != true) {
        return '无法发送「${item.name}」。${connection?.attachmentIssue(item.kind) ?? '请先配置模型。'}';
      }
    }
    return null;
  }

  String? send(String input, [List<ChatAttachment> attachments = const []]) {
    final text = input.trim();
    if (!canChat || isGenerating || (text.isEmpty && attachments.isEmpty)) {
      return '现在无法发送这条消息。';
    }
    final issue = _attachmentIssue(attachments);
    if (issue != null) return issue;
    final session = selected;
    if (session.messages.isEmpty) {
      session.title = text.isEmpty
          ? attachments.first.name
          : text.split('\n').first.trim();
    }
    session.messages.add(
      ChatMessage(
        MessageRole.user,
        text,
        createdAt: DateTime.now(),
        attachments: List.unmodifiable(attachments),
      ),
    );
    _start(session);
    return null;
  }

  String? retry() {
    if (!canChat || !canRetry) return null;
    final session = selected;
    final user = session.messages.lastWhere(
      (item) => item.role == MessageRole.user,
    );
    final issue = _attachmentIssue(user.attachments);
    if (issue != null) return issue;
    if (session.messages.last.role == MessageRole.assistant) {
      session.messages.removeLast();
    }
    _start(session);
    return null;
  }

  void stop() {
    final session = selected;
    final response = _responses[session.id];
    if (response == null) return;
    _finish(session, response, ReplyStatus.stopped);
  }

  void compress() {
    if (!canCompress) return;
    final session = selected;
    final model = connection!;
    final response = _Response(manual: true)..compressing = true;
    _responses[session.id] = response;
    _compressionNotices.remove(session.id);
    notifyListeners();
    unawaited(_runCompression(session, model, response));
  }

  void dismissCompressionNotice() {
    _compressionNotices.remove(_selectedId);
    notifyListeners();
  }

  Future<void> _runCompression(
    ChatSession session,
    ModelConnection model,
    _Response response,
  ) async {
    try {
      await _compress(session, model, response);
      if (_active(session, response)) {
        _finish(session, response, ReplyStatus.complete);
      }
    } catch (error) {
      _finish(session, response, ReplyStatus.failed, ChatApi.describe(error));
    }
  }

  void _start(ChatSession session) {
    final model = connection;
    final response = _Response();
    final threshold = _conversationSettings.thresholdFor(model?.model);
    final autoCompress = model != null && _conversationSettings.autoCompress;
    final prompt = _conversationSettings.promptWith(session.systemPrompt);
    final needCompression =
        model != null &&
        autoCompress &&
        threshold != null &&
        _compressionEnd(session) > _covered(session) &&
        _estimateContext(session, model, prompt) >= threshold;
    response.compressing = needCompression;
    final effort = session.effort;
    final search = session.webSearch;
    _responses[session.id] = response;
    _compressionNotices.remove(session.id);
    if (autoCompress && threshold == null) {
      _compressionNotices[session.id] = '模型上下文上限未知，本次跳过自动压缩。可在全局设置填写手动阈值。';
    }
    session.updatedAt = DateTime.now();
    _changed();
    unawaited(_runReply(session, response, model, effort, search, prompt));
  }

  Future<void> _runReply(
    ChatSession session,
    _Response response,
    ModelConnection? model,
    ReasoningEffort? effort,
    bool search,
    String prompt,
  ) async {
    final firstTurn = session.messages.length == 1;
    final nativeTitle = firstTurn && model?.supportsDeepSeekTitle == true;
    try {
      if (response.compressing) {
        try {
          await _compress(session, model!, response);
        } catch (error) {
          throw ChatApiException(
            '自动压缩失败。${ChatApi.describe(error)} 可关闭自动压缩后重试。',
          );
        }
        if (!_active(session, response)) return;
        response.compressing = false;
        notifyListeners();
      }
      final Stream<ReplyEvent> events;
      if (model == null) {
        events = _demoReply(session.messages.last.text);
      } else {
        final request = ChatRequest();
        response.request = request;
        events = _api.reply(
          model,
          request,
          _repository,
          prompt,
          session.summary,
          session.messages.skip(_covered(session)).toList(),
          effort: effort,
          search: search,
          requestTitle: nativeTitle,
          onAttachmentProgress: (progress) {
            if (!_active(session, response)) return;
            response.attachmentProgress = progress;
            notifyListeners();
          },
        );
      }
      await for (final event in events) {
        if (!_active(session, response)) return;
        response.add(event);
        notifyListeners();
      }
      if (!_active(session, response)) return;
      if (response.text.toString().trim().isEmpty) {
        _finish(session, response, ReplyStatus.failed, '模型没有返回文本，可以重试。');
      } else {
        final titleReady = firstTurn && response.searchError == null;
        if (titleReady && nativeTitle) {
          session.title = _validTitle(response.title) ?? session.title;
        }
        _finish(session, response, ReplyStatus.complete);
        if (titleReady && !nativeTitle && model != null) {
          unawaited(_generateTitle(session, model));
        }
      }
    } catch (error) {
      _finish(session, response, ReplyStatus.failed, ChatApi.describe(error));
    }
  }

  Future<void> _generateTitle(
    ChatSession session,
    ModelConnection model,
  ) async {
    if (_disposed || !_sessions.contains(session)) return;
    final request = ChatRequest();
    _titleRequests[session.id] = request;
    try {
      final title = _validTitle(
        await _api
            .generateTitle(
              model,
              request,
              session.messages.first,
              session.messages[1],
            )
            .timeout(const Duration(seconds: 25)),
      );
      if (title != null && _titleRequests[session.id] == request) {
        session.title = title;
        _changed();
      }
    } on Exception {
      // The temporary title remains usable if the provider cannot name the session.
    } finally {
      if (_titleRequests[session.id] == request) {
        _titleRequests.remove(session.id);
      }
      request.close();
    }
  }

  static String? _validTitle(String? value) {
    final title = value?.trim();
    if (title == null ||
        title.isEmpty ||
        title.runes.length > 64 ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch(title)) {
      return null;
    }
    return title;
  }

  Future<void> _compress(
    ChatSession session,
    ModelConnection model,
    _Response response,
  ) async {
    final end = _compressionEnd(session);
    final covered = session.messages.sublist(_covered(session), end);
    final previous = session.summary;
    final request = ChatRequest();
    response.request = request;
    final text = StringBuffer();
    try {
      await for (final event in _api.summarize(
        model,
        request,
        previous,
        covered,
      )) {
        if (!_active(session, response)) return;
        text.write(event.text);
      }
    } finally {
      request.close();
      response.request = null;
    }
    if (!_active(session, response)) return;
    final summary = text.toString().trim();
    final original =
        _estimateText(previous?.text ?? '') +
        covered.fold<int>(
          0,
          (total, item) => total + _estimateMessage(item, null),
        );
    if (summary.isEmpty || _estimateText(summary) >= original) {
      throw const ChatApiException('模型未生成更短的摘要。');
    }
    session.summary = ContextSummary(summary, end);
    _changed();
  }

  static int _covered(ChatSession session) {
    final count = session.summary?.coveredMessages ?? 0;
    return count.clamp(0, session.messages.length);
  }

  static int _compressionEnd(ChatSession session) {
    final messages = session.messages;
    final pending =
        messages.isNotEmpty &&
        (messages.last.role == MessageRole.user ||
            messages.last.status != ReplyStatus.complete);
    var keep = _recentRounds + (pending ? 1 : 0);
    for (var i = messages.length - 1; i >= 0; i--) {
      if (messages[i].role == MessageRole.user && --keep == 0) return i;
    }
    return 0;
  }

  static int _estimateContext(
    ChatSession session,
    ModelConnection model,
    String prompt,
  ) =>
      _estimateText(prompt) +
      _estimateText(session.summary?.text ?? '') +
      session.messages
          .skip(_covered(session))
          .fold<int>(
            0,
            (total, message) => total + _estimateMessage(message, model),
          );

  static int _estimateMessage(ChatMessage message, ModelConnection? model) {
    if (message.status == ReplyStatus.failed) return 0;
    return 4 +
        _estimateText(message.text) +
        message.attachments.fold<int>(0, (total, item) {
          if (model?.accepts(item.kind) != true) {
            return total + _estimateText(item.name);
          }
          if (item.kind.isText) {
            return total + (item.size + 2) ~/ 3 + _estimateText(item.name);
          }
          return total + (item.kind.isImage ? 1000 : 2500);
        });
  }

  static int _estimateText(String text) {
    var ascii = 0;
    var other = 0;
    for (final rune in text.runes) {
      if (rune < 128) {
        ascii++;
      } else {
        other++;
      }
    }
    return (ascii + 3) ~/ 4 + other;
  }

  bool _active(ChatSession session, _Response response) =>
      _responses[session.id] == response;

  void _finish(
    ChatSession session,
    _Response response,
    ReplyStatus status, [
    String? error,
  ]) {
    if (!_active(session, response)) return;
    _responses.remove(session.id);
    response.request?.close();
    if (response.manual) {
      _compressionNotices[session.id] = switch (status) {
        ReplyStatus.complete => '上下文已压缩，原对话仍可查看。',
        ReplyStatus.stopped => '已取消压缩。',
        ReplyStatus.failed => error ?? '压缩失败，可以重试。',
      };
    } else {
      session.messages.add(response.message(status, error));
      session.updatedAt = DateTime.now();
    }
    _changed();
  }

  Stream<ReplyEvent> _demoReply(String input) async* {
    for (final part in [
      '已收到你的消息：\n\n',
      '$input\n\n',
      '配置 API 后，就能与所选模型继续对话。',
    ]) {
      await Future<void>.delayed(const Duration(milliseconds: 420));
      yield ReplyEvent(text: part);
    }
  }

  void _changed() {
    unawaited(retrySave());
    notifyListeners();
  }

  Future<void> retrySave() async {
    var failed = false;
    try {
      await _repository.saveChats((
        sessions: _sessions,
        selectedId: _selectedId,
      ));
    } catch (_) {
      failed = true;
    }
    if (storageFailed == failed) return;
    storageFailed = failed;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    final active = _responses.values.toList();
    _responses.clear();
    for (final request in _titleRequests.values) {
      request.close();
    }
    _titleRequests.clear();
    for (final response in active) {
      response.request?.close();
    }
    super.dispose();
  }
}

class _Response {
  _Response({this.manual = false});

  final bool manual;
  ChatRequest? request;
  final text = StringBuffer();
  final startedAt = DateTime.now();
  final sources = <String, ReplySource>{};
  TokenUsage? usage;
  bool searched = false;
  bool compressing = false;
  String? attachmentProgress;
  bool searching = false;
  String? get progress => attachmentProgress ?? (searching ? '正在联网搜索…' : null);
  String? searchError;
  DeepSeekSearchHistory? deepSeekSearch;
  ReplyReasoning? reasoning;
  String? title;

  void add(ReplyEvent event) {
    text.write(event.text);
    usage = event.usage ?? usage;
    searched = searched || event.searched;
    searchError = event.searchError ?? searchError;
    deepSeekSearch = event.deepSeekSearch ?? deepSeekSearch;
    reasoning = event.reasoning ?? reasoning;
    title = event.title ?? title;
    attachmentProgress = event.attachmentProgress;
    searching = event.searching ?? searching;
    for (final source in event.sources) {
      sources[source.url] = source;
    }
  }

  ChatMessage message(ReplyStatus status, [String? error]) => ChatMessage(
    MessageRole.assistant,
    text.toString(),
    status: status,
    error: error,
    createdAt: startedAt,
    usage: usage,
    sources: sources.values.toList(),
    searched: searched,
    searchError: searchError,
    deepSeekSearch: status == ReplyStatus.complete ? deepSeekSearch : null,
    reasoning: reasoning,
  );
}
