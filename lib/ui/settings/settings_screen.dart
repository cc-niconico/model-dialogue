import 'package:material_ui/material_ui.dart';

import '../../data/chat_api.dart';
import '../../data/chat_models.dart';
import '../app_theme.dart';
import '../chat/chat_controller.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.chat});

  final ChatController chat;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  ChatController get _chat => widget.chat;
  late String _prompt = _chat.conversationSettings.systemPrompt;
  late bool _auto = _chat.conversationSettings.autoCompress;
  late int? _threshold = _chat.conversationSettings.manualThreshold;
  bool _saving = false;

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      await _chat.saveConversationSettings(
        ConversationSettings(
          systemPrompt: _prompt.trim(),
          autoCompress: _auto,
          manualThreshold: _threshold,
        ),
      );
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('无法保存对话设置，请重试。')));
    }
  }

  Future<void> _chooseThreshold() async {
    final result = await showDialog<({int? tokens})>(
      context: context,
      builder: (_) => _ThresholdDialog(initial: _threshold),
    );
    if (mounted && result != null) setState(() => _threshold = result.tokens);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _chat,
    builder: (context, _) {
      final theme = Theme.of(context);
      final model = _chat.connection?.model;
      final effective = ConversationSettings(manualThreshold: _threshold)
          .thresholdFor(model);
      final formatted = effective == null
          ? null
          : MaterialLocalizations.of(context).formatDecimal(effective);
      return Scaffold(
        appBar: AppBar(
          centerTitle: false,
          title: const Text(
            '设置',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
        body: Column(
          children: [
            Expanded(
              child: _SettingsBody(
                children: [
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.layers_outlined),
                      title: const Text('服务商与模型'),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: _saving
                          ? null
                          : () => Navigator.push(
                              context,
                              MaterialPageRoute<void>(
                                builder: (_) => _ProvidersScreen(chat: _chat),
                              ),
                            ),
                    ),
                  ),
                  const SizedBox(height: 22),
                  Text(
                    '全局对话',
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    initialValue: _prompt,
                    enabled: !_saving,
                    minLines: 2,
                    maxLines: 6,
                    decoration: const InputDecoration(
                      labelText: '系统提示词',
                      alignLabelWithHint: true,
                      helperText: '适用于全部会话',
                      suffixIcon: Icon(Icons.edit_outlined, size: 19),
                    ),
                    onChanged: (value) => _prompt = value,
                  ),
                  const SizedBox(height: 12),
                  Card(
                    child: SwitchListTile(
                      title: const Text('自动压缩'),
                      value: _auto,
                      onChanged: _saving
                          ? null
                          : (value) => setState(() => _auto = value),
                    ),
                  ),
                  Card(
                    child: ListTile(
                      title: const Text('触发阈值'),
                      subtitle: Text(
                        _threshold == null ? '模型上下文上限的 80%' : '全局手动阈值',
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (formatted != null) Text('$formatted Token'),
                          const Icon(Icons.chevron_right),
                        ],
                      ),
                      onTap: _saving ? null : _chooseThreshold,
                    ),
                  ),
                  if (formatted == null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(6, 6, 6, 0),
                      child: Text(
                        '当前模型上下文上限未知，会跳过自动压缩。请补充模型上限或填写全局手动阈值。',
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                ],
              ),
            ),
            SafeArea(
              top: false,
              child: Center(
                heightFactor: 1,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 640),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 6, 20, 12),
                    child: SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        onPressed: _saving ? null : _save,
                        child: Text(_saving ? '正在保存…' : '保存'),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    },
  );
}

class _ThresholdDialog extends StatefulWidget {
  const _ThresholdDialog({required this.initial});

  final int? initial;

  @override
  State<_ThresholdDialog> createState() => _ThresholdDialogState();
}

class _ThresholdDialogState extends State<_ThresholdDialog> {
  final _form = GlobalKey<FormState>();
  late bool _manual = widget.initial != null;
  late final _input = TextEditingController(text: widget.initial?.toString());

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('触发阈值'),
    scrollable: true,
    content: Form(
      key: _form,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('自定义 Token 阈值'),
            subtitle: const Text('关闭时使用模型上下文上限的 80%'),
            value: _manual,
            onChanged: (value) => setState(() => _manual = value),
          ),
          if (_manual)
            TextFormField(
              controller: _input,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: '估算 Token'),
              validator: (value) =>
                  (int.tryParse(value?.trim() ?? '') ?? 0) < 256
                  ? '请输入至少 256 的整数'
                  : null,
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: () {
          if (!_form.currentState!.validate()) return;
          Navigator.pop(context, (
            tokens: _manual ? int.parse(_input.text.trim()) : null,
          ));
        },
        child: const Text('确定'),
      ),
    ],
  );
}

