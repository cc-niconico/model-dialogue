# 模型对话

模型对话是一个可以连接自选模型 API 的 Flutter 聊天客户端，支持流式回复、Markdown 和公式、图片与文件、联网来源和上下文压缩。部分接口还支持思考内容和模型生成会话标题。

## 安装与试用

从 GitHub Releases 下载 1.4.2 正式签名 APK，支持 Android 7.0 及以上。打开 APK 后按系统提示允许当前安装来源。首次试装正式包时，选择未安装早期调试包的设备。调试包与正式包证书不同，Android 会拒绝直接覆盖。 [下载 1.4.2 试用版](https://github.com/cc-niconico/model-dialogue/releases/tag/v1.4.2) · [Android 覆盖安装规则](https://developer.android.com/google/play/app-updates#how-android-handles-app-updates)

打开 App 后可以选择 **使用本地演示**，或进入 **对话记录 → 设置 → 服务商与模型**，填写自己的 API 地址和 API Key。通过 **获取模型** 从服务商返回的列表选择模型，也可以手动添加。每个模型都可以单独测试连接。地址可以填 `https://api.example.com/v1` 这样的基础地址，App 会按所选协议构造请求地址。

正式试用包已在 Android 11 模拟器上完成全新安装和演示聊天。正式包的实体手机及真实服务商联调待验证。 [1.4.2 验收记录](docs/1.4.2验收记录.md#正式签名试用包)

## 从源码运行

本版使用 Flutter 3.50.3、Dart 3.14.3 验证。Android 最低版本为 Android 7.0（API 24）。iOS 工程的最低目标版本为 iOS 15.0，构建和设备验证需要 macOS 与 Xcode。

在项目根目录执行：

```powershell
flutter pub get
flutter analyze
flutter test
flutter devices
flutter run -d <设备 ID>
flutter build apk --release
```

Android 正式打包从本机的 `android/key.properties` 读取签名配置，包含 `storeFile`、`keyAlias`、`storePassword` 和 `keyPassword`。密钥库和密码保存在本机，后续用同一把密钥签名。 [Flutter Android 签名指南](https://docs.flutter.dev/deployment/android#sign-the-app)

APK 构建产物位于 `build/app/outputs/flutter-apk/app-release.apk`。把 APK 复制到 Android 手机并打开，按手机提示允许当前文件管理器安装应用。已通过 USB 调试连接的设备也可用 `adb install -r build/app/outputs/flutter-apk/app-release.apk`。

## 会话功能

- 底栏 **模型与档位** 用于当前会话。切换模型时，思考强度恢复为默认，联网开关关闭。新会话使用设置中的默认模型。
- 上滑阅读长回复时，新段落会继续生成，聊天页保留当前阅读位置。点输入框上方、水平居中的向下箭头，或手动滑到底部，可恢复跟随。
- **设置 → 全局对话** 管理系统提示词、自动压缩和阈值。1.4 新装默认开启自动压缩，1.3 覆盖升级沿用已保存的开关与阈值。未填手动阈值时使用当前模型上下文上限的 80%。模型上限未知时可填写全局手动阈值。底栏 **压缩** 可手动处理当前会话，保留最近三轮原文和完整本地历史。
- 旧会话的补充提示词在发送时排在全局提示词之后。打开 **对话记录 → 该会话的菜单 → 查看补充提示词** 可以查看和清除。
- **＋ → 图片** 从相册选 PNG 或 JPEG。**＋ → 文件** 从系统文件中选择，附件面板会列出当前模型可用格式。TXT、MD、CSV 以 UTF-8 文本随消息发送。PDF 按所选模型能力发送。DOCX、XLSX、PPTX 通过兼容 DeepSeek 文件协议的 `deepseek-flash`（Chat Completions）上传。每条消息最多 3 个附件，每个最多 10 MB。可预览图片、PDF 首页和支持的文档正文摘录。 [DeepSeek 文件解析](https://api-docs.deepseek.com/zh-cn/guides/document_parsing/) · [DeepSeek Files API](https://api-docs.deepseek.com/guides/files_api/)
- 底栏 **联网搜索** 直接开关本会话的搜索能力。回复下方展示前两条来源，来源较多时可点 **查看全部**。支持 OpenAI 兼容 Responses，以及 DeepSeek `deepseek-flash` 的 Chat Completions。 [DeepSeek 联网工具](https://api-docs.deepseek.com/zh-cn/guides/web_tools/)
- DeepSeek Chat Completions 的 **思考过程** 和支持摘要的 OpenAI Responses 模型的 **思考摘要** 显示在正文上方，默认折叠。兼容服务商确认支持时，可以在模型表单开启 **思考摘要**。 [DeepSeek 思考模式](https://api-docs.deepseek.com/guides/thinking_mode/) · [OpenAI 思考摘要](https://developers.openai.com/api/docs/guides/reasoning#reasoning-summaries)
- 新会话在首轮成功后更新标题。支持 DeepSeek 标题扩展的接口随首轮返回标题。其他接口使用同一模型后台请求简短标题，请求使用首轮文字和附件文件名，可能单独计量。 [DeepSeek 会话标题](https://api-docs.deepseek.com/zh-cn/guides/conversation_title/)
- 模型回复支持 Markdown，以及 `\(...\)`、`\[...\]`、`$...$` 和 `$$...$$` 公式。模型返回实际用量时，回复下方显示输入和输出 Token。

API 设置保存在系统安全存储中。会话历史与已发送附件保存在应用私有目录中。发送或切换模型后继续会话时，系统提示词、当前上下文和受支持的附件会提交到所选服务商。外部服务使用 HTTPS 地址。

## 文件放在哪里

Flutter 工程位于工作区根目录，界面原型和验收记录位于 [docs/](docs/)。

| 位置 | 内容 |
| --- | --- |
| `README.md` | 项目简介、目录说明、运行和打包方法 |
| `AGENTS.md` | 后续 Codex 对话需要遵循的项目约定 |
| `docs/` | 需求、设计图、实施计划和需要长期保留的决策。原始需求见 [设想.txt](docs/设想.txt) |
| `work/` | 临时原型、调试日志、待筛选的截图和手动保存的临时安装包。该目录由 Git 忽略 |
| `pubspec.yaml` | Flutter 项目配置、依赖和随 App 打包的资源清单 |
| `lib/` | Android 和 iOS 共用的 Dart 源码 |
| `android/`、`ios/` | 各平台的工程文件、权限和打包配置，由 Flutter 工具初始化 |
| `assets/` | App 运行时自带的图片、字体等资源，使用时在 `pubspec.yaml` 声明 |
| `test/`、`integration_test/` | 单元测试、界面组件测试，以及在设备或模拟器上运行的集成测试 |
| `build/`、`.dart_tool/` | 构建产物和工具缓存，由 Flutter 工具生成并由 Git 忽略 |

## 放置示例

- 聊天页、输入框和聊天页状态可以放在 `lib/ui/chat/`。设置页放在 `lib/ui/settings/`。
- 调用模型 API、读写本地会话等数据访问代码可以放在 `lib/data/`，具体子目录随功能增加。
- 打算写进文档的聊天界面草图放在 `docs/`。App 运行时要显示的内置图片放在 `assets/`。调试时随手截的图放在 `work/`。
- 用户填写的真实 API Key、聊天记录和上传文件属于设备运行数据。开发时用虚构密钥和样例文件进行测试。

以上是本项目的约定。Flutter 的界面和数据分层可参考 [应用架构指南](https://docs.flutter.dev/app-architecture/guide)，资源与测试分别参见 [资源打包](https://docs.flutter.dev/ui/assets/assets-and-images) 和 [测试指南](https://docs.flutter.dev/testing/overview)。

## 许可证

本项目采用 [MIT 许可证](LICENSE)。第三方依赖适用各自的许可证。
