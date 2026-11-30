# Azure AI Foundry 运维工具

使用 Azure CLI 管理 Microsoft Foundry / Azure OpenAI 资源。
网络和内容过滤脚本默认只读预览，实际修改需显式指定 `--apply`。
PTU 脚本需显式指定 `--dry-run` 才会只读预览。以下命令均在仓库根目录执行。

## 目录导航

| 目录 | 用途 | 使用说明 |
| --- | --- | --- |
| [networking/](networking/) | 配置 IP 白名单或允许所有网络，包含离线测试 | [中文](networking/README.zh-CN.md) / [English](networking/README.md) |
| [guardrails/](guardrails/) | 配置内容过滤策略并分配到模型部署，包含离线测试 | [English](guardrails/README.md) |
| [deployments/](deployments/) | 创建或删除 PTU 部署，配置 Global Standard 溢出 | [使用说明](#ptu-部署) |

源码与对应的 `test_*.py` 测试保留在各功能目录中。

## 运行准备

- 网络和内容过滤脚本需要 Python 3.9 或更高版本，无需安装额外的 pip 包。
- PTU 脚本需要 Bash。
- Azure CLI，使用 `az login --tenant <tenant-id>` 登录目标租户。
- 目标资源所需的读取与写入权限，详见各功能文档。

先查看帮助，再按功能文档进行只读预览：

```bash
python3 networking/set_foundry_ip_allowlist.py --help
python3 guardrails/apply_lowest_guardrail.py --help
./deployments/foundry_ptu.sh --help
```

应用前检查目标范围和变更内容。网络规则可能中断现有客户端连接；
内容过滤配置可能受 Azure 审批和平台管理的控制限制。

## PTU 部署

使用 Foundry **账户**的 ARM 资源 ID（不是项目 ID 或 URL），以及同时支持
`GlobalProvisionedManaged` 和 `GlobalStandard` 的 OpenAI 模型 ID：

```bash
ACCOUNT_ID='/subscriptions/<subscription-id>/resourceGroups/<resource-group>/providers/Microsoft.CognitiveServices/accounts/<account-name>'
MODEL='<model-id>'

./deployments/foundry_ptu.sh deploy "$ACCOUNT_ID" --model "$MODEL" --dry-run
./deployments/foundry_ptu.sh delete "$ACCOUNT_ID" --model "$MODEL" --dry-run
```

预览仍需登录 Azure CLI 并能读取目标账户。确认后，部署时去掉 `--dry-run`，
删除时将 `--dry-run` 换为 `--yes`。
部署默认创建 `<model>-ptu`，并创建或复用同版本的 `<model>-global-standard` 作为溢出目标。
删除只移除 PTU 部署，保留溢出部署。

## 本地运行文件

备份和日志不提交到 Git，统一存放在被忽略的 `.local/` 目录：

```text
.local/
├── networking/
│   └── backups/    # 网络配置备份
└── logs/          # 本地运行日志
```

现有根目录网络备份和 `a.log` 已归档至上述对应目录，文件名保留不变。
这些目录不会随 Git 克隆创建，使用前先创建：

```bash
mkdir -p .local/networking/backups .local/logs
```

网络脚本仍默认在当前工作目录生成备份。建议在应用命令中追加
`--backup-file .local/networking/backups/<unique-name>.json`；
每次使用不同文件名，脚本不会覆盖已有备份。
根目录默认命名的备份、验证输出及 `*.log` 同样被忽略。
备份包含网络配置和资源标识，请妥善保管；归档不会自动恢复 Azure 配置。

## 离线测试

分别发现两个功能目录中的测试，无需连接 Azure：

```bash
python3 -m unittest discover -s networking -p 'test_*.py' -v
python3 -m unittest discover -s guardrails -p 'test_*.py' -v
```
