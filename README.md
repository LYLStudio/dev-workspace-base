# 可攜式基礎開發環境（Linux / WSL2 / macOS / Windows + VS Code）

把 **dotnet 10 SDK**、**JDK 25（Eclipse Temurin，商業友善）**、
**Node.js（最新穩定版）**、**Python（uv 管理、自包含、支援 venv 快速切換）**
安裝到**使用者層共享目錄** `~/.devtoolchain`（Windows 為 `%USERPROFILE%\.devtoolchain`；
可用 `DEVTOOLCHAIN_HOME` 覆寫），
**同一台機器上的所有專案共用同一份工具鏈**，無需重複下載；
新機器跑一次 `bash toolchain/setup.sh`（Windows：`setup.ps1`）即可重建，
**不需要**修改系統設定，也**不需要**在 VS Code 做任何複雜加工。

> 支援平台：**Linux（含 WSL2）**、**macOS（Intel x64 / Apple Silicon arm64）**
> 與 **Windows（x64 / arm64）**。
> `setup.sh` / `setup.ps1` 會自動偵測 OS 與架構並下載對應的官方建置；
> 四套工具鏈（.NET / Temurin / Node.js / uv+CPython）皆有 x64 與 arm64 原生版本。
> CI（`.github/workflows/ci.yml`）在 ubuntu-latest、macos-latest 與 windows-latest 上持續驗證。

> 環境包的資產分兩層：
> - `toolchain/`（腳本，隨任一專案複製即可用）
> - `~/.devtoolchain/`（SDK 實體，一次安裝、跨專案共用，不進 git）

```
# 任一專案（本專案 / 新專案）
my-project/
├── toolchain/        # 環境包腳本（可拷貝到任何專案）
│   ├── setup.sh      # 一鍵安裝／更新全部 SDK（Linux/macOS；幂等、x64/arm64）
│   ├── setup.ps1     # 一鍵安裝／更新全部 SDK（Windows；幂等、x64/arm64）
│   ├── activate.sh   # source 之後目前 shell 使用工具鏈（可 deactivate、含 venv 切換）
│   ├── activate.ps1  # PowerShell：. .\activate.ps1（可 deactivate、含 venv 切換）
│   ├── activate.bat  # cmd.exe：toolchain\activate.bat（薄包裝，呼叫 activate.ps1）
│   ├── verify.sh     # 版本檢查（存在性 + 版本報表，不需先 activate）
│   └── verify.ps1    # 版本檢查（Windows 版）
├── .vscode/settings.json   # 終端機 PATH、JAVA_HOME、java.jdt.ls.java.home 等
│                             （本專案亦提供 templates/settings.json 供新專案直接複製）
└── <專案內容>/

# 使用者層（一次安裝，所有專案共用）
~/.devtoolchain/            # Windows: %USERPROFILE%\.devtoolchain\
├── dotnet/           # .NET 10 SDK（含 shared frameworks、SDKs）
├── jdk/current -> jdk-25.x.y.z+z    #  Eclipse Temurin 25
├── node/current -> node-vX.Y.Z-{os}-{arch}   # os=linux|darwin|win32, arch=x64|arm64
├── uv/bin/uv         # uv（Python 解譯器／套件管理器，單一靜態二進位）
│                     #   Windows: uv\uv.exe
└── python/
    ├── .venv/        #   預設虛擬環境
    ├── <name>/       #   其他 venv（用 venvnew 建立）
    └── current -> .venv   # 目前啟用的 venv（venvswitch 改變指向）
```

## 快速開始

**Linux / macOS（bash）：**

```bash
bash toolchain/setup.sh          # 首次安裝全部四套（約幾百 MB 下載；重跑會自動跳過）
bash toolchain/setup.sh jdk node # 或只裝需要的：jdk、node、dotnet、python（可混用）
source toolchain/activate.sh     # 目前終端機啟用
bash toolchain/verify.sh         # 驗證全部工具鏈
bash toolchain/verify.sh python  # 或只驗證其中一套
```

