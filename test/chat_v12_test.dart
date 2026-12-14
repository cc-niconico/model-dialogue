import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:chat_app/data/chat_api.dart';
import 'package:chat_app/data/chat_models.dart';
import 'package:chat_app/data/chat_repository.dart';
import 'package:chat_app/ui/chat/chat_controller.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

typedef FixtureRequest = ({String path, String body, String? authorization});

void main() {
  late Directory directory;
  late ChatRepository repository;
  late HttpServer server;
  late List<FixtureRequest> requests;
  late Future<void> Function(HttpResponse, FixtureRequest) respond;
  const flash = ModelConfig(name: 'deepseek-flash', pdf: true, webSearch: true);
  ProviderConfig provider() => ProviderConfig(
    id: 'fixture',
    name: 'Fixture',
    address: 'http://127.0.0.1:${server.port}/v1/chat/completions',
    key: 'mock-key',
    models: const [flash],
    deepSeekCompatible: true,
  );

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    directory = await Directory.systemTemp.createTemp('chat_v12_');
    repository = ChatRepository(directory, const FlutterSecureStorage());
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    requests = [];
    respond = (response, _) => _answer(response);
    server.listen((request) async {
      final entry = (
        path: request.uri.path,
        body: await utf8.decoder.bind(request).join(),
        authorization: request.headers.value(HttpHeaders.authorizationHeader),
      );
      if (entry.path.endsWith('/chat/completions') &&
          (jsonDecode(entry.body) as Map).containsKey('max_tokens')) {
        request.response.statusCode = 204;
        await request.response.close();
        return;
      }
      requests.add(entry);
      await respond(request.response, entry);
    });
  });

  tearDown(() async {
    await server.close(force: true);
    await directory.delete(recursive: true);
  });

  test('discovers metadata while preserving unknown capabilities', () async {
    respond = (response, _) => _json(response, {
      'data': [
        {
          'id': 'deepseek-flash',
          'name': 'DeepSeek-V4.1-Flash',
          'context_window': 1048576,
          'input_modalities': ['text', 'image'],
          'effort': {
            'supported_levels': ['low', 'max'],
          },
        },
        {'id': 'basic'},
        {
          'id': 'text-only',
          'input_modalities': ['text'],
        },
        {'id': 'basic'},
      ],
    });
    final request = ChatRequest();
    addTearDown(request.close);
    final api = ChatApi();
    final models = await api.listModels(provider(), request);
    expect(requests.single.path, '/v1/models');
    expect(requests.single.authorization, 'Bearer mock-key');
    expect(models.map((model) => model.name), [
      'deepseek-flash',
      'basic',
      'text-only',
    ]);
    final discovered = models.first;
    expect(discovered.label, 'DeepSeek-V4.1-Flash');
    expect(discovered.contextLimit, 1048576);
    expect(discovered.supportedEfforts, [
      ReasoningEffort.off,
      ReasoningEffort.low,
      ReasoningEffort.maximum,
    ]);
    expect(
      [
        discovered.imageSupport,
        discovered.pdfSupport,
        discovered.searchSupport,
      ],
      [true, true, true],
    );
    final basic = models[1];
    expect(
      [
        basic.imageSupport,
        basic.thinkingConfirmed,
        basic.pdfSupport,
        basic.searchSupport,
      ],
      [null, null, null, null],
    );
    expect(models[2].imageSupport, isFalse);
    expect(
      ApiSettings.routeUri('https://api.deepseek.com', 'models')?.path,
      '/models',
    );
    expect(
      ApiSettings.routeUri(
        'https://api.deepseek.com/chat/completions',
        'files',
      )?.path,
      '/files',
    );
    respond = (response, _) => _json(response, {}, status: 401);
    await expectLater(
      api.listModels(provider(), request),
      throwsA(
        isA<ChatApiException>().having(
          (error) => error.message,
          'message',
          contains('API Key'),
        ),
      ),
    );
    respond = (response, _) => _json(response, {}, status: 404);
    await expectLater(
      api.listModels(provider(), request),
      throwsA(
        isA<ChatApiException>().having(
          (error) => error.message,
          'message',
          contains('手动添加'),
        ),
      ),
    );
  });

  test(
    'streams DeepSeek search and replays search history after restart',
    () async {
      await repository.saveConfiguration(
        ApiConfiguration(providers: [provider()]),
      );
      var outcome = 'success';
      const call = {
        'type': 'deepseek_web_search',
        'id': 'search-1',
        'status': 'completed',
      };
      const steps = [
        {
          'index': 0,
          'reasoning_content': '前一步',
          'calls': [call],
        },
      ];
      respond = (response, request) async {
        final body = jsonDecode(request.body) as Map;
        response.headers.contentType = ContentType(
          'text',
          'event-stream',
          charset: 'utf-8',
        );
        void event(Map choice) => response.write(
          'data: ${jsonEncode({
            'choices': [choice],
          })}\n\n',
        );
        if (body['tools'] != null && outcome == 'success') {
          event({
            'delta': {'reasoning_content': '前一步'},
          });
          event({
            'delta': {},
            'server_tool_event': {'type': 'step_reasoning_done', 'step': 0},
          });
          event({
            'delta': {},
            'server_tool_event': {'type': 'call_started', 'call': call},
          });
          event({
            'delta': {},
            'server_tool_event': {'type': 'call_completed', 'call': call},
          });
          event({
            'delta': {'reasoning_content': '最后一步', 'content': '有引用的回答'},
          });
          event({
            'finish_reason': 'stop',
            'delta': {
              'server_tool_calls': steps,
              'annotations': [
                {
                  'type': 'url_citation',
                  'url_citation': {
                    'url': 'https://example.com/news',
                    'title': '报道',
                  },
                },
              ],
            },
          });
        } else {
          if (outcome == 'failed') {
            event({
              'delta': {},
              'server_tool_event': {
                'type': 'call_completed',
                'call': {...call, 'status': 'failed'},
              },
            });
          }
          event({
            'delta': {'content': '只有文字'},
            'finish_reason': 'stop',
          });
        }
        response.write('data: [DONE]\n\n');
        await response.close();
      };
      var chat = await ChatController.restore(repository);
      chat.setSearch(true);
      expect(chat.send('查资料'), isNull);
      await _settle(chat);
      final answer = chat.selected.messages.last;
      expect(answer.searched, isTrue);
      expect(answer.sources.single.title, '报道');
      expect(answer.deepSeekSearch?.reasoning, '最后一步');
      expect((jsonDecode(requests.first.body) as Map)['tools'], [
        {'type': 'deepseek_web_search'},
      ]);
      chat.dispose();
      chat = await ChatController.restore(repository);
      addTearDown(chat.dispose);
      outcome = 'plain';
      expect(chat.send('继续引用'), isNull);
      await _settle(chat);
      final followup = jsonDecode(requests.last.body) as Map;
      expect(followup['messages'][1]['server_tool_calls'], steps);
      expect(followup['messages'][1]['reasoning_content'], '最后一步');
      expect(chat.selected.messages.last.searched, isFalse);
      outcome = 'failed';
      expect(chat.send('再次搜索'), isNull);
      await _settle(chat);
      expect(chat.selected.messages.last.searchError, contains('关闭联网'));
      expect(chat.canRetry, isTrue);
      chat.setSearch(false);
      outcome = 'plain';
      expect(chat.retry(), isNull);
      await _settle(chat);
      expect(
        (jsonDecode(requests.last.body) as Map).containsKey('tools'),
        isFalse,
      );
    },
  );

  test(
    'uploads PDFs first and persists only successful file references',
    () async {
      await repository.saveConfiguration(
        ApiConfiguration(providers: [provider()]),
      );
      var uploads = 0;
      var chats = 0;
      respond = (response, request) {
        if (request.path == '/v1/files') {
          return switch (++uploads) {
            1 => _json(response, {}, status: 408),
            2 => _json(response, {}, status: 400),
            _ => _json(response, {'id': 'file-api-valid'}),
          };
        }
        return ++chats == 1
            ? _json(response, {}, status: 503)
            : _answer(response);
      };
      var chat = await ChatController.restore(repository);
      final pdf = await chat.addAttachment(
        'fixture.pdf',
        AttachmentKind.pdf,
        Uint8List.fromList(utf8.encode('%PDF-1.7 document sample')),
      );
      expect(chat.send('请看附件', [pdf]), isNull);
      await _settle(chat);
      expect(chat.selected.messages.last.error, contains('上传超过'));
      expect(chats, 0);
      expect(chat.retry(), isNull);
      await _settle(chat);
      expect(chat.selected.messages.last.error, contains('无法解析'));
      expect(chats, 0);
      expect(chat.retry(), isNull);
      await _settle(chat);
      expect(chat.selected.messages.last.error, contains('PDF 已解析，聊天请求失败'));
      chat.dispose();
      chat = await ChatController.restore(repository);
      addTearDown(chat.dispose);
      expect(chat.retry(), isNull);
      await _settle(chat);
      expect(chat.send('继续读这份文档'), isNull);
      await _settle(chat);
      expect(uploads, 3);
      expect(chats, 3);
      final multipart = requests.first.body;
      expect(multipart, contains('rich_layout_recognition'));
      expect(
        multipart.indexOf('name="purpose"'),
        lessThan(multipart.indexOf('name="file"')),
      );
      for (final request in requests.where(
        (item) => item.path.endsWith('/chat/completions'),
      )) {
        final body = jsonDecode(request.body) as Map;
        expect(
          body['messages'][0]['content'],
          contains(equals({'type': 'file', 'file_id': 'file-api-valid'})),
        );
      }
      expect(chat.selected.messages.first.attachments.single.id, pdf.id);
    },
  );

  test(
    'migrates a unique 1.1 compression default and persists global settings',
    () async {
      final source = provider();
      FlutterSecureStorage.setMockInitialValues({
        'chat_api_settings': jsonEncode({
          'providers': [
            {
              ...source.toJson(),
              'models': [
                {
                  'name': flash.name,
                  'protocol': 'chatCompletions',
                  'thinking': 'deepSeek',
                  'efforts': [],
                  'streamUsage': false,
                  'images': true,
                  'pdf': false,
                  'webSearch': false,
                  'compressionThreshold': 4321,
                },
              ],
            },
          ],
          'defaultProvider': source.id,
          'defaultModel': flash.name,
        }),
      });
      await repository.saveChats((
        selectedId: 'existing',
        sessions: [
          ChatSession(
            id: 'existing',
            updatedAt: DateTime(2026),
            messages: [
              for (var round = 0; round < 4; round++) ...[
                ChatMessage(MessageRole.user, '前文问题 $round'.padRight(120, 'x')),
                ChatMessage(
                  MessageRole.assistant,
                  '前文回答 $round'.padRight(120, 'x'),
                ),
              ],
            ],
          ),
        ],
      ));
      var chat = await ChatController.restore(repository);
      expect(chat.compressionThreshold, 4321);
      expect(chat.conversationSettings.autoCompress, isFalse);
      await chat.saveConfiguration(chat.configuration);
      await chat.saveConversationSettings(
        const ConversationSettings(autoCompress: true, manualThreshold: 5000),
      );
      await chat.retrySave();
      chat.dispose();
      chat = await ChatController.restore(repository);
      addTearDown(chat.dispose);
      expect(chat.conversationSettings.autoCompress, isTrue);
      expect(chat.compressionThreshold, 5000);
      await chat.saveConversationSettings(
        const ConversationSettings(autoCompress: true),
      );
      expect(chat.compressionThreshold, isNull);
      await chat.saveConversationSettings(
        const ConversationSettings(autoCompress: true, manualThreshold: 4321),
      );
      expect(chat.compressionThreshold, 4321);
      expect(
        chat.connection?.model.supportedEfforts,
        contains(ReasoningEffort.maximum),
      );
      expect(chat.send('触发压缩'.padRight(17400, 'x')), isNull);
      await _settle(chat);
      expect(chat.selected.summary?.coveredMessages, 2);
      expect(requests, hasLength(2));
      expect(requests.last.body, contains('以下是此前对话的摘要'));
    },
  );
}

Future<void> _settle(ChatController chat) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (chat.isGenerating && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(chat.isGenerating, isFalse);
  await chat.retrySave();
}

Future<void> _answer(HttpResponse response) => _json(response, {
  'choices': [
    {
      'message': {'content': '普通答复'},
    },
  ],
});

Future<void> _json(HttpResponse response, Map body, {int status = 200}) async {
  response.statusCode = status;
  response.headers.contentType = ContentType.json;
  response.write(jsonEncode(body));
  await response.close();
}
