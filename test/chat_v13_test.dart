import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:chat_app/data/chat_api.dart';
import 'package:chat_app/data/chat_models.dart';
import 'package:chat_app/data/chat_repository.dart';
import 'package:chat_app/ui/chat/chat_controller.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory directory;
  late ChatRepository repository;
  late HttpServer server;
  late List<Map<String, dynamic>> requests;
  late List<String> uploads;
  late Future<void> Function(HttpResponse, Map<String, dynamic>) answer;
  late int uploadStatus;

  const flash = ModelConfig(
    name: 'deepseek-flash',
    pdf: true,
    images: true,
    webSearch: true,
  );
  const small = ModelConfig(name: 'small', contextLimit: 1000);
  const large = ModelConfig(name: 'large', contextLimit: 2000);
  const unknown = ModelConfig(name: 'unknown');

  ProviderConfig provider(
    List<ModelConfig> models, {
    Map<String, int> old = const {},
  }) => ProviderConfig(
    id: 'fixture',
    name: 'Fixture',
    address: 'http://127.0.0.1:${server.port}/v1',
    key: 'test-only',
    models: models,
    deepSeekCompatible: true,
    compressionDefaults: old,
  );

  Future<ChatController> open(
    List<ModelConfig> models, {
    List<ChatSession> existing = const [],
    Map<String, int> old = const {},
  }) async {
    final config = provider(models, old: old);
    await repository.saveConfiguration(
      ApiConfiguration(
        providers: [config],
        defaultModel: (providerId: config.id, modelName: models.first.name),
      ),
    );
    if (existing.isNotEmpty) {
      await repository.saveChats((
        sessions: existing,
        selectedId: existing.first.id,
      ));
    }
    final chat = await ChatController.restore(repository);
    addTearDown(chat.dispose);
    return chat;
  }

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    directory = await Directory.systemTemp.createTemp('chat-v13-test-');
    repository = ChatRepository(directory, const FlutterSecureStorage());
    requests = [];
    uploads = [];
    uploadStatus = 200;
    answer = (response, body) =>
        _chatAnswer(response, text: _summarizing(body) ? '保留事实' : '已收到');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      if (request.uri.path.endsWith('/files')) {
        uploads.add(await latin1.decoder.bind(request).join());
        await _reply(request.response, {
          'id': 'file-api-${uploads.length}',
        }, status: uploadStatus);
      } else {
        final data = await utf8.decoder.bind(request).join();
        final body = jsonDecode(data) as Map<String, dynamic>;
        if (body.containsKey('max_tokens') ||
            body.containsKey('max_output_tokens')) {
          request.response.statusCode = 204;
          await request.response.close();
          return;
        }
        requests.add(body);
        await answer(request.response, body);
      }
    });
  });

  tearDown(() async {
    await server.close(force: true);
    await repository.loadChats();
    await directory.delete(recursive: true);
  });

  test('migrates one threshold, keeps legacy data and applies global prompts across restart', () async {
    final chat = await open(
      [small, unknown],
      old: {'small': 4321, 'unknown': 16000},
      existing: [
        _legacySession(
          'one',
          threshold: 4321,
          prompt: '旧会话补充',
          withSummary: true,
        ),
        _legacySession('two'),
      ],
    );
    expect(chat.selected.autoCompress, isTrue);
    expect(chat.conversationSettings.autoCompress, isFalse);
    expect(chat.compressionThreshold, 4321);
    expect(chat.selected.summary?.text, '已有摘要');
    await chat.saveConversationSettings(
      const ConversationSettings(systemPrompt: '全局第一版', manualThreshold: 4321),
    );
    await _send(chat, '会话一提问');
    expect(_messages(requests.last).first['content'], '全局第一版\n\n旧会话补充');
    expect(_messages(requests.last)[1]['content'], contains('已有摘要'));
    expect(chat.selected.messages.first.text, '测' * 70);
    chat.select('two');
    await _send(chat, '会话二提问');
    expect(_messages(requests.last).first['content'], '全局第一版');
    chat.newSession();
    expect(chat.connection?.selection, (
      providerId: 'fixture',
      modelName: 'small',
    ));
    await _send(chat, '新会话提问');
    expect(_messages(requests.last).first['content'], '全局第一版');
    await chat.saveConversationSettings(
      const ConversationSettings(systemPrompt: '全局第二版'),
    );
    await chat.retrySave();
    final reopened = await ChatController.restore(repository);
    addTearDown(reopened.dispose);
    expect(reopened.sessions, hasLength(3));
    expect(reopened.configuration.providers.single.key, 'test-only');
    expect(reopened.compressionThreshold, 800);
    reopened.select('one');
    await _send(reopened, '重启后提问');
    expect(_messages(requests.last).first['content'], '全局第二版\n\n旧会话补充');
    expect(reopened.selected.summary?.text, '已有摘要');
  });

  test('uses recalculated 80% at equality, supports unknown limits and manual compression', () async {
    final chat = await open(
      [small, large, unknown],
      old: {'small': 1000},
      existing: [
        _legacySession('below', threshold: 2000),
        _legacySession('equal'),
        _legacySession('large'),
        _legacySession('unknown'),
        _legacySession('manual'),
      ],
    );
    expect(chat.conversationSettings.manualThreshold, isNull);
    await chat.saveConversationSettings(
      const ConversationSettings(autoCompress: true),
    );
    expect(chat.compressionThreshold, 800);
    await _send(chat, '测' * 403); // 392 history + 4 overhead + 403 = 799.
    expect(requests, hasLength(1));
    expect(chat.selected.summary, isNull);
    chat.select('equal');
    await _send(chat, '测' * 404);
    expect(requests, hasLength(3));
    expect(_summarizing(requests[1]), isTrue);
    expect(chat.selected.summary?.coveredMessages, 2);
    chat.select('large');
    chat.chooseModel((providerId: 'fixture', modelName: large.name));
    expect(chat.compressionThreshold, 1600);
    await _send(chat, '测' * 1204);
    expect(requests, hasLength(5));
    expect(_summarizing(requests[3]), isTrue);
    chat.select('unknown');
    chat.chooseModel((providerId: 'fixture', modelName: unknown.name));
    expect(chat.compressionThreshold, isNull);
    await _send(chat, '测' * 2000);
    expect(requests, hasLength(6));
    await chat.saveConversationSettings(
      const ConversationSettings(autoCompress: true, manualThreshold: 256),
    );
    await _send(chat, '现在使用手动阈值规则');
    expect(requests, hasLength(8));
    expect(_summarizing(requests[6]), isTrue);
    chat.select('manual');
    await chat.saveConversationSettings(
      const ConversationSettings(autoCompress: false, manualThreshold: 256),
    );
    await _send(chat, '关闭自动压缩');
    expect(requests, hasLength(9));
    chat.compress();
    await _settle(chat);
    expect(_summarizing(requests[9]), isTrue);
    expect(chat.selected.summary?.coveredMessages, 4);
  });

  test(
    'sends UTF-8 documents as text on Chat Completions and Responses',
    () async {
      const responses = ModelConfig(
        name: 'responses',
        protocol: ApiProtocol.responses,
      );
      final chat = await open([small, responses]);
      final attachments = [
        await chat.addAttachment(
          'note.TXT',
          AttachmentKind.txt,
          utf8.encode('样本编号=TXT-4101'),
        ),
        await chat.addAttachment(
          'note.md',
          AttachmentKind.md,
          utf8.encode('# 跟进编号 MD-4202'),
        ),
        await chat.addAttachment(
          'table.csv',
          AttachmentKind.csv,
          utf8.encode('code,name\nCSV-4303,汇总'),
        ),
      ];
      await _send(chat, '三个文件的编号是什么？', attachments);
      final prompt = _messages(requests.single).last['content'] as String;
      for (final value in [
        'note.TXT',
        'note.md',
        'table.csv',
        'TXT-4101',
        'MD-4202',
        'CSV-4303',
      ]) {
        expect(prompt, contains(value));
      }
      expect(uploads, isEmpty);
      expect(
        await chat.previewTextAttachment(attachments.first),
        '样本编号=TXT-4101',
      );
      final reopened = await ChatController.restore(repository);
      addTearDown(reopened.dispose);
      expect(
        reopened.selected.messages.first.attachments.map((item) => item.name),
        ['note.TXT', 'note.md', 'table.csv'],
      );
      reopened.chooseModel((providerId: 'fixture', modelName: responses.name));
      answer = (response, body) => _reply(response, {
        'status': 'completed',
        'output': [
          {
            'content': [
              {'type': 'output_text', 'text': '已读取'},
            ],
          },
        ],
      });
      await _send(reopened, '再找 CSV', []);
      expect(jsonEncode(requests.last['input']), contains('CSV-4303'));
      expect(reopened.selected.messages.last.text, '已读取');
      expect(AttachmentKind.forName('fake.exe'), isNull);
      expect(AttachmentKind.forName('report.CsV'), AttachmentKind.csv);
      await expectLater(
        chat.addAttachment(
          'invalid.txt',
          AttachmentKind.txt,
          Uint8List.fromList([255]),
        ),
        throwsA(
          isA<ChatApiException>().having(
            (e) => e.message,
            'message',
            contains('UTF-8'),
          ),
        ),
      );
      await expectLater(
        chat.addAttachment(
          'large.md',
          AttachmentKind.md,
          Uint8List(ChatAttachment.maxSize + 1),
        ),
        throwsA(
          isA<ChatApiException>().having(
            (e) => e.message,
            'message',
            contains('10 MB'),
          ),
        ),
      );
    },
  );

  test('previews valid office files and uploads documented content types and purposes', () async {
    final chat = await open([flash, small]);
    final documents = [
      (
        kind: AttachmentKind.docx,
        part: 'word/document.xml',
        xml: '<document><p><r><t>DOCX-5601</t></r></p></document>',
        text: 'DOCX-5601',
        purpose: 'rich_layout_recognition',
      ),
      (
        kind: AttachmentKind.xlsx,
        part: 'xl/workbook.xml',
        xml: '<workbook/>',
        text: 'XLSX-5602',
        purpose: 'user_data',
      ),
      (
        kind: AttachmentKind.pptx,
        part: 'ppt/presentation.xml',
        xml: '<presentation/>',
        text: 'PPTX-5603',
        purpose: 'rich_layout_recognition',
      ),
    ];
    final attachments = <ChatAttachment>[];
    for (final document in documents) {
      final bytes = _office({
        document.part: document.xml,
        if (document.kind == AttachmentKind.xlsx) ...{
          'xl/worksheets/sheet1.xml':
              '<worksheet><row><c t="s"><v>0</v></c></row></worksheet>',
          'xl/sharedStrings.xml': '<sst><si><t>XLSX-5602</t></si></sst>',
        },
        if (document.kind == AttachmentKind.pptx)
          'ppt/slides/slide1.xml': '<slide><p><t>PPTX-5603</t></p></slide>',
      });
      final item = await chat.addAttachment(
        'report.${document.kind.name}',
        document.kind,
        bytes,
      );
      attachments.add(item);
      expect(await chat.previewTextAttachment(item), document.text);
    }
    final invalid = _office({'notes.txt': 'not a Word document'});
    await expectLater(
      chat.addAttachment('fake.docx', AttachmentKind.docx, invalid),
      throwsA(isA<ChatApiException>()),
    );
    chat.chooseModel((providerId: 'fixture', modelName: small.name));
    expect(chat.send('检查模型切换', attachments), contains('DOCX 需要'));
    expect(chat.selected.messages, isEmpty);
    chat.chooseModel((providerId: 'fixture', modelName: flash.name));
    await _send(chat, '验证文件发送', attachments);
    expect(uploads, hasLength(3));
    for (final document in documents) {
      final upload = uploads.singleWhere(
        (body) => body.contains('filename="report.${document.kind.name}"'),
      );
      expect(upload, contains('Content-Type: ${document.kind.mime}'));
      expect(upload, contains('\r\n${document.purpose}\r\n'));
      expect(
        upload.indexOf('name="purpose"'),
        lessThan(upload.indexOf('name="file"')),
      );
    }
    expect(
      _fileIds(requests.last),
      unorderedEquals(['file-api-1', 'file-api-2', 'file-api-3']),
    );
  });

  test('only replaces the rejected cached PDF and keeps other IDs on follow-ups', () async {
    final chat = await open([flash]);
    final pdf = await chat.addAttachment(
      'expired.pdf',
      AttachmentKind.pdf,
      utf8.encode('%PDF-1.7'),
    );
    final valid = await chat.addAttachment(
      'valid.pdf',
      AttachmentKind.pdf,
      utf8.encode('%PDF-1.7'),
    );
    await _send(chat, '读取两份 PDF', [pdf, valid]);
    final expiredId =
        'file-api-${uploads.indexWhere((body) => body.contains('expired.pdf')) + 1}';
    final validId = _fileIds(requests.single)
        .singleWhere((id) => id != expiredId);
    await _send(chat, '两份都有效时追问');
    expect(uploads, hasLength(2));
    answer = (response, body) => _fileIds(body).contains(expiredId)
        ? _reject(response, expiredId)
        : _chatAnswer(response, text: '重新读取成功');
    await _send(chat, '旧标识失效后的追问');
    expect(uploads, hasLength(3));
    expect(uploads.last, contains('expired.pdf'));
    expect(_fileIds(requests[2]), unorderedEquals([expiredId, validId]));
    expect(_fileIds(requests[3]), unorderedEquals(['file-api-3', validId]));
    expect(chat.selected.messages.last.text, '重新读取成功');
    expect(chat.selected.messages, hasLength(6));
    await _send(chat, '第三次追问');
    expect(uploads, hasLength(3));
    expect(_fileIds(requests.last), unorderedEquals(['file-api-3', validId]));
  });

  test('stops on repeated rejection, missing file or upload failure and keeps retry available', () async {
    final chat = await open([flash]);
    final pdf = await chat.addAttachment(
      'missing.pdf',
      AttachmentKind.pdf,
      utf8.encode('%PDF-1.7'),
    );
    await _send(chat, '读取 PDF', [pdf]);
    answer = (response, body) => _reject(response, _fileIds(body).single);
    await _send(chat, '新旧 ID 均被拒绝');
    expect(uploads, hasLength(2));
    expect(requests, hasLength(3));
    expect(
      chat.selected.messages.last.error,
      contains('拒绝了「missing.pdf」的文件引用'),
    );
    expect(chat.canRetry, isTrue);
    uploadStatus = 503;
    expect(chat.retry(), isNull);
    await _settle(chat);
    expect(uploads, hasLength(3));
    expect(requests, hasLength(3));
    expect(chat.selected.messages.last.error, contains('服务商未确认 PDF 上传和解析成功'));
    expect(chat.selected.messages, hasLength(4));
    await File(repository.attachmentPath(pdf)).delete();
    expect(chat.retry(), isNull);
    await _settle(chat);
    expect(chat.selected.messages.last.error, contains('请重新选择同名文件'));
    expect(uploads, hasLength(3));
    final replacement = await chat.addAttachment(
      'missing.pdf',
      AttachmentKind.pdf,
      utf8.encode('%PDF-1.7'),
    );
    uploadStatus = 200;
    answer = (response, body) => _chatAnswer(response);
    await _send(chat, '已补选原件', [replacement]);
    expect(_fileIds(requests.last), ['file-api-4']);
    expect(chat.selected.messages.last.status, ReplyStatus.complete);
    await _send(chat, '补选后继续追问');
    expect(_fileIds(requests.last), ['file-api-4']);
  });

  test('auth, rate limit, ordinary bad request and network error retain the cached ID', () async {
    final chat = await open([flash]);
    final pdf = await chat.addAttachment(
      'cached.pdf',
      AttachmentKind.pdf,
      utf8.encode('%PDF-1.7'),
    );
    await _send(chat, '上传原件', [pdf]);
    for (final (status, message) in [
      (401, 'API Key 无效'),
      (429, '调用次数过多'),
      (400, '服务商拒绝了请求'),
    ]) {
      answer = (response, body) => _reply(response, {
        'error': {'message': 'Request $status'},
      }, status: status);
      await _send(chat, '检查 HTTP $status');
      expect(chat.selected.messages.last.error, contains(message));
      expect(chat.canRetry, isTrue);
      expect(uploads, hasLength(1));
    }
    answer = (response, body) async {
      final socket = await response.detachSocket(writeHeaders: false);
      socket.destroy();
    };
    await _send(chat, '模拟断网');
    expect(chat.selected.messages.last.error, contains('连接中断'));
    expect(chat.canRetry, isTrue);
    answer = (response, body) => _chatAnswer(response);
    expect(chat.retry(), isNull);
    await _settle(chat);
    expect(uploads, hasLength(1));
    expect(_fileIds(requests.last), ['file-api-1']);
    expect(chat.selected.messages.last.status, ReplyStatus.complete);
  });
}