class _ProvidersScreen extends StatefulWidget {
  const _ProvidersScreen({required this.chat});
  final ChatController chat;

  @override
  State<_ProvidersScreen> createState() => _ProvidersScreenState();
}

class _ProvidersScreenState extends State<_ProvidersScreen> {
  bool _saving = false;
  ChatController get _chat => widget.chat;

  Future<void> _edit([ProviderConfig? existing]) async {
    final provider = await Navigator.of(context).push<ProviderConfig>(
      MaterialPageRoute(builder: (_) => _ProviderEditor(existing: existing)),
    );
    if (!mounted || provider == null) return;
    final configuration = _chat.configuration;
    final providers = [
      for (final item in configuration.providers)
        if (item.id == provider.id) provider else item,
      if (existing == null) provider,
    ];
    await _save(
      ApiConfiguration(
        providers: providers,
        defaultModel: configuration.defaultConnection?.selection,
      ),
    );
  }

  Future<void> _remove(ProviderConfig provider) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('移除服务商'),
        content: Text('移除「${provider.name}」的配置。聊天历史会保留。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    await _save(
      ApiConfiguration(
        providers: _chat.configuration.providers
            .where((item) => item.id != provider.id)
            .toList(),
        defaultModel: _chat.configuration.defaultConnection?.selection,
      ),
    );
  }

  Future<void> _chooseDefault() async {
    final configuration = _chat.configuration;
    final selection = await showModelSelector(
      context,
      configuration,
      configuration.defaultConnection?.selection,
      title: '新会话的默认模型',
    );
    if (!mounted || selection == null) return;
    await _save(
      ApiConfiguration(
        providers: configuration.providers,
        defaultModel: selection,
      ),
    );
  }

  Future<void> _save(ApiConfiguration draft) async {
    setState(() => _saving = true);
    try {
      await _chat.saveConfiguration(
        ApiConfiguration(
          providers: draft.providers,
          defaultModel: draft.defaultConnection?.selection,
        ),
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('保存设置失败，请重试。')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final configuration = _chat.configuration;
    final defaultModel = configuration.defaultConnection;
    return Scaffold(
      appBar: AppBar(title: const Text('服务商与模型')),
      body: _SettingsBody(
        children: [
          if (_saving) const LinearProgressIndicator(),
          if (defaultModel != null)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.star_outline),
              title: const Text('新会话的默认模型'),
              subtitle: Text(
                '${defaultModel.provider.name} / ${defaultModel.model.label}',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: _saving ? null : _chooseDefault,
            ),
          for (final provider in configuration.providers)
            Card(
              child: ListTile(
                leading: Icon(
                  provider.usesDeepSeek
                      ? Icons.view_in_ar
                      : Icons.layers_outlined,
                ),
                title: Text(provider.name),
                subtitle: Text('${provider.models.length} 个模型'),
                onTap: _saving ? null : () => _edit(provider),
                onLongPress: _saving ? null : () => _remove(provider),
                trailing: IconButton(
                  tooltip: '移除服务商',
                  onPressed: _saving ? null : () => _remove(provider),
                  icon: const Icon(Icons.delete_outline),
                ),
              ),
            ),
          const Divider(height: 28),
          Center(
            child: FilledButton.icon(
              onPressed: _saving ? null : _edit,
              icon: const Icon(Icons.add),
              label: const Text('添加服务商'),
              style: FilledButton.styleFrom(shape: const StadiumBorder()),
            ),
          ),
          if (defaultModel == null && !_chat.isDemo)
            TextButton(
              onPressed: _saving
                  ? null
                  : () {
                      _chat.startDemo();
                      Navigator.pop(context);
                    },
              child: const Text('使用本地演示'),
            ),
        ],
      ),
    );
  }
}

