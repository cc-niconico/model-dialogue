import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'chat_models.dart';

typedef SavedChats = ({List<ChatSession> sessions, String? selectedId});

class ChatRepository {
  ChatRepository(Directory directory, this._secureStorage)
    : _file = File('${directory.path}${Platform.pathSeparator}chats.json'),
      _attachments = Directory(
        '${directory.path}${Platform.pathSeparator}attachments',
      );

  static const _settingsKey = 'chat_api_settings';
  static const _conversationKey = 'chat_conversation_settings';
  final File _file;
  final Directory _attachments;
  final FlutterSecureStorage _secureStorage;
  Future<void> _pendingAccess = Future.value();

  Future<ApiConfiguration> loadConfiguration() async {
    final value = await _secureStorage.read(key: _settingsKey);
    if (value == null) return const ApiConfiguration();
    final json = jsonDecode(value) as Map<String, dynamic>;
    return json.containsKey('providers')
        ? ApiConfiguration.fromJson(json)
        : ApiConfiguration.fromLegacy(ApiSettings.fromJson(json));
  }

  Future<void> saveConfiguration(ApiConfiguration settings) => _secureStorage
      .write(key: _settingsKey, value: jsonEncode(settings.toJson()));

  Future<ConversationSettings> loadConversationSettings(
    ApiConfiguration configuration,
    List<ChatSession> sessions,
  ) async {
    final value = await _secureStorage.read(key: _conversationKey);
    if (value != null) {
      return ConversationSettings.fromJson(
        jsonDecode(value) as Map<String, dynamic>,
      );
    }
    final settings = ConversationSettings.migrate(configuration, sessions);
    await saveConversationSettings(settings);
    return settings;
  }

  Future<void> saveConversationSettings(ConversationSettings settings) =>
      _secureStorage.write(
        key: _conversationKey,
        value: jsonEncode(settings.toJson()),
      );

  Future<ChatAttachment> saveAttachment(
    String name,
    AttachmentKind kind,
    Uint8List bytes,
  ) async {
    await _attachments.create(recursive: true);
    final random = Random.secure();
    final id = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final attachment = ChatAttachment(id, name, kind, bytes.length);
    final file = _attachmentFile(attachment);
    try {
      await file.writeAsBytes(bytes, flush: true);
    } catch (_) {
      if (await file.exists()) await file.delete();
      rethrow;
    }
    return attachment;
  }

  Future<Uint8List> readAttachment(ChatAttachment attachment) =>
      _attachmentFile(attachment).readAsBytes();

  String attachmentPath(ChatAttachment attachment) =>
      _attachmentFile(attachment).path;

  Future<String?> readFileReference(
    ChatAttachment attachment,
    String scope,
  ) async {
    final file = File('${attachmentPath(attachment)}.$scope.ref');
    try {
      return await file.readAsString();
    } on PathNotFoundException {
      return null;
    }
  }

  Future<void> saveFileReference(
    ChatAttachment attachment,
    String scope,
    String id,
  ) async {
    await _accessChats(() => _writeFileReference(attachment, scope, id));
  }

  Future<void> invalidateFileReference(
    ChatAttachment attachment,
    String scope,
    String rejectedId,
  ) => _accessChats(() async {
    if (await readFileReference(attachment, scope) == rejectedId) {
      // An empty sidecar records a known invalid reference with no replacement.
      await _writeFileReference(attachment, scope, '');
    }
  });

  Future<void> _writeFileReference(
    ChatAttachment attachment,
    String scope,
    String id,
  ) async {
    final path = '${attachmentPath(attachment)}.$scope.ref';
    final staged = File('$path.tmp');
    await staged.writeAsString(id, flush: true);
    await staged.rename(path);
  }

  Future<void> discardAttachment(ChatAttachment attachment) async {
    final file = _attachmentFile(attachment);
    if (await file.exists()) await file.delete();
  }

  File _attachmentFile(ChatAttachment attachment) {
    if (!RegExp(r'^[0-9a-f]{32}$').hasMatch(attachment.id)) {
      throw const FormatException('无效的附件标识');
    }
    return File(
      '${_attachments.path}${Platform.pathSeparator}${attachment.id}',
    );
  }

  Future<SavedChats> loadChats() => _accessChats(() async {
    if (!await _file.exists()) {
      return (sessions: <ChatSession>[], selectedId: null);
    }
    final json = jsonDecode(await _file.readAsString()) as Map<String, dynamic>;
    return (
      sessions: (json['sessions'] as List<dynamic>)
          .map((item) => ChatSession.fromJson(item as Map<String, dynamic>))
          .toList(),
      selectedId: json['selectedId'] as String?,
    );
  });

  Future<void> saveChats(SavedChats chats) {
    final snapshot = jsonEncode({
      'selectedId': chats.selectedId,
      'sessions': chats.sessions.map((session) => session.toJson()).toList(),
    });
    return _accessChats(() async {
      await _file.parent.create(recursive: true);
      final staged = File('${_file.path}.tmp');
      await staged.writeAsString(snapshot, flush: true);
      await staged.rename(_file.path);
    });
  }

  Future<T> _accessChats<T>(Future<T> Function() action) {
    final access = _pendingAccess.then((_) => action());
    _pendingAccess = access.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return access;
  }
}
