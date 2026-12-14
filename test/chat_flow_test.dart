import 'dart:async';
import 'dart:convert';
import 'dart:io';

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
  late ApiSettings settings;
  late ApiConfiguration configuration;
  late List<Map<String, dynamic>> requests;
  late int resultCode;
  late bool holdStream;
  late bool interruptStream;
  late Completer<void> release;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('chat_flow_');
    FlutterSecureStorage.setMockInitialValues({});
    repository = ChatRepository(directory, const FlutterSecureStorage());
    requests = [];
    resultCode = 200;
    holdStream = false;
    interruptStream = false;
    release = Completer<void>();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    settings = ApiSettings(
      address: 'http://127.0.0.1:${server.port}/v1/',
      key: 'mock-key',
      model: 'mock-model',
    );
    configuration = ApiConfiguration.fromLegacy(settings);
    server.listen((http) async {
      expect(http.uri.path, '/v1/chat/completions');
      expect(
        http.headers.value(HttpHeaders.authorizationHeader),
        'Bearer mock-key',
      );
      final body = jsonDecode(
        await utf8.decoder.bind(http).join(),
      ) as Map<String, dynamic>;
      if (body.containsKey('max_tokens')) {
        http.response.statusCode = 204;
        await http.response.close();
        return;
      }
      requests.add(body);
      final response = http.response..statusCode = resultCode;
      if (resultCode == 200 && body['stream'] == true) {
        response.headers.contentType = ContentType(
          'text',
          'event-stream',
          charset: 'utf-8',
        );
        response.bufferOutput = false;
        response.write(
          ': heartbeat\r\n\r\ndata: {"choices": [{"delta":\r\ndata: {"content":"你好"}}]}\r\n\r\n',
        );
        await response.flush();
        if (holdStream) await release.future;
        if (!interruptStream) {
          response.write(
            'data: {"choices":[{"delta":{"content":"，世界"},"finish_reason":"stop"}]}\n\ndata: [DONE]\n\n',
          );
        }
      } else if (resultCode == 200) {
        response.headers.contentType = ContentType.json;
        response.write('{"choices":[{"message":{"content":"OK"}}]}');
      }
      await response.close();
    });
  });

  tearDown(() async {
    if (!release.isCompleted) release.complete();
    await server.close(force: true);
    await directory.delete(recursive: true);
  });

  test('normalizes service roots and preserves complete endpoints', () {
    expect(
      ApiSettings.completionUri('https://example.com/').toString(),
      'https://example.com/v1/chat/completions',
    );
    expect(
      ApiSettings.completionUri('https://example.com/gateway/v2/?api-version=1')
          .toString(),
      'https://example.com/gateway/v2/chat/completions?api-version=1',
    );
    expect(
      ApiSettings.completionUri('https://example.com/v1/chat/completions')
          .toString(),
      'https://example.com/v1/chat/completions',
    );
    expect(ApiSettings.completionUri('https://username@example.com'), isNull);
  });

  test('connection test uses a non-streaming completion and reports authentication errors', () async {
    final api = ChatApi();
    final first = ChatRequest();
    addTearDown(first.close);
    await api.test(configuration.defaultConnection!, first);
    expect(requests.single['stream'], false);
    expect(requests.single['model'], 'mock-model');

    final second = ChatRequest();
    addTearDown(second.close);
    resultCode = 401;
    await expectLater(
      api.test(configuration.defaultConnection!, second),
      throwsA(
        isA<ChatApiException>().having(
          (error) => error.message,
          'message',
          contains('API Key 无效'),
        ),
      ),
    );
  });

  test('processes streamed events, stops, retries, and restores separate histories', () async {
    final chat = await ChatController.restore(repository);
    addTearDown(chat.dispose);
    await chat.saveConfiguration(configuration);
    final firstId = chat.selected.id;
    chat.setSystemPrompt('只用中文');
    holdStream = true;
    chat.send('第一条');
    await _until(() => chat.liveReply?.text == '你好', 'first streamed chunk');
    chat.stop();
    expect(chat.selected.messages.last.status, ReplyStatus.stopped);
    expect(chat.selected.messages.last.text, '你好');
    holdStream = false;
    release.complete();
    chat.retry();
    await _until(() => !chat.isGenerating, 'retry after cancellation');
    expect(chat.selected.messages.map((message) => message.text), [
      '第一条',
      '你好，世界',
    ]);
    expect(requests[1]['messages'], [
      {'role': 'system', 'content': '只用中文'},
      {'role': 'user', 'content': '第一条'},
    ]);

    chat.newSession();
    final secondId = chat.selected.id;
    chat.setSystemPrompt('Use English');
    resultCode = 401;
    chat.send('第二个会话');
    await _until(() => !chat.isGenerating, 'authentication error');
    expect(chat.selected.messages.last.status, ReplyStatus.failed);
    resultCode = 200;
    interruptStream = true;
    chat.retry();
    await _until(() => !chat.isGenerating, 'interrupted stream');
    expect(chat.selected.messages.last.status, ReplyStatus.failed);
    expect(chat.selected.messages.last.text, '你好');
    interruptStream = false;
    chat.retry();
    await _until(() => !chat.isGenerating, 'retry after interruption');
    expect(chat.selected.messages, hasLength(2));
    expect(requests.last['messages'], [
      {'role': 'system', 'content': 'Use English'},
      {'role': 'user', 'content': '第二个会话'},
    ]);

    chat.select(firstId);
    final saved = await repository.loadChats();
    expect(chat.storageFailed, isFalse);
    expect(saved.selectedId, firstId);
    expect(
      saved.sessions
          .singleWhere((session) => session.id == secondId)
          .messages
          .last
          .status,
      ReplyStatus.complete,
    );
    final restored = await ChatController.restore(repository);
    addTearDown(restored.dispose);
    expect(restored.selected.id, firstId);
    expect(restored.connection?.provider.key, 'mock-key');
    expect(
      await File('${directory.path}${Platform.pathSeparator}chats.json')
          .readAsString(),
      isNot(contains('mock-key')),
    );
    restored.send('接着说');
    await _until(() => !restored.isGenerating, 'reply after reopening');
    expect(requests.last['messages'], [
      {'role': 'system', 'content': '只用中文'},
      {'role': 'user', 'content': '第一条'},
      {'role': 'assistant', 'content': '你好，世界'},
      {'role': 'user', 'content': '接着说'},
    ]);
    expect(
      (await repository.loadChats()).sessions.first.messages,
      hasLength(4),
    );
  });
}

Future<void> _until(bool Function() predicate, String description) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Timed out waiting for $description');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}