Future<ModelSelection?> showModelSelector(
  BuildContext context,
  ApiConfiguration configuration,
  ModelSelection? selected, {
  String title = '选择模型',
}) => showDialog<ModelSelection>(
  context: context,
  builder: (context) => AlertDialog(
    title: Text(title),
    scrollable: true,
    contentPadding: const EdgeInsets.fromLTRB(10, 12, 10, 8),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final provider in configuration.providers) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                provider.name,
                style: const TextStyle(color: mutedColor),
              ),
            ),
          ),
          for (final model in provider.models)
            ListTile(
              selected:
                  selected == (providerId: provider.id, modelName: model.name),
              leading: Icon(
                selected == (providerId: provider.id, modelName: model.name)
                    ? Icons.radio_button_checked
                    : Icons.radio_button_off,
              ),
              title: Text(model.label),
              onTap: () => Navigator.pop(context, (
                providerId: provider.id,
                modelName: model.name,
              )),
            ),
        ],
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
    ],
  ),
);

class _ProviderEditor extends StatefulWidget {
  const _ProviderEditor({this.existing});

  final ProviderConfig? existing;

  @override
  State<_ProviderEditor> createState() => _ProviderEditorState();
}

class _ProviderEditorState extends State<_ProviderEditor> {
  final _form = GlobalKey<FormState>();
  late String _address = widget.existing?.address ?? '';
  late String _key = widget.existing?.key ?? '';
  late String _name = widget.existing?.name ?? '';
  late bool _deepSeekCompatible = widget.existing?.deepSeekCompatible ?? false;
  late bool _deepSeekTitle = widget.existing?.deepSeekTitle ?? false;
  late final _models = List<ModelConfig>.of(widget.existing?.models ?? []);
  final _api = ChatApi();
  ChatRequest? _testing;
  bool _hidden = true;
  bool _success = false;
  String? _result;

  ProviderConfig _readProvider() {
    final name = _name.trim();
    final address = _address.trim();
    return ProviderConfig(
      id: widget.existing?.id ?? '${DateTime.now().microsecondsSinceEpoch}',
      name: name.isEmpty ? Uri.parse(address).host : name,
      address: address,
      key: _key.trim(),
      models: List.unmodifiable(_models),
      deepSeekCompatible: _deepSeekCompatible,
      deepSeekTitle: _deepSeekCompatible && _deepSeekTitle,
      compressionDefaults: widget.existing?.compressionDefaults ?? const {},
    );
  }

  List<ModelConfig> _available = const [];
  final _selectedModels = <String>{};

  Future<void> _fetchModels() async {
    if (_form.currentState?.validate() == false) return;
    final request = ChatRequest();
    setState(() {
      _testing = request;
      _result = null;
    });
    FocusScope.of(context).unfocus();
    try {
      final available = await _api.listModels(_readProvider(), request);
      if (!mounted) return;
      setState(() {
        _available = available;
        _selectedModels.clear();
        if (available.isEmpty) {
          _success = false;
          _result = '模型列表为空，仍可手动添加。';
        }
      });
    } catch (error) {
      _success = false;
      _result = ChatApi.describe(error);
    } finally {
      request.close();
      if (mounted) setState(() => _testing = null);
    }
  }

