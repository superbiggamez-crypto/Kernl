# iOS secrets generation

`generate_secrets.py` runs in the Runner target's **Generate Secrets** build phase, before sources are compiled.

In Codemagic, store the NIM API key as a secure environment variable named `NVIDIA` in the `main` variable group. That group is referenced by `workflows.kernl-ios.environment.groups` in `codemagic.yaml`. The script reads `NVIDIA` directly.

The build phase invokes:

```sh
/usr/bin/python3 "$SRCROOT/scripts/generate_secrets.py"
```

Python is used deliberately: the previous `xcrun swift` invocation could fail on Codemagic with `unable to load standard library for target arm64-apple-macosx...` when the selected Xcode/Command Line Tools SDKs disagreed.

Every build creates a fresh random mask, splits it into three XOR shares, and writes `ios/Runner/Generated/KernlSecrets.swift` with only the masked bytes and shares. The generated file is gitignored and must never be committed. If `NVIDIA` is not set, the generated `KernlSecrets.nimKey()` returns `nil`.
