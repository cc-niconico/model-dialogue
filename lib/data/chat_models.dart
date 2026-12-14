import 'dart:convert';

enum ApiProtocol {
  chatCompletions('Chat Completions'),
  responses('Responses');

  const ApiProtocol(this.label);

  final String label;
}

class ApiSettings {
  const ApiSettings({
    required this.address,
    required this.key,
    required this.model,
  });

  final String address;
  final String key;
  final String model;

  static Uri? completionUri(String input) =>
      endpoint(input, ApiProtocol.chatCompletions);

  static Uri? endpoint(String input, ApiProtocol protocol) => routeUri(
    input,
    protocol == ApiProtocol.responses ? 'responses' : 'chat/completions',
  );

  static Uri? routeUri(String input, String route) {
    final uri = Uri.tryParse(input.trim());
    if (uri == null ||
        (uri.scheme != 'https' && uri.scheme != 'http') ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment) {
      return null;
    }
    final base = uri.path
        .replaceFirst(RegExp(r'/+$'), '')
        .replaceFirst(
          RegExp(r'/(chat/completions|responses|models|files)$'),
          '',
        );
    final prefix =
        base.isEmpty &&
            uri.path.replaceAll('/', '').isEmpty &&
            !isOfficialDeepSeek(input)
        ? '/v1'
        : base;
    return uri.replace(path: '$prefix/$route');
  }

  static bool isOfficialDeepSeek(String input) {
    final uri = Uri.tryParse(input.trim());
    return uri?.scheme == 'https' &&
        uri?.host == 'api.deepseek.com' &&
        uri?.port == 443;
  }

  static bool isOfficialOpenAi(String input) {
    final uri = Uri.tryParse(input.trim());
    return uri?.scheme == 'https' &&
        uri?.host == 'api.openai.com' &&
        uri?.port == 443;
  }

  Map<String, String> toJson() => {
    'address': address,
    'key': key,
    'model': model,
  };

  factory ApiSettings.fromJson(Map<String, dynamic> json) => ApiSettings(
    address: json['address'] as String,
    key: json['key'] as String,
    model: json['model'] as String,
  );
}

enum ThinkingStyle {
  none('不支持'),
  openAi('OpenAI'),
  deepSeek('DeepSeek Chat Completions');

  const ThinkingStyle(this.label);
  final String label;
}

enum ReasoningEffort {
  off('关闭', 'none'),
  minimal('极低', 'minimal'),
  low('低', 'low'),
  medium('中', 'medium'),
  high('高', 'high'),
  xhigh('极高', 'xhigh'),
  maximum('最大', 'max');

  const ReasoningEffort(this.label, this.value);
  final String label;
  final String value;
}

enum Capability {
  supported('支持'),
  unsupported('不支持'),
  unknown('未确认');

  const Capability(this.label);
  final String label;

  static Capability read(bool? value) => switch (value) {
    true => supported,
    false => unsupported,
    null => unknown,
  };
}

class ModelConfig {
  const ModelConfig({
    required this.name,
    this.displayName = '',
    this.contextLimit,
    this.protocol = ApiProtocol.chatCompletions,
    this.thinking = ThinkingStyle.none,
    List<ReasoningEffort>? efforts,
    this.streamUsage = false,
    bool? images,
    bool? pdf,
    bool? webSearch,
    this.thinkingConfirmed,
    this.reasoningSummary,
    this.compressionThreshold = 16000,
  }) : efforts =
           efforts ??
           (thinking == ThinkingStyle.deepSeek
               ? const [
                   ReasoningEffort.low,
                   ReasoningEffort.high,
                   ReasoningEffort.maximum,
                 ]
               : const []),
       imageSupport = images,
       pdfSupport = pdf,
       searchSupport = webSearch;

  final String name;
  final String displayName;
  final int? contextLimit;
  String get label => displayName.isEmpty ? name : displayName;
  final ApiProtocol protocol;
  final ThinkingStyle thinking;
  final List<ReasoningEffort> efforts;
  final bool streamUsage;
  final bool? imageSupport;
  final bool? pdfSupport;
  final bool? searchSupport;
  final bool? thinkingConfirmed;
  final bool? reasoningSummary;
  bool get images => imageSupport == true;
  bool get pdf => pdfSupport == true;
  bool get webSearch => searchSupport == true;
  final int compressionThreshold;