**Windows（PowerShell）：**

```powershell
powershell -ExecutionPolicy Bypass -File toolchain\setup.ps1          # 首次安裝全部四套
powershell -ExecutionPolicy Bypass -File toolchain\setup.ps1 jdk node # 或只裝需要的
. .\toolchain\activate.ps1        # 目前 PowerShell 工作區啟用（dot-source）
.\toolchain\activate.bat          # cmd.exe 使用（薄包裝，呼叫 activate.ps1）
powershell -ExecutionPolicy Bypass -File toolchain\verify.ps1         # 驗證全部工具鏈
powershell -ExecutionPolicy Bypass -File toolchain\verify.ps1 python  # 或只驗證其中一套
```

> 工具名稱別名：`java` → jdk、`py`/`uv` → python、`net` → dotnet；
> `bash toolchain/setup.sh --help`（或 `setup.ps1 -Help`）可看完整說明。

## 弱點風險管理：追蹤上游最新版本

安裝時 `setup.sh` 一律解析各上游的**最新穩定版**（.NET 最新 GA SDK、
Temurin 最新 LTS、Node.js 最新 stable、CPython 3.13 最新點版），因此
「新安裝」即已包含當時所有已發布的安全修補。但已安裝的版本不會自動
跟隨上游更新，可用內建的比對功能定期健檢：

```bash
bash toolchain/setup.sh --check-updates           # 比對全部工具鏈 vs 上游
bash toolchain/setup.sh --check-updates node      # 只比對 Node.js
bash toolchain/setup.sh --upgrade                 # 比對後自動強制升級落後者
bash toolchain/verify.sh --check-updates          # verify 亦可附帶比對
```

Windows 對應指令：

```powershell
powershell -ExecutionPolicy Bypass -File toolchain\setup.ps1 -CheckUpdates
powershell -ExecutionPolicy Bypass -File toolchain\setup.ps1 -CheckUpdates node
powershell -ExecutionPolicy Bypass -File toolchain\setup.ps1 -Upgrade
powershell -ExecutionPolicy Bypass -File toolchain\verify.ps1 --check-updates
```

- 報表中 **✘ BEHIND UPSTREAM** 表示已安裝版本落後上游最新版（常見於
  上游發布安全修補之後），exit code 為 1，可用於 CI 守門；
- **✔** 表示與上游一致；**? could not verify** 表示上游查詢失敗（離線等）；
- `--upgrade` 僅對落後的工具 `FORCE` 重裝，其他不受影響；
- 落後時建議動作：`FORCE=1 bash toolchain/setup.sh <tool>` 重裝後重跑
  `--check-updates` 確認。

VS Code 使用者：**什麼都不用做**。`.vscode/settings.json` 已將
`PATH`／`JAVA_HOME`／`DOTNET_ROOT`／`VIRTUAL_ENV`／`UV_PYTHON_INSTALL_DIR`
注入整合終端機（Linux/macOS/Windows 三套分别設定），並把 Java 語言伺服器
（`java.jdt.ls.java.home`）指向 `~/.devtoolchain/jdk/current`、
`python.defaultInterpreterPath` 指向 `~/.devtoolchain/python/current/bin/python`
（Windows 為 `...\python\current\Scripts\python.exe`），因此終端機與 IDE 內建命令
（`dotnet build`、`mvn`、`npm`、`python`…）全部使用共享工具鏈。

