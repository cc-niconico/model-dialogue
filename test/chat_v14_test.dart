import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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
  late Future<void> Function(HttpResponse, Map<String, dynamic>) reply;

  Future<ChatController> open(
    ModelConfig model, {
    bool deepSeek = false,
  }) async {
    await repository.saveConfiguration(
      ApiConfiguration(
        providers: [
          ProviderConfig(
            id: 'fixture',
            name: 'Fixture',
            key: 'fixture-only',
            address: 'http://127.0.0.1:${server.port}/v1',
            models: [model],
            deepSeekCompatible: deepSeek,
            deepSeekTitle: deepSeek,
          ),
        ],
        defaultModel: (providerId: 'fixture', modelName: model.name),
      ),
    );
    final chat = await ChatController.restore(repository);
    addTearDown(chat.dispose);
    return chat;
  }

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    directory = await Directory.systemTemp.createTemp('chat_v14_');
    repository = ChatRepository(directory, const FlutterSecureStorage());
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    requests = [];
    server.listen((request) async {
      final body = jsonDecode(
        await utf8.decoder.bind(request).join(),
      ) as Map<String, dynamic>;
      requests.add(body);
      try {
        await reply(request.response, body);
      } on HttpException {
        // A stopped reply or deleted session can disconnect mid-stream.
      }
    });
  });

  tearDown(() async {
    await server.close(force: true);
    await repository.loadChats();
    await directory.delete(recursive: true);
  });

  test('preserves DeepSeek reasoning without search and requests a native title only on the first turn', () async {
    final release = Completer<void>();
    addTearDown(() {
      if (!release.isCompleted) release.complete();
    });
    reply = (response, body) async {
      _sse(response);
      if (body.containsKey('title')) {
        _delta(response, {'reasoning_content': '先核对'});
        await response.flush();
        await release.future;
        _delta(response, {
          'reasoning_content': '数字',
          'content': '首轮正文',
          'title': '核对数字',
        }, finish: true);
      } else {
        _delta(
          response,
          {'reasoning_content': '检索前'},
          toolEvent: {'type': 'step_reasoning_done', 'step': 0},
        );
        _delta(response, {'reasoning_content': '检索后', 'content': '追问正文'});
        _delta(response, {
          'server_tool_calls': [
            {'step': 0, 'reasoning_content': '检索前', 'calls': []},
          ],
        }, finish: true);
      }
      response.write('data: [DONE]\n\n');
      await response.close();
    };
    final chat = await open(
      const ModelConfig(name: 'deepseek-flash', webSearch: true),
      deepSeek: true,
    );
    expect(chat.send('第一个问题'), isNull);
    await _until(() => chat.liveReply?.reasoning?.text == '先核对');
    expect(chat.liveReply?.text, isEmpty);
    expect(chat.selected.title, '第一个问题');
    expect(requests.single['title'], {'enabled': true});
    expect(requests.single.containsKey('tools'), isFalse);
    release.complete();
    await _until(() => !chat.isGenerating);
    expect(chat.selected.title, '核对数字');
    expect(chat.selected.messages.last.reasoning?.text, '先核对数字');
    expect(chat.selected.messages.last.text, '首轮正文');

    chat.setSearch(true);
    expect(chat.send('联网追问'), isNull);
    await _until(() => !chat.isGenerating);
    expect(requests.last.containsKey('title'), isFalse);
    final history = (requests.last['messages'] as List)[1] as Map;
    expect(history['reasoning_content'], '先核对数字');
    final reopened = await ChatController.restore(repository);
    addTearDown(reopened.dispose);
    expect(reopened.selected.title, '核对数字');
    expect(reopened.selected.messages.last.reasoning?.text, '检索前\n\n检索后');
    expect(reopened.selected.messages.last.deepSeekSearch?.reasoning, '检索后');
    expect(reopened.selected.messages.last.deepSeekSearch?.calls, hasLength(1));
  });

  test(
    'streams Responses summary without duplicating done and final events',
    () async {
      final release = Completer<void>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      reply = (response, body) async {
        if (body['stream'] == false) {
          expect(body['max_output_tokens'], 256);
          return _json(response, {
            'status': 'completed',
            'output': [_output('接口摘要标题')],
          });
        }
        _sse(response);
        _event(response, {
          'type': 'response.reasoning_summary_text.delta',
          'output_index': 0,
          'summary_index': 0,
          'delta': '概要',
        });
        await response.flush();
        await release.future;
        _event(response, {
          'type': 'response.reasoning_summary_text.done',
          'output_index': 0,
          'summary_index': 0,
          'text': '概要一',
        });
        _event(response, {
          'type': 'response.reasoning_summary_text.delta',
          'output_index': 0,
          'summary_index': 1,
          'delta': '概要二',
        });
        _event(response, {
          'type': 'response.output_text.delta',
          'delta': '独立正文',
        });
        _event(response, {
          'type': 'response.completed',
          'response': {
            'output': [
              {
                'type': 'reasoning',
                'summary': [
                  {'type': 'summary_text', 'text': '概要一'},
                  {'type': 'summary_text', 'text': '概要二'},
                ],
              },
              _output('独立正文'),
            ],
          },
        });
        await response.close();
      };
      final chat = await open(
        const ModelConfig(
          name: 'fixture-responses',
          protocol: ApiProtocol.responses,
          reasoningSummary: true,
        ),
      );
      expect(chat.send('摘要测试'), isNull);
      await _until(() => chat.liveReply?.reasoning?.text == '概要');
      expect(requests.first['reasoning'], {'summary': 'auto'});
      expect(chat.liveReply?.reasoning?.kind, ReasoningKind.summary);
      release.complete();
      await _until(() => chat.selected.title == '接口摘要标题');
      final message = chat.selected.messages.last;
      expect(message.reasoning?.text, '概要一\n\n概要二');
      expect(message.text, '独立正文');
      expect(requests.last.containsKey('reasoning'), isFalse);
      expect(requests.last['store'], isFalse);
    },
  );

  test('isolates delayed titles by session, skips failed turns and preserves fallbacks', () async {
    final lateTitle = Completer<void>();
    final deletedTitle = Completer<void>();
    final stopped = Completer<void>();
    addTearDown(() {
      for (final gate in [lateTitle, deletedTitle, stopped]) {
        if (!gate.isCompleted) gate.complete();
      }
    });
    reply = (response, body) async {
      final last = (body['messages'] as List).last['content'];
      if (body['stream'] == false) {
        final firstTurn = jsonDecode(last as String) as Map;
        final question = firstTurn['question'];
        if (question == 'keep temporary') {
          response.statusCode = 500;
          return response.close();
        }
        if (question == 'delete me') {
          await deletedTitle.future;
          return _json(response, _completion('deleted title'));
        }
        if (question == 'stop and retry') {
          return _json(response, _completion('   '));
        }
        expect(firstTurn['files'], ['notes.txt']);
        expect(firstTurn['answer'], 'first answer');
        expect(question, '');
        await lateTitle.future;
        return _json(response, _completion('Document discussion'));
      }
      if (last == 'stop and retry' &&
          requests
                  .where((r) => (r['messages'] as List).last['content'] == last)
                  .length ==
              1) {
        _sse(response);
        _delta(response, {'content': 'partial'});
        await response.flush();
        await stopped.future;
        return response.close();
      }
      return _json(response, _completion('first answer'));
    };
    final chat = await open(const ModelConfig(name: 'fixture'));
    final first = chat.selected;
    final notes = await chat.addAttachment(
      'notes.txt',
      AttachmentKind.txt,
      Uint8List.fromList(utf8.encode('private fixture bytes')),
    );
    expect(chat.send('', [notes]), isNull);
    await _until(() => requests.length >= 2 && !chat.isGenerating);
    expect(first.title, 'notes.txt');
    expect(
      jsonEncode(requests.last).contains('private fixture bytes'),
      isFalse,
    );
    expect(chat.send('follow up without waiting'), isNull);
    await _until(() => !chat.isGenerating);
    chat.newSession();
    final second = chat.selected;
    expect(chat.send('keep temporary'), isNull);
    await _until(() => requests.length >= 5 && !chat.isGenerating);
    lateTitle.complete();
    await _until(() => first.title == 'Document discussion');
    expect(second.title, 'keep temporary');

    chat.newSession();
    final removed = chat.selected;
    expect(chat.send('delete me'), isNull);
    await _until(() => requests.length >= 7 && !chat.isGenerating);
    await chat.deleteSession(removed.id);
    deletedTitle.complete();
    chat.newSession();
    expect(chat.send('stop and retry'), isNull);
    await _until(() => chat.liveReply?.text == 'partial');
    chat.stop();
    stopped.complete();
    expect(chat.selected.title, 'stop and retry');
    expect(chat.selected.messages.last.status, ReplyStatus.stopped);
    expect(requests, hasLength(8));
    expect(chat.retry(), isNull);
    await _until(() => requests.length >= 10 && !chat.isGenerating);
    expect(chat.selected.title, 'stop and retry');
    final reopened = await ChatController.restore(repository);
    addTearDown(reopened.dispose);
    expect(
      reopened.sessions.any((session) => session.id == removed.id),
      isFalse,
    );
    expect(
      reopened.sessions.map((session) => session.title),
      containsAll(['Document discussion', 'keep temporary', 'stop and retry']),
    );
  });

  test('fresh compression starts on and stored switches, summaries and supplements migrate', () async {
    final fresh = await ChatController.restore(repository);
    expect(fresh.conversationSettings.autoCompress, isTrue);
    fresh.dispose();
    const model = ModelConfig(name: 'fixture', contextLimit: 5000);
    reply = (response, _) => _json(response, _completion('answer'));
    final seed = await open(model);
    seed.selected.summary = const ContextSummary('legacy summary', 0);
    await seed.setSystemPrompt('legacy supplement');
    for (final enabled in [true, false]) {
      await seed.saveConversationSettings(
        ConversationSettings(
          systemPrompt: 'global prompt',
          autoCompress: enabled,
          manualThreshold: 3456,
        ),
      );
      final migrated = await ChatController.restore(repository);
      expect(migrated.conversationSettings.autoCompress, enabled);
      expect(migrated.compressionThreshold, 3456);
      expect(migrated.selected.summary?.text, 'legacy summary');
      expect(migrated.selected.systemPrompt, 'legacy supplement');
      migrated.dispose();
    }
    expect(seed.send('with legacy prompt'), isNull);
    await _until(() => !seed.isGenerating);
    expect(
      (requests.first['messages'] as List).first['content'],
      'global prompt\n\nlegacy supplement',
    );
    await seed.clearSystemPrompt(seed.selected.id);
    expect(seed.send('no legacy prompt'), isNull);
    await _until(() => !seed.isGenerating);
    final followUp = requests.where((body) => body['stream'] == true).last;
    expect((followUp['messages'] as List).first['content'], 'global prompt');
    final reopened = await ChatController.restore(repository);
    addTearDown(reopened.dispose);
    expect(reopened.selected.systemPrompt, isEmpty);
    expect(reopened.selected.summary?.text, 'legacy summary');
  });
}