  void _closeDiscovery() {
    setState(() {
      _available = const [];
      _selectedModels.clear();
      _result = null;
    });
  }

  Widget _discovery(BuildContext context) {
    final added = _models.map((model) => model.name).toSet();
    final provider = _readProvider();
    final theme = Theme.of(context);
    final busy = _testing != null;
    return Scaffold(
      appBar: AppBar(
        title: Text(provider.name),
        leading: BackButton(onPressed: _closeDiscovery),
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Card(
                child: ListTile(
                  leading: Icon(Icons.key_outlined),
                  title: Text('API 已配置'),
                ),
              ),
              const SizedBox(height: 10),
              FilledButton(
                onPressed: busy ? null : _fetchModels,
                child: const Text('获取模型'),
              ),
              TextButton(
                onPressed: busy ? null : _editModel,
                child: const Text('手动添加'),
              ),
              if (busy) const LinearProgressIndicator(),
              if (_result case final result?) Text(result),
              const Divider(),
              Text(
                '可添加模型',
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Expanded(
                child: ListView.builder(
                  itemCount: _available.length,
                  itemBuilder: (context, index) {
                    final model = _available[index];
                    final exists = added.contains(model.name);
                    return Card(
                      child: CheckboxListTile(
                        controlAffinity: ListTileControlAffinity.leading,
                        title: Text(model.label),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              [
                                model.name,
                                if (exists) '已添加',
                                if (model.contextLimit case final limit?)
                                  '$limit Token',
                              ].join(' · '),
                            ),
                            const SizedBox(height: 3),
                            _ModelCapabilities(
                              connection: (model: model, provider: provider),
                            ),
                          ],
                        ),
                        value: exists || _selectedModels.contains(model.name),
                        onChanged: exists || busy
                            ? null
                            : (checked) {
                                setState(() {
                                  if (checked == true) {
                                    _selectedModels.add(model.name);
                                  } else {
                                    _selectedModels.remove(model.name);
                                  }
                                });
                              },
                      ),
                    );
                  },
                ),
              ),
              FilledButton(
                onPressed:
                    busy ||
                        !_selectedModels.any((name) => !added.contains(name))
                    ? null
                    : () {
                        _models.addAll(
                          _available.where(
                            (model) =>
                                _selectedModels.contains(model.name) &&
                                !added.contains(model.name),
                          ),
                        );
                        _closeDiscovery();
                      },
                child: const Text('添加所选模型'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _save() {
    if (!_form.currentState!.validate()) return;
    if (_models.isEmpty) {
      setState(() {
        _success = false;
        _result = '请至少添加一个模型。';
      });
      return;
    }
    Navigator.pop(context, _readProvider());
  }

  Future<void> _test(ModelConfig model) async {
    if (!_form.currentState!.validate()) return;
    final request = ChatRequest();
    setState(() {
      _testing = request;
      _result = null;
    });
    FocusScope.of(context).unfocus();
    try {
      await _api.test((provider: _readProvider(), model: model), request);
      _success = true;
      _result = '连接成功，${model.name} 已返回文本。';
    } catch (error) {
      _success = false;
      _result = ChatApi.describe(error);
    } finally {
      request.close();
      if (mounted) setState(() => _testing = null);
    }
  }

  Future<void> _editModel([int? index]) async {
    final model = await showDialog<ModelConfig>(
      context: context,
      builder: (_) => _ModelEditor(
        model: index == null ? null : _models[index],
        deepSeek:
            _deepSeekCompatible || ApiSettings.isOfficialDeepSeek(_address),
        takenNames: {
          for (var i = 0; i < _models.length; i++)
            if (i != index) _models[i].name,
        },
      ),
    );
    if (!mounted || model == null) return;
    setState(() {
      if (index == null) {
        _models.add(model);
      } else {
        _models[index] = model;
      }
      _result = null;
    });
  }

  void _clearResult() {
    if (_result != null) setState(() => _result = null);
  }

  @override
  void dispose() {
    _testing?.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_available.isNotEmpty) return _discovery(context);
    final busy = _testing != null;
    return Scaffold(
      appBar: AppBar(title: Text(widget.existing?.name ?? '添加服务商')),
      body: Form(
        key: _form,
        child: _SettingsBody(
          children: [
            TextFormField(
              initialValue: _address,
              enabled: !busy,
              decoration: const InputDecoration(
                labelText: 'API 地址',
                hintText: 'https://api.example.com/v1',
              ),
              keyboardType: TextInputType.url,
              autocorrect: false,
              onChanged: (value) {
                setState(() {
                  _address = value;
                  _result = null;
                });
              },
              validator: (value) =>
                  ApiSettings.completionUri(value ?? '') == null
                  ? '请输入有效的 HTTP 或 HTTPS 地址'
                  : null,
            ),
            const SizedBox(height: 12),
            TextFormField(
              initialValue: _key,
              enabled: !busy,
              decoration: InputDecoration(
                labelText: 'API Key',
                suffixIcon: IconButton(
                  tooltip: _hidden ? '显示密钥' : '隐藏密钥',
                  icon: Icon(
                    _hidden
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                  ),
                  onPressed: () => setState(() => _hidden = !_hidden),
                ),
              ),
              obscureText: _hidden,
              enableSuggestions: false,
              autocorrect: false,
              onChanged: (value) {
                _key = value;
                _clearResult();
              },
              validator: (value) {
                final key = value?.trim() ?? '';
                return key.isEmpty || RegExp(r'\s').hasMatch(key)
                    ? '请输入有效的 API Key'
                    : null;
              },
            ),
            const SizedBox(height: 12),
            TextFormField(
              initialValue: _name,
              enabled: !busy,
              decoration: const InputDecoration(labelText: '服务商名称（可选）'),
              onChanged: (value) => _name = value,
            ),
            if (!ApiSettings.isOfficialDeepSeek(_address))
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('兼容 DeepSeek 官方工具协议'),
                subtitle: const Text('仅在服务商声明兼容 DeepSeek 联网和 Files API 时开启'),
                value: _deepSeekCompatible,
                onChanged: busy
                    ? null
                    : (value) => setState(() => _deepSeekCompatible = value),
              ),
            if (_deepSeekCompatible &&
                !ApiSettings.isOfficialDeepSeek(_address))
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('支持 DeepSeek 会话标题'),
                subtitle: const Text('仅在服务商确认支持首轮标题扩展时开启'),
                value: _deepSeekTitle,
                onChanged: busy
                    ? null
                    : (value) => setState(() => _deepSeekTitle = value),
              ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: busy ? null : _fetchModels,
              child: const Text('获取模型'),
            ),
            TextButton(
              onPressed: busy ? null : _editModel,
              child: const Text('手动添加'),
            ),
            for (var i = 0; i < _models.length; i++)
              Card(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ListTile(
                      title: Text(_models[i].label),
                      subtitle: Text(
                        '${_models[i].name} · ${_models[i].protocol.label}',
                      ),
                      onTap: busy ? null : () => _editModel(i),
                      trailing: IconButton(
                        tooltip: '移除模型',
                        onPressed: busy
                            ? null
                            : () => setState(() {
                                _models.removeAt(i);
                                _result = null;
                              }),
                        icon: const Icon(Icons.delete_outline),
                      ),
                    ),
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton(
                        onPressed: busy ? null : () => _test(_models[i]),
                        child: const Text('测试连接'),
                      ),
                    ),
                  ],
                ),
              ),
            if (busy) const LinearProgressIndicator(),
            if (_result case final result?)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    result,
                    style: TextStyle(
                      color: _success
                          ? const Color(0xFF176641)
                          : Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: busy ? null : _save,
              child: const Text('保存设置'),
            ),
          ],
        ),
      ),
    );
  }
}