> 路徑語法差異（已在上表設定中分別處理）：
> - 終端機環境由 **VS Code 核心** 解析 → 用 `${env:HOME}/.devtoolchain/...`
>   （Windows 上 `${env:HOME}` 對應 `%USERPROFILE%`，路徑分隔符號為 `\`）
> - Java 語言伺服器由 **redhat.java 擴充功能** 解析 → 只認得 `~/` → 用 `~/.devtoolchain/...`

## 新專案初始化

本專案的 `toolchain/` 腳本與 `templates/settings.json` 就是為了「一份工具鏈、N 份專案」而設計：

```bash
# 新機器上（一次）— Linux / macOS
bash toolchain/setup.sh                 # 安裝全部 SDK 到 ~/.devtoolchain
```

```powershell
# 新機器上（一次）— Windows
powershell -ExecutionPolicy Bypass -File toolchain\setup.ps1   # 安裝全部 SDK 到 %USERPROFILE%\.devtoolchain
```

```bash
# 每個新專案（Linux / macOS / Windows 通用）
mkdir my-proj && cd my-proj
cp -r /path/to/dev-workspace-base/toolchain .
mkdir .vscode
cp /path/to/dev-workspace-base/templates/settings.json .vscode/settings.json
# 完事。該專案即可直接使用共享工具鏈。
```

## Python 虛擬環境：快速切換

`setup.sh` 會透過 [uv](https://docs.astral.sh/uv/) 在 `~/.devtoolchain/` 內安裝：
- **uv** 本身（`~/.devtoolchain/uv/bin/uv`，單一靜態二進位，不需系統套件）
- **Python 解譯器**（由 uv 下載到 `~/.devtoolchain/python` 內，完全自包含）
- **預設 venv**（`~/.devtoolchain/python/.venv`，由 `python/current` 符號鏈接指認）

啟用工具鏈後，`activate.sh`（或 Windows 的 `activate.ps1`）會自動載入「目前 venv」，並提供三個小指令：

```bash
venvnew myproj            # 建立名為 myproj 的 venv（用預設 Python），並立即切換
venvnew legacy 3.9        # 建立 venv 並指定 Python 版本（uv 會自動下載對應解譯器）
venvlist                  # 列出所有 venv，* 為目前啟用
venvswitch .venv          # 切回預設 venv
uv pip install requests   # 向「目前 venv」安裝套件
uv python list            # 列出 uv 已管理的 Python 版本
```

> Windows 上 venv 的執行檔位於 `<venv>\Scripts\`（而非 `bin/`），
> `activate.ps1` 與 `verify.ps1` 已自動處理此差異。

**切換是即時的**：`venvswitch` 只重新指認 `python/current` 符號鏈接並更新
`VIRTUAL_ENV`／`PATH`，不會重新下載或重新安裝任何東西——多組 venv 並排存在於
`~/.devtoolchain/python/` 下，隨時切換。VS Code 端若切換 venv 後語言伺服器未跟著更新，
執行 `Python: Select Interpreter` 重新選取 `~/.devtoolchain/python/current/bin/python` 即可。

**提示符號會顯示目前 venv**：啟用後終端機提示符號會加上 `(<venv名稱>)` 前綴
（例如 `(.venv)`、`(myproj)`），一眼看出目前在哪個虛擬環境；`venvswitch` 會即時更新前綴，
`deactivate` 會完整還原原來的提示符號。此行為只在 `PS1`／`$Prompt` 已設定時生效，
不影響使用自訂 prompt 工具（starship、oh-my-zsh 等）或非互動式 shell。

## 版本鎖定與升級

所有版本都由 `setup.sh` 在安裝時解析並記錄在 `~/.devtoolchain/versions.txt`：

| 工具    | 預設             | 鎖版方式                                   |
| ------- | ---------------- | ------------------------------------------ |
| .NET    | 10.0 channel 最新 | `DOTNET_CHANNEL=10.0 bash toolchain/setup.sh` |
| JDK     | Temurin 25 最新  | `JDK_VERSION=25 bash toolchain/setup.sh`    |
| Node.js | nodejs.org 最新  | `NODE_VERSION=26.12.0 bash toolchain/setup.sh` |
| Python  | 最新穩定 CPython | `PYTHON_VERSION=3.13 bash toolchain/setup.sh` |

要升級到次版，例如 JDK 26：`JDK_VERSION=26 FORCE=1 bash toolchain/setup.sh jdk`
（`FORCE=1` 會先清掉舊版本再重裝；加 `jdk` 表示只重裝 JDK，其他工具不受影響）。
離線／隔行環境可用 `OFFLINE=1 bash toolchain/setup.sh` 跳過所有下載，
只驗證並記錄已就位的工具。
每個工具都放在獨立目錄且以 `current` 軟鏈接（Windows 為目錄 junction）指認，
因此可以並排安裝多個大版本後只改 `current` 指向即可切換：

```bash
cd ~/.devtoolchain/jdk && ln -sfn jdk-26.0.2+7 current     # 切到 26
cd ~/.devtoolchain/jdk && ln -sfn jdk-25.0.4.1+1 current   # 切回 25
```

```powershell
# Windows（PowerShell，需系統管理權限或開發者模式才能建立 symlink；
# 一般情況用 junction 即可，setup.ps1 預設使用 junction）
Remove-Item "$env:USERPROFILE\.devtoolchain\jdk\current" -Force -Recurse
New-Item -ItemType Junction -Path "$env:USERPROFILE\.devtoolchain\jdk\current" -Target "$env:USERPROFILE\.devtoolchain\jdk\jdk-26.0.2+7"
```

Python 端建議直接用 `venvswitch`（activate.sh 提供的指令），不必手動改鏈接。

## 移植到另一台機器

```bash
# 方式 A：整包拷貝（含 ~/.devtoolchain/，最快）— 僅限 Linux/macOS 同 OS 同架構
scp -r ~/.devtoolchain user@newbox:~/.devtoolchain
scp -r dev-workspace-base/ user@newbox:~/   # 任一專案即可

