# iOS secrets generation

`GenerateSecrets.swift` runs in the Runner target's **Generate Secrets** build phase, before sources are compiled.

In Codemagic, store the NIM API key as a secure environment variable named `NVIDIA` in the `main` variable group. That group is referenced by `workflows.kernl-ios.environment.groups` in `codemagic.yaml`. The script reads `NVIDIA` directly.

The build phase invokes:

```sh
xcrun swift "$SRCROOT/scripts/GenerateSecrets.swift"
```

Every build creates a fresh 256-bit AES-GCM key, encrypts the API key, and writes `ios/Runner/Generated/KernlSecrets.swift` with only ciphertext, nonce, tag, and three scattered XOR shares. The generated file is gitignored and must never be committed. If `NVIDIA` is not set, the generated `KernlSecrets.nimKey()` returns `nil`.