class _ModelCapabilities extends StatelessWidget {
  const _ModelCapabilities({required this.connection});

  final ModelConnection connection;

  @override
  Widget build(BuildContext context) {
    final model = connection.model;
    final labels = [
      if (model.images) '图片',
      if (model.pdf || connection.deepSeekTools) '文件',
      if (connection.canSearch) '联网',
      if (model.supportedEfforts.isNotEmpty) '思考',
      if (model.imageSupport == null &&
          model.pdfSupport == null &&
          model.searchSupport == null &&
          model.thinkingConfirmed == null)
        '能力未确认',
    ];
    return Wrap(
      spacing: 5,
      runSpacing: 4,
      children: [
        for (final label in labels)
          DecoratedBox(
            decoration: const ShapeDecoration(
              shape: StadiumBorder(),
              color: tintColor,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              child: Text(label, style: Theme.of(context).textTheme.labelSmall),
            ),
          ),
      ],
    );
  }
}

class _ModelEditor extends StatefulWidget {
  const _ModelEditor({
    this.model,
    required this.takenNames,
    required this.deepSeek,
  });
  final ModelConfig? model;
  final Set<String> takenNames;
  final bool deepSeek;

  @override
  State<_ModelEditor> createState() => _ModelEditorState();
}

class _ModelEditorState extends State<_ModelEditor> {
  final _form = GlobalKey<FormState>();
  late String _name = widget.model?.name ?? '';
  late String _displayName = widget.model?.displayName ?? '';
  late String _contextLimit = widget.model?.contextLimit?.toString() ?? '';
  late ApiProtocol _protocol =
      widget.model?.protocol ?? ApiProtocol.chatCompletions;
  late ThinkingStyle? _thinking =
      widget.model?.thinkingConfirmed == null &&
          (widget.model?.thinking ?? ThinkingStyle.none) == ThinkingStyle.none
      ? null
      : widget.model?.thinking;
  late final _efforts = {...?widget.model?.efforts};
  late bool _usage = widget.model?.streamUsage ?? false;
  late bool? _images = widget.model?.imageSupport;
  late bool? _pdf = widget.model?.pdfSupport;
  late bool? _search = widget.model?.searchSupport;
  late bool? _reasoningSummary = widget.model?.reasoningSummary;
  bool get _deepSeekTools =>
      widget.deepSeek &&
      _name.trim() == 'deepseek-flash' &&
      _protocol == ApiProtocol.chatCompletions;
  bool get _canConfigureSearch =>
      widget.deepSeek ? _deepSeekTools : _protocol == ApiProtocol.responses;