  bool get canSearch => protocol == ApiProtocol.responses && webSearch;

  List<ReasoningEffort> get supportedEfforts {
    if (thinking == ThinkingStyle.none) return const [];
    if (thinking == ThinkingStyle.deepSeek &&
        protocol == ApiProtocol.chatCompletions) {
      return [
        ReasoningEffort.off,
        ...efforts.where((item) => item != ReasoningEffort.off),
      ];
    }
    return efforts;
  }

  bool accepts(AttachmentKind kind) => switch (kind) {
    AttachmentKind.png || AttachmentKind.jpeg => images,
    AttachmentKind.pdf => pdf,
    AttachmentKind.txt || AttachmentKind.md || AttachmentKind.csv => true,
    AttachmentKind.docx || AttachmentKind.xlsx || AttachmentKind.pptx => false,
  };

  Map<String, Object?> toJson() => {
    'name': name,
    'displayName': displayName,
    'contextLimit': contextLimit,
    'protocol': protocol.name,
    'thinking': thinking.name,
    'efforts': efforts.map((item) => item.name).toList(),
    'streamUsage': streamUsage,
    'images': imageSupport,
    'pdf': pdfSupport,
    'webSearch': searchSupport,
    'thinkingConfirmed': thinkingConfirmed,
    'reasoningSummary': ?reasoningSummary,
  };

  factory ModelConfig.fromJson(
    Map<String, dynamic> json, {
    bool legacyDeepSeekTools = false,
  }) => ModelConfig(
    name: json['name'] as String,
    displayName: json['displayName'] as String? ?? '',
    contextLimit: json['contextLimit'] as int?,
    protocol: ApiProtocol.values.byName(json['protocol'] as String),
    thinking: ThinkingStyle.values.byName(json['thinking'] as String),
    efforts:
        (json['efforts'] as List).isEmpty &&
            json.containsKey('compressionThreshold') &&
            json['thinking'] == 'deepSeek'
        ? const [
            ReasoningEffort.low,
            ReasoningEffort.high,
            ReasoningEffort.maximum,
          ]
        : (json['efforts'] as List)
              .map((item) => ReasoningEffort.values.byName(item as String))
              .toList(),
    streamUsage: json['streamUsage'] as bool,
    images: json['images'] as bool?,
    pdf: legacyDeepSeekTools ? true : json['pdf'] as bool?,
    webSearch: legacyDeepSeekTools ? true : json['webSearch'] as bool?,
    thinkingConfirmed:
        json['thinkingConfirmed'] as bool? ??
        (json.containsKey('compressionThreshold')
            ? json['thinking'] != 'none'
            : null),
    reasoningSummary: json['reasoningSummary'] as bool?,
    compressionThreshold: json['compressionThreshold'] as int? ?? 16000,
  );
}

class ProviderConfig {
  const ProviderConfig({
    required this.id,
    required this.name,
    required this.address,
    required this.key,
    required this.models,
    this.deepSeekCompatible = false,
    this.deepSeekTitle = false,
    this.compressionDefaults = const {},
  });

  final String id;
  final String name;
  final String address;
  final String key;
  final List<ModelConfig> models;
  final bool deepSeekCompatible;
  final bool deepSeekTitle;
  final Map<String, int> compressionDefaults;
  bool get usesDeepSeek =>
      deepSeekCompatible || ApiSettings.isOfficialDeepSeek(address);

  Map<String, Object> toJson() => {
    'id': id,
    'name': name,
    'address': address,
    'key': key,
    'models': models.map((model) => model.toJson()).toList(),
    'deepSeekCompatible': deepSeekCompatible,
    'deepSeekTitle': deepSeekTitle,
    'compressionDefaults': {
      for (final model in models)
        if (compressionDefaults[model.name] case final threshold?)
          model.name: threshold
        else if (model.compressionThreshold != 16000)
          model.name: model.compressionThreshold,
    },
  };

