# Foundry PTU 部署

使用 [foundry_ptu.sh](foundry_ptu.sh) 创建或删除 Microsoft Foundry 的 PTU 模型部署。
脚本创建 `GlobalProvisionedManaged` 部署，并使用同一账户中同模型、同版本的
`GlobalStandard` 部署作为流量溢出目标。

## 运行准备

- Bash 和 Azure CLI。使用 `az login --tenant <tenant-id>` 登录目标租户。
- `--dry-run` 仍会读取 Azure；实际部署或删除时还需相应的权限。
- 在 Azure 门户打开 Foundry **账户**的 **Resource JSON**，复制 **Resource ID**
  作为 `RESOURCE_ID`。它以 `/accounts/<account-name>` 结尾，不是项目 ID 或 URL。
- `MODEL` 为同时支持 `GlobalProvisionedManaged` 和 `GlobalStandard` 的 OpenAI 模型 ID。

以下命令均在仓库根目录执行：

```bash
./deployments/foundry_ptu.sh --help

RESOURCE_ID='/subscriptions/<subscription-id>/resourceGroups/<resource-group>/providers/Microsoft.CognitiveServices/accounts/<account-name>'
MODEL='<model-id>'
```

## 部署

先预览，不创建资源：

```bash
./deployments/foundry_ptu.sh deploy "$RESOURCE_ID" --model "$MODEL" --dry-run
```

确认目标、版本和容量后，去掉 `--dry-run` 创建部署（可能产生费用）：

```bash
./deployments/foundry_ptu.sh deploy "$RESOURCE_ID" --model "$MODEL" --wait
```

默认的部署名为 `<model>-ptu`，溢出目标为 `<model>-global-standard`。脚本会创建或
复用溢出目标，等它就绪后才创建 PTU 部署。`--wait` 还会等待 PTU 就绪，最多 10 分钟。
新建部署默认使用模型目录中的最小容量。可用 `--model-version` 指定版本，
用 `--ptu` 和 `--spillover-capacity` 指定新建部署的容量。

## 删除

先预览要删除的部署：

```bash
./deployments/foundry_ptu.sh delete "$RESOURCE_ID" --model "$MODEL" --dry-run
```

确认后，将 `--dry-run` 换为 `--yes`：

```bash
./deployments/foundry_ptu.sh delete "$RESOURCE_ID" --model "$MODEL" --yes
```

如果创建 PTU 部署时使用了 `--name`，删除时请传入同一个名称。删除只移除 PTU 部署，
保留 Global Standard 溢出部署。
