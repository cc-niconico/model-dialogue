import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:chat_app/data/chat_api.dart';
import 'package:chat_app/data/chat_models.dart';
import 'package:chat_app/data/chat_repository.dart';
import 'package:chat_app/ui/chat/chat_controller.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

typedef CapturedRequest = ({
  Uri uri,
  String? authorization,
  Map<String, dynamic> body,
});

void main() {
  late Directory directory;
  late ChatRepository repository;
  late HttpServer server;
  late String address;
  late List<CapturedRequest> requests;
  late Future<void> Function(HttpResponse, CapturedRequest) respond;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('chat_v11_');
    FlutterSecureStorage.setMockInitialValues({});
    repository = ChatRepository(directory, const FlutterSecureStorage());
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    address = 'http://127.0.0.1:${server.port}';
    requests = [];
    respond = (response, _) => _chatReply(response);
    server.listen((request) async {
      final body = jsonDecode(await utf8.decoder.bind(request).join());
      if (body is Map &&
          (body.containsKey('max_tokens') ||
              body.containsKey('max_output_tokens') ||
              body.containsKey('max_completion_tokens'))) {
        request.response.statusCode = 204;
        await request.response.close();
        return;
      }
      final captured = (
        uri: request.uri,
        authorization: request.headers.value(HttpHeaders.authorizationHeader),
        body: body as Map<String, dynamic>,
      );
      requests.add(captured);
      await respond(request.response, captured);
    });
  });

  tearDown(() async {
    await server.close(force: true);
    await repository.loadChats();
    await directory.delete(recursive: true);
  });

  test(
    'reads v1 storage and preserves model choices, time and usage',
    () async {
      FlutterSecureStorage.setMockInitialValues({
        'chat_api_settings': jsonEncode({
          'address': '$address/legacy/v1',
          'key': 'legacy-key',
          'model': 'legacy-model',
        }),
      });
      await File('${directory.path}/chats.json').writeAsString(
        jsonEncode({
          'selectedId': 'old',
          'sessions': [
            {
              'id': 'old',
              'updatedAt': DateTime(2025).toIso8601String(),
              'title': '旧会话',
              'systemPrompt': '旧提示词',
              'messages': [
                {'role': 'user', 'text': '旧问题'},
                {'role': 'assistant', 'text': '旧回复', 'status': 'complete'},
              ],
            },
          ],
        }),
      );

      final chat = await ChatController.restore(repository);
      addTearDown(chat.dispose);
      expect(chat.connection?.model.name, 'legacy-model');
      expect(chat.selected.messages.first.createdAt, isNull);
      await _send(chat, '我还可以接着问吗');
      expect(requests.single.uri.path, '/legacy/v1/chat/completions');
      expect(requests.single.authorization, 'Bearer legacy-key');
      expect(requests.single.body['messages'], [
        {'role': 'system', 'content': '旧提示词'},
        {'role': 'user', 'content': '旧问题'},
        {'role': 'assistant', 'content': '旧回复'},
        {'role': 'user', 'content': '我还可以接着问吗'},
      ]);
      expect(chat.selected.messages.last.usage, isNull);

      const reasoningModel = ModelConfig(
        name: 'reasoning',
        thinking: ThinkingStyle.openAi,
        efforts: [ReasoningEffort.high],
        streamUsage: true,
      );
      const textModel = ModelConfig(name: 'plain');
      final provider = ProviderConfig(
        id: 'new',
        name: '另一服务商',
        address: '$address/new/v1',
        key: 'other-key',
        models: const [reasoningModel, textModel],
      );
      await chat.saveConfiguration(
        ApiConfiguration(
          providers: [...chat.configuration.providers, provider],
          defaultModel: (providerId: provider.id, modelName: textModel.name),
        ),
      );
      chat.newSession();
      expect(chat.connection?.model.name, 'plain');
      final plainSession = chat.selected.id;
      chat.select('old');
      expect(chat.connection?.model.name, 'legacy-model');

      respond = (response, request) =>
          _chatReply(response, usage: request.body['stream_options'] != null);
      chat.chooseModel((
        providerId: provider.id,
        modelName: reasoningModel.name,
      ));
      chat.setEffort(ReasoningEffort.high);
      await _send(chat, '开始推理');
      expect(requests.last.uri.path, '/new/v1/chat/completions');
      expect(requests.last.authorization, 'Bearer other-key');
      expect(requests.last.body['reasoning_effort'], 'high');
      expect(requests.last.body['stream_options'], {'include_usage': true});
      final before = chat.selected.messages.last;
      expect(before.usage?.input, 113);
      expect(before.usage?.output, 29);
      expect(before.createdAt, isNotNull);
      await repository.loadChats();

      final reopened = await ChatController.restore(repository);
      addTearDown(reopened.dispose);
      expect(reopened.selected.messages.last.createdAt, before.createdAt);
      expect(reopened.selected.messages.last.usage?.input, 113);
      expect(reopened.selected.effort, ReasoningEffort.high);
      expect(reopened.configuration.providers, hasLength(2));

      reopened.setEffort(null);
      await _send(reopened, '使用默认档位');
      expect(requests.last.body, isNot(contains('reasoning_effort')));
      reopened.select(plainSession);
      expect(reopened.connection?.model.name, 'plain');
      reopened.setEffort(ReasoningEffort.high);
      await _send(reopened, '普通聊天');
      expect(requests.last.body['model'], 'plain');
      expect(requests.last.body, isNot(contains('reasoning_effort')));
      expect(requests.last.body, isNot(contains('stream_options')));
      expect(reopened.selected.messages.last.usage, isNull);
    },
  );

  test('compresses incrementally and preserves previous summary on failure or cancellation', () async {
    final hold = Completer<void>();
    addTearDown(() {
      if (!hold.isCompleted) hold.complete();
    });
    var mode = 'normal';
    respond = (response, request) async {
      final messages = request.body['messages'] as List;
      final system = messages.first['content'] as String;
      if (!system.startsWith('把提供的历史对话')) {
        return _chatReply(response);
      }
      if (mode == 'failed') {
        response.statusCode = 503;
        await response.close();
      } else if (mode == 'hold') {
        _events(response);
        _event(response, {
          'choices': [
            {
              'delta': {'content': '不应写入的部分'},
            },
          ],
        });
        await response.flush();
        await hold.future;
      } else {
        await _chatReply(response, text: '历史确认：会议在星期四，编号 2048。');
      }
    };
    final chat = await ChatController.restore(repository);
    addTearDown(chat.dispose);
    await chat.saveConfiguration(
      _configuration(address, const [
        ModelConfig(name: 'small-context', compressionThreshold: 256),
      ]),
    );
    await chat.setSystemPrompt('只用中文回答');
    for (var turn = 0; turn < 4; turn++) {
      await _send(chat, '第 $turn 轮，编号 2048。${'待核对' * 100}');
    }
    expect(chat.selected.summary, isNull);
    expect(chat.canCompress, isTrue);
    chat.compress();
    await _idle(chat);
    final summary = chat.selected.summary!;
    expect(summary.coveredMessages, 2);
    expect(chat.selected.messages.first.text, contains('第 0 轮'));
    expect(chat.selected.messages, hasLength(8));
    final originalLength = jsonEncode(requests[3].body['messages']).length;

    await _send(chat, '历史编号是什么？');
    final compressed = requests.last.body['messages'] as List;
    expect(compressed.first['content'], '只用中文回答');
    expect(compressed[1]['content'], contains('编号 2048'));
    expect(compressed[2]['content'], contains('第 1 轮'));
    expect(jsonEncode(compressed), isNot(contains('第 0 轮')));
    expect(jsonEncode(compressed).length, lessThan(originalLength + 180));

    await chat.saveConversationSettings(
      const ConversationSettings(autoCompress: true, manualThreshold: 256),
    );
    mode = 'failed';
    await _send(chat, '第六问');
    expect(chat.selected.messages.last.status, ReplyStatus.failed);
    expect(chat.selected.messages.last.error, contains('自动压缩失败'));
    expect(chat.selected.summary!.text, summary.text);
    expect(chat.selected.summary!.coveredMessages, 2);

    mode = 'hold';
    final beforeStop = requests.length;
    chat.retry();
    await _wait(() => requests.length > beforeStop);
    expect(chat.isCompressing, isTrue);
    chat.stop();
    expect(chat.selected.messages.last.status, ReplyStatus.stopped);
    expect(chat.selected.summary!.coveredMessages, 2);
    hold.complete();

    mode = 'normal';
    chat.retry();
    await _idle(chat);
    expect(chat.selected.messages.last.status, ReplyStatus.complete);
    expect(chat.selected.summary!.coveredMessages, 4);
    final automaticSummaryRequest =
        requests[requests.length - 2].body['messages'] as List;
    expect(automaticSummaryRequest.last['content'], contains('已有摘要'));
    expect(automaticSummaryRequest.last['content'], contains('第 1 轮'));
    expect(automaticSummaryRequest.last['content'], isNot(contains('第 0 轮')));
    final automaticReply = requests.last.body['messages'] as List;
    expect(automaticReply.last['content'], '第六问');
    await repository.loadChats();
    final reopened = await ChatController.restore(repository);
    addTearDown(reopened.dispose);
    expect(reopened.selected.summary!.coveredMessages, 4);
    expect(reopened.selected.messages, hasLength(12));
    expect(reopened.conversationSettings.autoCompress, isTrue);
  });

  test(
    'sends Responses attachments and search, handles retry and saves citations',
    () async {
      const media = ModelConfig(
        name: 'multimodal',
        protocol: ApiProtocol.responses,
        images: true,
        pdf: true,
        webSearch: true,
        thinking: ThinkingStyle.openAi,
        efforts: [ReasoningEffort.low],
      );
      final chat = await ChatController.restore(repository);
      addTearDown(chat.dispose);
      final config = _configuration(address, const [
        media,
        ModelConfig(name: 'text'),
      ]);
      await chat.saveConfiguration(config);
      chat.setSearch(true);
      chat.setEffort(ReasoningEffort.low);

      final png = await chat.addAttachment(
        'photo.png',
        AttachmentKind.png,
        Uint8List.fromList([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
      );
      final jpeg = await chat.addAttachment(
        'removed.jpg',
        AttachmentKind.jpeg,
        Uint8List.fromList([0xff, 0xd8, 0xff]),
      );
      final pdf = await chat.addAttachment(
        'note.pdf',
        AttachmentKind.pdf,
        Uint8List.fromList(ascii.encode('%PDF-1.7')),
      );
      expect(
        () => chat.addAttachment('bad.png', AttachmentKind.png, Uint8List(8)),
        throwsA(isA<ChatApiException>()),
      );
      expect(
        () => chat.addAttachment(
          'too-big.png',
          AttachmentKind.png,
          Uint8List(ChatAttachment.maxSize + 1),
        ),
        throwsA(isA<ChatApiException>()),
      );
      await chat.discardAttachment(jpeg);
      await expectLater(
        repository.readAttachment(jpeg),
        throwsA(isA<FileSystemException>()),
      );

      respond = (response, _) async {
        response.statusCode = 503;
        await response.close();
      };
      expect(chat.send('图片和文件里有什么？', [png, pdf]), isNull);
      await _idle(chat);
      expect(chat.selected.messages.last.status, ReplyStatus.failed);
      final sent = requests.last;
      expect(sent.uri.path, '/v1/responses');
      expect(sent.body['tools'], [
        {'type': 'web_search'},
      ]);
      expect(sent.body['reasoning'], {'effort': 'low'});
      expect(sent.body['store'], false);
      final content = (sent.body['input'] as List).last['content'] as List;
      expect(content.map((part) => part['type']), [
        'input_text',
        'input_image',
        'input_file',
      ]);
      expect(content[1]['image_url'], startsWith('data:image/png;base64,'));
      expect(content[2]['filename'], 'note.pdf');
      expect(
        content[2]['file_data'],
        startsWith('data:application/pdf;base64,'),
      );
      expect(jsonEncode(sent.body), isNot(contains('removed.jpg')));

      chat.chooseModel((providerId: 'test', modelName: 'text'));
      expect(chat.retry(), contains('当前模型不支持'));
      expect(chat.send('附件发不出去时保留草稿', [pdf]), contains('当前模型不支持'));
      expect(chat.selected.messages, hasLength(2));
      chat.chooseModel((providerId: 'test', modelName: 'multimodal'));
      chat.setSearch(true);

      respond = (response, request) async {
        final isSearch = request.body['tools'] != null;
        _events(response);
        if (isSearch) {
          _event(response, {'type': 'response.web_search_call.completed'});
        }
        _event(response, {
          'type': 'response.output_text.delta',
          'delta': '# 结果\n\n**星期四**',
        });
        _event(response, {
          'type': 'response.completed',
          'response': {
            'usage': {'input_tokens': 341, 'output_tokens': 47},
            'output': [
              {
                'type': 'message',
                'content': [
                  {
                    'type': 'output_text',
                    'text': '# 结果\n\n**星期四**',
                    'annotations': [
                      if (isSearch)
                        {
                          'type': 'url_citation',
                          'url': 'https://example.com/source',
                          'title': '原始资料',
                        },
                      {
                        'type': 'url_citation',
                        'url': 'file:///secret',
                        'title': '无效来源',
                      },
                    ],
                  },
                ],
              },
            ],
          },
        });
        await response.close();
      };
      expect(chat.retry(), isNull);
      await _idle(chat);
      final reply = chat.selected.messages.last;
      expect(chat.selected.messages, hasLength(2));
      expect(reply.searched, isTrue);
      expect(reply.sources.single.url, 'https://example.com/source');
      expect(reply.text, '# 结果\n\n**星期四**');
      expect(reply.usage?.output, 47);

      chat.setSearch(false);
      final supportedJpeg = await chat.addAttachment(
        'photo.jpg',
        AttachmentKind.jpeg,
        Uint8List.fromList([0xff, 0xd8, 0xff]),
      );
      expect(chat.send('', [supportedJpeg]), isNull);
      await _idle(chat);
      expect(requests.last.body, isNot(contains('tools')));
      expect(
        ((requests.last.body['input'] as List).last['content'] as List)
            .single['image_url'],
        startsWith('data:image/jpeg;base64,'),
      );
      expect(chat.selected.messages.last.searched, isFalse);
      await repository.loadChats();
      final reopened = await ChatController.restore(repository);
      addTearDown(reopened.dispose);
      expect(
        reopened.selected.messages.first.attachments.map((item) => item.name),
        ['photo.png', 'note.pdf'],
      );
      expect(reopened.selected.messages[1].sources.single.title, '原始资料');
      expect(await repository.readAttachment(pdf), isNotEmpty);
    },
  );

  test(
    'passes DeepSeek thinking toggles and requests default when unset',
    () async {
      final configuration = _configuration(address, const [
        ModelConfig(name: 'deepseek-flash', thinking: ThinkingStyle.deepSeek),
      ]);
      final chat = await ChatController.restore(repository);
      addTearDown(chat.dispose);
      await chat.saveConfiguration(configuration);
      await _send(chat, '默认');
      expect(requests.last.body, isNot(contains('thinking')));
      chat.setEffort(ReasoningEffort.high);
      await _send(chat, '高');
      expect(requests.last.body['thinking'], {'type': 'enabled'});
      expect(requests.last.body['reasoning_effort'], 'high');
      chat.setEffort(ReasoningEffort.off);
      await _send(chat, '关闭');
      expect(requests.last.body['thinking'], {'type': 'disabled'});
      expect(requests.last.body, isNot(contains('reasoning_effort')));
      expect(ChatApi.sourceUri('javascript:alert(1)'), isNull);
    },
  );
}

ApiConfiguration _configuration(String address, List<ModelConfig> models) =>
    ApiConfiguration(
      providers: [
        ProviderConfig(
          id: 'test',
          name: '测试服务商',
          address: '$address/v1',
          key: 'mock-key',
          models: models,
        ),
      ],
    );

Future<void> _send(ChatController chat, String text) async {
  expect(chat.send(text), isNull);
  await _idle(chat);
}

Future<void> _idle(ChatController chat) => _wait(() => !chat.isGenerating);

Future<void> _wait(bool Function() ready) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!ready()) {
    if (DateTime.now().isAfter(deadline)) fail('Timed out waiting for request');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void _events(HttpResponse response) {
  response.bufferOutput = false;
  response.headers.contentType = ContentType(
    'text',
    'event-stream',
    charset: 'utf-8',
  );
}

void _event(HttpResponse response, Map<String, Object> payload) =>
    response.write('data: ${jsonEncode(payload)}\n\n');

Future<void> _chatReply(
  HttpResponse response, {
  String text = '已收到。',
  bool usage = false,
}) async {
  _events(response);
  _event(response, {
    'choices': [
      {
        'delta': {'content': text},
        'finish_reason': 'stop',
      },
    ],
  });
  if (usage) {
    _event(response, {
      'choices': [],
      'usage': {'prompt_tokens': 113, 'completion_tokens': 29},
    });
  }
  response.write('data: [DONE]\n\n');
  await response.close();
}
