---
name: dotnet-csharp
description: Build and test offline zero-dependency .NET (C#) console, library, and domain projects with a Makefile. Use when creating or editing .csproj or .cs files.
---

# .NET (C#) + Makefile Guide

## Minimal `App.csproj` (TargetFramework `net11.0`, zero NuGet deps)

```xml
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <OutputType>Exe</OutputType>
    <TargetFramework>net11.0</TargetFramework>
    <ImplicitUsings>enable</ImplicitUsings>
    <Nullable>enable</Nullable>
  </PropertyGroup>
</Project>
```

## Minimal `Makefile` (literal TAB on recipe lines)

```makefile
.PHONY: check test

check:
	dotnet build --nologo -v quiet

test:
	dotnet run --nologo
```

## Idiomatic .NET / C# Rules

- Only ONE file (`Program.cs`) may have top-level statements; put all other types in `src/<Name>.cs` and `tests/<Name>Tests.cs` under file-scoped `namespace App;`.
- Prefer `readonly record struct` for value objects, `record` for immutable models, and primary constructors where concise; positional `record` properties are `init`-only, so update them with `item with { Prop = val }` rather than direct assignment.
- Respect `<Nullable>enable</Nullable>`: annotate nullable types (`string?`), validate arguments (`ArgumentNullException.ThrowIfNull`, `InvalidOperationException`), and avoid nullability warnings.
- For offline zero-NuGet tests, NEVER write `using Xunit;`, `using NUnit;`, or `Assert.*`. Put plain `if (!(cond)) throw new Exception("...");` checks in `tests/<Name>Tests.cs` (`public static void Run()`) and call `App.<Name>Tests.Run(); Console.WriteLine("OK");` from `Program.cs`.
- Verify with `LC_ALL=C make check && make test`.
