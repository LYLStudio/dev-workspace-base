# Sample projects — 驗證可攜式工具鏈

每個子目錄對應一個工具鏈的最小範例。執行前請先啟用工具鏈（或直接在 VS Code 內開啟整合終端機，環境已自動注入）：

```bash
source toolchain/activate.sh     # Linux / macOS：自工作區根目錄執行
```

```powershell
. .\toolchain\activate.ps1       # Windows PowerShell：自工作區根目錄執行
```

```bat
toolchain\activate.bat           # Windows cmd.exe
```

## .NET 10

```bash
cd sample/dotnet
dotnet run
```

## Java 25 (Temurin)

```bash
cd sample/java
javac -d build Hello.java
java -cp build Hello
```

## Node.js

```bash
cd sample/node
node hello.js
```

## Python (uv 管理)

```bash
cd sample/python
python hello.py

# 建立／切換虛擬環境（activate.sh 已提供以下指令）
venvnew myproj            # 用預設 Python 建立名為 myproj 的 venv 並切換
venvnew legacy 3.9        # 指定特定 Python 版本
venvlist                  # 列出所有 venv（* 為目前啟用）
venvswitch .venv          # 切回預設 venv
uv pip install requests   # 向目前 venv 安裝套件
```

> 四組命令中的 `dotnet` / `javac` / `java` / `node` / `python` 都應該解析到
> `~/.devtoolchain/`（Windows：`%USERPROFILE%\.devtoolchain\`）底下的可攜式版本，
> 而非系統安裝的版本。
> 可用 `command -v dotnet java node python`（bash）或 `Get-Command dotnet, java, node, python`（PowerShell）快速確認。
> Python 的「目前 venv」由 `~/.devtoolchain/python/current` 符號鏈接（Windows 為目錄 junction）決定，
> `venvswitch` 只重新指認該鏈接即可瞬間切換，不需重新下載。