  factory ProviderConfig.fromJson(Map<String, dynamic> json) => ProviderConfig(
    id: json['id'] as String,
    name: json['name'] as String,
    address: json['address'] as String,
    key: json['key'] as String,
    deepSeekCompatible: json['deepSeekCompatible'] as bool? ?? false,
    deepSeekTitle: json['deepSeekTitle'] as bool? ?? false,
    compressionDefaults: {
      for (final item in (json['models'] as List).whereType<Map>())
        if (item['compressionThreshold'] case final int threshold)
          item['name'] as String: threshold,
      ...Map<String, int>.from(json['compressionDefaults'] as Map? ?? {}),
    },
    models: (json['models'] as List)
        .cast<Map<String, dynamic>>()
        .map(
          (item) => ModelConfig.fromJson(
            item,
            legacyDeepSeekTools:
                item.containsKey('compressionThreshold') &&
                ApiSettings.isOfficialDeepSeek(json['address'] as String) &&
                item['name'] == 'deepseek-flash' &&
                item['protocol'] == 'chatCompletions',
          ),
        )
        .toList(),
  );
}

typedef ModelSelection = ({String providerId, String modelName});
typedef ModelConnection = ({ProviderConfig provider, ModelConfig model});

extension ModelConnectionSelection on ModelConnection {
  ModelSelection get selection =>
      (providerId: provider.id, modelName: model.name);

  bool get deepSeekChat =>
      provider.usesDeepSeek && model.protocol == ApiProtocol.chatCompletions;
  bool get deepSeekTools => deepSeekChat && model.name == 'deepseek-flash';
  bool get supportsDeepSeekTitle =>
      provider.usesDeepSeek &&
      const {'deepseek-flash', 'deepseek-v4-pro'}.contains(model.name) &&
      (provider.deepSeekTitle ||
          ApiSettings.isOfficialDeepSeek(provider.address));

  static final _officialSummaryModels = RegExp(
    r'^(o3|o3-pro|o4-mini|gpt-5|gpt-5-mini|gpt-5-nano|gpt-5\.1|gpt-5\.2|gpt-5\.4|gpt-5\.4-mini|gpt-5\.4-nano|gpt-5\.5|gpt-6\.3-astra)(-\d{4}-\d{2}-\d{2})?$',
  );

  bool get supportsReasoningSummary =>
      model.protocol == ApiProtocol.responses &&
      (model.reasoningSummary ??
          (ApiSettings.isOfficialOpenAi(provider.address) &&
              _officialSummaryModels.hasMatch(model.name)));
  bool get canSearch =>
      model.webSearch &&
      (provider.usesDeepSeek ? deepSeekTools : model.canSearch);
  bool usesFileReference(AttachmentKind kind) =>
      deepSeekTools &&
      (kind.isOffice || kind == AttachmentKind.pdf && model.pdf);

  bool accepts(AttachmentKind kind) =>
      usesFileReference(kind) ||
      (model.accepts(kind) &&
          (kind != AttachmentKind.pdf || !provider.usesDeepSeek));

  String? attachmentIssue(AttachmentKind kind) {
    if (accepts(kind)) return null;
    if (kind.isOffice) {
      return '${kind.label} 需要支持 DeepSeek 文件协议的 deepseek-flash（Chat Completions）。';
    }
    if (kind == AttachmentKind.pdf && provider.usesDeepSeek && !deepSeekTools) {
      return 'DeepSeek PDF 需要 deepseek-flash 和 Chat Completions。';
    }
    final capability = kind.isImage ? model.imageSupport : model.pdfSupport;
    return capability == null
        ? '当前模型不支持发送此附件。${kind.isImage ? '图片' : 'PDF'}能力未确认，可在设置中编辑。'
        : '当前模型不支持${kind.isImage ? '图片' : 'PDF'}。';
  }
}

class ApiConfiguration {
  const ApiConfiguration({this.providers = const [], this.defaultModel});

  factory ApiConfiguration.fromLegacy(ApiSettings settings) => ApiConfiguration(
    providers: [
      ProviderConfig(
        id: 'legacy',
        name: '原有配置',
        address: settings.address,
        key: settings.key,
        models: [ModelConfig(name: settings.model)],
      ),
    ],
    defaultModel: (providerId: 'legacy', modelName: settings.model),
  );

  final List<ProviderConfig> providers;
  final ModelSelection? defaultModel;

