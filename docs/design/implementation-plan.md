# 按改动选择检查

在仓库根目录手动运行 `Scripts/verify.sh`。开发时可选择受影响的阶段，例如 `Scripts/verify.sh style docs`。交付前不带参数运行全部常规检查。工具版本、结果位置和最低环境的独立命令见[本地验证指南](../verification.md)。

| 改动范围 | 优先运行的阶段 | 人工复核 |
| --- | --- | --- |
| Swift 公开声明、注释、DocC | `style docs consumer` | 对照[接入示例](../agent-integration.md)检查方法签名、隔离、所有权和错误。用只导入公开模块的 App 编译示例。 |
| 视图安装、代理、来源策略 | `package ios` | 按[宿主接入](host-integration-design.md)验证脚本与代理归属、解绑后的业务交互及下一次导航。 |
| 会话、调度、调用与模块注册 | `package ios` | 对照[行为矩阵](rebuild-plan.md)检查取消重入、编码或解码中换页、重复 ID、模块重装和传输释放。 |
| 报文、网页运行时、类型包 | `web package ios` | 两端共用[协议样本](../../Contracts/v1/README.md)。修改网页源码时，按 [Web SDK 维护说明](../../WebSDK/README.md)同步模板。类型包示例从打包后的 README 提取。 |
| Demo、离线资源、工程或清单 | `style web consumer ios` | 核对 UIKit 和 SwiftUI 的实际操作、首帧及无障碍。改动共享网页资源后用 `node Scripts/demo-pages.mjs --write` 同步离线页面，再运行检查。 |
| 接入指南、示例或维护说明 | 按示例选择 `consumer` 或 `web` | 核对相对链接和标题锚点。从仓库根执行文档中的命令，确认依赖、输出位置和示例结果与说明一致。 |

新增测试文件时，核对共享工程和独立 SwiftPM 的实际用例清单。`ios` 已含包测试，`package` 会在独立 scheme 重跑这些用例。两者的通过数不能直接相加。

## 提交记录

把解决同一个问题的实现、生成资源、测试和说明放在同一条提交里。标题说明行为变化，正文记录原因、影响范围、实际执行的验证和仍待确认的环境。独立改动分别提交，便于逐项复查或撤回。

用 `git log --first-parent main` 查看主线记录，用 `git log --follow -- 文件路径` 追踪单个文件。文档使用仓库相对路径链接源码。每次验证的环境、日志和结果包保留在本地。

[Swift 维护规范](swift6-quality-plan.md) · [架构与源码入口](architecture.md) · [Apple 平台依据](apple-platform-basis.md) · [发布前验证](../verification.md#发布前验证)
