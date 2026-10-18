# Sample projects — 驗證可攜式工具鏈

每個子目錄對應一個工具鏈的最小範例。執行前請先啟用工具鏈（或直接在 VS Code 內開啟整合終端機，環境已自動注入）：

```bash
source toolchain/activate.sh     # 自工作區根目錄執行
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

> 三個命令中的 `dotnet` / `javac` / `java` / `node` 都應該解析到
> `../tools/` 底下的可攜式版本，而非系統安裝的版本。
> 可用 `command -v dotnet java node` 快速確認。
