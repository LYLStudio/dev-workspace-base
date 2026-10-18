# 可攜式基礎開發環境（WSL2 / Linux + VS Code）

把工作區內部的 **dotnet 10 SDK**、**JDK 25（Eclipse Temurin，商業友善）**、
**Node.js（最新穩定版）** 全部安裝在 `./tools/` 下，整個資料夾拷貝到任何
WSL／Linux 機器都能重建，**不需要**修改系統設定，也**不需要**在 VS Code
做任何複雜加工——打開工作區即用。

```
test-context/
├── setup.sh          # 一鍵安裝／更新全部 SDK 到 ./tools（幂等、支援 x64/arm64）
├── activate.sh       # source activate.sh 後，目前 shell 使用工具鏈（可 deactivate）
├── verify.sh         # 版本檢查 + 冒煙測試
├── tools/            # 實際的 SDK（不進 git，可重新下載）
│   ├── dotnet/       #   .NET 10 SDK（含 shared frameworks、SDKs）
│   ├── jdk/current -> jdk-25.x.y.z+z    #  Eclipse Temurin 25
│   └── node/current -> node-vX.Y.Z-linux-arch
├── sample/           # 三個工具鏈的最小 hello-world（見 sample/README.md）
└── .vscode/
    ├── settings.json # 終端機 PATH、JAVA_HOME、DOTNET_ROOT、java.home 等
    └── extensions.json
```

## 快速開始

```bash
bash setup.sh          # 首次安裝（約幾百 MB 下載；重跑會自動跳過）
source activate.sh     # 目前終端機啟用
bash verify.sh         # 驗證三套工具鏈
```

VS Code 使用者：**什麼都不用做**。`.vscode/settings.json` 已將
`PATH`／`JAVA_HOME`／`DOTNET_ROOT` 注入整合終端機，並把 Java 語言伺服器
（`java.home`）指向工作區 JDK，因此終端機與 IDE 內建命令（`dotnet build`、
`mvn`、`npm`…）全部使用本地工具鏈。

## 版本鎖定與升級

所有版本都由 `setup.sh` 在安裝時解析並記錄在 `tools/versions.txt`：

| 工具    | 預設             | 鎖版方式                                   |
| ------- | ---------------- | ------------------------------------------ |
| .NET    | 10.0 channel 最新 | `DOTNET_CHANNEL=10.0 bash setup.sh`        |
| JDK     | Temurin 25 最新  | `JDK_VERSION=25 bash setup.sh`             |
| Node.js | nodejs.org 最新  | `NODE_VERSION=24.13.0 bash setup.sh`       |

要升級到次版，例如 JDK 26：`JDK_VERSION=26 FORCE=1 bash setup.sh`
（`FORCE=1` 會先清掉舊版本再重裝）。
每個工具都放在獨立目錄且以 `current` 軟鏈接指認，因此可以並排安裝多個
大版本後只改 `current` 指向即可切換：

```bash
cd tools/jdk && ln -sfn jdk-26.0.2+7 current     # 切到 26
cd tools/jdk && ln -sfn jdk-25.0.4.1+1 current   # 切回 25
```

## 移植到另一台機器

```bash
# 方式 A：整包拷貝（含 tools/）
scp -r test-context/ user@newbox:~/

# 方式 B：只拷貝來源，到新機器重建
git clone <repo> && cd test-context && bash setup.sh
```

## 在終端機裡使用（不用 VS Code）

```bash
source activate.sh     # 啟用
dotnet --list-sdks     # 確認版本
deactivate             # 退出（還原 PATH）
```