Future<void> _until(bool Function() done) async {
  final deadline = Stopwatch()..start();
  while (!done()) {
    if (deadline.elapsed > const Duration(seconds: 5)) {
      fail('Timed out waiting for the fixture.');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void _sse(HttpResponse response) {
  response.bufferOutput = false;
  response.headers.contentType = ContentType(
    'text',
    'event-stream',
    charset: 'utf-8',
  );
}

void _event(HttpResponse response, Map<String, Object> data) {
  response.write('data: ${jsonEncode(data)}\n\n');
}

void _delta(
  HttpResponse response,
  Map<String, Object> delta, {
  bool finish = false,
  Map<String, Object>? toolEvent,
}) {
  _event(response, {
    'choices': [
      {
        'delta': delta,
        if (finish) 'finish_reason': 'stop',
        'server_tool_event': ?toolEvent,
      },
    ],
  });
}

Future<void> _json(HttpResponse response, Map<String, Object> data) async {
  response.headers.contentType = ContentType.json;
  response.write(jsonEncode(data));
  await response.close();
}

Map<String, Object> _completion(String answer) => {
  'choices': [
    {
      'message': {'content': answer},
      'finish_reason': 'stop',
    },
  ],
};

Map<String, Object> _output(String text) => {
  'type': 'message',
  'content': [
    {'type': 'output_text', 'text': text},
  ],
};