# 方式 B：只拷貝專案來源，到新機器重建（全平台通用）
git clone <repo> && cd dev-workspace-base && bash toolchain/setup.sh
```

```powershell
# Windows：方式 B（重建）
git clone <repo>; cd dev-workspace-base
powershell -ExecutionPolicy Bypass -File toolchain\setup.ps1
```

> 注意：
> - **方式 A 僅適用於「同 OS + 同架構」**（例如 Linux x64 → Linux x64）。
>   跨 OS（Linux ↔ macOS ↔ Windows）或跨架構（x64 ↔ arm64）搬移時，二進位不相容，
>   請改用方式 B 到新機器重跑 `setup.sh` / `setup.ps1`（會自動下載對應 OS/架構的建置）。
> - venv 內的部分元資料（如 `pyvenv.cfg` 的 `home`）可能寫入絕對路徑，
>   跨機器搬移後若遇到路徑問題，用 `venvnew <name>` 重建即可（`uv` 會保留
>   已下載的解譯器，重建速度很快）。

## 在終端機裡使用（不用 VS Code）

**Linux / macOS（bash/zsh）：**

```bash
source toolchain/activate.sh     # 啟用
dotnet --list-sdks               # 確認版本
python --version                 # 確認 Python（含 venv 資訊）
venvlist                         # 看有哪些 venv
venvswitch myproj                # 切換 venv
deactivate                       # 退出（還原 PATH、卸除 venv 函式）
```

**Windows（PowerShell）：**

```powershell
. .\toolchain\activate.ps1       # 啟用（dot-source，環境套用到目前工作區）
dotnet --list-sdks               # 確認版本
python --version                 # 確認 Python（含 venv 資訊）
venvlist                         # 看有哪些 venv
venvswitch myproj                # 切換 venv
deactivate                       # 退出（還原 PATH、卸除 venv 函式）
```

**Windows（cmd.exe）：**

```bat
toolchain\activate.bat           # 啟用（薄包裝，內部呼叫 activate.ps1）
dotnet --list-sdks
python --version
```