  void _save() {
    if (!_form.currentState!.validate()) return;
    Navigator.pop(
      context,
      ModelConfig(
        name: _name.trim(),
        displayName: _displayName.trim(),
        contextLimit: int.tryParse(_contextLimit.trim()),
        protocol: _protocol,
        thinking: _thinking ?? ThinkingStyle.none,
        thinkingConfirmed: _thinking == null
            ? null
            : _thinking != ThinkingStyle.none,
        efforts: _efforts.toList(),
        streamUsage: _usage,
        images: _images,
        pdf: _pdf,
        webSearch: _search,
        reasoningSummary: _reasoningSummary,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.model == null ? '添加模型' : '编辑模型'),
    scrollable: true,
    content: Form(
      key: _form,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          TextFormField(
            initialValue: _name,
            decoration: const InputDecoration(labelText: '模型 ID'),
            autocorrect: false,
            onChanged: (value) => setState(() => _name = value),
            validator: (value) {
              final name = value?.trim() ?? '';
              if (name.isEmpty) return '请输入模型 ID';
              return widget.takenNames.contains(name) ? '该模型已存在' : null;
            },
          ),
          const SizedBox(height: 12),
          TextFormField(
            initialValue: _displayName,
            decoration: const InputDecoration(labelText: '显示名称（可选）'),
            onChanged: (value) => _displayName = value,
          ),
          const SizedBox(height: 12),
          TextFormField(
            initialValue: _contextLimit,
            decoration: const InputDecoration(
              labelText: '服务商上下文上限（Token）',
              hintText: '未确认',
            ),
            keyboardType: TextInputType.number,
            onChanged: (value) => _contextLimit = value,
            validator: (value) =>
                value == null ||
                    value.trim().isEmpty ||
                    (int.tryParse(value.trim()) ?? 0) > 0
                ? null
                : '请输入正整数',
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<ApiProtocol>(
            initialValue: _protocol,
            isExpanded: true,
            decoration: const InputDecoration(labelText: '接口类型'),
            items: [
              for (final protocol in ApiProtocol.values)
                DropdownMenuItem(value: protocol, child: Text(protocol.label)),
            ],
            onChanged: (value) => setState(() {
              _protocol = value!;
              if (_protocol == ApiProtocol.responses &&
                  _thinking == ThinkingStyle.deepSeek) {
                _thinking = null;
              }
            }),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<ThinkingStyle?>(
            key: ValueKey(_protocol),
            initialValue: _thinking,
            isExpanded: true,
            decoration: const InputDecoration(labelText: '思考能力与参数'),
            items: [
              const DropdownMenuItem(value: null, child: Text('未确认')),
              for (final style in ThinkingStyle.values)
                if (style != ThinkingStyle.deepSeek ||
                    _protocol == ApiProtocol.chatCompletions)
                  DropdownMenuItem(
                    value: style,
                    child: Text(style.label, overflow: TextOverflow.ellipsis),
                  ),
            ],
            onChanged: (value) => setState(() => _thinking = value),
          ),
          if (_thinking == ThinkingStyle.openAi ||
              _thinking == ThinkingStyle.deepSeek) ...[
            const SizedBox(height: 8),
            const Text('选择该模型支持的档位'),
            Wrap(
              spacing: 6,
              children: [
                for (final effort in ReasoningEffort.values)
                  if (_thinking != ThinkingStyle.deepSeek ||
                      effort != ReasoningEffort.off)
                    FilterChip(
                      label: Text(effort.label),
                      selected: _efforts.contains(effort),
                      onSelected: (chosen) => setState(() {
                        if (chosen) {
                          _efforts.add(effort);
                        } else {
                          _efforts.remove(effort);
                        }
                      }),
                    ),
              ],
            ),
          ],
          if (_protocol == ApiProtocol.chatCompletions)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: const Text('请求流式用量'),
              value: _usage,
              onChanged: (value) => setState(() => _usage = value!),
            ),
          _capability('图片（PNG、JPEG）', _images, (value) => _images = value),
          _capability(
            'PDF 文件',
            _pdf,
            (value) => _pdf = value,
            available: !widget.deepSeek || _deepSeekTools,
          ),
          _capability(
            '联网搜索',
            _search,
            (value) => _search = value,
            available: _canConfigureSearch,
          ),
          if (_protocol == ApiProtocol.responses && !widget.deepSeek)
            _capability(
              '思考摘要',
              _reasoningSummary,
              (value) => _reasoningSummary = value,
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: _save, child: const Text('确定')),
    ],
  );

  Widget _capability(
    String label,
    bool? supported,
    ValueChanged<bool?> change, {
    bool available = true,
  }) => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: DropdownButtonFormField<Capability>(
      key: ValueKey((label, available)),
      initialValue: available
          ? Capability.read(supported)
          : Capability.unsupported,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: label,
        helperText: available ? null : '当前服务商、协议或模型组合不支持',
      ),
      items: [
        for (final capability in Capability.values)
          DropdownMenuItem(value: capability, child: Text(capability.label)),
      ],
      onChanged: available
          ? (value) => setState(
              () => change(switch (value) {
                Capability.supported => true,
                Capability.unsupported => false,
                _ => null,
              }),
            )
          : null,
    ),
  );
}

class _SettingsBody extends StatelessWidget {
  const _SettingsBody({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      ),
    ),
  );
}
