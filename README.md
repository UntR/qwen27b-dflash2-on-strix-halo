# Qwen3.8-27B + DFlash2 on AMD Strix Halo

[中文说明](README.zh-CN.md)

A small, reproducible recipe for serving **Qwen3.8-27B UD-Q5_K_XL** with the **Qwen3.8-27B DFlash2 Q4_K_M** draft model on an AMD Ryzen AI Max+ 395 (Strix Halo), using `llama.cpp` and the Vulkan/RADV backend.

This repository contains only documentation and helper scripts. It does not redistribute model weights, runtime binaries, or private machine configuration.

## What this setup is

- Target model: [`unsloth/Qwen3.8-27B-GGUF`, `UD-Q5_K_XL`](https://huggingface.co/unsloth/Qwen3.8-27B-GGUF/blob/main/Qwen3.8-27B-UD-Q5_K_XL.gguf)
- Draft model: [`incoai/Qwen3.8-27B-DFlash2-GGUF`, `Q4_K_M`](https://huggingface.co/incoai/Qwen3.8-27B-DFlash2-GGUF/blob/main/Qwen3.8-27B-DFlash2-Q4_K_M.gguf)
- Runtime: a DFlash2-capable `llama.cpp` build
- GPU backend used here: **Vulkan with Mesa RADV**, not ROCm/HIP
- Concurrency: one request slot (`-np 1`)
- Recommended draft block for this machine: `--spec-draft-n-max 4`

The target quantization is roughly 5-bit. It is not FP4, and DFlash2 is not another weight quantization format. DFlash2 is a speculative decoding method layered on top of the quantized target model.

## How DFlash2 works

Autoregressive decoding normally runs the large target model once per generated token. For a dense model, that repeatedly streams nearly all target weights from memory.

DFlash2 changes the schedule:

1. A small, target-specific draft model uses hidden states from Qwen3.8-27B.
2. It proposes a block of token candidates in one forward pass.
3. The 27B target model verifies those positions together in a batch.
4. The runtime accepts the longest valid prefix and corrects the first mismatch.

Accepted tokens still come from the target model's distribution. The speedup comes from amortizing expensive target-model work across several positions, not from skipping verification or changing the target into a smaller model.

The drafter is trained for this exact target family. Do not treat it as a universal draft model for unrelated GGUFs.

## Measured result

The following numbers are observations from one 128 GB Ryzen AI Max+ 395 system, not a general guarantee:

| Configuration | Weighted decode | Observed range | Draft acceptance |
| --- | ---: | ---: | ---: |
| DFlash2, `n=4` | **26.63 tok/s** | 23.49–29.14 tok/s | 58.90% |
| DFlash2, `n=7` | 22.82 tok/s | 19.46–26.29 tok/s | 41.75% |

A repeated 2048-token coding prompt produced 30.40 tok/s in one run and 20.91 tok/s in another. Treat 30 tok/s as a favorable observation, not sustained throughput. There is no same-build, same-prompt non-DFlash baseline in this repository, so it does **not** claim a local “200% faster” result.

## Prerequisites

- Linux on AMD Strix Halo
- Read access to `/dev/dri`
- `curl`, `sha256sum`, and `ss`
- Around 22 GB for the two GGUF files, plus room for the runtime and KV cache
- A DFlash2-capable `llama-server`

For Strix Halo, the simplest known route is the portable Vulkan build from [`Nathanw1014/strix-halo-llamacpp`](https://github.com/Nathanw1014/strix-halo-llamacpp). Download the latest Vulkan portable archive from its [Releases page](https://github.com/Nathanw1014/strix-halo-llamacpp/releases), then verify that its bundled RADV backend is selected rather than CPU fallback.

DFlash2 support is still moving upstream. Track [`llama.cpp` PR #27342](https://github.com/ggml-org/llama.cpp/pull/27342) and the current [`llama.cpp` speculative decoding documentation](https://github.com/ggml-org/llama.cpp/blob/master/docs/speculative.md) before swapping runtimes.

## Download the models

With the Hugging Face CLI installed:

```bash
hf download unsloth/Qwen3.8-27B-GGUF \
  Qwen3.8-27B-UD-Q5_K_XL.gguf \
  --local-dir ./models

hf download incoai/Qwen3.8-27B-DFlash2-GGUF \
  Qwen3.8-27B-DFlash2-Q4_K_M.gguf \
  --local-dir ./models
```

Reference hashes for the artifacts used in the test:

```text
8601193d3d5760c37fb8ce1b43afebc69df5fb24e1fbc5a547c32e2200305276  Qwen3.8-27B-UD-Q5_K_XL.gguf
18a380efc9b7ed8d88677fc895f5c11ae170653434ee378f7348f715c14d0594  Qwen3.8-27B-DFlash2-Q4_K_M.gguf
```

Verify them locally:

```bash
sha256sum ./models/*.gguf
```

## Configure and run

```bash
cp .env.example .env
$EDITOR .env
chmod +x scripts/*.sh
./scripts/start-server.sh
./scripts/healthcheck.sh
```

The helper starts `llama-server` in the background and writes only a PID file and log under the repository. The effective core command is:

```bash
llama-server \
  -m Qwen3.8-27B-UD-Q5_K_XL.gguf \
  -md Qwen3.8-27B-DFlash2-Q4_K_M.gguf \
  -ngl 999 -ngld 999 \
  -fa on \
  -ctk f16 -ctv f16 -ctkd q8_0 -ctvd q8_0 \
  -c 65536 -np 1 -b 4096 -ub 4096 \
  -t 16 -tb 32 --fit off \
  --jinja --metrics \
  --spec-type draft-dflash --spec-draft-n-max 4 \
  --host 127.0.0.1 --port 8080
```

Test the OpenAI-compatible endpoint:

```bash
curl http://127.0.0.1:8080/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{
    "model": "qwen3.8-27b-q5-dflash2",
    "messages": [{"role": "user", "content": "Write a short hello."}],
    "max_tokens": 128
  }'
```

Stop only the process recorded by this repository:

```bash
./scripts/stop-server.sh
```

The stop helper checks the recorded process command line against the configured server, target model, draft model, alias, and port before sending `SIGTERM`. It never uses `pkill`.

## LAN access

The default bind address is `127.0.0.1`. To expose the server on a trusted LAN, set `BIND_HOST=0.0.0.0` in `.env`, restrict the port with your firewall, and access it through the host's LAN address.

`llama-server` is not made private merely by using a non-default port. Do not expose this unauthenticated endpoint directly to the internet.

## Tuning notes

- Start with `DRAFT_N_MAX=4`. A longer block did worse in the measured workload because acceptance fell faster than verification amortization improved.
- Keep `PARALLEL=1` when optimizing interactive single-user decode latency. More slots change memory use and throughput behavior.
- A 65,536-token context reserves substantial KV memory. Lower `CONTEXT_SIZE` if you do not need it.
- Confirm GPU offload in the server log. CPU fallback can start successfully while performing much worse.
- Compare configurations with the same prompt, output length, context, sampler, runtime build, and concurrency.
- DFlash2 improves decode, not model loading or prompt prefill in the same way.

## Sources

- [DFlash 2 project and paper links](https://github.com/z-lab/dflash)
- [DFlash2 GGUF model card](https://huggingface.co/incoai/Qwen3.8-27B-DFlash2-GGUF)
- [Qwen3.8-27B GGUF repository](https://huggingface.co/unsloth/Qwen3.8-27B-GGUF)
- [Strix Halo llama.cpp builds and notes](https://github.com/Nathanw1014/strix-halo-llamacpp)
- [`llama.cpp` speculative decoding documentation](https://github.com/ggml-org/llama.cpp/blob/master/docs/speculative.md)
- [`llama.cpp` DFlash2 pull request](https://github.com/ggml-org/llama.cpp/pull/27342)

