# .NET (C#) Example

Minimal offline .NET console app with a static ledger utility and self-contained tests.

- `App.csproj`: SDK-style .NET project (no external NuGet dependencies)
- `src/Ledger.cs`: ledger calculations (`Ledger.Total`)
- `tests/test_Ledger.cs`: companion test assertions
- `Program.cs`: runs `LedgerTests.Run()`

## Build & Test

```sh
dotnet build --nologo -v quiet
dotnet run --nologo
```