  Iterable<ModelConnection> get models sync* {
    for (final provider in providers) {
      for (final model in provider.models) {
        yield (provider: provider, model: model);
      }
    }
  }

  ModelConnection? resolve(ModelSelection? selection) {
    for (final connection in models) {
      if (connection.selection == selection) return connection;
    }
    return null;
  }

  ModelConnection? get defaultConnection =>
      resolve(defaultModel) ?? models.firstOrNull;

  Map<String, Object?> toJson() => {
    'providers': providers.map((provider) => provider.toJson()).toList(),
    'defaultProvider': defaultModel?.providerId,
    'defaultModel': defaultModel?.modelName,
  };

  factory ApiConfiguration.fromJson(Map<String, dynamic> json) =>
      ApiConfiguration(
        providers: (json['providers'] as List)
            .map(
              (item) => ProviderConfig.fromJson(item as Map<String, dynamic>),
            )
            .toList(),
        defaultModel: readModelSelection(
          json['defaultProvider'],
          json['defaultModel'],
        ),
      );
}

class ConversationSettings {
  const ConversationSettings({
    this.systemPrompt = '',
    this.autoCompress = true,
    this.manualThreshold,
  });

  final String systemPrompt;
  final bool autoCompress;
  final int? manualThreshold;

  int? thresholdFor(ModelConfig? model) {
    if (manualThreshold case final threshold?) return threshold;
    final limit = model?.contextLimit;
    return limit != null && limit > 0 ? limit * 4 ~/ 5 : null;
  }

  String promptWith(String supplement) =>
      [systemPrompt, supplement].where((part) => part.isNotEmpty).join('\n\n');

  Map<String, Object?> toJson() => {
    'systemPrompt': systemPrompt,
    'autoCompress': autoCompress,
    'manualThreshold': manualThreshold,
  };

  factory ConversationSettings.fromJson(Map<String, dynamic> json) =>
      ConversationSettings(
        systemPrompt: json['systemPrompt'] as String? ?? '',
        autoCompress: json['autoCompress'] as bool? ?? false,
        manualThreshold: json['manualThreshold'] as int?,
      );

  factory ConversationSettings.migrate(
    ApiConfiguration configuration,
    List<ChatSession> sessions,
  ) {
    final modelThresholds = configuration.models.map(
      (connection) =>
          connection.provider.compressionDefaults[connection.model.name] ??
          connection.model.compressionThreshold,
    );
    final thresholds = {
      // Version 1.1 serialized this default alongside customized model values.
      ...modelThresholds.where((value) => value != 16000),
      ...sessions
          .map((session) => session.compressionThreshold)
          .whereType<int>(),
    }.where((value) => value >= 256).toSet();
    return ConversationSettings(
      autoCompress: configuration.providers.isEmpty && sessions.isEmpty,
      manualThreshold: thresholds.length == 1 ? thresholds.single : null,
    );
  }
}

ModelSelection? readModelSelection(Object? provider, Object? model) =>
    provider is String && model is String
    ? (providerId: provider, modelName: model)
    : null;

enum AttachmentKind {
  png('image/png', ['png']),
  jpeg('image/jpeg', ['jpg', 'jpeg']),
  pdf('application/pdf', ['pdf']),
  txt('text/plain', ['txt']),
  md('text/markdown', ['md']),
  csv('text/csv', ['csv']),
  docx(
    'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    ['docx'],
  ),
  xlsx('application/vnd.openxmlformats-officedocument.spreadsheetml.sheet', [
    'xlsx',
  ]),
  pptx(
    'application/vnd.openxmlformats-officedocument.presentationml.presentation',
    ['pptx'],
  );

  const AttachmentKind(this.mime, this.extensions);
  final String mime;
  final List<String> extensions;
  String get label => name.toUpperCase();
  bool get isImage => this == png || this == jpeg;
  bool get isText => this == txt || this == md || this == csv;
  bool get isOffice => this == docx || this == xlsx || this == pptx;

  static AttachmentKind? forName(String name) {
    final dot = name.lastIndexOf('.');
    if (dot < 1) return null;
    final extension = name.substring(dot + 1).toLowerCase();
    return values
        .where((kind) => kind.extensions.contains(extension))
        .firstOrNull;
  }

