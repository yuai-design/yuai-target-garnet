# yuai-target-garnet

Garnet UI output port driver and `garnet.port.json` manifest for [Yuai](https://github.com/yuai-design/yuai).

Depends on [`yuai-source-crystal`](https://github.com/yuai-design/yuai-source-crystal) for the `Yuai::VM` FFI runtime and `yuai-codegen-crystal`.

## Checking `.yuai` UI against Garnet

Reference `garnet.port.json` in your project's `yuai.toml`:

```toml
targets = ["web", "garnet"]
ports = ["lib/yuai-target-garnet/garnet.port.json"]
```

Then run:

```sh
yuai check ./src/Main.yuai
```
