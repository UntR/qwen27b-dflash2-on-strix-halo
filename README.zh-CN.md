# 在 AMD Strix Halo 上运行 Qwen3.8-27B + DFlash2

[English](README.md)

这是一套尽量精简、可复现的部署方案：在 AMD Ryzen AI Max+ 395（Strix Halo）上，通过 `llama.cpp` 的 Vulkan/RADV 后端运行 **Qwen3.8-27B UD-Q5_K_XL**，并搭配 **Qwen3.8-27B DFlash2 Q4_K_M** 草稿模型。

仓库只包含说明和辅助脚本，不分发模型权重、运行时二进制或任何私有机器配置。

## 这套方案是什么

- 目标模型：[`unsloth/Qwen3.8-27B-GGUF` 的 `UD-Q5_K_XL`](https://huggingface.co/unsloth/Qwen3.8-27B-GGUF/blob/main/Qwen3.8-27B-UD-Q5_K_XL.gguf)
- 草稿模型：[`incoai/Qwen3.8-27B-DFlash2-GGUF` 的 `Q4_K_M`](https://huggingface.co/incoai/Qwen3.8-27B-DFlash2-GGUF/blob/main/Qwen3.8-27B-DFlash2-Q4_K_M.gguf)
- 运行时：支持 DFlash2 的 `llama.cpp`
- 本次实测后端：**Mesa RADV 上的 Vulkan**，不是 ROCm/HIP
- 并发：单请求槽（`-np 1`）
- 这台机器建议的草稿块长度：`--spec-draft-n-max 4`

目标模型大约是 5-bit 量化。它不是 FP4；DFlash2 也不是另一种权重量化格式，而是叠加在量化目标模型之上的推测解码方法。

## DFlash2 的工作逻辑

普通自回归解码每生成一个 token，通常都要完整运行一次大模型。对于 Dense 模型，这意味着反复从内存读取接近全部的目标模型权重。

DFlash2 改变的是执行节奏：

1. 一个与目标模型绑定的小型草稿模型读取 Qwen3.8-27B 的隐藏状态。
2. 它一次前向提出一组 token 候选。
3. 27B 目标模型批量验证这些位置。
4. 运行时接收最长的有效前缀，并在第一次不匹配的位置纠正结果。

最终被接收的 token 仍来自目标模型的分布。加速来源是把昂贵的目标模型计算摊到多个位置上，而不是跳过验证，也不是把 27B 偷换成更小的模型。

这个草稿模型是针对特定目标模型训练的，不能把它当成适用于任意 GGUF 的通用插件。

## 实测结果

下面是单台 128 GB Ryzen AI Max+ 395 的观测数据，不代表所有机器都能复现：

| 配置 | 加权解码速度 | 观测范围 | 草稿接收率 |
| --- | ---: | ---: | ---: |
| DFlash2，`n=4` | **26.63 tok/s** | 23.49–29.14 tok/s | 58.90% |
| DFlash2，`n=7` | 22.82 tok/s | 19.46–26.29 tok/s | 41.75% |

同一个 2048-token 编程提示重复运行时，一次得到 30.40 tok/s，另一次是 20.91 tok/s。因此 30 tok/s 只能视为有利场景下的一次观测，不能当成稳定吞吐。仓库里没有同版本、同提示、同参数的非 DFlash 基线，所以这里**不宣称**本机获得了“200% 提升”。

## 前置条件

- AMD Strix Halo Linux 主机
- 对 `/dev/dri` 有读取权限
- 已安装 `curl`、`sha256sum` 和 `ss`
- 两个 GGUF 约需 22 GB，此外还要给运行时和 KV Cache 留空间
- 支持 DFlash2 的 `llama-server`

Strix Halo 上目前较简单的路径是使用 [`Nathanw1014/strix-halo-llamacpp`](https://github.com/Nathanw1014/strix-halo-llamacpp) 提供的 Vulkan 便携构建。从其 [Releases 页面](https://github.com/Nathanw1014/strix-halo-llamacpp/releases)下载最新版 Vulkan portable 压缩包，并确认实际加载的是随包提供的 RADV 后端，而不是 CPU 回退。

DFlash2 的上游支持仍在变化。更换运行时时，请先查看 [`llama.cpp` PR #27342](https://github.com/ggml-org/llama.cpp/pull/27342) 和最新的 [`llama.cpp` 推测解码文档](https://github.com/ggml-org/llama.cpp/blob/master/docs/speculative.md)。

## 下载模型

安装 Hugging Face CLI 后执行：

```bash
hf download unsloth/Qwen3.8-27B-GGUF \
  Qwen3.8-27B-UD-Q5_K_XL.gguf \
  --local-dir ./models

hf download incoai/Qwen3.8-27B-DFlash2-GGUF \
  Qwen3.8-27B-DFlash2-Q4_K_M.gguf \
  --local-dir ./models
```

本次实测文件的参考哈希：

```text
8601193d3d5760c37fb8ce1b43afebc69df5fb24e1fbc5a547c32e2200305276  Qwen3.8-27B-UD-Q5_K_XL.gguf
18a380efc9b7ed8d88677fc895f5c11ae170653434ee378f7348f715c14d0594  Qwen3.8-27B-DFlash2-Q4_K_M.gguf
```

本地校验：

```bash
sha256sum ./models/*.gguf
```

## 配置与启动

```bash
cp .env.example .env
$EDITOR .env
chmod +x scripts/*.sh
./scripts/start-server.sh
./scripts/healthcheck.sh
```

辅助脚本会在后台启动 `llama-server`，只在仓库目录下写入 PID 文件和日志。核心命令等价于：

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

测试 OpenAI 兼容接口：

```bash
curl http://127.0.0.1:8080/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{
    "model": "qwen3.8-27b-q5-dflash2",
    "messages": [{"role": "user", "content": "请简短地打个招呼。"}],
    "max_tokens": 128
  }'
```

只停止由本仓库记录的进程：

```bash
./scripts/stop-server.sh
```

停止脚本会先把目标进程的命令行与配置中的运行程序、目标模型、草稿模型、别名和端口逐项比对，再发送 `SIGTERM`。脚本不会使用 `pkill`。

## 局域网访问

默认只监听 `127.0.0.1`。如果要在可信局域网内访问，把 `.env` 中的 `BIND_HOST` 改为 `0.0.0.0`，用防火墙限制端口，再通过主机的局域网地址访问。

使用非默认端口并不等于增加了身份验证。不要把这个未鉴权接口直接暴露到公网。

## 调优说明

- 从 `DRAFT_N_MAX=4` 开始。实测中更长的草稿块让接收率下降得更快，抵消了批量验证的收益。
- 优化单用户交互解码速度时，先保持 `PARALLEL=1`。增加请求槽会改变内存占用和吞吐特征。
- 65,536 上下文会预留大量 KV 内存；不需要时应降低 `CONTEXT_SIZE`。
- 在服务日志中确认 GPU offload。CPU 回退可能正常启动，但性能会差很多。
- 对比参数时，必须保持提示词、输出长度、上下文、采样器、运行时版本和并发一致。
- DFlash2 主要改善 decode，不会以同样方式加速模型加载和 prompt prefill。

## 资料来源

- [DFlash 2 项目与论文入口](https://github.com/z-lab/dflash)
- [DFlash2 GGUF 模型卡](https://huggingface.co/incoai/Qwen3.8-27B-DFlash2-GGUF)
- [Qwen3.8-27B GGUF 仓库](https://huggingface.co/unsloth/Qwen3.8-27B-GGUF)
- [Strix Halo llama.cpp 构建与说明](https://github.com/Nathanw1014/strix-halo-llamacpp)
- [`llama.cpp` 推测解码文档](https://github.com/ggml-org/llama.cpp/blob/master/docs/speculative.md)
- [`llama.cpp` DFlash2 PR](https://github.com/ggml-org/llama.cpp/pull/27342)