  bool matches(List<int> bytes) {
    if (isText) {
      try {
        return !utf8.decode(bytes).contains('\x00');
      } on FormatException {
        return false;
      }
    }
    final header = switch (this) {
      png => const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A],
      jpeg => const [0xFF, 0xD8, 0xFF],
      pdf => const [0x25, 0x50, 0x44, 0x46, 0x2D],
      docx || xlsx || pptx => const [0x50, 0x4B, 0x03, 0x04],
      txt || md || csv => throw StateError('Text was already checked'),
    };
    if (bytes.length < header.length) return false;
    for (var i = 0; i < header.length; i++) {
      if (bytes[i] != header[i]) return false;
    }
    return true;
  }
}

class ChatAttachment {
  const ChatAttachment(this.id, this.name, this.kind, this.size);

  static const maxSize = 10 * 1024 * 1024;
  static const maxCount = 3;
  static const maxRequestSize = 30 * 1024 * 1024;

  final String id;
  final String name;
  final AttachmentKind kind;
  final int size;

  Map<String, Object> toJson() => {
    'id': id,
    'name': name,
    'kind': kind.name,
    'size': size,
  };

  factory ChatAttachment.fromJson(Map<String, dynamic> json) => ChatAttachment(
    json['id'] as String,
    json['name'] as String,
    AttachmentKind.values.byName(json['kind'] as String),
    json['size'] as int,
  );
}

class DeepSeekSearchHistory {
  const DeepSeekSearchHistory(
    this.providerId,
    this.endpoint,
    this.calls,
    this.reasoning,
  );

  final String providerId;
  final String endpoint;
  final List<dynamic> calls;
  final String? reasoning;

  Map<String, Object?> toJson() => {
    'provider': providerId,
    'endpoint': endpoint,
    'calls': calls,
    'reasoning': reasoning,
  };

  factory DeepSeekSearchHistory.fromJson(Map json) => DeepSeekSearchHistory(
    json['provider'] as String,
    json['endpoint'] as String,
    json['calls'] as List,
    json['reasoning'] as String?,
  );
}

class TokenUsage {
  const TokenUsage(this.input, this.output);

  final int input;
  final int output;

  Map<String, int> toJson() => {'input': input, 'output': output};
}

class ReplySource {
  const ReplySource(this.url, this.title);

  final String url;
  final String title;

  Map<String, String> toJson() => {'url': url, 'title': title};

  factory ReplySource.fromJson(Map<String, dynamic> json) =>
      ReplySource(json['url'] as String, json['title'] as String);
}

class ContextSummary {
  const ContextSummary(this.text, this.coveredMessages);

  final String text;
  final int coveredMessages;

  Map<String, Object> toJson() => {
    'text': text,
    'coveredMessages': coveredMessages,
  };

  factory ContextSummary.fromJson(Map<String, dynamic> json) =>
      ContextSummary(json['text'] as String, json['coveredMessages'] as int);
}

enum MessageRole { user, assistant }

enum ReplyStatus { complete, stopped, failed }

enum ReasoningKind { process, summary }

class ReplyReasoning {
  const ReplyReasoning(this.kind, this.text);

  final ReasoningKind kind;
  final String text;

  Map<String, String> toJson() => {'kind': kind.name, 'text': text};

  static ReplyReasoning? fromJson(Object? json) => switch (json) {
    {'kind': 'process', 'text': final String text} => ReplyReasoning(
      ReasoningKind.process,
      text,
    ),
    {'kind': 'summary', 'text': final String text} => ReplyReasoning(
      ReasoningKind.summary,
      text,
    ),
    _ => null,
  };
}

class ChatMessage {
  const ChatMessage(
    this.role,
    this.text, {
    this.status = ReplyStatus.complete,
    this.error,
    this.createdAt,
    this.usage,
    this.attachments = const [],
    this.sources = const [],
    this.searched = false,
    this.searchError,
    this.deepSeekSearch,
    this.reasoning,
  });

  final MessageRole role;
  final String text;
  final ReplyStatus status;
  final String? error;
  final DateTime? createdAt;
  final TokenUsage? usage;
  final List<ChatAttachment> attachments;
  final List<ReplySource> sources;
  final bool searched;
  final String? searchError;
  final DeepSeekSearchHistory? deepSeekSearch;
  final ReplyReasoning? reasoning;

