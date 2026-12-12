# Swift 质量与维护规范

## 工具链与交付

SwiftPM 清单使用 tools 6.0 和 `swiftLanguageModes: [.v6]`。库、Demo、宿主测试、UI 测试与独立包测试默认按 Swift 6 编译，最低工具链为 Xcode 16.0，部署目标为 iOS / iPadOS 15.0。消费方链接 `JavascriptBridgeKit` 产品。唯一的 Swift 运行时 target 随包复制 `Resources/bridge.js`。宿主可直接打开已生成的 Demo 工程运行离线 UIKit 和 SwiftUI 页面。

`Examples/BridgeDemo/project.yml` 是工程源。用 XcodeGen 2.49.0 生成并交付完整工程与共享 scheme。验证命令从清单、工程及实际 Swift 驱动读取语言、警告和部署设置。一次运行在独立目录内保存日志与结果包，隔离消费使用全新的构建目录和系统工具 PATH。

## 源码与公开契约

- 使用 Xcode 26.6（17F113）随附的 swift-format 6.3.0 和根 `.swift-format`。四空格缩进、120 列行宽、空行上限一行，保留多行字符串内容。`Scripts/format-swift.sh --check` 只读检查，`--write` 修改并复检包清单、库、包测试、Demo 和两个 Demo 测试目录内的 Swift 源。
- 升级格式器时对比 Swift 前端解析的嵌入 JavaScript 字符串值，验证带空格的新源文件会被检查、写入可重复，工程产物可重新生成。
- 每个显式公开符号及枚举分支就地写中文 DocC，说明调用方能观察到的行为。按声明补全参数、结果、异常，涉及 WebKit 或任务时说明隔离、所有权、重入与取消。DocC 严格构建检查符号链接和当前源码的文档覆盖。
- `WebBridge` 的可变状态归 MainActor。状态观察者在 MainActor 同步执行，支持 `@Sendable`、同步重入和弱捕获。赋值后可读取 `state` 取得当前值。宿主结束页面时同步调用 `invalidate()`。
- `Engine` 负责会话决策，`Runtime` 持有任务和执行命令，`WebKit` 负责核实实际视图、导航与 frame。审查 `Task.cancel()`、`Codable`、观察者和跨端投递时，逐个核对同步重入之后的身份与状态。旧记录的回收不得依赖新会话仍有效。
- 多方法注册以整批为单位校验名称与冲突。`WebBridge.unregister(_:)` 按名称移除当前处理器，即使该名称已由其他模块重用。模块清理时用 `BridgeRegistration.uninstall()`，它只移除仍属于本批的方法，可重复调用。补充端到端测试时同时验证卸载、重用名称、未结束的旧执行和页面释放。
- 按会话、文档与执行记录身份处理异步完成。逻辑等待可立即结束，物理槽持续到传输完成或通道退役，执行 ID 持续到原 handler 退出。用具名方法、`Codable & Sendable` DTO 和已协商事件扩展业务。协议 v1 的容量、授权顺序和错误优先级见[架构](architecture.md)及[通信契约](../../Contracts/v1/README.md)。

## 验证与发布

在本地执行 `Scripts/verify.sh`，或[按改动选择检查](implementation-plan.md)。脚本在终端打印本次结果目录。检查失败时先读 `environment.log`，再按命令定位 `logs/` 中的分阶段日志。

发布前在同一份干净提交上分别验证 Xcode 16.0 编译和 iOS 15.0 运行。保留实际工具链、模拟器系统、回环 HTTPS 测试和两套测试结果包。具体命令及尚未覆盖的环境见[发布前验证](../verification.md#发布前验证)。