ChatSession _legacySession(
  String id, {
  int? threshold,
  String prompt = '',
  bool withSummary = false,
}) => ChatSession(
  id: id,
  updatedAt: DateTime(2026),
  systemPrompt: prompt,
  autoCompress: true,
  compressionThreshold: threshold,
  summary: withSummary ? ContextSummary('已有摘要', 2) : null,
  messages: [
    for (var i = 0; i < 4; i++) ...[
      ChatMessage(MessageRole.user, '测' * 70),
      ChatMessage(MessageRole.assistant, '答' * 20),
    ],
  ],
);

List<dynamic> _messages(Map<String, dynamic> body) => body['messages'] as List;

bool _summarizing(Map<String, dynamic> body) =>
    _messages(body).first['content'].toString().startsWith('把提供的历史对话压缩');

List<String> _fileIds(Map<String, dynamic> body) => [
  for (final message in _messages(body))
    if (message['content'] case final List parts)
      for (final part in parts)
        if (part['file_id'] case final String id) id,
];

Future<void> _send(
  ChatController chat,
  String text, [
  List<ChatAttachment> attachments = const [],
]) async {
  expect(chat.send(text, attachments), isNull);
  await _settle(chat);
}

Future<void> _settle(ChatController chat) async {
  final limit = DateTime.now().add(const Duration(seconds: 8));
  while (chat.isGenerating && DateTime.now().isBefore(limit)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(chat.isGenerating, isFalse);
  await chat.retrySave();
}

Future<void> _reject(HttpResponse response, String id) => _reply(response, {
  'error': {
    'code': 'invalid_request_error',
    'message': 'The file_id $id expired.',
  },
}, status: 400);

Future<void> _chatAnswer(HttpResponse response, {String text = '已收到'}) =>
    _reply(response, {
      'choices': [
        {
          'message': {'content': text},
        },
      ],
    });

Future<void> _reply(
  HttpResponse response,
  Map<String, Object> data, {
  int status = 200,
}) async {
  response.statusCode = status;
  response.headers.contentType = ContentType.json;
  response.write(jsonEncode(data));
  await response.close();
}

Uint8List _office(Map<String, String> parts) {
  final archive = Archive();
  for (final entry in {'[Content_Types].xml': '<Types/>', ...parts}.entries) {
    final bytes = utf8.encode(entry.value);
    archive.addFile(ArchiveFile(entry.key, bytes.length, bytes));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive)!);
}