  Map<String, Object> toJson() => {
    'role': role.name,
    'text': text,
    'status': status.name,
    'error': ?error,
    if (createdAt != null) 'createdAt': createdAt!.toIso8601String(),
    if (usage != null) 'usage': usage!.toJson(),
    if (attachments.isNotEmpty)
      'attachments': attachments.map((item) => item.toJson()).toList(),
    if (sources.isNotEmpty)
      'sources': sources.map((item) => item.toJson()).toList(),
    if (searched) 'searched': true,
    'searchError': ?searchError,
    if (deepSeekSearch != null) 'deepSeekSearch': deepSeekSearch!.toJson(),
    if (reasoning != null) 'reasoning': reasoning!.toJson(),
  };

  factory ChatMessage.fromJson(Map<String, dynamic> json) => ChatMessage(
    MessageRole.values.byName(json['role'] as String),
    json['text'] as String,
    status: ReplyStatus.values.byName(json['status'] as String? ?? 'complete'),
    error: json['error'] as String?,
    createdAt: DateTime.tryParse(json['createdAt'] as String? ?? ''),
    usage: switch (json['usage']) {
      {'input': final int input, 'output': final int output} => TokenUsage(
        input,
        output,
      ),
      _ => null,
    },
    attachments: (json['attachments'] as List? ?? [])
        .map((item) => ChatAttachment.fromJson(item as Map<String, dynamic>))
        .toList(),
    sources: (json['sources'] as List? ?? [])
        .map((item) => ReplySource.fromJson(item as Map<String, dynamic>))
        .toList(),
    searched: json['searched'] as bool? ?? false,
    searchError: json['searchError'] as String?,
    deepSeekSearch: json['deepSeekSearch'] is Map
        ? DeepSeekSearchHistory.fromJson(json['deepSeekSearch'] as Map)
        : null,
    reasoning: ReplyReasoning.fromJson(json['reasoning']),
  );
}

class ChatSession {
  ChatSession({
    required this.id,
    required this.updatedAt,
    this.title = '新会话',
    this.systemPrompt = '',
    this.model,
    this.effort,
    this.autoCompress = false,
    this.compressionThreshold,
    this.webSearch = false,
    this.summary,
    List<ChatMessage> messages = const [],
  }) : messages = List.of(messages);

  final String id;
  DateTime updatedAt;
  String title;
  String systemPrompt;
  ModelSelection? model;
  ReasoningEffort? effort;
  bool autoCompress;
  int? compressionThreshold;
  bool webSearch;
  ContextSummary? summary;
  final List<ChatMessage> messages;

  Map<String, Object> toJson() => {
    'id': id,
    'updatedAt': updatedAt.toIso8601String(),
    'title': title,
    'systemPrompt': systemPrompt,
    if (model != null) 'provider': model!.providerId,
    if (model != null) 'model': model!.modelName,
    if (effort != null) 'effort': effort!.name,
    'autoCompress': autoCompress,
    'compressionThreshold': ?compressionThreshold,
    'webSearch': webSearch,
    if (summary != null) 'summary': summary!.toJson(),
    'messages': messages.map((message) => message.toJson()).toList(),
  };

  factory ChatSession.fromJson(Map<String, dynamic> json) => ChatSession(
    id: json['id'] as String,
    updatedAt: DateTime.parse(json['updatedAt'] as String),
    title: json['title'] as String,
    systemPrompt: json['systemPrompt'] as String,
    model: readModelSelection(json['provider'], json['model']),
    effort: ReasoningEffort.values
        .where((item) => item.name == json['effort'])
        .firstOrNull,
    autoCompress: json['autoCompress'] as bool? ?? false,
    compressionThreshold: json['compressionThreshold'] as int?,
    webSearch: json['webSearch'] as bool? ?? false,
    summary: json['summary'] is Map<String, dynamic>
        ? ContextSummary.fromJson(json['summary'] as Map<String, dynamic>)
        : null,
    messages: (json['messages'] as List<dynamic>)
        .map((message) => ChatMessage.fromJson(message as Map<String, dynamic>))
        .toList(),
  );
}
